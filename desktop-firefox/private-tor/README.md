# Oxide Private / Tor — Tor live wiring (2026-12-26)

Landing page (Private ember / Tor purple, fallback UI; native chrome
panel is primary) + `background.js` engine + native Tor helper.
Settings → Privacy → Private & Tor drives the same background.

## Private
- Real Firefox private window (`windows.create({incognito:true})`) — a
  separate window by engine design, the one one-window exception.
- Burn closes all private windows. Search opens in a private window.

## Tor — how it actually connects
- Dedicated **Tor container** (purple). The **native helper**
  (`native-host/oxide-tor-host.py`, name `oxide_tor`) starts the
  bundled `tor.exe`, waits for bootstrap on Tor's **control port**
  (cookie auth, `GETINFO status/bootstrap-phase`), and streams real
  bootstrap % to the extension. `SIGNAL NEWNYM` = New identity
  (rate-limited to Tor's own 10 s), `SIGNAL HALT` = clean stop,
  health checks ask Tor itself — a dead Tor flips to error, never a
  stale "running".
- **Routing gate:** Tor-container traffic goes via SOCKS5
  `127.0.0.1:9050` with `proxyDNS` **only** when the helper reports
  bootstrap = 100 (or manual mode is on). Before that, navigations
  get the honest blocked page (`?blocked=1`, no target URL stored)
  and subresources are cancelled. Never direct, never a hopeful
  SOCKS attempt, and `proxyInfo` sets **no `failoverTimeout`** (that
  would let Firefox fall back to a direct connection).
- `.onion` outside the container is redirected to the landing page,
  never resolved on the clearnet. Opening a Tor tab with a URL, or
  searching, is refused until Tor is ready.
- Helper disconnect = Tor state unknown = blocked immediately.
- **Manual mode** (helper/bundle absent): route via a Tor the user
  already runs on 127.0.0.1:9050. Labelled "not checked by Oxide" —
  the extension cannot verify that process.
- New identity: helper NEWNYM (verified-ready only) + Tor cookies
  cleared + Tor tabs reloaded. Burn Tor: close tabs + clear cookies.
- Leak guards set from the extension: WebRTC
  `disable_non_proxied_udp`, network prediction off. The rest are
  fork/profile prefs — pinned in `tor-core.js` `LEAK_GUARD_PREFS`,
  owned by `build/patches/tor-live.md`.

## Windows bundle
`build/windows/tor/Fetch-TorExpertBundle.ps1` downloads the Tor
Expert Bundle from dist.torproject.org, verifies SHA-256 against
`sha256sums-signed-build.txt` (mandatory) + OpenPGP `.asc` when gpg
is present, and lays out `build/windows/tor/bundle/` (gitignored).
`installer-tor.nsh` installs it to `<install>\tor\` and registers
the native host. See `build/windows/tor/README.md`.

## Tests (no live Tor, loopback fakes only)
```
node --test private-tor/tests/tor-core.test.js
python3 -m unittest discover -s private-tor/tests -v
```
Fake Tor (`tests/fake_tor.py`) covers start → bootstrap % → running
→ NEWNYM (+rate limit) → HALT stop, dead Tor, stalled bootstrap,
missing binary, port-in-use, framing/parsing, and Windows-script
invariants.

## Honest limits
- **No Tor binary is bundled in this repo and no live Tor connection
  has been made** (sandbox rule). Live Tor is unproven until it runs
  on Qasim's PC with a fetched bundle + registered helper.
- `tor.exe` signing is the **Tor Project's** (Authenticode + OpenPGP
  on the archive); Oxide does not re-sign it.
- The helper needs a Python runtime on the user's PC: ship embeddable
  Python in the installer or compile the host — decision owed
  (tor-live.md). Dev fallback is `py -3`.
- WebRTC is fully off only with the fork pref
  (`media.peerconnection.enabled=false`); the extension alone can
  only force non-proxied-UDP off. Per-container WebRTC does not exist.
- No bridges/pluggable-transport UI in v1 (bundle ships lyrebird;
  wiring is future work). Container name/colour still stock Firefox
  until the branded build renames it.
