"""Talks to GitHub as the App or as a runner. Uses only the standard library and openssl."""
import base64, json, os, subprocess, tempfile, time, urllib.error, urllib.request

ORG = "pumphouse-dev"
API = "https://api.github.com"
RUNNER = {"contents": "write"}


def b64(raw):
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def jwt():
    now = int(time.time())
    head = b64(b'{"alg":"RS256","typ":"JWT"}')
    body = b64(json.dumps({"iat": now - 30, "exp": now + 500, "iss": os.environ["GITHUB_APP_CLIENT_ID"]}).encode())
    with tempfile.NamedTemporaryFile() as key:
        key.write(base64.b64decode(os.environ["GITHUB_APP_PRIVATE_KEY_BASE64"]))
        key.flush()
        signed = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key.name], input=f"{head}.{body}".encode(), capture_output=True, check=True)
    return f"{head}.{body}.{b64(signed.stdout)}"


def call(method, path, token, body=None):
    request = urllib.request.Request(API + path, method=method, data=None if body is None else json.dumps(body).encode())
    request.add_header("Authorization", f"Bearer {token}")
    request.add_header("Accept", "application/vnd.github+json")
    request.add_header("X-GitHub-Api-Version", "2022-11-28")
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


def token(repo=None, permissions=None):
    app = jwt()
    _, installs = call("GET", "/app/installations", app)
    body = {}
    if repo:
        body["repositories"] = [repo]
    if permissions:
        body["permissions"] = permissions
    status, reply = call("POST", f"/app/installations/{installs[0]['id']}/access_tokens", app, body)
    assert status == 201, (status, reply)
    return reply["token"]


def git(tok, *args, cwd=None):
    """Runs Git with a token that never appears in the output or the repo's configuration."""
    basic = base64.b64encode(f"x-access-token:{tok}".encode()).decode()
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_CONFIG_COUNT="3",
               GIT_CONFIG_KEY_0="http.https://github.com/.extraheader", GIT_CONFIG_VALUE_0=f"Authorization: Basic {basic}",
               GIT_CONFIG_KEY_1="credential.helper", GIT_CONFIG_VALUE_1="",
               GIT_CONFIG_KEY_2="core.hooksPath", GIT_CONFIG_VALUE_2="/dev/null",
               GIT_AUTHOR_NAME="Spike", GIT_AUTHOR_EMAIL="spike@example.com", GIT_COMMITTER_NAME="Spike", GIT_COMMITTER_EMAIL="spike@example.com")
    done = subprocess.run(["git", *args], cwd=cwd, env=env, capture_output=True, text=True, timeout=60)
    return done.returncode, (done.stdout + done.stderr).strip()


def create_repo(tok, name):
    return call("POST", f"/orgs/{ORG}/repos", tok, {"name": name, "private": False, "auto_init": False, "has_issues": False, "has_wiki": False,
                "allow_merge_commit": False, "allow_squash_merge": False, "allow_rebase_merge": True, "description": "Temporary Pumphouse platform check"})
