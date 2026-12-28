#!/usr/bin/env python3
"""Offline guards for the Windows Tor bundle scripts.

PowerShell is not available in the Linux sandbox, so the .ps1 is
pinned by invariant checks here and must get a real -DryRun /
-VerifyOnly run on Windows before release (tor-live.md checklist).
Nothing here downloads or runs Tor.
"""
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..", "..")
TOR_DIR = os.path.join(ROOT, "build", "windows", "tor")


def read(*parts):
    with open(os.path.join(*parts), encoding="utf-8") as fh:
        return fh.read()


class FetchScriptTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ps1 = read(TOR_DIR, "Fetch-TorExpertBundle.ps1")

    def test_official_source_only_https(self):
        self.assertIn("https://dist.torproject.org/torbrowser/", self.ps1)
        self.assertNotIn("http://", self.ps1)
        # No other download hosts.
        for host in ("github.com", "sourceforge", "mirror"):
            self.assertNotIn(host, self.ps1)

    def test_checksum_mandatory_and_signature_checked(self):
        self.assertIn("sha256sums-signed-build.txt", self.ps1)
        self.assertIn("Get-FileHash", self.ps1)
        self.assertIn("SHA-256 mismatch", self.ps1)
        self.assertIn("--verify", self.ps1)          # gpg
        self.assertIn("RequireGpg", self.ps1)
        self.assertIn("Get-AuthenticodeSignature", self.ps1)

    def test_never_runs_tor_or_imports_keys(self):
        for banned in ("Start-Process", "Invoke-Expression",
                       "--import", "--recv-keys", "certutil"):
            self.assertNotIn(banned, self.ps1)

    def test_dry_run_and_verify_only_exist(self):
        self.assertIn("[switch]$DryRun", self.ps1)
        self.assertIn("[switch]$VerifyOnly", self.ps1)
        # DryRun returns before any download code runs.
        self.assertLess(self.ps1.index("if ($DryRun)"),
                        self.ps1.index("Invoke-WebRequest"))

    def test_unsafe_archive_paths_refused(self):
        self.assertIn("Unsafe path in archive", self.ps1)


class LayoutAgreementTests(unittest.TestCase):
    """Installer, launcher, host search and torrc template must agree
    on one layout — drift here is how Tor silently never starts."""

    def test_installer_registers_native_host(self):
        nsh = read(TOR_DIR, "installer-tor.nsh")
        self.assertIn(r"Software\Mozilla\NativeMessagingHosts\oxide_tor",
                      nsh)
        self.assertIn("private-tor@oxide.orin", nsh)
        self.assertIn("oxide-tor-host.cmd", nsh)

    def test_launcher_sets_binary_and_stays_silent(self):
        cmd = read(TOR_DIR, "oxide-tor-host.cmd")
        self.assertIn(r"OXIDE_TOR_BIN=%~dp0tor\tor.exe", cmd)
        self.assertIn("@echo off", cmd)

    def test_torrc_template_matches_host_generator(self):
        spec = importlib.util.spec_from_file_location(
            "oxide_tor_host",
            os.path.join(ROOT, "private-tor", "native-host",
                         "oxide-tor-host.py"))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        generated = mod.build_torrc(
            socks_port=9050, control_port=9051, data_dir="D",
            auth_file="D/control_auth_cookie", geoip="G", geoip6="G6",
            owner_pid=1)
        template = read(TOR_DIR, "torrc.template")
        gen_keys = {ln.split()[0] for ln in generated.splitlines()
                    if ln and not ln.startswith("#")}
        tpl_keys = {ln.split()[0] for ln in template.splitlines()
                    if ln and not ln.startswith("#")}
        self.assertEqual(gen_keys, tpl_keys)

    def test_bundle_not_committed(self):
        gitignore = read(TOR_DIR, ".gitignore")
        self.assertIn("bundle/", gitignore)
        self.assertIn("downloads/", gitignore)


if __name__ == "__main__":
    unittest.main()
