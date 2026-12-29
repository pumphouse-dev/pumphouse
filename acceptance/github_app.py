"""Acts as the GitHub App or as a runner. The owner's Google account signs through Cloud KMS, so no key is needed here."""
import base64, hashlib, json, os, pathlib, re, subprocess, tempfile, time, urllib.error, urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[1]
_text = (ROOT / "installation.yaml").read_text()
setting = lambda name: re.search(rf"^ *{name}: *\"?([^\"\s]+)", _text, re.M)[1]
ORG, DOMAIN, ACCEPTED = setting("organization"), setting("domain"), setting("accepted_workflow")
_key = f"projects/{setting('google_project')}/locations/{setting('region')}/keyRings/pumphouse/cryptoKeys/github-app"


def _b64(raw):
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def send(method, url, token, body=None, headers=()):
    request = urllib.request.Request(url, method=method, data=None if body is None else json.dumps(body).encode())
    for name, value in {"Authorization": f"Bearer {token}", "Content-Type": "application/json", **dict(headers)}.items():
        request.add_header(name, value)
    try:
        with urllib.request.urlopen(request, timeout=30) as reply:
            raw = reply.read()
            return reply.status, json.loads(raw) if raw else None
    except urllib.error.HTTPError as error:
        raw = error.read()
        try:
            return error.code, json.loads(raw)
        except ValueError:
            return error.code, raw.decode(errors="replace")


def call(method, path, token, body=None):
    return send(method, "https://api.github.com" + path, token, body, {"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"})


def app_token():
    google = subprocess.run(["gcloud", "auth", "print-access-token"], capture_output=True, text=True, check=True).stdout.strip()
    _, found = send("GET", f"https://cloudkms.googleapis.com/v1/{_key}/cryptoKeyVersions?filter=state%3DENABLED", google)
    now = int(time.time())
    text = _b64(b'{"alg":"RS256","typ":"JWT"}') + "." + _b64(json.dumps({"iat": now - 30, "exp": now + 500, "iss": setting("app_client_id")}).encode())
    digest = base64.b64encode(hashlib.sha256(text.encode()).digest()).decode()
    _, signed = send("POST", f"https://cloudkms.googleapis.com/v1/{found['cryptoKeyVersions'][-1]['name']}:asymmetricSign", google, {"digest": {"sha256": digest}})
    return text + "." + _b64(base64.b64decode(signed["signature"]))


def token(repo=None, permissions=None):
    """An installation token. With only the contents permission on one repo, it is what a runner gets."""
    body = ({"repositories": [repo]} if repo else {}) | ({"permissions": permissions} if permissions else {})
    status, reply = call("POST", f"/app/installations/{setting('app_installation_id')}/access_tokens", app_token(), body)
    assert status == 201, (status, reply)
    return reply["token"]


def git(tok, *args, cwd=None):
    """Runs Git with a token that never appears in the output or the repo's configuration."""
    basic = base64.b64encode(f"x-access-token:{tok}".encode()).decode()
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_COUNT="4",
               GIT_CONFIG_KEY_0="http.https://github.com/.extraheader", GIT_CONFIG_VALUE_0=f"Authorization: Basic {basic}",
               GIT_CONFIG_KEY_1="credential.helper", GIT_CONFIG_VALUE_1="",
               GIT_CONFIG_KEY_2="core.hooksPath", GIT_CONFIG_VALUE_2="/dev/null",
               GIT_CONFIG_KEY_3="commit.gpgsign", GIT_CONFIG_VALUE_3="false",
               GIT_AUTHOR_NAME="Acceptance", GIT_AUTHOR_EMAIL="acceptance@example.com", GIT_COMMITTER_NAME="Acceptance", GIT_COMMITTER_EMAIL="acceptance@example.com")
    done = subprocess.run(["git", *args], cwd=cwd, env=env, capture_output=True, text=True, timeout=90)
    return done.returncode, (done.stdout + done.stderr).strip()


def clone(tok, repo):
    work = tempfile.mkdtemp()
    code, out = git(tok, "clone", "-q", f"https://github.com/{ORG}/{repo}.git", work)
    assert code == 0, out
    return work


def job_log(tok, repo, job):
    """GitHub answers with a link that must be opened without the token."""
    class Bare(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, url):
            return urllib.request.Request(url)

    request = urllib.request.Request(f"https://api.github.com/repos/{ORG}/{repo}/actions/jobs/{job}/logs", headers={"Authorization": f"Bearer {tok}"})
    try:
        return urllib.request.build_opener(Bare).open(request, timeout=30).read().decode(errors="replace")
    except urllib.error.HTTPError:
        return ""
