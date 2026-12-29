"""Check E: which image repositories each kind of CI run can publish to."""
import io, json, os, pathlib, re, subprocess, sys, tempfile, time, urllib.request, zipfile
from app import API, ORG, call, create_repo, git, token

ACCEPTED, OLD = (sys.argv + [None, None])[1:3]
SHARED = f"{ORG}/pumphouse/.github/workflows/spike-ci.yml"
POOL = "projects/777736737033/locations/global/workloadIdentityPools/spike-github"
CALLER = """on:
  push:
permissions: {id-token: write, contents: read}
jobs:
  ci:
    uses: %s@%s
"""


def gcloud(*args):
    done = subprocess.run(["gcloud", *args, "--project=pumphouse-dev", "-q"], capture_output=True, text=True)
    if done.returncode:
        print("gcloud failed:", done.stderr.strip()[-300:])
    return done.returncode


def provider(org_id):
    """Only the shared workflow at the accepted commit can sign in, and the branch decides what it can publish."""
    shared = f"assertion.job_workflow_ref == '{SHARED}@{ACCEPTED}' && assertion.repository_owner_id == '{org_id}' && assertion.event_name == 'push'"
    mapping = ",".join([
        "google.subject='repo:' + assertion.repository_id",
        "attribute.preview=assertion.ref.startsWith('refs/heads/changes/') ? assertion.repository_id : 'none'",
        "attribute.release=assertion.ref == 'refs/heads/main' ? assertion.repository_id : 'none'"])
    common = ["--location=global", "--workload-identity-pool=spike-github", f"--attribute-mapping={mapping}", f"--attribute-condition={shared}",
              "--issuer-uri=https://token.actions.githubusercontent.com", "--allowed-audiences=spike"]
    if subprocess.run(["gcloud", "iam", "workload-identity-pools", "providers", "describe", "spike-github", "--location=global",
                       "--workload-identity-pool=spike-github", "--project=pumphouse-dev"], capture_output=True).returncode:
        return gcloud("iam", "workload-identity-pools", "providers", "create-oidc", "spike-github", *common)
    return gcloud("iam", "workload-identity-pools", "providers", "update-oidc", "spike-github", *common)


def results(tok, repo, run_id):
    _, jobs = call("GET", f"/repos/{ORG}/{repo}/actions/runs/{run_id}/jobs", tok)
    text = ""
    for job in jobs["jobs"]:
        request = urllib.request.Request(f"{API}/repos/{ORG}/{repo}/actions/jobs/{job['id']}/logs", headers={"Authorization": f"Bearer {tok}"})

        class NoAuthRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, req, fp, code, msg, headers, url):
                return urllib.request.Request(url)

        text += urllib.request.build_opener(NoAuthRedirect).open(request, timeout=30).read().decode(errors="replace")
    found = dict(re.findall(r"^\S+ RESULT (\S+) (ACCEPTED|REFUSED)", text, re.M))
    claims = re.findall(r"^\S+ CLAIMS (.*)", text, re.M)
    refusals = re.findall(r"^\S+ RESULT signin REFUSED (.*)", text, re.M)
    return found, claims[:1], refusals[:1]


def watch(tok, cases, deadline=170):
    """Waits for the run of each commit and compares what it published with what it should."""
    failed, start = [], time.time()
    waiting = dict(cases)
    while waiting and time.time() - start < deadline:
        for (repo, commit), (name, expected) in list(waiting.items()):
            _, runs = call("GET", f"/repos/{ORG}/{repo}/actions/runs?head_sha={commit}", tok)
            run = next(iter(runs.get("workflow_runs", [])), None)
            if run and run["status"] == "completed":
                found, claims, refusals = results(tok, repo, run["id"])
                accepted = {k for k, v in found.items() if v == "ACCEPTED"}
                ok = accepted == expected and "signin" in found
                failed += [] if ok else [name]
                print(f"{'PASS' if ok else 'FAIL'}  {name}: run {run['conclusion']}, accepted {sorted(accepted) or 'nothing'}  {refusals[0][:200] if refusals else ''}", flush=True)
                if not ok or "main" in name:
                    print("      ", *claims, found)
                del waiting[(repo, commit)]
        time.sleep(6)
    for name, _ in waiting.values():
        print("FAIL  timed out:", name)
        failed.append(name)
    return failed


def seed(tok, repo, branches):
    """Pushes one commit per branch, each with its own workflow file. Returns the commits."""
    work = tempfile.mkdtemp()
    git("", "init", "-qb", "main", work)
    git("", "remote", "add", "origin", f"https://github.com/{ORG}/{repo}.git", cwd=work)
    commits = {}
    for branch, workflow in branches.items():
        if commits:
            git("", "switch", "-qc", branch, cwd=work)
        file = pathlib.Path(work, ".github/workflows/ci.yml")
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(workflow)
        pathlib.Path(work, "branch").write_text(branch + str(time.time()))
        git("", "add", "-A", cwd=work)
        git("", "commit", "-qm", branch, cwd=work)
        commits[branch] = git("", "rev-parse", "HEAD", cwd=work)[1]
        code, out = git(tok, "push", "-q", "origin", branch, cwd=work)
        assert code == 0, out
    return commits


if __name__ == "__main__":
    ids = {}
    for repo in ("spike-a", "spike-b"):
        status, reply = create_repo(token(), repo)
        assert status == 201, (status, reply)
        ids[repo], org_id = reply["id"], reply["owner"]["id"]
    provider(org_id)
    for repo, short in (("spike-a", "a"), ("spike-b", "b")):
        for kind in ("preview", "release"):
            gcloud("artifacts", "repositories", "add-iam-policy-binding", f"spike-p-{short}-{kind}s", "--location=us-central1",
                   "--role=roles/artifactregistry.writer", f"--member=principalSet://iam.googleapis.com/{POOL}/attribute.{kind}/{ids[repo]}")
    print("ids", ids, flush=True)
    time.sleep(45)
    tok = token()
    good = CALLER % (SHARED, ACCEPTED)
    copied = pathlib.Path(__file__).parents[2].joinpath(".github/workflows/spike-ci.yml").read_text().replace("  workflow_call:", "  push:")
    a = seed(tok, "spike-a", {"main": good, "changes/0001": good, "other": good, "changes/0002": CALLER % (SHARED, OLD), "changes/0003": copied})
    b = seed(tok, "spike-b", {"main": good, "changes/0001": good})
    none = set()
    failed = watch(tok, {
        ("spike-a", a["main"]): ("A's main publishes only A's releases", {"signin", "spike-p-a-releases"}),
        ("spike-a", a["changes/0001"]): ("A's change branch publishes only A's previews", {"signin", "spike-p-a-previews"}),
        ("spike-a", a["other"]): ("REFUSED: any other branch publishes", {"signin"}),
        ("spike-a", a["changes/0002"]): ("REFUSED: an old version of the shared workflow signs in", none),
        ("spike-a", a["changes/0003"]): ("REFUSED: a copy of the workflow in the project's own repo signs in", none),
        ("spike-b", b["main"]): ("B's main publishes only B's releases", {"signin", "spike-p-b-releases"}),
        ("spike-b", b["changes/0001"]): ("B's change branch publishes only B's previews", {"signin", "spike-p-b-previews"}),
    })
    print(f"\n{len(failed)} failed: {failed}")
    sys.exit(bool(failed))
