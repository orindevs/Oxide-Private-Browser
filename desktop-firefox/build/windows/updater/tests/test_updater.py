#!/usr/bin/env python3
"""Offline updater tests: fixture manifest, no network.

Run: python3 -m unittest discover -s build/windows/updater/tests -v
"""
import base64
import hashlib
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import oxide_update as ou

# RFC 8032 TEST 1 (empty message).
RFC_SEED = bytes.fromhex(
    "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
RFC_PUB = bytes.fromhex(
    "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
RFC_SIG = bytes.fromhex(
    "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
    "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")


class Ed25519Test(unittest.TestCase):
    def test_rfc8032_vector(self):
        self.assertEqual(ou.ed25519_publickey(RFC_SEED), RFC_PUB)
        self.assertEqual(ou.ed25519_sign(RFC_SEED, b""), RFC_SIG)
        self.assertTrue(ou.ed25519_verify(RFC_PUB, b"", RFC_SIG))

    def test_tampered_message_and_wrong_key(self):
        sig = ou.ed25519_sign(RFC_SEED, b"oxide")
        self.assertFalse(ou.ed25519_verify(RFC_PUB, b"oxide!", sig))
        other = ou.ed25519_publickey(b"\x01" * 32)
        self.assertFalse(ou.ed25519_verify(other, b"oxide", sig))
        self.assertFalse(ou.ed25519_verify(RFC_PUB, b"oxide", sig[:-1] + b"\x00"))


def fixture(tmp, version="0.2.0", channel="stable"):
    exe = os.path.join(tmp, f"oxide-desktop-{version}-win64.exe")
    with open(exe, "wb") as f:
        f.write(b"fake installer bytes for fixture only")
    manifest = ou.make_manifest(version, channel, "153.9.0",
                                [("windows-x64", exe)])
    data = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode()
    sig = base64.b64encode(ou.ed25519_sign(RFC_SEED, data)).decode()
    pub = base64.b64encode(RFC_PUB).decode()
    return manifest, data, sig, pub


class ManifestTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def verify(self, data, sig, pub, **kw):
        expect = dict(channel="stable", version="0.2.0",
                      current_version="0.1.0")
        expect.update(kw)
        return ou.verify_signed_manifest(data, sig, pub, **expect)

    def test_good_manifest(self):
        manifest, data, sig, pub = fixture(self.tmp)
        ok, why = self.verify(data, sig, pub)
        self.assertTrue(ok, why)
        asset = manifest["assets"][0]
        self.assertEqual(asset["sha256"], hashlib.sha256(
            b"fake installer bytes for fixture only").hexdigest())
        self.assertTrue(asset["url"].endswith(
            "/releases/download/desktop-v0.2.0/oxide-desktop-0.2.0-win64.exe"))

    def test_tampered_manifest_refused(self):
        _, data, sig, pub = fixture(self.tmp)
        tampered = data.replace(b"0.2.0", b"0.2.1")
        ok, why = self.verify(tampered, sig, pub)
        self.assertFalse(ok)
        self.assertIn("signature", why)

    def test_wrong_version_refused(self):
        # Signed correctly, but for a different version than the tag.
        _, data, sig, pub = fixture(self.tmp)
        ok, why = self.verify(data, sig, pub, version="0.3.0")
        self.assertFalse(ok)
        self.assertIn("version", why)

    def test_no_update_when_not_newer(self):
        _, data, sig, pub = fixture(self.tmp)
        for current in ("0.2.0", "0.3.0"):
            ok, why = self.verify(data, sig, pub, current_version=current)
            self.assertFalse(ok, current)
            self.assertIn("not newer", why)

    def test_wrong_channel_refused(self):
        _, data, sig, pub = fixture(self.tmp, channel="beta")
        ok, why = self.verify(data, sig, pub)
        self.assertFalse(ok)
        self.assertIn("channel", why)

    def test_asset_url_outside_release_refused(self):
        manifest, _, _, pub = fixture(self.tmp)
        manifest["assets"][0]["url"] = "https://evil.example/oxide.exe"
        data = (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode()
        sig = base64.b64encode(ou.ed25519_sign(RFC_SEED, data)).decode()
        ok, why = self.verify(data, sig, pub)
        self.assertFalse(ok)
        self.assertIn("outside", why)


if __name__ == "__main__":
    unittest.main()
