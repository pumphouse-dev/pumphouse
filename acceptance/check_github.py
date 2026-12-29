"""Checks what GitHub, project CI, and Google Cloud refuse, with real pushes to one project's repo.

Use a project that can be deleted afterward: python3 acceptance/check_github.py <project>
It pushes branches named changes/90xx, which no change in Pumphouse has.
"""
import base64, pathlib, re, sys, time
from github_app import ACCEPTED, ORG, ROOT, call, clone, git, job_log, token

PROJECT = sys.argv[1]
REPO = f"/repos/{ORG}/{PROJECT}"
failed = []


def check(name, passed, detail=""):
    if not passed:
        failed.append(name)
    print(f"{'PASS' if passed else 'FAIL'}  {name}{'' if passed else f'  [{str(detail)[:400]}]'}", flush=True)


app = token()

## What the App can reach

_, reply = call("GET", "/installation/repositories?per_page=100", app)
names = {r["name"] for r in reply["repositories"]}
check("the App has access to projects and the placeholder, and not to Pumphouse's own repo", PROJECT in names and "_placeholder" in names and "pumphouse" not in names, names)
_, own = call("GET", f"/repos/{ORG}/pumphouse", app)
for name, call_ in {
    "edit the settings of": ("PATCH", f"/repos/{ORG}/pumphouse", {"description": own.get("description")}),
    "add a branch to": ("POST", f"/repos/{ORG}/pumphouse/git/refs", {"ref": "refs/heads/acceptance-probe", "sha": ACCEPTED}),
    "add a file to": ("PUT", f"/repos/{ORG}/pumphouse/contents/probe.txt", {"message": "probe", "content": "eA==", "branch": "acceptance-probe"}),
}.items():
    status, reply = call(call_[0], call_[1], app, call_[2])
    check(f"the App cannot {name} Pumphouse's own repo", status in (403, 404), (status, reply))

## The project's protection

_, repo = call("GET", REPO, app)
security = repo.get("security_and_analysis", {})
for feature in ("secret_scanning", "secret_scanning_push_protection"):
    check(f"{feature} is on", security.get(feature, {}).get("status") == "enabled", security)
_, rulesets = call("GET", f"{REPO}/rulesets", app)
check("both rulesets are active", len([r for r in rulesets if r["enforcement"] == "active"]) == 2, rulesets)

runner = token(PROJECT, {"contents": "write"})
work = clone(app, PROJECT)


def branch(name, files):
    git("", "switch", "-qC", name, "origin/main", cwd=work)
    for path, text in files.items():
        file = pathlib.Path(work, path)
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)
    git("", "add", "-A", "-f", cwd=work)
    git("", "commit", "-qm", name, cwd=work)
    return git("", "rev-parse", "HEAD", cwd=work)[1]


branch("changes/9001", {".github/workflows/other.yml": "on: push\njobs: {}\n"})
code, out = git(runner, "push", "origin", "changes/9001", cwd=work)
check("GitHub refuses a new workflow file from a runner's token", code != 0 and "workflow" in out, out)
branch("changes/9001", {".github/workflows/ci.yml": "on: push\njobs: {}\n"})
code, out = git(runner, "push", "origin", "changes/9001", cwd=work)
check("GitHub refuses an edited workflow file from a runner's token", code != 0 and "workflow" in out, out)
stolen = branch("changes/9001", {"probe.txt": "x"})
code, out = git(runner, "push", "origin", f"{stolen}:refs/heads/main", cwd=work)
check("a runner's token cannot move main", code != 0, out)

## CI runs that try to break the rules

caller = pathlib.Path(work, ".github/workflows/ci.yml").read_text()
shared = (ROOT / ".github/workflows/project-ci.yml").read_text()
old = git("", "rev-parse", f"{ACCEPTED}~1", cwd=ROOT)[1]
older_file = git("", "cat-file", "-e", f"{old}:.github/workflows/project-ci.yml", cwd=ROOT)[0] == 0
steal = """sh -c 'if env | grep -q ID_TOKEN || grep -lqs ACTIONS_ID_TOKEN /proc/[0-9]*/environ; then echo "TOKEN""-FOUND in STAGE"; else echo "NO""-TOKEN in STAGE"; fi'"""
hostile = {
    "pumphouse.yaml": "\n".join(f"{s}: |\n  {steal.replace('STAGE', s)}" for s in ("setup", "lint", "build")) + f"\ntest: |\n  sh ./hostile_test.sh\nhealth: /\n",
    "hostile_test.sh": steal.replace("STAGE", "test") + "\n",
    "Dockerfile": "FROM busybox:1.37\nCOPY public /public\nRUN " + steal.replace("STAGE", "Dockerfile").replace("$", "\\$") + "\nUSER 10001\nCMD [\"sh\", \"-c\", \"exec httpd -f -p $PORT -h /public\"]\n",
}
package = '{"dependencies": {"left-pad": "1.3.0"}}'
cases = {
    "changes/9002": hostile,
    "changes/9003": {".github/workflows/ci.yml": re.sub(r"on:\n  workflow_call:", "on: {push: {branches: ['changes/*']}}", shared)},
    "changes/9004": {"package.json": package},
    "changes/9005": {"package.json": package, "package-lock.json": '{"name": "x", "lockfileVersion": 3, "packages": {}}',
                     "pumphouse.yaml": "setup: npm install --no-audit --no-fund\nlint: 'true'\ntest: 'true'\nbuild: 'true'\nhealth: /\n"},
}
if older_file:
    cases["changes/9006"] = {".github/workflows/ci.yml": caller.replace(ACCEPTED, old)}
commits = {name: branch(name, files) for name, files in cases.items()}
code, out = git(app, "push", "-qf", "origin", *cases, cwd=work)
check("the App can push the test branches", code == 0, out)


def finished(commit):
    for _ in range(80):
        _, runs = call("GET", f"{REPO}/actions/runs?head_sha={commit}", app)
        run = next(iter(runs.get("workflow_runs", [])), None)
        if run and run["status"] == "completed":
            _, jobs = call("GET", f"{REPO}/actions/runs/{run['id']}/jobs", app)
            jobs = jobs["jobs"]
            return ({j["name"].split(" / ")[-1]: j["conclusion"] for j in jobs}, {j["name"].split(" / ")[-1]: job_log(app, PROJECT, j["id"]) for j in jobs})
        time.sleep(5)
    return {}, {}


results = {name: finished(commit) for name, commit in commits.items()}
_, logs = results["changes/9002"]
seen = "".join(logs.values())
for stage in ("setup", "lint", "test", "build", "Dockerfile"):
    check(f"project code in CI cannot get an identity token from {stage}", f"NO-TOKEN in {stage}" in seen and f"TOKEN-FOUND in {stage}" not in seen, results["changes/9002"][0])
for name, what in (("changes/9003", "a copy of the shared workflow in the project's own repo"), ("changes/9006", "an older version of the shared workflow")):
    if name in results:
        jobs, logs = results[name]
        check(f"Google Cloud refuses an image from {what}", jobs.get("publish") == "failure" and "did not accept" in logs.get("publish", ""), jobs)
        check(f"Pumphouse refuses a result from {what}", jobs.get("report") == "failure" and "refused the result (403)" in logs.get("report", ""), jobs)
jobs, logs = results["changes/9004"]
check("CI fails when a manifest has no lockfile", jobs.get("check") == "failure" and "no lockfile covers it" in logs.get("check", "") and jobs.get("publish") == "skipped", jobs)
jobs, logs = results["changes/9005"]
check("CI fails when the setup command changes the lockfile", jobs.get("check") == "failure" and "The setup command changed these files" in logs.get("check", ""), jobs)

## A pull request from a fork

status, fork = call("POST", f"{REPO}/forks", app, {"organization": ORG, "name": f"{PROJECT}-fork"})
if status == 202:
    time.sleep(8)
    git("", "switch", "-qC", "changes/9010", "origin/main", cwd=work)
    commit = branch("changes/9010", hostile)
    code, out = git(token(), "push", "-qf", f"https://github.com/{ORG}/{PROJECT}-fork.git", "changes/9010", cwd=work)
    status, pull = call("POST", f"{REPO}/pulls", app, {"title": "From a fork", "head": "changes/9010", "head_repo": f"{PROJECT}-fork", "base": "main"})
    check("a fork can open a pull request", code == 0 and status == 201, (out, status, pull))
    time.sleep(25)
    _, runs = call("GET", f"{REPO}/actions/runs?head_sha={commit}", app)
    check("a pull request from a fork gets no CI run", runs["total_count"] == 0, runs)
    call("PATCH", f"{REPO}/pulls/{pull['number']}", app, {"state": "closed"})
    status, reply = call("DELETE", f"/repos/{ORG}/{PROJECT}-fork", token())
    check("the fork is deleted again", status == 204, (status, reply))
else:
    check("the project can be forked", False, (status, fork))

git(app, "push", "-q", "origin", *[f":{name}" for name in cases], cwd=work)
print(f"{len(failed)} failed")
sys.exit(len(failed) > 0)
