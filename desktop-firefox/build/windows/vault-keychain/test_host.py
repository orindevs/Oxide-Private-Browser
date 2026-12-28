#!/usr/bin/env python3
"""Protocol tests for the Windows keychain host.

DPAPI is mocked (a reversible test double that binds entropy) or
absent (Linux): these tests prove framing, validation and plain
errors — NOT real Windows protection. Real DPAPI needs a Windows run.

Run: python3 -m unittest test_host -v   (from this directory)
"""
import base64
import io
import json
import struct
import unittest

import oxide_vault_keychain as host_mod
from oxide_vault_keychain import Host, read_frame, write_frame

KEY_ID = "a" * 32
RAW = bytes(range(32))


def fake_protect(data, entropy):
    # Test double only: binds the blob to the entropy like DPAPI does.
    return b"FAKE-DPAPI:" + entropy + b":" + data[::-1]


def fake_unprotect(data, entropy):
    prefix = b"FAKE-DPAPI:" + entropy + b":"
    if not data.startswith(prefix):
        raise OSError("Windows could not unlock this vault on this "
                      "account. Use your master password.")
    return data[len(prefix):][::-1]


def windows_host():
    creds = {}
    return Host(protect=fake_protect, unprotect=fake_unprotect,
                is_windows=True,
                cred_write_fn=lambda k, v: creds.__setitem__(k, v) or True,
                cred_delete_fn=lambda k: creds.pop(k, None) is not None), creds


class HostProtocolTest(unittest.TestCase):
    def test_status_on_linux_is_honest(self):
        resp = Host(is_windows=False).handle({"op": "status"})
        self.assertTrue(resp["ok"])
        self.assertFalse(resp["available"])
        self.assertFalse(resp["helloAvailable"])
        self.assertIn("Windows", resp["reason"])

    def test_wrap_unwrap_round_trip_and_cred_mirror(self):
        host, creds = windows_host()
        resp = host.handle({"op": "wrap", "keyId": KEY_ID,
                            "key": base64.b64encode(RAW).decode()})
        self.assertTrue(resp["ok"], resp)
        self.assertTrue(resp["credentialManager"])
        self.assertIn(KEY_ID, creds)
        self.assertNotIn(base64.b64encode(RAW).decode(), resp["wrapped"])
        back = host.handle({"op": "unwrap", "keyId": KEY_ID,
                            "wrapped": resp["wrapped"]})
        self.assertTrue(back["ok"], back)
        self.assertEqual(base64.b64decode(back["key"]), RAW)
        forgot = host.handle({"op": "forget", "keyId": KEY_ID})
        self.assertTrue(forgot["forgotten"])
        self.assertNotIn(KEY_ID, creds)

    def test_blob_bound_to_key_id(self):
        host, _ = windows_host()
        wrapped = host.handle({"op": "wrap", "keyId": KEY_ID,
                               "key": base64.b64encode(RAW).decode()}
                              )["wrapped"]
        resp = host.handle({"op": "unwrap", "keyId": "b" * 32,
                            "wrapped": wrapped})
        self.assertFalse(resp["ok"])
        self.assertIn("master password", resp["error"])

    def test_validation_and_plain_errors(self):
        host, _ = windows_host()
        for req in ({"op": "wrap", "keyId": "nope", "key": "AAAA"},
                    {"op": "wrap", "keyId": KEY_ID, "key": "!!!"},
                    {"op": "wrap", "keyId": KEY_ID,
                     "key": base64.b64encode(b"short").decode()},
                    {"op": "unwrap", "keyId": KEY_ID, "wrapped": "!!!"},
                    {"op": "bogus"}, {"nope": 1}, "not-a-dict"):
            resp = host.handle(req)
            self.assertFalse(resp["ok"], req)
            self.assertTrue(resp["error"])

    def test_non_windows_ops_fail_plainly(self):
        host = Host(is_windows=False)
        resp = host.handle({"op": "wrap", "keyId": KEY_ID,
                            "key": base64.b64encode(RAW).decode()})
        self.assertFalse(resp["ok"])
        self.assertIn("master password", resp["error"])

    def test_hello_is_stubbed_not_faked(self):
        with self.assertRaises(NotImplementedError):
            host_mod.request_hello_presence()
        resp = windows_host()[0].handle({"op": "status"})
        self.assertFalse(resp["helloAvailable"])

    def test_framing_round_trip_and_caps(self):
        buf = io.BytesIO()
        write_frame(buf, {"op": "status"})
        buf.seek(0)
        self.assertEqual(read_frame(buf), {"op": "status"})
        self.assertIsNone(read_frame(io.BytesIO(b"")))
        oversize = io.BytesIO(struct.pack("<I", host_mod.MAX_FRAME + 1))
        with self.assertRaises(ValueError):
            read_frame(oversize)
        # Full request/response over frames, as native messaging does:
        host, _ = windows_host()
        buf = io.BytesIO()
        write_frame(buf, {"op": "status"})
        buf.seek(0)
        resp = host.handle(read_frame(buf))
        out = io.BytesIO()
        write_frame(out, resp)
        out.seek(0)
        self.assertTrue(json.loads(out.getvalue()[4:])["ok"])


if __name__ == "__main__":
    unittest.main()
