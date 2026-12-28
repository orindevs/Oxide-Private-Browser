#!/usr/bin/env python3
"""Fake Tor for host tests -- loopback only, never touches a network.

Speaks just enough of the control protocol (cookie AUTHENTICATE,
GETINFO bootstrap-phase / circuit-established, SIGNAL NEWNYM/HALT)
and binds the SOCKS port so port checks behave like real Tor.
Behaviour via env:
  FAKE_TOR_STEPS="0,45,100"  bootstrap values, advanced per GETINFO
  FAKE_TOR_EXIT=1            exit immediately with code 3
  FAKE_TOR_NEWNYM_LOG=path   append a line per NEWNYM received
"""
import os
import re
import socket
import sys
import threading

AUTH = bytes(range(32))


def parse_torrc(path):
    cfg = {}
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            key, _, rest = line.partition(" ")
            cfg[key] = rest.strip().strip('"')
    return cfg


def main():
    if os.environ.get("FAKE_TOR_EXIT"):
        print("[err] fake tor exiting", flush=True)
        return 3
    torrc = sys.argv[sys.argv.index("-f") + 1]
    cfg = parse_torrc(torrc)
    socks_port = int(re.search(r":(\d+)", cfg["SocksPort"]).group(1))
    control_port = int(re.search(r":(\d+)", cfg["ControlPort"]).group(1))
    auth_file = cfg["CookieAuthFile"].replace("\\\\", "\\")
    os.makedirs(os.path.dirname(auth_file), exist_ok=True)
    with open(auth_file, "wb") as fh:
        fh.write(AUTH)
    steps = [int(s) for s in
             os.environ.get("FAKE_TOR_STEPS", "0,45,100").split(",")]
    state = {"i": 0, "halt": threading.Event()}

    socks = socket.socket()
    socks.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    socks.bind(("127.0.0.1", socks_port))
    socks.listen(5)

    def progress():
        return steps[min(state["i"], len(steps) - 1)]

    def handle(conn):
        f = conn.makefile("rb")
        authed = False
        for raw in f:
            line = raw.decode().strip()
            if line.startswith("AUTHENTICATE"):
                authed = line.split()[-1].lower() == AUTH.hex()
                conn.sendall(b"250 OK\r\n" if authed
                             else b"515 Bad authentication\r\n")
            elif not authed:
                conn.sendall(b"514 Authentication required\r\n")
            elif line == "GETINFO status/bootstrap-phase":
                p = progress()
                state["i"] += 1
                print("[notice] Bootstrapped %d%% (fake): fake" % p,
                      flush=True)
                conn.sendall(
                    ('250-status/bootstrap-phase=NOTICE BOOTSTRAP '
                     'PROGRESS=%d TAG=fake SUMMARY="Fake bootstrap"\r\n'
                     '250 OK\r\n' % p).encode())
            elif line == "GETINFO status/circuit-established":
                conn.sendall(
                    ("250-status/circuit-established=%d\r\n250 OK\r\n"
                     % (1 if progress() >= 100 else 0)).encode())
            elif line == "SIGNAL NEWNYM":
                log = os.environ.get("FAKE_TOR_NEWNYM_LOG")
                if log:
                    with open(log, "a", encoding="utf-8") as fh:
                        fh.write("NEWNYM\n")
                conn.sendall(b"250 OK\r\n")
            elif line == "SIGNAL HALT":
                conn.sendall(b"250 OK\r\n")
                state["halt"].set()
                return
            elif line == "QUIT":
                conn.sendall(b"250 closing connection\r\n")
                return
            else:
                conn.sendall(b"510 Unrecognized command\r\n")

    control = socket.socket()
    control.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    control.bind(("127.0.0.1", control_port))
    control.listen(5)
    control.settimeout(0.2)
    print("[notice] fake tor up", flush=True)
    while not state["halt"].is_set():
        try:
            conn, _ = control.accept()
        except socket.timeout:
            continue
        threading.Thread(target=handle, args=(conn,),
                         daemon=True).start()
    return 0


if __name__ == "__main__":
    sys.exit(main())
