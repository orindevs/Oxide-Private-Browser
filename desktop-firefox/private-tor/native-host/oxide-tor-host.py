#!/usr/bin/env python3
"""Oxide Tor helper -- native messaging host (name: oxide_tor).

Starts/stops the bundled Tor process for the Oxide Private/Tor
extension and reports *real* bootstrap progress from Tor's own
control port (cookie authentication). Never invents a connection:
missing binary, taken ports, dead Tor or stalled bootstrap are all
reported in plain language and Tor tabs stay blocked (fail-closed).

Protocol: length-prefixed JSON over stdio (native messaging).
  {"cmd": "start", "bridges": ["obfs4 ip:port fp cert=.. iat-mode=0"]}
                     -> status stream until bootstrap 100 / error
                        (bridges optional; validated, never logged)
  {"cmd": "stop"}    -> clean shutdown (SIGNAL HALT, then terminate)
  {"cmd": "status"}  -> one status (live control-port health)
  {"cmd": "health"}  -> same as status
  {"cmd": "newnym"}  -> SIGNAL NEWNYM (new identity / fresh circuits)
  {"cmd": "ping"}    -> {"type": "pong", ...}

Status: {"type":"status",
  "state":"unavailable|stopped|starting|running|error",
  "bootstrap":0-100|null, "circuitEstablished":true|false|null,
  "socksHost":"127.0.0.1", "socksPort":9050, "message":"plain text"}

Binary lookup: $OXIDE_TOR_BIN, then bundled layouts
(<host>/../tor/tor.exe installer, <host>/tor/tor.exe,
<host>/../../build/windows/tor/bundle/tor/tor.exe repo dev,
<host>/../../../tools/tor/current/tor/tor workspace Expert Bundle
dev layout; bare "tor" on Linux), then PATH (dev only).
Data dir: $OXIDE_TOR_DATA_DIR, else %LOCALAPPDATA%\\Oxide\\Tor\\data
(Windows) / ~/.local/share/oxide/tor/data. Nothing written beside
the binary, so a read-only Program Files install works.

Cleanup so Tor never outlives Oxide: stdin EOF -> stop; torrc
__OwningControllerProcess=<host pid> (Tor exits if host is killed);
Windows Job Object JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE +
CREATE_NO_WINDOW|CREATE_NEW_PROCESS_GROUP (best effort via ctypes).
Stdlib only; loopback only -- Tor itself talks to the Tor network.
"""
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time
import urllib.parse

HOST_NAME = "oxide_tor"
DEFAULT_SOCKS_PORT = 9050
DEFAULT_CONTROL_PORT = 9051
MAX_MESSAGE_BYTES = 64 * 1024
BOOTSTRAP_TIMEOUT_S = 180
POLL_INTERVAL_S = 0.5
NEWNYM_MIN_INTERVAL_S = 10


def encode_message(msg):
    data = json.dumps(msg).encode("utf-8")
    return struct.pack("<I", len(data)) + data


def read_message(stream):
    """One length-prefixed JSON message, or None on clean EOF.
    Raises ValueError on malformed/oversized frames (caller stops
    Tor and exits rather than guess at a desynced stream)."""
    header = stream.read(4)
    if not header:
        return None
    if len(header) < 4:
        raise ValueError("truncated native-message header")
    (length,) = struct.unpack("<I", header)
    if length > MAX_MESSAGE_BYTES:
        raise ValueError("native message too large: %d bytes" % length)
    body = b""
    while len(body) < length:
        chunk = stream.read(length - len(body))
        if not chunk:
            raise ValueError("truncated native-message body")
        body += chunk
    msg = json.loads(body.decode("utf-8"))
    if not isinstance(msg, dict):
        raise ValueError("native message is not a JSON object")
    return msg


_BOOTSTRAP_LOG_RE = re.compile(r"Bootstrapped (\d+)%")
_BOOTSTRAP_PHASE_RE = re.compile(
    r"BOOTSTRAP\s+PROGRESS=(\d+)(?:\s+TAG=(\S+))?"
    r'(?:\s+SUMMARY="([^"]*)")?')


def parse_bootstrap_log(line):
    m = _BOOTSTRAP_LOG_RE.search(str(line or ""))
    return int(m.group(1)) if m else None


def parse_bootstrap_phase(value):
    """GETINFO status/bootstrap-phase -> (progress, tag, summary)."""
    m = _BOOTSTRAP_PHASE_RE.search(str(value or ""))
    if not m:
        return (None, None, None)
    return (int(m.group(1)), m.group(2), m.group(3))


def parse_control_reply(lines):
    """Reply lines -> (code, {key: value}, [texts]).
    Handles '250-k=v', '250 k=v', '250 OK', '250+k=' data blocks."""
    code, values, texts, block_key = None, {}, [], None
    for raw in lines:
        line = raw.rstrip("\r\n")
        if block_key is not None:
            if line == ".":
                block_key = None
            else:
                values.setdefault(block_key, []).append(line)
            continue
        m = re.match(r"^(\d{3})([ +-])(.*)$", line)
        if not m:
            texts.append(line)
            continue
        code = int(m.group(1))
        sep, rest = m.group(2), m.group(3)
        if sep == "+":
            block_key = rest.rstrip("=")
            values.setdefault(block_key, [])
        elif "=" in rest:
            key, _, val = rest.partition("=")
            values[key] = val
        elif rest:
            texts.append(rest)
    return code, values, texts


class ControlError(Exception):
    pass


class ControlClient:
    """Minimal control-port client: cookie auth, one connection per
    command batch (simple; a dead Tor fails fast)."""

    def __init__(self, port, auth_file, host="127.0.0.1", timeout=5.0,
                 connect=None):
        self.port, self.host = port, host
        self.auth_file, self.timeout = auth_file, timeout
        self._connect = connect or (
            lambda: socket.create_connection((host, port), timeout=timeout))

    def _read_reply(self, sock_file):
        lines, in_block, total = [], False, 0
        while True:
            raw = sock_file.readline(65536)
            if not raw:
                raise ControlError("Tor closed the control connection.")
            total += len(raw)
            if total > 1024 * 1024 or len(lines) > 1000:
                raise ControlError("Tor sent too much control data.")
            line = raw.decode("utf-8", "replace")
            if not in_block and line.startswith("650"):
                continue                      # async event; skip
            lines.append(line)
            if re.match(r"^\d{3}\+", line):
                in_block = True
            elif in_block and line.rstrip("\r\n") == ".":
                in_block = False
            elif not in_block and re.match(r"^\d{3} ", line):
                return parse_control_reply(lines)

    def command(self, *commands):
        """Authenticate + run commands; return [(code, values, texts)].
        Raises ControlError (plain language) on any failure."""
        try:
            with open(self.auth_file, "rb") as fh:
                auth_hex = fh.read(4096).hex()
        except OSError:
            raise ControlError(
                "Tor is not ready yet (its control file is missing).")
        if not auth_hex:
            raise ControlError("Tor is not ready yet (empty control file).")
        try:
            sock = self._connect()
        except OSError:
            raise ControlError("Could not reach Tor on this computer. "
                               "It may have stopped.")
        results = []
        try:
            sock_file = sock.makefile("rb")
            sock.sendall(("AUTHENTICATE %s\r\n" % auth_hex).encode())
            code, _, _ = self._read_reply(sock_file)
            if code != 250:
                raise ControlError(
                    "Tor refused the helper's login. Restart Tor and "
                    "try again.")
            for cmd in commands:
                sock.sendall((cmd + "\r\n").encode())
                code, values, texts = self._read_reply(sock_file)
                results.append((code, values, texts))
                if code is None or code >= 400:
                    detail = texts[0] if texts else "error %s" % code
                    raise ControlError("Tor said: %s" % detail[:200])
            try:
                sock.sendall(b"QUIT\r\n")
            except OSError:
                pass
        except socket.timeout:
            raise ControlError("Tor did not answer in time. "
                               "It may be stuck; restart Tor.")
        finally:
            try:
                sock.close()
            except OSError:
                pass
        return results

    def bootstrap(self):
        """(progress|None, circuit_established|None) from Tor itself."""
        replies = self.command(
            "GETINFO status/bootstrap-phase",
            "GETINFO status/circuit-established")
        progress = parse_bootstrap_phase(
            replies[0][1].get("status/bootstrap-phase"))[0]
        raw = replies[1][1].get("status/circuit-established")
        return progress, (None if raw is None else raw.strip() == "1")


def is_windows(platform=None):
    return (platform or sys.platform).startswith("win")


def tor_binary_candidates(host_dir, platform=None):
    names = ["tor.exe", "tor"] if is_windows(platform) else ["tor", "tor.exe"]
    roots = [os.path.join(host_dir, "..", "tor"),
             os.path.join(host_dir, "tor"),
             os.path.join(host_dir, ".."),
             os.path.join(host_dir, "..", "..", "build", "windows",
                          "tor", "bundle", "tor"),
             # Dev/workspace Expert Bundle (not published):
             # ~/workspace/tools/tor/current -> <version>/, whose
             # tor/ holds the binary + its bundled shared libs.
             os.path.join(host_dir, "..", "..", "..", "tools",
                          "tor", "current", "tor"),
             os.path.join(host_dir, "..", "..", "..", "tools",
                          "tor", "tor")]
    return [os.path.join(r, n) for r in roots for n in names]


def find_tor(host_dir=None, env=None, platform=None, which=None):
    """(path, source) or (None, None); source: env|bundled|path."""
    env = os.environ if env is None else env
    host_dir = host_dir or os.path.dirname(os.path.abspath(__file__))
    override = env.get("OXIDE_TOR_BIN")
    if override:
        # Explicit override wins outright: a set-but-missing path
        # is "unavailable", never a silent fallback to another Tor.
        return (override, "env") if os.path.isfile(override) \
            else (None, None)
    for cand in tor_binary_candidates(host_dir, platform):
        if os.path.isfile(cand):
            return os.path.normpath(cand), "bundled"
    # PATH fallback is dev-only: a planted tor earlier in PATH must
    # never run in a shipped build when the bundled binary is absent.
    if env.get("OXIDE_TOR_ALLOW_PATH") == "1":
        found = (which or shutil.which)("tor")
        return (found, "path") if found else (None, None)
    return (None, None)


def default_data_dir(env=None, platform=None):
    env = os.environ if env is None else env
    if env.get("OXIDE_TOR_DATA_DIR"):
        return env["OXIDE_TOR_DATA_DIR"]
    if is_windows(platform):
        base = env.get("LOCALAPPDATA") or os.path.expanduser("~")
        return os.path.join(base, "Oxide", "Tor", "data")
    base = env.get("XDG_DATA_HOME") or os.path.join(
        os.path.expanduser("~"), ".local", "share")
    return os.path.join(base, "oxide", "tor", "data")


def geoip_files(tor_path):
    """GeoIP files from the Expert Bundle (data/ beside tor/)."""
    if not tor_path:
        return (None, None)
    tor_dir = os.path.dirname(os.path.abspath(tor_path))
    found = []
    for name in ("geoip", "geoip6"):
        hit = None
        for cand in (os.path.join(tor_dir, "..", "data", name),
                     os.path.join(tor_dir, "data", name),
                     os.path.join(tor_dir, name)):
            if os.path.isfile(cand):
                hit = os.path.normpath(cand)
                break
        found.append(hit)
    return tuple(found)


def https_proxy_from_env(env=None):
    """(host:port, user:pass|None) from OXIDE_TOR_HTTPS_PROXY or
    the standard https_proxy env, else (None, None). Tor itself
    ignores proxy env vars, so on a network whose only egress is
    an HTTP CONNECT proxy (corporate/sandbox) bootstrap stalls at
    10% unless the helper passes HTTPSProxy explicitly. The
    authenticator is written only into the 0600 torrc in the
    0700 data dir and never logged or sent to the UI."""
    env = os.environ if env is None else env
    raw = (env.get("OXIDE_TOR_HTTPS_PROXY")
           or env.get("https_proxy") or env.get("HTTPS_PROXY") or "")
    if not raw:
        return (None, None)
    try:
        u = urllib.parse.urlparse(
            raw if "://" in raw else "http://" + raw)
        if not u.hostname:
            return (None, None)
        host = u.hostname
        if ":" in host and not host.startswith("["):
            host = "[%s]" % host
        # Reject anything that could break out of its torrc line.
        if any(ord(c) < 33 or c in '"\\;' for c in host):
            return (None, None)
        auth = None
        if u.username:
            auth = "%s:%s" % (
                urllib.parse.unquote(u.username),
                urllib.parse.unquote(u.password or ""))
            if any(ord(c) < 33 or c in '"\\;' for c in auth):
                return (None, None)
        port = u.port or 3128
        if not (1 <= port <= 65535):
            return (None, None)
        return ("%s:%d" % (host, port), auth)
    except ValueError:
        return (None, None)



# --- Bridges (pluggable transports) ------------------------------------
# Expert Bundle ships lyrebird (obfs4 / snowflake / webtunnel) at
# tor/pluggable_transports/lyrebird(.exe) beside tor(.exe). Bridge
# lines come from the user (bridges.torproject.org / a trusted
# contact); they are sensitive for censored users: never log them,
# never echo them to the UI, write them only into the 0600 torrc.
# Validation is strict and fail-closed: anything unrecognised means
# Tor does not start at all (never silently fall back to direct).
SUPPORTED_TRANSPORTS = ("obfs4", "snowflake", "webtunnel")
MAX_BRIDGES = 10
_BRIDGE_TOKEN_RE = re.compile(r"^[A-Za-z0-9._:+/=@%\[\]-]+$")
_FINGERPRINT_RE = re.compile(r"^[0-9A-Fa-f]{40}$")
_HOSTPORT_RE = re.compile(
    r"^(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9.-]+):([0-9]{1,5})$")


def validate_bridge_lines(lines):
    """Normalised bridge lines, or ValueError (plain language).

    Accepts vanilla "ip:port FINGERPRINT" and PT forms
    "obfs4 ip:port FINGERPRINT cert=... iat-mode=0",
    "snowflake ip:port FINGERPRINT ...", "webtunnel ip:port
    FINGERPRINT url=https://...". Rejects newlines/quotes/control
    characters outright so a line can never inject torrc options.
    """
    if lines is None:
        return []
    if not isinstance(lines, (list, tuple)):
        raise ValueError("bridge list is not a list")
    if len(lines) > MAX_BRIDGES:
        raise ValueError("too many bridge lines (max %d)" % MAX_BRIDGES)
    out = []
    for raw in lines:
        line = str(raw or "").strip()
        if not line:
            continue
        if len(line) > 512 or any(ord(c) < 32 or c in '"\\;'
                                  for c in line):
            raise ValueError("a bridge line contains characters "
                             "Oxide cannot accept")
        # Tolerate a pasted leading "Bridge " keyword.
        if line.lower().startswith("bridge "):
            line = line[7:].strip()
        tokens = line.split()
        transport = None
        if tokens and tokens[0].lower() in SUPPORTED_TRANSPORTS:
            transport = tokens[0].lower()
            tokens[0] = transport
        elif tokens and tokens[0].isalpha() and ":" not in tokens[0]:
            raise ValueError("unsupported bridge transport: %s"
                             % tokens[0][:32])
        addr_idx = 1 if transport else 0
        if len(tokens) <= addr_idx:
            raise ValueError("a bridge line is missing its address")
        m = _HOSTPORT_RE.match(tokens[addr_idx])
        if not m or not (1 <= int(m.group(2)) <= 65535):
            raise ValueError("a bridge line has a bad address")
        for tok in tokens:
            if not _BRIDGE_TOKEN_RE.match(tok):
                raise ValueError("a bridge line contains characters "
                                 "Oxide cannot accept")
        # Fingerprint, when present, is the token after the address.
        if len(tokens) > addr_idx + 1 and "=" not in tokens[addr_idx + 1]:
            if not _FINGERPRINT_RE.match(tokens[addr_idx + 1]):
                raise ValueError("a bridge line has a bad fingerprint")
        if transport == "obfs4" and not any(
                t.startswith("cert=") for t in tokens):
            raise ValueError("an obfs4 bridge line is missing cert=")
        if transport == "webtunnel" and not any(
                t.startswith("url=https://") for t in tokens):
            raise ValueError("a webtunnel bridge line is missing "
                             "url=https://...")
        out.append(" ".join(tokens))
    return out


def bridge_transports(lines):
    return sorted({ln.split()[0] for ln in lines
                   if ln.split() and ln.split()[0] in SUPPORTED_TRANSPORTS})


def find_lyrebird(tor_path, platform=None):
    """lyrebird beside tor(.exe) in the Expert Bundle layout."""
    if not tor_path:
        return None
    exe = "lyrebird.exe" if is_windows(platform) else "lyrebird"
    cand = os.path.join(os.path.dirname(os.path.abspath(tor_path)),
                        "pluggable_transports", exe)
    return cand if os.path.isfile(cand) else None


def build_torrc(*, socks_port, control_port, data_dir, auth_file,
                geoip=None, geoip6=None, owner_pid=None,
                https_proxy=None, https_proxy_auth=None,
                bridges=None, lyrebird_path=None):
    """Loopback-only, client-only, cookie-auth torrc. Quoted paths."""
    def q(path):
        text = str(path)
        if any(ord(c) < 32 for c in text):
            raise ValueError("a path contains control characters")
        return '"%s"' % text.replace("\\", "\\\\").replace('"', '\\"')
    lines = [
        "# Generated by the Oxide Tor helper; rewritten on every start.",
        "ClientOnly 1",
        "SocksPort 127.0.0.1:%d IsolateSOCKSAuth" % socks_port,
        "ControlPort 127.0.0.1:%d" % control_port,
        "CookieAuthentication 1",
        "CookieAuthFile %s" % q(auth_file),
        "DataDirectory %s" % q(data_dir),
        "AvoidDiskWrites 1",
        "SafeSocks 1",
        "TestSocks 0",
        "Log notice stdout",
        "DormantCanceledByStartup 1",
    ]
    if geoip:
        lines.append("GeoIPFile %s" % q(geoip))
    if geoip6:
        lines.append("GeoIPv6File %s" % q(geoip6))
    if https_proxy:
        if any(ord(c) < 33 or c in '"\\;' for c in str(https_proxy)):
            raise ValueError("proxy address contains bad characters")
        lines.append("HTTPSProxy %s" % https_proxy)
        if https_proxy_auth:
            if any(ord(c) < 33 or c in '"\\;'
                   for c in str(https_proxy_auth)):
                raise ValueError("proxy login contains bad characters")
            lines.append("HTTPSProxyAuthenticator %s"
                         % https_proxy_auth)
    bridges = validate_bridge_lines(bridges)
    if bridges:
        transports = bridge_transports(bridges)
        if transports and not lyrebird_path:
            raise ValueError("bridge transport helper (lyrebird) "
                             "is missing from this build")
        lines.append("UseBridges 1")
        if transports:
            lines.append("ClientTransportPlugin %s exec %s"
                         % (",".join(transports), q(lyrebird_path)))
        for bridge in bridges:
            lines.append("Bridge %s" % bridge)
    if owner_pid:
        lines.append("__OwningControllerProcess %d" % owner_pid)
    return "\n".join(lines) + "\n"


def port_is_free(port, host="127.0.0.1"):
    """False if something already listens (another Tor, usually):
    we refuse to fight it instead of routing into the void."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        sock.bind((host, port))
        return True
    except OSError:
        return False
    finally:
        sock.close()


def windows_creation_flags(platform=None):
    if not is_windows(platform):
        return 0
    return 0x08000000 | 0x00000200  # CREATE_NO_WINDOW|NEW_PROCESS_GROUP


def tor_spawn_env(tor_path, env=None, platform=None):
    """Environment for the Tor child. The Expert Bundle ships its
    own libevent/OpenSSL beside the binary and the binary has no
    rpath to them, so on Linux/macOS its directory must lead the
    loader path or tor dies instantly with a loader error."""
    merged = dict(os.environ)
    if env:
        merged.update(env)
    if tor_path and not is_windows(platform):
        tor_dir = os.path.dirname(os.path.abspath(tor_path))
        key = ("DYLD_LIBRARY_PATH"
               if (platform or sys.platform).startswith("darwin")
               else "LD_LIBRARY_PATH")
        existing = merged.get(key, "")
        parts = [tor_dir] + [x for x in existing.split(os.pathsep)
                             if x and x != tor_dir]
        merged[key] = os.pathsep.join(parts)
    return merged


def assign_to_job_object(proc, platform=None):
    """Windows kill-on-close Job Object (best effort). True on
    success/not-Windows. Job handle kept open for host lifetime --
    closing it (host exit) is what kills Tor."""
    if not is_windows(platform):
        return True
    try:
        import ctypes
        from ctypes import wintypes

        class IO_COUNTERS(ctypes.Structure):
            _fields_ = [(n, ctypes.c_ulonglong) for n in (
                "ReadOperationCount", "WriteOperationCount",
                "OtherOperationCount", "ReadTransferCount",
                "WriteTransferCount", "OtherTransferCount")]

        class BASIC_LIMIT(ctypes.Structure):
            _fields_ = [
                ("PerProcessUserTimeLimit", ctypes.c_longlong),
                ("PerJobUserTimeLimit", ctypes.c_longlong),
                ("LimitFlags", wintypes.DWORD),
                ("MinimumWorkingSetSize", ctypes.c_size_t),
                ("MaximumWorkingSetSize", ctypes.c_size_t),
                ("ActiveProcessLimit", wintypes.DWORD),
                ("Affinity", ctypes.c_size_t),
                ("PriorityClass", wintypes.DWORD),
                ("SchedulingClass", wintypes.DWORD)]

        class EXTENDED_LIMIT(ctypes.Structure):
            _fields_ = [("BasicLimitInformation", BASIC_LIMIT),
                        ("IoInfo", IO_COUNTERS),
                        ("ProcessMemoryLimit", ctypes.c_size_t),
                        ("JobMemoryLimit", ctypes.c_size_t),
                        ("PeakProcessMemoryUsed", ctypes.c_size_t),
                        ("PeakJobMemoryUsed", ctypes.c_size_t)]

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        job = kernel32.CreateJobObjectW(None, None)
        if not job:
            return False
        info = EXTENDED_LIMIT()
        info.BasicLimitInformation.LimitFlags = 0x2000  # KILL_ON_JOB_CLOSE
        if not kernel32.SetInformationJobObject(
                job, 9, ctypes.byref(info), ctypes.sizeof(info)):
            return False
        handle = getattr(proc, "_handle", None)
        if handle is None or not kernel32.AssignProcessToJobObject(
                job, int(handle)):
            return False
        proc._oxide_job_handle = job
        return True
    except Exception:
        return False


class TorHost:
    """One Tor child process; injectable seams for unit tests with a
    fake Tor / fake control socket (no live Tor needed)."""

    def __init__(self, send, *, env=None, platform=None, host_dir=None,
                 popen=None, find=None, data_dir=None,
                 bootstrap_timeout=BOOTSTRAP_TIMEOUT_S,
                 poll_interval=POLL_INTERVAL_S, sleep=time.sleep,
                 clock=time.monotonic):
        self._send = send
        self.env = os.environ if env is None else env
        self.platform = platform or sys.platform
        self.host_dir = host_dir or os.path.dirname(
            os.path.abspath(__file__))
        self._popen = popen or subprocess.Popen
        self._find = find or (
            lambda: find_tor(self.host_dir, self.env, self.platform))
        self.data_dir = data_dir or default_data_dir(self.env, self.platform)
        def env_port(name, default):
            try:
                value = int(self.env.get(name, default))
            except (TypeError, ValueError):
                return default
            return value if 1 <= value <= 65535 else default
        self.socks_port = env_port(
            "OXIDE_TOR_SOCKS_PORT", DEFAULT_SOCKS_PORT)
        self.control_port = env_port(
            "OXIDE_TOR_CONTROL_PORT", DEFAULT_CONTROL_PORT)
        if self.control_port == self.socks_port:
            self.control_port = DEFAULT_CONTROL_PORT \
                if DEFAULT_CONTROL_PORT != self.socks_port \
                else (self.socks_port % 65535) + 1
        self.bootstrap_timeout = bootstrap_timeout
        self.poll_interval = poll_interval
        self._sleep, self._clock = sleep, clock
        self._lock = threading.Lock()
        self._proc = None
        self._state = "stopped"
        self._bootstrap = None
        self._circuit = None
        self._message = "Tor is not connected yet."
        self._binary_source = None
        self._last_newnym = None
        self._stop_requested = threading.Event()

    @property
    def auth_file(self):
        return os.path.join(self.data_dir, "control_auth_cookie")

    def status_dict(self):
        return {"type": "status", "state": self._state,
                "bootstrap": self._bootstrap,
                "circuitEstablished": self._circuit,
                "socksHost": "127.0.0.1", "socksPort": self.socks_port,
                "message": self._message}

    def _emit(self, state=None, message=None, bootstrap="keep",
              circuit="keep"):
        if state is not None:
            self._state = state
        if message is not None:
            self._message = message
        if bootstrap != "keep":
            self._bootstrap = bootstrap
        if circuit != "keep":
            self._circuit = circuit
        self._send(self.status_dict())

    def _running(self):
        return self._proc is not None and self._proc.poll() is None

    def handle(self, msg):
        cmd = (msg or {}).get("cmd")
        if cmd == "start":
            self.start(bridges=(msg or {}).get("bridges"))
        elif cmd == "stop":
            self.stop()
        elif cmd in ("status", "health"):
            self.health()
        elif cmd == "newnym":
            self.newnym()
        elif cmd == "ping":
            self._send({"type": "pong", "host": HOST_NAME,
                        "state": self._state})
        else:
            self._send({"type": "error",
                        "message": "Unknown Tor helper request."})

    def start(self, bridges=None):
        with self._lock:
            if self._running():
                self._emit()
                return
            try:
                bridges = validate_bridge_lines(bridges)
            except ValueError as exc:
                self._emit(
                    "error",
                    "Tor was not started: %s. Check the bridge "
                    "lines and try again; Tor tabs stay blocked."
                    % exc, bootstrap=None, circuit=None)
                return
            tor_path, source = self._find()
            if not tor_path:
                self._emit(
                    "unavailable",
                    "Tor is not included in this Oxide build yet, so "
                    "Tor tabs stay blocked. Nothing was sent over "
                    "your normal connection.",
                    bootstrap=None, circuit=None)
                return
            for port, what in ((self.socks_port, "Tor"),
                               (self.control_port, "Tor control")):
                if not port_is_free(port):
                    self._emit(
                        "error",
                        "Something is already using the %s port (%d) "
                        "on this computer. If you already run Tor "
                        "yourself, use the manual option instead; "
                        "otherwise close that program and try again."
                        % (what, port), bootstrap=None, circuit=None)
                    return
            try:
                os.makedirs(self.data_dir, exist_ok=True)
                try:
                    os.chmod(self.data_dir, 0o700)
                except OSError:
                    pass
                geoip, geoip6 = geoip_files(tor_path)
                proxy, proxy_auth = https_proxy_from_env(self.env)
                torrc_path = os.path.join(self.data_dir, "torrc")
                if os.path.islink(torrc_path):
                    raise OSError("torrc is a symlink")
                fd = os.open(torrc_path,
                             os.O_CREAT | os.O_TRUNC | os.O_WRONLY,
                             0o600)
                with os.fdopen(fd, "w", encoding="utf-8") as fh:
                    fh.write(build_torrc(
                        socks_port=self.socks_port,
                        control_port=self.control_port,
                        data_dir=self.data_dir, auth_file=self.auth_file,
                        geoip=geoip, geoip6=geoip6,
                        owner_pid=os.getpid(),
                        https_proxy=proxy,
                        https_proxy_auth=proxy_auth,
                        bridges=bridges,
                        lyrebird_path=find_lyrebird(
                            tor_path, self.platform)))
                try:
                    os.chmod(torrc_path, 0o600)
                except OSError:
                    pass
            except (OSError, ValueError):
                self._emit("error",
                           "Oxide could not prepare Tor's folder on "
                           "this computer, so Tor was not started.",
                           bootstrap=None, circuit=None)
                return
            self._stop_requested.clear()
            self._binary_source = source
            self._emit("starting", "Starting Tor…", bootstrap=0,
                       circuit=False)
            kwargs = dict(stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, bufsize=1,
                          env=tor_spawn_env(tor_path, self.env,
                                            self.platform))
            flags = windows_creation_flags(self.platform)
            if flags:
                kwargs["creationflags"] = flags
            try:
                self._proc = self._popen([tor_path, "-f", torrc_path],
                                         **kwargs)
            except OSError:
                self._proc = None
                self._emit("error",
                           "Tor could not be started on this computer. "
                           "Tor tabs stay blocked.",
                           bootstrap=None, circuit=None)
                return
            assign_to_job_object(self._proc, self.platform)
            proc = self._proc
        threading.Thread(target=self._drain_stdout, args=(proc,),
                         daemon=True).start()
        threading.Thread(target=self._watch_bootstrap, args=(proc,),
                         daemon=True).start()

    def _drain_stdout(self, proc):
        """Log progress is a fallback only; control port is truth.
        Raw Tor logs (paths!) are never forwarded to the UI."""
        try:
            for line in proc.stdout or []:
                progress = parse_bootstrap_log(line)
                if progress is not None and self._proc is proc \
                        and self._state == "starting" \
                        and (self._bootstrap or 0) < progress:
                    self._emit("starting",
                               "Connecting to Tor… %d%%" % progress,
                               bootstrap=progress)
        except (OSError, ValueError):
            pass

    def _control(self):
        return ControlClient(self.control_port, self.auth_file)

    def _watch_bootstrap(self, proc):
        deadline = self._clock() + self.bootstrap_timeout
        last = None
        while not self._stop_requested.is_set():
            if proc.poll() is not None:
                if self._proc is proc \
                        and not self._stop_requested.is_set():
                    self._proc = None
                    self._emit(
                        "error",
                        "Tor stopped unexpectedly (code %s). Tor tabs "
                        "stay blocked; try connecting again."
                        % proc.returncode, bootstrap=None, circuit=None)
                return
            try:
                progress, circuit = self._control().bootstrap()
            except ControlError:
                progress, circuit = None, None
            if progress is not None:
                if progress >= 100 and circuit is not False:
                    self._emit("running", "Tor connected.",
                               bootstrap=100, circuit=circuit)
                    return
                if progress != last:
                    last = progress
                    self._emit("starting",
                               "Connecting to Tor… %d%%" % progress,
                               bootstrap=progress, circuit=circuit)
            if self._clock() > deadline:
                self._emit(
                    "error",
                    "Tor could not connect in time. Your network may "
                    "be blocking Tor. Tor tabs stay blocked; nothing "
                    "went over your normal connection.",
                    bootstrap=None, circuit=None)
                self._terminate(proc)
                if self._proc is proc:
                    self._proc = None
                return
            self._sleep(self.poll_interval)

    def health(self):
        """Ask Tor itself; dead/unreachable flips to error, never a
        stale 'running'."""
        if not self._running():
            if self._state in ("running", "starting"):
                self._proc = None
                self._emit("error",
                           "Tor is no longer running. Tor tabs stay "
                           "blocked until you connect again.",
                           bootstrap=None, circuit=None)
            else:
                self._emit()
            return
        try:
            progress, circuit = self._control().bootstrap()
        except ControlError as exc:
            if self._state == "starting":
                self._emit()      # control port not up yet; still starting
            else:
                self._emit("error", str(exc), bootstrap=None, circuit=None)
            return
        if progress is not None and progress >= 100 \
                and circuit is not False:
            self._emit("running", "Tor connected.", bootstrap=100,
                       circuit=circuit)
        elif progress is not None:
            self._emit("starting", "Connecting to Tor… %d%%" % progress,
                       bootstrap=progress, circuit=circuit)
        else:
            self._emit()

    def newnym(self):
        if not self._running() or self._bootstrap != 100:
            self._emit(message="Connect Tor first, then ask for a new "
                               "identity.")
            return
        now = self._clock()
        if self._last_newnym is not None and \
                now - self._last_newnym < NEWNYM_MIN_INTERVAL_S:
            wait = int(NEWNYM_MIN_INTERVAL_S
                       - (now - self._last_newnym)) + 1
            self._emit(message="Tor only allows a new identity every "
                               "few seconds. Try again in %ds." % wait)
            return
        try:
            self._control().command("SIGNAL NEWNYM")
        except ControlError as exc:
            self._emit("error", str(exc), bootstrap=None, circuit=None)
            return
        self._last_newnym = now
        self._emit("running",
                   "New Tor identity requested. New tabs will use "
                   "fresh Tor circuits.", bootstrap=100)

    def _terminate(self, proc):
        """SIGNAL HALT, wait, terminate, kill -- in that order."""
        try:
            self._control().command("SIGNAL HALT")
        except ControlError:
            pass
        for action in (None, "terminate", "kill"):
            try:
                if action:
                    getattr(proc, action)()
                proc.wait(timeout=5)
                break
            except Exception:
                continue
        try:
            if proc.stdout:
                proc.stdout.close()
        except Exception:
            pass

    def stop(self):
        self._stop_requested.set()
        with self._lock:
            proc, self._proc = self._proc, None
        if proc is not None and proc.poll() is None:
            self._terminate(proc)
        self._emit("stopped", "Tor stopped. Tor tabs are blocked "
                              "until you connect again.",
                   bootstrap=None, circuit=None)


def main(stdin=None, stdout=None):
    stdin = stdin or sys.stdin.buffer
    stdout = stdout or sys.stdout.buffer
    write_lock = threading.Lock()

    def send(msg):
        with write_lock:
            stdout.write(encode_message(msg))
            stdout.flush()

    host = TorHost(send)
    try:
        while True:
            try:
                msg = read_message(stdin)
            except (ValueError, UnicodeDecodeError):
                break
            if msg is None:      # browser closed the host
                break
            host.handle(msg)
    finally:
        host.stop()


if __name__ == "__main__":
    main()
