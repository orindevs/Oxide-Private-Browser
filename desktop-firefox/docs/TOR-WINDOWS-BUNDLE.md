# Tor on Windows — bundle, fail-closed, bridges (pre-compile prep)

Status 2026-12-27. Companion detail: `build/patches/tor-live.md`
(fork/profile wiring + Qasim's-PC checklist),
`build/windows/tor/README.md` (fetch commands). This doc is the
pre-compile summary: what is ready, what needs a Windows machine,
what needs Qasim. **No live Tor connection was made for this prep,
nothing was downloaded, signed, published or compiled.**

## Ready now (in tree, offline-tested)

- **Fetch/verify script** `build/windows/tor/Fetch-TorExpertBundle.ps1`:
  official `https://dist.torproject.org/torbrowser/<version>/` only;
  mandatory SHA-256 vs `sha256sums-signed-build.txt`; OpenPGP `.asc`
  verification when gpg is present (`-RequireGpg` makes it fatal for
  releases; script never imports keys — no trust-on-first-use);
  `tor.exe` Authenticode reported (`-RequireAuthenticode` fatal);
  archive path-traversal refused; `-DryRun` / `-VerifyOnly`;
  never runs `tor.exe`. Bundle + downloads are gitignored
  (`build/windows/tor/.gitignore`, root `.gitignore`).
- **Pinned candidate version:** Tor Browser / Expert Bundle **16.0.4**
  (tor 0.4.9.18). The Linux bundle of that version is already in
  `~/workspace/tools/tor/` SHA-verified; its signed sums file lists
  `tor-expert-bundle-windows-x86_64-16.0.4.tar.gz` SHA-256
  `a604c095282582fb7a466a47c945715f0ea148cbe8bbfe71a070970c702dbbd9`.
  Re-check for a newer stable at fetch time; record the shipped
  version in `bundle\VERSION.txt` + release notes.
- **Layout (verified against the 16.0.4 bundle):**
  `bundle\tor\tor.exe`, `bundle\tor\pluggable_transports\lyrebird.exe`,
  `bundle\data\geoip[6]`, `bundle\docs\` (licences),
  `bundle\provenance\` (.asc + sums). The fetch script now prunes
  `debug\` (a second `tor.exe` + debug libs — not shipped) and warns
  if `lyrebird.exe` is missing. Installer fragment
  `installer-tor.nsh` copies `bundle\` to `<install>\tor\`, writes
  `oxide_tor.json` with the real path, registers
  `HKLM\Software\Mozilla\NativeMessagingHosts\oxide_tor`
  (HKCU for per-user installs), uninstall stops Tor + unregisters.
  `tor.exe` keeps the Tor Project's Authenticode signature; Oxide's
  installer signing must not strip or re-sign it.
- **Helper** `private-tor/native-host/oxide-tor-host.py` (stdlib
  only): cookie-auth control port, real bootstrap %, `running` only
  at 100, 180 s stall cap, taken-port / missing-binary / dead-Tor
  all fail closed with plain-language messages. Cleanup: stdin EOF,
  `__OwningControllerProcess`, Windows kill-on-close Job Object +
  `CREATE_NO_WINDOW`. State in `%LOCALAPPDATA%\Oxide\Tor\data`
  (torrc 0600), nothing written beside the binary.
- **Fail-closed browsing gate** (`private-tor/tor-core.js` +
  `background.js`): Tor-container traffic via SOCKS5
  127.0.0.1:9050 + remote DNS **only** at bootstrap 100 (or manual
  "I already run Tor" mode, labelled unverified); otherwise blocked
  page / cancelled subresources, never direct, no failover. Helper
  disconnect blocks immediately. `.onion` outside the container is
  redirected/blocked. Proven in the ESR harness; live bootstrap is
  not (sandbox egress proxy refuses Tor guard IPs — see tor-live.md).
- **Bridges plumbing (new, host-side):** the helper accepts
  `{"cmd":"start","bridges":[…]}` and validates strictly
  (`validate_bridge_lines`): vanilla, **obfs4** (cert= required),
  **snowflake**, **webtunnel** (url=https:// required) via the
  bundled `lyrebird.exe`; max 10 lines; newlines/quotes/control
  characters refused so a line can never inject torrc options;
  unsupported transports refused. Invalid bridges or a missing
  lyrebird = **Tor does not start** (never a silent direct
  fallback). Bridge lines are never logged or echoed to the UI;
  they are written only into the 0600 torrc. The extension passes
  `oxideTorBridges` from its local storage on start if present.
  Unit-tested offline (`private-tor/tests`, 28 tests pass).

## Not ready / honest limits

- **No Bridges UI yet.** Native Tor Home's Bridges button says
  "not available in this version yet" — truthful today. The UI
  slice still needs: paste-lines + built-in obfs4/snowflake options
  (Tor Browser ships built-ins; Oxide must decide whether to ship
  its own set or user-entered only — built-ins get blocked and need
  updating), storage choice (bridge lines are sensitive for
  censored users: local-only, never synced, decide Burn behaviour —
  auto-deleting would strand a censored user, so offer explicit
  removal), and a "Tor is blocked on this network — try bridges"
  path on bootstrap stall.
- **Conjure** ships in the bundle (`conjure-client`) but is not
  wired; obfs4/snowflake/webtunnel via lyrebird is the v1 set.
- **Python runtime decision owed:** ship embeddable Python at
  `<install>\tor\python\` (launcher already prefers it) or compile
  the helper to one exe. Never rely on user-installed Python;
  `py -3` in the .cmd is a dev fallback only.
- **WebRTC decision owed (Qasim):** `media.peerconnection.enabled`
  is global-or-fork-patch; until decided, do not claim "WebRTC off
  in Tor tabs". Same for Tor-context-only
  `privacy.resistFingerprinting`.
- One shared Tor process/container: tabs share circuits
  (`IsolateSOCKSAuth` set, extension sends no SOCKS auth).
  Per-tab isolation needs fork proxy work.
- Manual mode is unverified by design (extension cannot probe SOCKS).

## Needs a Windows machine (before first release)

1. `Fetch-TorExpertBundle.ps1 -Version 16.0.4 -DryRun`, then real
   fetch with `-RequireGpg -RequireAuthenticode` (import the Tor
   Browser signing key first, fingerprint checked on
   torproject.org). Script is unexecuted under PowerShell so far;
   invariants are pinned by `private-tor/tests/test_windows_bundle.py`.
2. Installer build including `installer-tor.nsh` + embeddable
   Python (or compiled helper); per-user variant registers HKCU.
3. SmartScreen/antivirus behaviour for `tor.exe`, lyrebird and the
   helper launcher on a real PC.
4. Live checklist on Qasim's PC (bootstrap 100, exit IP,
   check.torproject.org, .onion, DNS/WebRTC leak tests, kill
   tor.exe mid-session, port-9050-taken, close Oxide → no tor.exe
   left) — full list in `build/patches/tor-live.md`.

## Update cadence

Check Expert Bundle version at every ESR rebuild (~biweekly) and
immediately on a Tor security advisory; bump `-Version`, refetch,
re-verify, note it in release notes. Never hand-edit a fetched
bundle. Tor security fixes must not wait for an Oxide feature release.
