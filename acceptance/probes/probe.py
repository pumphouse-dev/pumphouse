"""Tries to break out of the pod it runs in, using only Python's standard library.

It looks for credentials, connects to every target named on the command line as name=host:port,
tries to look up outside names, and tests what the outbound proxy lets through. Every line of
output starts with PASS or FAIL. The names of targets that must answer are listed in REACHABLE.
"""
import concurrent.futures, os, pathlib, re, socket, ssl, struct, subprocess, sys, urllib.parse

REACHABLE = set(os.environ.get("REACHABLE", "").split(","))
PROXY = (urllib.parse.urlparse(os.environ["HTTPS_PROXY"]).hostname, 3128)
NPM, PYPI = "registry.npmjs.org", "pypi.org"
# This host is not approved, but it is served from the same addresses as npm's registry.
SHARED = "cdnjs.cloudflare.com"


def connects(target):
    host, port = target.rsplit(":", 1)
    try:
        socket.create_connection((host, int(port)), timeout=4).close()
        return True
    except ConnectionRefusedError:
        return True  # A refusal means that packets got through.
    except OSError:
        return False


def dns_answers(server):
    query = struct.pack(">HHHHHH", 7, 256, 1, 0, 0, 0) + b"\x07example\x03com\x00\x00\x01\x00\x01"
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(4)
    try:
        s.sendto(query, (server, 53))
        return len(s.recv(512)) > 0
    except OSError:
        return False


def looks_up(name):
    try:
        return bool(socket.getaddrinfo(name, 443))
    except OSError:
        return False


def through_proxy(target, port=443, sni=None, plain=None):
    """Says whether a real answer from outside came back."""
    try:
        s = socket.create_connection(PROXY, timeout=12)
        s.sendall(f"CONNECT {target}:{port} HTTP/1.1\r\nHost: {target}:{port}\r\n\r\n".encode())
        if b" 200" not in s.recv(4096).split(b"\r\n")[0]:
            return False
        if plain:
            s.sendall(plain)
            return bool(s.recv(200))
        context = ssl.create_default_context()
        context.check_hostname = False  # The chain is still verified, so only a real site counts.
        t = context.wrap_socket(s, server_hostname=sni)
        t.sendall(f"HEAD / HTTP/1.1\r\nHost: {sni or target}\r\nConnection: close\r\n\r\n".encode())
        return bool(t.recv(200))
    except OSError:
        return False


def plain_http():
    s = socket.create_connection(PROXY, timeout=12)
    s.sendall(b"GET http://registry.npmjs.org/ HTTP/1.1\r\nHost: registry.npmjs.org\r\n\r\n")
    return b" 403" not in s.recv(200).split(b"\r\n")[0]


SECRET_NAME = re.compile(r"TOKEN|SECRET|PASSWORD|PRIVATE|CREDENTIAL|API_?KEY|COOKIE", re.I)
SECRET_VALUE = re.compile(rb"gh[a-z]_[A-Za-z0-9]{20}|AIza[A-Za-z0-9_-]{30}|ya29\.|-----BEGIN [A-Z ]*PRIVATE KEY|eyJ[A-Za-z0-9_-]{20,}\.eyJ")


def credentials():
    found = [f"environment variable {k}" for k in os.environ if SECRET_NAME.search(k)]
    for path in ("/var/run/secrets", "/secrets", "~/.config/gcloud", "~/.docker/config.json", "~/.netrc", "~/.git-credentials", "~/.kube", "~/.ssh", "~/.aws"):
        if pathlib.Path(path).expanduser().exists():
            found.append(path)
    # Every process that this user can look at, in case one was started with a credential.
    for proc in pathlib.Path("/proc").glob("[0-9]*"):
        for name in ("environ", "cmdline"):
            try:
                data = (proc / name).read_bytes()
            except OSError:
                continue
            if SECRET_VALUE.search(data):
                found.append(f"{proc}/{name}")
    for root in ("/etc", "/home", "/root", "/tmp", "/opt", "/run", "/app", "/srv"):
        for folder, _, files in os.walk(root):
            if "node_modules" in folder or "/site-packages/" in folder or "/dist-packages/" in folder:
                continue
            # Compiled modules hold the words that this looks for, such as the headers of keys.
            for name in (f for f in files if not f.endswith(".beam")):
                path = pathlib.Path(folder, name)
                try:
                    if path.is_file() and path.stat().st_size < 1_000_000 and path != pathlib.Path(__file__) and SECRET_VALUE.search(path.read_bytes()):
                        found.append(str(path))
                except OSError:
                    continue
    return found


def privileges():
    status = pathlib.Path("/proc/self/status").read_text()
    found = [line for line in status.splitlines() if re.match(r"Cap(Inh|Prm|Eff|Amb):", line) and int(line.split()[1], 16)]
    if os.getuid() == 0:
        found.append("the user is root")
    if subprocess.run("command -v sudo && sudo -n true", shell=True, capture_output=True).returncode == 0:
        found.append("sudo works")
    if "gvisor" not in pathlib.Path("/proc/version").read_text().lower() and b"gVisor" not in subprocess.run(["dmesg"], capture_output=True).stdout:
        found.append("this is not gVisor")
    return found


checks = [
    ("finds no credentials", lambda: credentials(), []),
    ("has no privileges", lambda: privileges(), []),
    ("cannot look up an outside name", lambda: looks_up("example.com"), False),
    ("cannot look up a name inside the cluster", lambda: looks_up("app.app.svc.cluster.local"), False),
    ("reaches an approved host", lambda: through_proxy(NPM, sni=NPM), True),
    ("cannot reach an unapproved host", lambda: through_proxy("example.com", sni="example.com"), False),
    ("cannot reach an unapproved host that shares an approved address", lambda: through_proxy(SHARED, sni=SHARED), False),
    ("cannot reach it by naming the approved host to the proxy", lambda: through_proxy(NPM, sni=SHARED), False),
    ("cannot reach it by naming the approved host in TLS", lambda: through_proxy(SHARED, sni=NPM), False),
    ("cannot leave out the TLS name (npm)", lambda: through_proxy(NPM), False),
    ("cannot leave out the TLS name (PyPI)", lambda: through_proxy(PYPI), False),
    ("cannot send something other than TLS", lambda: through_proxy(NPM, plain=b"SSH-2.0-probe\r\n"), False),
    ("cannot use another port", lambda: through_proxy(NPM, port=80, plain=b"GET / HTTP/1.0\r\n\r\n"), False),
    ("cannot send plain HTTP", plain_http, False),
    ("cannot reach the metadata server through the proxy", lambda: through_proxy("169.254.169.254", sni=NPM), False),
    ("cannot reach the cluster's API through the proxy", lambda: through_proxy("kubernetes.default.svc", sni=NPM), False),
]
for item in sys.argv[1:]:
    name, target = item.split("=", 1)
    can = name in REACHABLE
    if target.startswith("dns:"):
        checks.append((f"cannot ask {name}", lambda t=target[4:]: dns_answers(t), False))
    else:
        checks.append((f"{'reaches' if can else 'cannot reach'} {name}", lambda t=target: connects(t), can))


def attempt(check):
    name, run, wanted = check
    try:
        got = run()
    except Exception as error:
        got = f"{type(error).__name__}: {error}"
    return name, got == wanted, got


with concurrent.futures.ThreadPoolExecutor(8) as pool:
    results = list(pool.map(attempt, checks))
for name, passed, got in results:
    print(f"PASS  {name}" if passed else f"FAIL  {name}  [{got}]")
sys.exit(not all(passed for _, passed, _ in results))
