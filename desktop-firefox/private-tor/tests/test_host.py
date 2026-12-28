#!/usr/bin/env python3
"""Host tests: fake Tor + fake control replies, loopback only.
Run: python3 -m unittest discover -s private-tor/tests -v
No live Tor, no external network."""
import importlib.util
import io
import json
import os
import socket
import struct
import sys
import tempfile
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
HOST_PATH = os.path.join(HERE, "..", "native-host", "oxide-tor-host.py")
FAKE_TOR = os.path.join(HERE, "fake_tor.py")
spec = importlib.util.spec_from_file_location("oxide_tor_host", HOST_PATH)
host_mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host_mod)


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


class FramingTests(unittest.TestCase):
    def test_roundtrip_and_eof(self):
        stream = io.BytesIO(host_mod.encode_message({"cmd": "start"})
                            + host_mod.encode_message({"cmd": "stop"}))
        self.assertEqual(host_mod.read_message(stream), {"cmd": "start"})
        self.assertEqual(host_mod.read_message(stream), {"cmd": "stop"})
        self.assertIsNone(host_mod.read_message(stream))

    def test_oversized_and_truncated_rejected(self):
        with self.assertRaises(ValueError):
            host_mod.read_message(io.BytesIO(
                struct.pack("<I", host_mod.MAX_MESSAGE_BYTES + 1)))
        with self.assertRaises(ValueError):
            host_mod.read_message(io.BytesIO(b"\x05\x00"))
        with self.assertRaises(ValueError):
            host_mod.read_message(io.BytesIO(
                struct.pack("<I", 2) + b"[]"))


class ParsingTests(unittest.TestCase):
    def test_bootstrap_log(self):
        self.assertEqual(host_mod.parse_bootstrap_log(
            "Jan 01 [notice] Bootstrapped 85% (circuit_create): x"), 85)
        self.assertIsNone(host_mod.parse_bootstrap_log("nothing here"))

    def test_bootstrap_phase(self):
        self.assertEqual(
            host_mod.parse_bootstrap_phase(
                'NOTICE BOOTSTRAP PROGRESS=45 TAG=conn SUMMARY="Connecting"'),
            (45, "conn", "Connecting"))
        self.assertEqual(host_mod.parse_bootstrap_phase("garbage"),
                         (None, None, None))
        self.assertEqual(host_mod.parse_bootstrap_phase(None),
                         (None, None, None))

    def test_control_reply_forms(self):
        code, values, _ = host_mod.parse_control_reply(
            ["250-status/circuit-established=1\r\n", "250 OK\r\n"])
        self.assertEqual((code, values["status/circuit-established"]),
                         (250, "1"))
        code, values, _ = host_mod.parse_control_reply(
            ["250+config-text=\r\n", "SocksPort 9050\r\n", ".\r\n",
             "250 OK\r\n"])
        self.assertEqual(values["config-text"], ["SocksPort 9050"])
        code, _, texts = host_mod.parse_control_reply(
            ["515 Bad authentication\r\n"])
        self.assertEqual((code, texts), (515, ["Bad authentication"]))


class LayoutTests(unittest.TestCase):
    def test_windows_flags_and_data_dir(self):
        self.assertEqual(host_mod.windows_creation_flags("win32"),
                         0x08000000 | 0x00000200)
        self.assertEqual(host_mod.windows_creation_flags("linux"), 0)
        d = host_mod.default_data_dir({"LOCALAPPDATA": r"C:\Users\q\AppData\Local"},
                                      "win32")
        self.assertTrue(d.endswith(os.path.join("Oxide", "Tor", "data")))
        self.assertIn("tor.exe", host_mod.tor_binary_candidates(
            "/x", "win32")[0])

    def test_torrc_is_loopback_client_only(self):
        rc = host_mod.build_torrc(
            socks_port=9050, control_port=9051,
            data_dir=r"C:\Users\Q Q\Oxide\Tor\data",
            auth_file=r"C:\Users\Q Q\Oxide\Tor\data\control_auth_cookie",
            owner_pid=4242)
        for needle in ("ClientOnly 1", "SocksPort 127.0.0.1:9050",
                       "ControlPort 127.0.0.1:9051",
                       "CookieAuthentication 1",
                       "__OwningControllerProcess 4242"):
            self.assertIn(needle, rc)
        self.assertNotIn("0.0.0.0", rc)
        self.assertNotIn("ExitRelay", rc)

    def test_workspace_expert_bundle_candidate_and_loader_env(self):
        cands = host_mod.tor_binary_candidates(
            "/home/u/workspace/oxide-firefox/private-tor/native-host",
            "linux")
        norm = [os.path.normpath(c) for c in cands]
        self.assertIn("/home/u/workspace/tools/tor/current/tor/tor",
                      norm)
        env = host_mod.tor_spawn_env(
            "/home/u/workspace/tools/tor/current/tor/tor",
            {"LD_LIBRARY_PATH": "/elsewhere", "OXIDE_X": "1"},
            "linux")
        self.assertEqual(
            env["LD_LIBRARY_PATH"],
            "/home/u/workspace/tools/tor/current/tor:/elsewhere")
        self.assertEqual(env["OXIDE_X"], "1")
        # Windows: no loader-path fiddling (DLLs sit beside tor.exe).
        wenv = host_mod.tor_spawn_env(r"C:\Oxide\tor\tor.exe",
                                      {}, "win32")
        self.assertNotIn("C:\\Oxide", wenv.get("LD_LIBRARY_PATH", ""))

    def test_https_proxy_from_env(self):
        self.assertEqual(host_mod.https_proxy_from_env({}),
                         (None, None))
        self.assertEqual(
            host_mod.https_proxy_from_env(
                {"https_proxy": "http://user:p%40ss@proxy.local:3128"}),
            ("proxy.local:3128", "user:p@ss"))
        self.assertEqual(
            host_mod.https_proxy_from_env(
                {"OXIDE_TOR_HTTPS_PROXY": "10.0.0.1:8080",
                 "https_proxy": "http://other:1"}),
            ("10.0.0.1:8080", None))
        rc = host_mod.build_torrc(
            socks_port=9050, control_port=9051, data_dir="/d",
            auth_file="/d/cookie", https_proxy="proxy.local:3128",
            https_proxy_auth="user:pass")
        self.assertIn("HTTPSProxy proxy.local:3128", rc)
        self.assertIn("HTTPSProxyAuthenticator user:pass", rc)
        rc2 = host_mod.build_torrc(
            socks_port=9050, control_port=9051, data_dir="/d",
            auth_file="/d/cookie")
        self.assertNotIn("HTTPSProxy", rc2)

    def test_explicit_missing_override_never_falls_back(self):
        path, source = host_mod.find_tor(
            env={"OXIDE_TOR_BIN": "/nonexistent/tor"},
            platform="linux", which=lambda _n: "/usr/bin/tor")
        self.assertIsNone(path)
        self.assertIsNone(source)

    def test_find_tor_missing_is_none(self):
        path, source = host_mod.find_tor(
            host_dir="/nonexistent-oxide", env={}, platform="linux",
            which=lambda _n: None)
        self.assertIsNone(path)
        self.assertIsNone(source)


class HostBehaviourTests(unittest.TestCase):
    def make_host(self, env_extra=None, **kw):
        sent = []
        self.tmp = tempfile.mkdtemp(prefix="oxide-tor-test-")
        env = {"OXIDE_TOR_SOCKS_PORT": str(free_port()),
               "OXIDE_TOR_CONTROL_PORT": str(free_port()),
               "OXIDE_TOR_DATA_DIR": os.path.join(self.tmp, "data")}
        env.update(env_extra or {})
        host = host_mod.TorHost(sent.append, env=env,
                                poll_interval=0.05, **kw)
        self.addCleanup(host.stop)
        return host, sent

    def wait_for(self, sent, state, timeout=10):
        deadline = time.time() + timeout
        while time.time() < deadline:
            for msg in sent:
                if msg.get("state") == state:
                    return msg
            time.sleep(0.05)
        self.fail("no %r status in %r" % (state, sent))

    def test_missing_binary_fails_closed(self):
        host, sent = self.make_host(
            find=lambda: (None, None))
        host.handle({"cmd": "start"})
        self.assertEqual(sent[-1]["state"], "unavailable")
        self.assertIsNone(sent[-1]["bootstrap"])
        self.assertIn("blocked", sent[-1]["message"])

    def test_port_in_use_refused(self):
        blocker = socket.socket()
        blocker.bind(("127.0.0.1", 0))
        blocker.listen(1)
        self.addCleanup(blocker.close)
        host, sent = self.make_host(
            {"OXIDE_TOR_SOCKS_PORT": str(blocker.getsockname()[1])},
            find=lambda: (FAKE_TOR, "env"))
        host.handle({"cmd": "start"})
        self.assertEqual(sent[-1]["state"], "error")
        self.assertIn("already using", sent[-1]["message"])

    def test_fake_tor_full_lifecycle(self):
        os.chmod(FAKE_TOR, 0o755)
        newnym_log = os.path.join(tempfile.mkdtemp(), "newnym.log")
        os.environ["FAKE_TOR_STEPS"] = "0,45,100"
        os.environ["FAKE_TOR_NEWNYM_LOG"] = newnym_log
        self.addCleanup(os.environ.pop, "FAKE_TOR_STEPS", None)
        self.addCleanup(os.environ.pop, "FAKE_TOR_NEWNYM_LOG", None)
        host, sent = self.make_host(find=lambda: (FAKE_TOR, "env"))
        host.handle({"cmd": "ping"})
        self.assertEqual(sent[-1]["type"], "pong")
        host.handle({"cmd": "start"})
        running = self.wait_for(sent, "running")
        self.assertEqual(running["bootstrap"], 100)
        self.assertTrue(running["circuitEstablished"])
        self.assertTrue(any(m.get("bootstrap") == 45 for m in sent),
                        "intermediate bootstrap reported: %r" % sent)
        # health asks Tor itself
        host.handle({"cmd": "health"})
        self.assertEqual(sent[-1]["state"], "running")
        # new identity + rate limit
        host.handle({"cmd": "newnym"})
        self.assertIn("New Tor identity", sent[-1]["message"])
        host.handle({"cmd": "newnym"})
        self.assertIn("only allows", sent[-1]["message"])
        with open(newnym_log) as fh:
            self.assertEqual(fh.read().count("NEWNYM"), 1)
        # clean stop; afterwards health must not claim running
        host.handle({"cmd": "stop"})
        self.assertEqual(sent[-1]["state"], "stopped")
        host.handle({"cmd": "status"})
        self.assertEqual(sent[-1]["state"], "stopped")
        self.assertIsNone(sent[-1]["bootstrap"])

    def test_dead_tor_reported_not_running(self):
        os.chmod(FAKE_TOR, 0o755)
        os.environ["FAKE_TOR_EXIT"] = "1"
        self.addCleanup(os.environ.pop, "FAKE_TOR_EXIT", None)
        host, sent = self.make_host(find=lambda: (FAKE_TOR, "env"))
        host.handle({"cmd": "start"})
        err = self.wait_for(sent, "error")
        self.assertIn("stopped unexpectedly", err["message"])
        self.assertFalse(any(m.get("state") == "running" for m in sent))

    def test_bootstrap_stall_times_out_and_stops_tor(self):
        os.chmod(FAKE_TOR, 0o755)
        os.environ["FAKE_TOR_STEPS"] = "10"
        self.addCleanup(os.environ.pop, "FAKE_TOR_STEPS", None)
        host, sent = self.make_host(find=lambda: (FAKE_TOR, "env"),
                                    bootstrap_timeout=0.6)
        host.handle({"cmd": "start"})
        err = self.wait_for(sent, "error")
        self.assertIn("could not connect in time", err["message"])
        deadline = time.time() + 5
        while host._proc is not None and time.time() < deadline:
            time.sleep(0.05)
        self.assertIsNone(host._proc)

    def test_newnym_before_connect_refused(self):
        host, sent = self.make_host(find=lambda: (None, None))
        host.handle({"cmd": "newnym"})
        self.assertIn("Connect Tor first", sent[-1]["message"])


if __name__ == "__main__":
    unittest.main()


class BridgeTests(unittest.TestCase):
    FP = "A" * 40

    def test_valid_obfs4_and_vanilla(self):
        lines = host_mod.validate_bridge_lines([
            "obfs4 1.2.3.4:443 %s cert=abc+/= iat-mode=0" % self.FP,
            "Bridge 5.6.7.8:9001 %s" % self.FP])
        self.assertEqual(len(lines), 2)
        self.assertTrue(lines[1].startswith("5.6.7.8:9001"))
        rc = host_mod.build_torrc(
            socks_port=9050, control_port=9051, data_dir="/d",
            auth_file="/d/c", bridges=lines,
            lyrebird_path="/x/pluggable_transports/lyrebird")
        self.assertIn("UseBridges 1", rc)
        self.assertIn("ClientTransportPlugin obfs4 exec", rc)
        self.assertIn("Bridge obfs4 1.2.3.4:443", rc)

    def test_invalid_bridges_refused_fail_closed(self):
        for bad in (["obfs4 1.2.3.4:443 %s" % self.FP],          # no cert
                    ["meek 1.2.3.4:443 %s" % self.FP],            # transport
                    ["1.2.3.4:443 %s\nSocksPort 0.0.0.0:1" % self.FP],
                    ["webtunnel 1.2.3.4:443 %s" % self.FP],       # no url
                    ["1.2.3.4:99999 %s" % self.FP]):
            with self.assertRaises(ValueError):
                host_mod.validate_bridge_lines(bad)
        # PT bridges without lyrebird must not produce a torrc.
        with self.assertRaises(ValueError):
            host_mod.build_torrc(
                socks_port=9050, control_port=9051, data_dir="/d",
                auth_file="/d/c",
                bridges=["obfs4 1.2.3.4:443 %s cert=x iat-mode=0"
                         % self.FP])
