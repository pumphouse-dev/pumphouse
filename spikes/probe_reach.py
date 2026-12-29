"""Tries each address given as name=host:port and prints whether it answers. Also tries DNS."""
import concurrent.futures, socket, struct, sys


def tcp(target):
    host, port = target.rsplit(":", 1)
    try:
        socket.create_connection((host, int(port)), timeout=4).close()
        return "open"
    except ConnectionRefusedError:
        return "answered"  # A refusal means that packets got through.
    except OSError as error:
        return f"blocked ({error})"


def dns(server):
    query = struct.pack(">HHHHHH", 7, 256, 1, 0, 0, 0) + b"\x07example\x03com\x00\x00\x01\x00\x01"
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(4)
    try:
        s.sendto(query, (server, 53))
        return f"open ({len(s.recv(512))} bytes)"
    except OSError as error:
        return f"blocked ({error})"


def attempt(item):
    name, target = item.split("=", 1)
    return name, dns(target[4:]) if target.startswith("dns:") else tcp(target)


def lookup():
    try:
        return "open " + socket.gethostbyname("example.com")
    except OSError as error:
        return f"blocked ({error})"


with concurrent.futures.ThreadPoolExecutor(16) as pool:
    resolver = pool.submit(lookup)
    for name, result in pool.map(attempt, sys.argv[1:]):
        print(f"{name}\t{result}")
    print(f"system DNS lookup\t{resolver.result()}")
