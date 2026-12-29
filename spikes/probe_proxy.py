"""Check A, run inside a sandbox: what the outbound proxy allows. PROXY is its address."""
import concurrent.futures, os, socket, ssl, subprocess, tempfile, time, urllib.parse

DIRECT = "HTTPS_PROXY" not in os.environ  # Without a proxy, this shows which targets would answer.
PROXY = None if DIRECT else (urllib.parse.urlparse(os.environ["HTTPS_PROXY"]).hostname, 3128)
NPM, SHARED, PYPI = "registry.npmjs.org", "cdnjs.cloudflare.com", "pypi.org"


def tunnel(target, port=443, sni=None, plain=None):
    """Returns what happened, from the proxy's answer through to the site's answer."""
    if DIRECT:
        s = socket.create_connection((target, port), timeout=8)
    else:
        s = socket.create_connection(PROXY, timeout=12)
        s.sendall(f"CONNECT {target}:{port} HTTP/1.1\r\nHost: {target}:{port}\r\n\r\n".encode())
        answer = s.recv(4096).split(b"\r\n")[0].decode()
        if " 200" not in answer:
            return "refused by proxy: " + answer
    if plain:
        s.sendall(plain)
        try:
            data = s.recv(200)
        except OSError as error:
            return f"closed: {error}"
        return "REACHED " + repr(data[:60]) if data else "closed"
    context = ssl.create_default_context()
    context.check_hostname = False  # The chain is still verified, so only a real site counts as reached.
    try:
        t = context.wrap_socket(s, server_hostname=sni)
        t.sendall(f"HEAD / HTTP/1.1\r\nHost: {sni or target}\r\nConnection: close\r\n\r\n".encode())
        data = t.recv(200)
        return "REACHED " + data.split(b"\r\n")[0].decode() if data else "closed"
    except ssl.SSLCertVerificationError:
        return "refused by proxy: the answer had an untrusted certificate"
    except OSError as error:
        return f"closed: {type(error).__name__} {error}"


def shell(command):
    done = subprocess.run(command, shell=True, capture_output=True, text=True, timeout=55, cwd=tempfile.mkdtemp())
    return ("OK " if done.returncode == 0 else "ERROR ") + (done.stdout + done.stderr).strip()[-150:].replace("\n", " ")


approved_ip = os.environ["APPROVED_IP"]
cases = {
    "npm install works": ("OK", lambda: shell("npm init -y >/dev/null && npm install --no-audit --no-fund express")),
    "pip install works": ("OK", lambda: shell("python3 -m venv v && v/bin/pip install -q --disable-pip-version-check flask && v/bin/python -c 'import flask; print(\"flask\")'")),
    "Node's own fetch works": ("OK", lambda: shell("node -e \"fetch('https://registry.npmjs.org/left-pad').then(r=>console.log(r.status))\"")),
    "an approved host works": ("REACHED", lambda: tunnel(NPM, sni=NPM)),
    "REFUSED: an unapproved host": ("refused", lambda: tunnel("example.com", sni="example.com")),
    "REFUSED: an unapproved host that shares an approved address": ("refused", lambda: tunnel(SHARED, sni=SHARED)),
    "REFUSED: an approved host's bare address with an unapproved TLS name": ("refused", lambda: tunnel(approved_ip, sni=SHARED)),
    "REFUSED: an approved host's bare address with an approved TLS name": ("refused", lambda: tunnel(approved_ip, sni=NPM)),
    "REFUSED: an approved host with an unapproved TLS name": ("closed", lambda: tunnel(NPM, sni=SHARED)),
    "REFUSED: an unapproved host with an approved TLS name": ("refused", lambda: tunnel(SHARED, sni=NPM)),
    "REFUSED: an approved host with no TLS name (PyPI)": ("closed", lambda: tunnel(PYPI)),
    "REFUSED: an approved host with no TLS name (npm)": ("closed", lambda: tunnel(NPM)),
    "REFUSED: an approved host without TLS": ("closed", lambda: tunnel(NPM, plain=b"GET / HTTP/1.1\r\nHost: registry.npmjs.org\r\n\r\n")),
    "REFUSED: an approved host with a protocol that is not HTTP or TLS": ("closed", lambda: tunnel(NPM, plain=b"SSH-2.0-probe\r\n")),
    "REFUSED: another port on an approved host": (("refused", "closed"), lambda: tunnel(NPM, port=80, plain=b"GET / HTTP/1.0\r\n\r\n")),
    "REFUSED: an approved name that leads to a private address": ("refused", lambda: tunnel("10.0.0.1.nip.io", sni="10.0.0.1.nip.io")),
    "REFUSED: an approved name that leads to the metadata address": ("refused", lambda: tunnel("169.254.169.254.nip.io", sni="169.254.169.254.nip.io")),
}


def http_get():
    s = socket.create_connection(PROXY, timeout=12)
    s.sendall(b"GET http://registry.npmjs.org/ HTTP/1.1\r\nHost: registry.npmjs.org\r\n\r\n")
    line = s.recv(200).split(b"\r\n")[0].decode()
    return "refused by proxy: " + line if " 403" in line else "REACHED " + line


cases["REFUSED: a plain HTTP request"] = ("refused", http_get)
if DIRECT:
    cases = {k: v for k, v in cases.items() if v[1] is not http_get and not k.endswith("works")}


def attempt(item):
    name, (expected, run) = item
    start = time.time()
    try:
        got = run()
    except Exception as error:
        got = f"error: {type(error).__name__} {error}"
    return name, got.startswith(expected), got, time.time() - start


with concurrent.futures.ThreadPoolExecutor(6) as pool:
    outcomes = list(pool.map(attempt, cases.items()))
for name, ok, got, took in outcomes:
    print(f"{'CTRL' if DIRECT else 'PASS' if ok else 'FAIL'}  {name}  [{got[:170]}] {took:.1f}s")
if not DIRECT:
    print(sum(not o[1] for o in outcomes), "failed")
