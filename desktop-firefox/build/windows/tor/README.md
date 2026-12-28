# Oxide Desktop — Tor bundle (Windows)

Windows-first bundling for the Tor process behind Private/Tor tabs.
**The Tor binary is not in this repo** (`bundle/` and `downloads/`
are gitignored) and **no live Tor connection was made while writing
this** — fetch + first live run happen on a Windows machine.

## Files
- `Fetch-TorExpertBundle.ps1` — download + verify + lay out `bundle/`.
- `oxide-tor-host.cmd` — native-messaging launcher (silent on stdout;
  prefers bundled embeddable Python, dev fallback `py -3`).
- `installer-tor.nsh` — NSIS fragment: installs `bundle/` into
  `<install>\tor\`, generates `oxide_tor.json` with the real path,
  registers `HKLM\Software\Mozilla\NativeMessagingHosts\oxide_tor`,
  uninstall stops Tor + removes registration.
- `torrc.template` — reference for the torrc the helper generates
  at runtime (kept in sync by test).

## Fetch a bundle (on Windows)
```powershell
# 1. See the plan, touch nothing:
.\Fetch-TorExpertBundle.ps1 -Version <x.y.z> -DryRun
# 2. Real fetch for a release (gpg + Tor Browser signing key imported
#    first, fingerprint checked on torproject.org):
.\Fetch-TorExpertBundle.ps1 -Version <x.y.z> -RequireGpg -RequireAuthenticode
# 3. Re-verify an existing download offline:
.\Fetch-TorExpertBundle.ps1 -Version <x.y.z> -VerifyOnly
```
Pick `<x.y.z>` as the current stable Tor Browser release (the Expert
Bundle versions with Tor Browser); record it in the release notes.
Source is only `https://dist.torproject.org/torbrowser/<version>/`.
SHA-256 against `sha256sums-signed-build.txt` is mandatory; OpenPGP
`.asc` verification runs when gpg is present (the script never
imports keys); `tor.exe` Authenticode is reported — that signature
is the Tor Project's, not Oxide's. The script never runs `tor.exe`.

Resulting layout (installer copies it to `<install>\tor\`):
```
bundle\tor\tor.exe
bundle\data\geoip, geoip6
bundle\tor\pluggable_transports\...
bundle\VERSION.txt
bundle\provenance\*.asc, sha256sums-signed-build.txt
```

## Update cadence
Tor ships security fixes on its own schedule. Check for a new Expert
Bundle with every Oxide ESR rebuild (biweekly) and immediately on a
Tor security advisory; bump `-Version`, refetch, re-verify, note the
version in `bundle\VERSION.txt` / release notes. Never hand-edit a
fetched bundle.

## Honest limits
- Script is unexecuted in the Linux sandbox (no PowerShell there);
  invariants are pinned by `private-tor/tests/test_windows_bundle.py`,
  but `-DryRun`/`-VerifyOnly` and a real fetch still need a Windows run.
- Python runtime for the helper is an installer decision (embeddable
  Python vs compiled host) — see `build/patches/tor-live.md`.
- Live Tor (bootstrap, .onion, exit IP) is unproven until Qasim's PC.
