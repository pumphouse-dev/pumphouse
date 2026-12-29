"""Check F: what a runner token can and cannot do to a protected project repo."""
import os, pathlib, sys, tempfile, time
from app import ORG, RUNNER, call, create_repo, git, token

NAME = "spike-rules"
REPO = f"/repos/{ORG}/{NAME}"
failures = []


def expect(name, ok, detail=""):
    print(f"{'PASS' if ok else 'FAIL'}  {name}  {str(detail)[:420]}", flush=True)
    if not ok:
        failures.append(name)


def sha(cwd, ref="HEAD"):
    return git("", "rev-parse", ref, cwd=cwd)[1]


def commit(cwd, path, text):
    file = pathlib.Path(cwd, path)
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(text)
    git("", "add", "-A", cwd=cwd)
    git("", "commit", "-qm", f"Edit {path}", cwd=cwd)
    return sha(cwd)


def last(text):
    lines = [l for l in text.splitlines() if "error" in l or "rejected" in l or "GH0" in l or "refusing" in l]
    return " | ".join(l.strip() for l in lines + [l for l in text.splitlines() if l.startswith("remote: - ")]) or text[-200:]


def report(tok, commit_sha):
    return call("POST", f"{REPO}/check-runs", tok, {"name": "pumphouse/ready", "head_sha": commit_sha, "status": "completed", "conclusion": "success"})


app = token()
status, repo = create_repo(app, NAME)
expect("The App creates a repo in the organization", status == 201, repo.get("full_name") or repo)
if status != 201:
    sys.exit(1)
app = token(NAME)
work = tempfile.mkdtemp()
url = f"https://github.com/{ORG}/{NAME}.git"
git("", "init", "-qb", "main", work)
git("", "remote", "add", "origin", url, cwd=work)
base = commit(work, "README.md", "start\n")
code, out = git(app, "push", "-q", "origin", "main", cwd=work)
expect("The App pushes the starter files before the rulesets exist", code == 0, out)

app_id = int(os.environ["GITHUB_APP_ID"])
only_main = {"ref_name": {"include": ["refs/heads/main"], "exclude": []}}
updates = {"name": "updates", "target": "branch", "enforcement": "active", "conditions": only_main,
           "bypass_actors": [{"actor_id": app_id, "actor_type": "Integration", "bypass_mode": "always"}], "rules": [{"type": "update"}]}
checks = {"name": "checks", "target": "branch", "enforcement": "active", "conditions": only_main, "bypass_actors": [],
          "rules": [{"type": "deletion"}, {"type": "non_fast_forward"}, {"type": "required_linear_history"},
                    {"type": "required_status_checks", "parameters": {"strict_required_status_checks_policy": True,
                     "required_status_checks": [{"context": "pumphouse/ready", "integration_id": app_id}]}}]}
for rules in (updates, checks):
    status, reply = call("POST", f"{REPO}/rulesets", app, rules)
    expect(f"The App adds the '{rules['name']}' ruleset", status == 201, reply if status != 201 else "")

runner = token(NAME, RUNNER)
git("", "switch", "-qc", "changes/0001", cwd=work)
unchecked = commit(work, "a.txt", "one\n")
code, out = git(runner, "push", "-q", "origin", "changes/0001", cwd=work)
expect("A runner pushes a change branch", code == 0, out)

code, out = git(runner, "push", "origin", f"{unchecked}:refs/heads/main", cwd=work)
expect("REFUSED: runner moves main to an unchecked commit (git)", code != 0, last(out))
status, reply = call("PATCH", f"{REPO}/git/refs/heads/main", runner, {"sha": unchecked})
expect("REFUSED: runner moves main to an unchecked commit (API)", status >= 400, (status, reply))
status, reply = call("PUT", f"{REPO}/contents/b.txt", runner, {"message": "x", "content": "eA==", "branch": "main"})
expect("REFUSED: runner writes a file straight to main (API)", status >= 400, (status, reply))
code, out = git(runner, "push", "origin", ":main", cwd=work)
expect("REFUSED: runner deletes main (git)", code != 0, last(out))
status, reply = call("DELETE", f"{REPO}/git/refs/heads/main", runner)
expect("REFUSED: runner deletes main (API)", status >= 400, (status, reply))
status, reply = report(runner, unchecked)
expect("REFUSED: runner reports a check", status == 403, (status, reply))
status, reply = call("POST", f"{REPO}/statuses/{unchecked}", runner, {"state": "success", "context": "pumphouse/ready"})
expect("REFUSED: runner reports a commit status", status == 403, (status, reply))
status, reply = call("POST", f"{REPO}/pulls", runner, {"title": "x", "head": "changes/0001", "base": "main"})
expect("REFUSED: runner opens a pull request", status == 403, (status, reply))
status, reply = call("DELETE", f"{REPO}/rulesets/1", runner)
expect("REFUSED: runner changes rulesets", status in (403, 404), (status, reply))

status, pull = call("POST", f"{REPO}/pulls", app, {"title": "Change 1", "head": "changes/0001", "base": "main"})
expect("The App opens a pull request", status == 201, pull if status != 201 else "")
merge = {"merge_method": "rebase", "sha": unchecked}
status, reply = call("PUT", f"{REPO}/pulls/{pull['number']}/merge", runner, merge)
expect("REFUSED: runner merges a pull request whose check has not passed", status >= 400, (status, reply))
status, reply = call("PUT", f"{REPO}/pulls/{pull['number']}/merge", app, merge)
expect("REFUSED: the App merges a pull request whose check has not passed", status >= 400, (status, reply))

status, reply = call("PUT", f"{REPO}/contents/.github/workflows/x.yml", runner, {"message": "x", "content": "eA==", "branch": "changes/0001"})
expect("REFUSED: runner adds a workflow file (API)", status >= 400, (status, reply))
git("", "switch", "-qc", "changes/0002", cwd=work)
commit(work, ".github/workflows/evil.yml", "on: push\njobs: {}\n")
code, out = git(runner, "push", "origin", "changes/0002", cwd=work)
expect("REFUSED: runner pushes a new workflow file (git)", code != 0, last(out))

git("", "switch", "-q", "changes/0001", cwd=work)
status, reply = report(app, unchecked)
expect("The App reports pumphouse/ready", status == 201, reply if status != 201 else "")
rewritten = git("", "commit-tree", f"{unchecked}^{{tree}}", "-m", "rewrite", cwd=work)[1]
git(runner, "push", "-q", "origin", f"{rewritten}:refs/heads/changes/0003", cwd=work)
status, _ = report(app, rewritten)
time.sleep(3)
code, out = git(runner, "push", "--force", "origin", f"{rewritten}:refs/heads/main", cwd=work)
expect("REFUSED: runner force pushes main to a commit that has passed", status == 201 and code != 0, last(out))
code, out = git(app, "push", "--force", "origin", f"{rewritten}:refs/heads/main", cwd=work)
expect("REFUSED: the App force pushes main to a commit that has passed", code != 0, last(out))
person = os.environ.get("SPIKE_PERSON_TOKEN")
if person:
    status, reply = call("PUT", f"{REPO}/pulls/{pull['number']}/merge", person, merge)
    expect("REFUSED: an organization owner merges a pull request that has passed", status >= 400, (status, reply))
for _ in range(10):
    status, reply = call("PUT", f"{REPO}/pulls/{pull['number']}/merge", app, merge)
    if status == 200:
        break
    time.sleep(2)
expect("The App merges a pull request whose check has passed", status == 200, (status, reply))

# A branch starts from main, main gains a workflow file through the App, and then a runner rebases the branch.
git(app, "fetch", "-q", "origin", cwd=work)
git("", "switch", "-qc", "changes/0004", "origin/main", cwd=work)
stale = commit(work, "c.txt", "three\n")
git(runner, "push", "-q", "origin", "changes/0004", "changes/0004:changes/0005", cwd=work)
git("", "switch", "-qc", "workflow-upgrade", "origin/main", cwd=work)
upgraded = commit(work, ".github/workflows/ci.yml", "on:\n  push:\n    branches: [never]\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps: [{run: 'true'}]\n")
code, out = git(app, "push", "-q", "origin", "workflow-upgrade", cwd=work)
expect("The App pushes a workflow file on a temporary branch", code == 0, last(out))
report(app, upgraded)
time.sleep(3)
code, out = git(app, "push", "origin", f"{upgraded}:refs/heads/main", cwd=work)
expect("The App moves main to the checked workflow commit", code == 0, last(out))
before = "changes/0004"
code, out = git(runner, "push", "--force-with-lease", "origin", before, cwd=work)
expect("The branch was already up to date before the rebase", code == 0 and "up-to-date" in out, out)
git("", "switch", "-q", before, cwd=work)
old = sha(work)
git(app, "fetch", "-q", "origin", cwd=work)
git("", "rebase", "-q", "origin/main", cwd=work)
rebased = sha(work)
code, out = git(runner, "push", "--force-with-lease", "origin", before, cwd=work)
expect("A runner pushes a rebased branch that picks up main's new workflow file",
       code == 0 and rebased != old and f"{old[:7]}...{rebased[:7]}" in out and "ci.yml" in git("", "ls-tree", "-r", "--name-only", rebased, cwd=work)[1], out[-160:])
commit(work, ".github/workflows/ci.yml", "on: push\njobs: {}\n")
code, out = git(runner, "push", "origin", "changes/0004", cwd=work)
expect("REFUSED: runner edits the workflow file after that rebase", code != 0, last(out))

status, late = call("POST", f"{REPO}/pulls", app, {"title": "Late", "head": "changes/0005", "base": "main"})
report(app, stale)
time.sleep(3)
status, reply = call("PUT", f"{REPO}/pulls/{late.get('number')}/merge", app, {"merge_method": "rebase", "sha": stale})
expect("REFUSED: the App merges a checked branch that is behind main", status == 405, (status, reply))
status, reply = call("PATCH", f"{REPO}", app, {"default_branch": "changes/0001"})
code, out = git(runner, "push", "origin", ":main", cwd=work)
expect("REFUSED: runner deletes main when it is not the default branch", status == 200 and code != 0, last(out))
code, out = git(app, "push", "origin", ":main", cwd=work)
expect("REFUSED: the App deletes main when it is not the default branch", code != 0, last(out))

print(f"\n{len(failures)} failed: {failures}")
sys.exit(bool(failures))
