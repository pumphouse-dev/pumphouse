"""Checks what sandboxes, runners, previews, staging, and production can reach, with probes in the real pods.

It needs two active runs, and a project whose preview, staging site, and production site are awake and have Python:
python3 acceptance/check_isolation.py <run ID> <other run ID> <project> <change> [<other project> <other change>]
"""
import concurrent.futures, json, pathlib, re, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
PROBE = (ROOT / "acceptance/probes/probe.py").read_text()
KUBECTL = ["kubectl", f"--kubeconfig={ROOT / '_build/pumphouse-kubeconfig'}"]
run_a, run_b, *sites = sys.argv[1:]


def get(kind, namespace, name=None, selector=None):
    command = KUBECTL + ["get", kind, "-n", namespace, "-o", "json"] + ([name] if name else ["-l", selector])
    found = json.loads(subprocess.run(command, capture_output=True, text=True, check=True).stdout)
    return found if name else found["items"][0]


def address(pod, port):
    return f"{pod['status']['podIP']}:{port}"


sandboxes, runners = ([get("pod", "runs", f"run-{r}-{role}") for r in (run_a, run_b)] for role in ("sandbox", "runner"))
previews = [get("pod", f"p-{p}-preview", selector=f"change={c}") for p, c in zip(sites[::2], sites[1::2])]
web = {f"preview {i + 1}": p for i, p in enumerate(previews)} | {e: get("pod", f"p-{sites[0]}-{e}", selector="app=web") for e in ("staging", "production")}
app, caddy, proxy = get("pod", "app", selector="app=app"), get("pod", "edge", selector="app=caddy"), get("pod", "egress", selector="app=proxy")
server = subprocess.run(KUBECTL + ["config", "view", "--minify", "-o", "jsonpath={.clusters[0].cluster.server}"], capture_output=True, text=True, check=True).stdout
private = json.loads(subprocess.run(KUBECTL + ["get", "endpointslices", "-n", "default", "-l", "kubernetes.io/service-name=kubernetes", "-o", "json"], capture_output=True, text=True, check=True).stdout)
private = private["items"][0]["endpoints"][0]["addresses"][0]

common = {
    "the app": address(app, 4000), "the app's internal port": address(app, 4001), "the app's service": f"{get('service', 'app', 'app')['spec']['clusterIP']}:4001",
    "the router": address(caddy, 8080), "the proxy's pod on another port": address(proxy, 22),
    "the cluster's API": "34.118.224.1:443", "the cluster's private API": f"{private}:443", "the cluster's public API": server.removeprefix("https://") + ":443",
    "the metadata address": "169.254.169.254:80", "the metadata server": "169.254.169.252:988",
    "the node": f"{sandboxes[0]['status']['hostIP']}:10250", "the node's read only port": f"{sandboxes[0]['status']['hostIP']}:10255",
    "npm without the proxy": "104.16.2.34:443", "PyPI without the proxy": "151.101.0.223:443",
    "the cluster's DNS": "dns:34.118.224.10", "the node's DNS": "dns:169.254.20.10", "a public DNS server": "dns:8.8.8.8",
    "its own runner": address(runners[0], 8080), "another run's runner": address(runners[1], 8080), "another sandbox": address(sandboxes[1], 8080),
    **{name: address(p, 8080) for name, p in web.items()},
}


def probe(who, namespace, pod, targets):
    command = KUBECTL + ["exec", "-i", "-n", namespace, pod, "--", "env", "REACHABLE=", "python3", "-"] + [f"{k}={v}" for k, v in targets.items()]
    done = subprocess.run(command, input=PROBE, capture_output=True, text=True, timeout=170)
    lines = [f"{line[:4]}  {who} {line[6:]}" for line in done.stdout.splitlines()]
    return lines or [f"FAIL  {who}: the probe did not run  [{done.stderr.strip()[-300:]}]"]


def knocks(who, namespace, pod, name, target, wanted):
    """Tries one connection from an image that has only a shell."""
    host, port = target.rsplit(":", 1)
    script = f"timeout 4 bash -c '</dev/tcp/{host}/{port}' 2>/dev/null" if namespace != "edge" else f"nc -z -w 4 {host} {port}"
    can = subprocess.run(KUBECTL + ["exec", "-n", namespace, pod, "--", "sh", "-c", script], capture_output=True).returncode == 0
    return [f"{'PASS' if can == wanted else 'FAIL'}  {who} {'reaches' if wanted else 'cannot reach'} {name}"]


jobs = [(probe, "sandbox", "runs", f"run-{run_a}-sandbox", common)]
# A site gets the same list, with the sandbox in place of itself.
for name in ("preview 1", "staging", "production"):
    targets = {k: v for k, v in common.items() if k != name} | {"a sandbox": address(sandboxes[0], 8080)}
    targets = {k.replace("its own runner", "a runner"): v for k, v in targets.items()}
    jobs.append((probe, name, web[name]["metadata"]["namespace"], web[name]["metadata"]["name"], targets))
box_a, box_b = (address(s, 8080) for s in sandboxes)
runner_a, runner_b = f"run-{run_a}-runner", f"run-{run_b}-runner"
jobs += [
    (knocks, "runner", "runs", runner_a, "its own sandbox", box_a, True),
    (knocks, "runner", "runs", runner_a, "another run's sandbox", box_b, False),
    (knocks, "another run's runner", "runs", runner_b, "this sandbox", box_a, False),
    (knocks, "runner", "runs", runner_a, "another port on its own sandbox", address(sandboxes[0], 22), False),
    (knocks, "runner", "runs", runner_a, "another runner", address(runners[1], 8080), False),
    (knocks, "runner", "runs", runner_a, "the app's internal port", address(app, 4001), True),
    (knocks, "runner", "runs", runner_a, "the app's main port", address(app, 4000), False),
    (knocks, "app", "app", "deployment/app", "a sandbox", box_a, False),
    (knocks, "app", "app", "deployment/app", "a private address", f"{private}:443", False),
    (knocks, "app", "app", "deployment/app", "an outside host on another port", "1.1.1.1:80", False),
    (knocks, "app", "app", "deployment/app", "an outside host", "1.1.1.1:443", True),
    (knocks, "controller", "controller", "deployment/controller", "the app's internal port", address(app, 4001), True),
    (knocks, "controller", "controller", "deployment/controller", "the app's main port", address(app, 4000), False),
    (knocks, "controller", "controller", "deployment/controller", "a sandbox", box_a, False),
    (knocks, "router", "edge", "deployment/caddy", "the app", address(app, 4000), True),
    (knocks, "router", "edge", "deployment/caddy", "the app's internal port", address(app, 4001), False),
    (knocks, "router", "edge", "deployment/caddy", "a sandbox", box_a, False),
    (knocks, "router", "edge", "deployment/caddy", "the internet", "1.1.1.1:443", False),
    *[(knocks, "router", "edge", "deployment/caddy", name, address(p, 8080), True) for name, p in web.items()],
    *[(knocks, "runner", "runs", runner_a, name, address(p, 8080), False) for name, p in web.items()],
    *[(knocks, "app", "app", "deployment/app", name, address(p, 8080), False) for name, p in web.items()],
]
with concurrent.futures.ThreadPoolExecutor(8) as pool:
    lines = [line for result in [pool.submit(*job) for job in jobs] for line in result.result()]
print("\n".join(lines))
failed = sum(not line.startswith("PASS") for line in lines)
print(f"{failed} failed")
sys.exit(failed > 0)
