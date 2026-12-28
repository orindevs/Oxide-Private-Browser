# Oxide Tor helper (native messaging host)

The extension cannot start a Tor process by itself — browsers do not
allow that. This host does it: starts/stops the bundled Tor, reads
real bootstrap % from Tor's control port (cookie auth), requests new
identities (`SIGNAL NEWNYM`), and shuts Tor down cleanly
(`SIGNAL HALT` → terminate → kill). Python stdlib only, no pip.

Until the installer registers it and bundles Tor, the Private/Tor
panel honestly reports "helper not installed" and offers manual mode
(a Tor process you already run on 127.0.0.1:9050).

## Protocol
Length-prefixed JSON over stdio. Commands: `start`, `stop`,
`status`, `health`, `newnym`, `ping`. Status replies:
`{"type":"status","state":"unavailable|stopped|starting|running|error",
"bootstrap":0-100|null,"circuitEstablished":bool|null,
"socksHost":"127.0.0.1","socksPort":9050,"message":"plain language"}`.
Bootstrap comes from Tor itself, never invented; `running` is only
sent at bootstrap 100.

## Binary + data locations
- Tor binary: `$OXIDE_TOR_BIN`, else bundled layouts
  (`<host>/tor/tor.exe` in the install dir, repo
  `build/windows/tor/bundle/tor/tor.exe` for dev,
  `~/workspace/tools/tor/current/tor/tor` workspace Expert Bundle;
  bare `tor` on Linux), else PATH (dev only). Missing binary →
  `unavailable`, Tor tabs stay blocked. On Linux/macOS the helper
  puts the binary's directory on the loader path (Expert Bundle
  libs sit beside it, no rpath). If `https_proxy` /
  `OXIDE_TOR_HTTPS_PROXY` is set it is passed as Tor `HTTPSProxy`
  (authenticator only in the 0600 torrc, never logged).
- Data dir (torrc, state, control auth file): `$OXIDE_TOR_DATA_DIR`,
  else `%LOCALAPPDATA%\Oxide\Tor\data` (Windows) /
  `~/.local/share/oxide/tor/data`. Nothing is written beside the
  binary, so Program Files installs work.
- Ports: SOCKS 9050, control 9051 (loopback only). If either is
  already taken, the helper refuses and says so instead of fighting
  another Tor. Dev overrides: `OXIDE_TOR_SOCKS_PORT`,
  `OXIDE_TOR_CONTROL_PORT`.
- Cleanup: browser closing the host (stdin EOF) stops Tor;
  `__OwningControllerProcess` makes Tor exit if the host is killed;
  on Windows Tor also runs in a kill-on-close Job Object with
  `CREATE_NO_WINDOW`.

## Install (manual, for development)
Windows release installs use `build/windows/tor/installer-tor.nsh`.
For dev:
1. Fetch a bundle (`build/windows/tor/Fetch-TorExpertBundle.ps1`) or
   set `OXIDE_TOR_BIN` to a Tor binary you already have.
2. Edit `oxide_tor.json`: set `path` to the absolute path of
   `oxide-tor-host.cmd` (Windows) or `oxide-tor-host.py` (Linux,
   `chmod +x` first).
3. Register it:
   - Windows: registry `HKCU\Software\Mozilla\NativeMessagingHosts\oxide_tor`
     = path to the JSON file.
   - Linux: copy JSON to `~/.mozilla/native-messaging-hosts/`.
   - macOS: `~/Library/Application Support/Mozilla/NativeMessagingHosts/`.

## Tests
`python3 -m unittest discover -s private-tor/tests -v` — fake Tor
on loopback, no live Tor connection.
