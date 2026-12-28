# Windows 0.1.0 Beta pullback (2026-12-27)

Pulled from the Windows build machine (SSH key, port 443 forward)
before it is stopped/deleted, per Qasim. Ported into the local tree:

- `build/apply-branding.sh` — ESR 153.9 moved MOZ_APP_VENDOR/
  MOZ_APP_ID to `imply_option()` in `browser/moz.configure`;
  script now patches there, basename via mozconfig.
- `build/autoconfig/oxide.cfg` — profile-template first-run copy
  (ESR 153.9 no longer copies defaults/profile; never overwrites
  an existing user.js).
- `build/branding/oxide/branding.nsi` — full NSIS defines as used
  (BrandShortName from defines.nsi, Channel beta, stub URLs).
- `build/branding/oxide/moz.build` — DIRS content/locales,
  DIST_SUBDIR browser, relative branding-common include.
- `build/branding/oxide/pref/firefox-branding.js` — unsigned-XPI
  prefs baked into branding defaults (17 slices activate fresh).
- `build/mozconfig.windows` — --with-redist,
  --disable-default-browser-agent, MAR channel oxide-release,
  sccache. Exact used mozconfig: `mozconfig.windows.used` here
  (pinned -j12; emptied MOZ_TELEMETRY_REPORTING/MOZ_CRASHREPORTER).
- `packaging/` — oxide-signing-prefs.js + bundled-extensions.json
  as generated for the transfer package.
- This folder: toolchain install/verify/final PowerShell, build/
  package inner+task scripts, remote.sh (final artifact copy +
  zip cfg check), fixver.py (installer PE version-resource patch
  to Oxide 0.1.0 / Orin Developers), shot.ps1/gui-launch.bat.

Tor bundle on the machine was Expert Bundle 16.0.4 (VERSION.txt);
binaries not pulled (re-fetchable, verified by Fetch script).
No secrets/keys were on the machine or in this pullback.
