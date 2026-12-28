# Tor live wiring — fork integration plan (Windows-first)

Status 2026-12-27: extension + native helper + Windows bundle scripts
are implemented and unit-tested with a fake Tor (loopback only).
**No Tor binary is bundled in the repo. A live attempt with the
official Expert Bundle 16.0.4 (tor 0.4.9.18, in
`~/workspace/tools/tor/`, SHA-verified) reached bootstrap 10% via
the real helper, then stalled: sandbox egress is an HTTP CONNECT
proxy that refuses IP-literal CONNECT (407) and Tor guards are
IPs, so bootstrap 100 / exit IP / .onion remain unproven until an
unrestricted network or Qasim's PC.** The attempt fixed real bugs:
`__OwningControllerProcess` spelling, obsolete `WarnUnsafeSocks`,
bundle `LD_LIBRARY_PATH`, workspace-bundle detection,
`https_proxy` env -> `HTTPSProxy`, and
`network.dns.blockDotOnion=false` in the profile. Fail-closed
blocked landing proven in the ESR harness for check.torproject.org
and the DDG .onion (TEST-REPORT 2026-12-27). Everything below the "already done" line is what the
fork/installer/chrome owners must still wire, in dependency order.

## Already done (private-tor/, build/windows/tor/)
- Native host `oxide_tor` (`private-tor/native-host/oxide-tor-host.py`,
  stdlib only): start/stop/health/newnym/ping; bootstrap % from the
  control port with cookie auth (`GETINFO status/bootstrap-phase`,
  `status/circuit-established`); `running` only at 100; stall
  (180 s), dead Tor, taken ports, missing binary all fail closed
  with plain-language messages. Cleanup: stdin EOF,
  `__OwningControllerProcess`, Windows kill-on-close Job Object +
  `CREATE_NO_WINDOW`. Data in `%LOCALAPPDATA%\Oxide\Tor\data`.
- Extension gate (`tor-core.js` + `background.js`): Tor-container
  traffic via SOCKS5 127.0.0.1:9050 + `proxyDNS` **only** at
  bootstrap 100 (or manual mode, labelled unverified); otherwise
  blocked page (main frame) / cancel (subresources), never direct,
  no `failoverTimeout`. `.onion` outside the container redirected.
  Helper disconnect blocks immediately. Landing page shows live %,
  circuit state, New identity gated on verified-ready, Disconnect.
- `Fetch-TorExpertBundle.ps1`: official dist.torproject.org only,
  mandatory SHA-256 vs `sha256sums-signed-build.txt`, OpenPGP `.asc`
  when gpg present (never imports keys), Authenticode report,
  path-traversal refusal, `-DryRun`/`-VerifyOnly`. Never runs tor.exe.
- `installer-tor.nsh` + `oxide-tor-host.cmd` + `torrc.template`.
- Tests: `node --test private-tor/tests/tor-core.test.js`,
  `python3 -m unittest discover -s private-tor/tests -v` (fake Tor).

## Still needed — fork / profile (owner: build/autoconfig + profile)
Prefs the extension cannot set. `LEAK_GUARD_PREFS` in
`private-tor/tor-core.js` pins the list; profile already holds most.
Verify each in the shipped profile, Tor context where noted:
- `media.peerconnection.enabled=false` — WebRTC fully off. Extension
  only forces `disable_non_proxied_udp`; per-container WebRTC does
  not exist in Firefox, so this is global-or-fork-patch. Decide:
  global off (breaks calls in normal tabs) vs fork per-container
  pref. **Decision owed from Qasim.** Until then, do not claim
  "WebRTC off in Tor tabs" in UI/store text.
- `network.proxy.socks_remote_dns=true`, `network.trr.mode=0`
  (no DoH bypass), DNS/prefetch/predictor off, `geo.enabled=false`
  — confirm present; Tor tabs must never resolve locally.
- `privacy.resistFingerprinting` in Tor context only (global breaks
  sites); needs fork/container-scoped pref work, not a user.js line.
- Container UI: rename/recolour the "Tor" container in chrome,
  Tor-tab styling, `oxide://` blocked-page route instead of the
  extension page when the scheme lands.
- Native chrome panel: consume `tor:status`/`tor:connect`/
  `tor:disconnect`/`tor:newIdentity` (external messages already
  accepted from `settings@oxide.orin`; allow the chrome panel's id
  the same way). Show bootstrap %, circuit-ready, New identity,
  Disconnect. Extension HTML stays fallback only.

## Still needed — installer / release (owner: Windows build)
1. On Windows: `Fetch-TorExpertBundle.ps1 -Version <stable>
   -DryRun`, then real fetch with `-RequireGpg
   -RequireAuthenticode` (import Tor Browser signing key first,
   fingerprint from torproject.org). Record version in release notes.
2. Python runtime decision: ship embeddable Python at
   `<install>\tor\python\` (launcher already prefers it) **or**
   compile `oxide-tor-host.py` to a single exe and point
   `oxide_tor.json` at it. Do not rely on user-installed Python.
3. Include `installer-tor.nsh` macros; per-user installs must use
   HKCU instead of HKLM for the native-host registration.
4. `tor.exe` keeps the Tor Project's Authenticode signature; Oxide's
   installer signing must not strip/re-sign it. SmartScreen story
   for tor.exe + host launcher needs a real-PC check.
5. Update cadence: check Expert Bundle version at every ESR rebuild
   and on Tor security advisories; refetch + re-verify, never patch
   a fetched bundle by hand.

## First live test — Qasim's PC checklist (the real verdict)
1. Install build with bundle + registered helper; open Private/Tor.
2. Connect Tor: % climbs, reaches 100, "circuit ready" shows.
3. Tor tab: check.torproject.org says Tor; exit IP ≠ real IP;
   DNS leak test shows Tor exits only; WebRTC leak test per the
   decision above; a known .onion loads in Tor tab and is blocked
   in a normal tab.
4. Disconnect mid-session: Tor tabs block, nothing loads direct.
5. New identity: exit IP changes; rapid second click shows the
   wait message. Burn Tor clears tabs/cookies.
6. Kill tor.exe in Task Manager while connected: panel flips to
   error/blocked, no direct loads. Close Oxide: no tor.exe left.
7. Port 9050 already taken (run Tor Browser first): plain-language
   refusal, manual-mode offer. Antivirus/SmartScreen prompts noted.

## Known limits (do not overclaim)
- Live Tor unproven until the checklist above passes on a real PC.
- Manual mode is unverified by design (extension cannot probe SOCKS).
- No bridges UI yet (native Tor Home says so). Host-side bridges
  plumbing landed 2026-12-27: validated obfs4/snowflake/webtunnel
  via bundled lyrebird, fail-closed (docs/TOR-WINDOWS-BUNDLE.md).
  UI + built-in bridge set decision still owed.
- One shared Tor process/container: no per-tab circuit isolation
  beyond `IsolateSOCKSAuth` (extension sets no SOCKS auth, so tabs
  share circuits). Per-tab isolation needs fork proxy work.
- Bootstrap can take minutes on slow/censored networks; 180 s stall
  cap may need raising after real-PC timings.
