"""Checks that GitHub refuses every merge that Pumphouse should not make, in a repo that exists only for this script.

Run it with: python3 acceptance/check_merging.py
A runner's token acts as the App, so GitHub lets it merge a pull request that is complete. Pumphouse reports a commit as ready only when it is about to merge it, so nothing else can get in that way.

The repo has the same two rulesets as a project's, and it is deleted at the end. The GitHub CLI must be signed in as an owner of the organization, whose account is one of those that try to merge.
"""
import json, pathlib, subprocess, sys, time
from github_app import ORG, call, clone, git, setting, token

NAME = f"acceptance-merging-{int(time.time())}"
REPO = f"/repos/{ORG}/{NAME}"
failed = []


def check(name, passed, detail=""):
    if not passed:
        failed.append(name)
    print(f"{'PASS' if passed else 'FAIL'}  {name}{'' if passed else f'  [{str(detail)[:400]}]'}", flush=True)


def as_owner(method, path, body):
    """Calls GitHub as the person who is signed in to the GitHub CLI."""
    done = subprocess.run(["gh", "api", "-i", "-X", method, path, "--input", "-"], input=json.dumps(body), capture_output=True, text=True)
    return int(done.stdout.split()[1]) if done.stdout else 0, done.stdout.split("\r\n\r\n")[-1] or done.stderr


def rulesets():
    app_id = int(setting("app_id"))
    common = {"target": "branch", "enforcement": "active", "conditions": {"ref_name": {"include": ["refs/heads/main"], "exclude": []}}}
    ready = {"strict_required_status_checks_policy": True, "required_status_checks": [{"context": "pumphouse/ready", "integration_id": app_id}]}
    return [
        common | {"name": "updates", "bypass_actors": [{"actor_id": app_id, "actor_type": "Integration", "bypass_mode": "always"}], "rules": [{"type": "update"}]},
        common | {"name": "checks", "bypass_actors": [], "rules": [{"type": "deletion"}, {"type": "non_fast_forward"}, {"type": "required_linear_history"}, {"type": "required_status_checks", "parameters": ready}]},
    ]


def commit(work, path, text):
    pathlib.Path(work, path).write_text(text)
    git("", "add", "-A", cwd=work)
    git("", "commit", "-qm", path, cwd=work)
    return git("", "rev-parse", "HEAD", cwd=work)[1]


def pull_request(app, work, branch, path):
    git("", "switch", "-qC", branch, "origin/main", cwd=work)
    head = commit(work, path, "x\n")
    code, out = git(app, "push", "-q", "origin", branch, cwd=work)
    assert code == 0, out
    status, pull = call("POST", f"{REPO}/pulls", app, {"title": branch, "head": branch, "base": "main"})
    assert status == 201, pull
    settle(app, pull["number"])
    return head, pull["number"]


def settle(app, number):
    """GitHub works out in the background whether a pull request has conflicts, and refuses it until then."""
    for _ in range(20):
        _, pull = call("GET", f"{REPO}/pulls/{number}", app)
        if pull["mergeable"] is not None:
            return
        time.sleep(1)


def ready(app, head, conclusion="success"):
    status, reply = call("POST", f"{REPO}/check-runs", app, {"name": "pumphouse/ready", "head_sha": head, "status": "completed", "conclusion": conclusion})
    assert status == 201, reply


def merge(tok, number, head):
    return call("PUT", f"{REPO}/pulls/{number}/merge", tok, {"merge_method": "rebase", "sha": head})


def allowed_merge(app, number, head):
    for _ in range(8):
        status, reply = merge(app, number, head)
        if status == 200:
            break
        time.sleep(1)
    return status, reply


def main_head(app):
    return call("GET", f"{REPO}/git/ref/heads/main", app)[1]["object"]["sha"]


def run():
    app, runner = token(NAME), token(NAME, {"contents": "write"})
    for rules in rulesets():
        status, reply = call("POST", f"{REPO}/rulesets", app, rules)
        assert status == 201, reply
    work = clone(app, NAME)
    head, number = pull_request(app, work, "changes/0001", "one.txt")
    before = main_head(app)

    status, reply = merge(app, number, head)
    check("the App cannot merge before it has reported that the commit is ready", status == 405, (status, reply))
    ready(app, head)
    ready(app, head, "failure")
    status, reply = merge(app, number, head)
    check("nobody can merge a commit after the App takes its report back, not even the App", status == 405, (status, reply))

    status, reply = as_owner("POST", f"{REPO}/statuses/{head}", {"state": "success", "context": "pumphouse/ready"})
    assert status == 201, reply
    status, reply = merge(app, number, head)
    check("a check with the same name from another account does not count", status == 405, (status, reply))
    status, reply = as_owner("PUT", f"{REPO}/pulls/{number}/merge", {"merge_method": "rebase", "sha": head})
    check("an owner of the organization cannot merge an incomplete pull request", status == 405, (status, reply))

    status, reply = merge(runner, number, head)
    check("a runner's token cannot merge an incomplete pull request", status == 405, (status, reply))
    status, reply = call("POST", f"{REPO}/check-runs", runner, {"name": "pumphouse/ready", "head_sha": head, "status": "completed", "conclusion": "success"})
    check("a runner's token cannot report a check", status == 403, (status, reply))
    code, out = git(runner, "push", "origin", f"{head}:refs/heads/main", cwd=work)
    check("a runner's token cannot push an incomplete commit to main", code != 0, out)
    check("main has not moved", main_head(app) == before)

    other, other_number = pull_request(app, work, "changes/0002", "two.txt")
    ready(app, head)
    ready(app, other)
    status, reply = as_owner("PUT", f"{REPO}/pulls/{number}/merge", {"merge_method": "rebase", "sha": head})
    check("an owner of the organization cannot merge a complete pull request", status == 405, (status, reply))
    check("main has still not moved", main_head(app) == before)

    status, reply = allowed_merge(app, other_number, other)
    check("the App merges a complete pull request", status == 200, (status, reply))
    merged = reply.get("sha")
    check("GitHub answers with the new commit on main, which is not the approved one", merged == main_head(app) and merged != other, (merged, other))
    _, pull = call("GET", f"{REPO}/pulls/{other_number}", app)
    check("the pull request names the same commit afterward", pull["merged"] and pull["merge_commit_sha"] == merged, pull.get("merge_commit_sha"))

    settle(app, number)
    status, reply = merge(app, number, head)
    check("the App cannot merge a complete pull request that is behind main", status == 405, (status, reply))
    git(app, "fetch", "-q", "origin", cwd=work)
    git("", "switch", "-q", "changes/0001", cwd=work)
    git("", "rebase", "-q", "origin/main", cwd=work)
    rebased = git("", "rev-parse", "HEAD", cwd=work)[1]
    code, out = git(runner, "push", "-q", f"--force-with-lease=changes/0001:{head}", "origin", "changes/0001", cwd=work)
    check("a runner's token can push the rebased branch", code == 0, out)
    settle(app, number)
    status, reply = merge(app, number, rebased)
    check("the check of the commit before a rebase does not count for the new one", status == 405, (status, reply))
    ready(app, rebased)
    status, reply = merge(app, number, head)
    check("a merge that names an older commit is refused", status == 409, (status, reply))
    status, reply = allowed_merge(app, number, rebased)
    check("the App merges the rebased pull request once it is complete", status == 200, (status, reply))


status, reply = call("POST", f"/orgs/{ORG}/repos", token(), {"name": NAME, "description": "Temporary, for an acceptance test", "auto_init": True, "has_issues": False, "allow_merge_commit": False, "allow_squash_merge": False, "allow_rebase_merge": True})
assert status == 201, (status, reply)
try:
    run()
finally:
    status, reply = call("DELETE", REPO, token(NAME))
    check("the temporary repo is deleted", status == 204, (status, reply))
print(f"{len(failed)} failed")
sys.exit(len(failed) > 0)
