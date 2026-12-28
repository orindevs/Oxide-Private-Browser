# Oxide Sync — transport complete in code (2026-12-26)

No account, no Oxide server, no server sync shipped. A future
self-hosted/official E2E sync server remains a proposal only
(Qasim decision) — nothing here builds or deploys one.

## Direct Wi-Fi pairing (WebRTC) — `sync-transport.js`
- Real `RTCPeerConnection` data channel, **no STUN/TURN**
  (`iceServers: []`, host candidates only = same network), manual
  offer/answer code exchange (the code is the real SDP, base64url).
- Protocol order is enforced in code, not just in the UI:
  1. `hello` (device name + ephemeral ECDH P-256 public key — no user
     data),
  2. both users compare the 6-digit SAS (derived from both DTLS
     fingerprints) and confirm **on their own device**; payload frames
     are refused if sent or received before both confirmations, and
     "doesn't match" aborts before any payload exists,
  3. payloads move AES-GCM-encrypted under the ECDH session key
     (HKDF-bound to both fingerprints) on top of DTLS, chunked
     (12k chars, window 8) with per-chunk acks, retransmit of unacked
     chunks, resume (receiver reports exactly which chunks it has),
     abort either side, partial transfers discarded, tampered
     ciphertext fails GCM and nothing is applied.
- "Sync both ways" sends and requests; reports keep sent + received
  counts; synced devices + real last-synced times recorded; Forget
  removes the record. Pairing is per-session (no persistent trust key
  yet): pair again with a fresh code next time. Received tabs open
  only if the user ticks that box (deduped against open tabs).

## Manual fallback (no WebRTC)
- Encrypted export/import file (`.oxide-sync.json`, PBKDF2-SHA256
  600k → AES-GCM-256), plus a paste-able **sync code**
  (`OXIDE-SYNC-DATA-1.…`, same envelope) for clipboard/USB — provable
  fully offline. A full payload is usually too big for a scannable QR
  code, so Oxide does not offer QR for it.

## What syncs / never syncs
Bookmarks, open tabs, sync settings, history (off by default).
`Core.sanitizePayload` runs on collect **and** apply: passwords/vault
data, private/Tor/incognito tabs, non-http(s) URLs and embedded URL
credentials are stripped; caps bookmarks 10k / history 5k / tabs 200 /
8 MiB; settings are an allowlist of boolean toggles. Merge dedupes by
URL (bookmarks, history, tabs). Home shortcuts / reading list /
Shield exceptions live in other extensions' storage (per-extension
isolation) and are not in the payload yet — switches persist but move
nothing until the fork unifies storage.

## Tests / honest limits
`node --test sync/sync-transport.test.js` — two peers over a fake
channel: SAS-gated round-trip both ways, one-sided confirm refused,
SAS mismatch aborts with zero payload chunks, pre-SAS chunk refused,
tamper applies nothing, dropped chunks resume, sanitize/merge,
manual-code round-trip. **Not yet proven:** pairing between two real
devices/browsers (WebRTC host-candidate reachability, Windows
firewall prompts), large real profiles, Android peer. Codes are long
text, not QR.

## Native Sync surface (oxide://sync, 2026-12-26)
The native page now drives this background over the same
ECDH+AES-GCM encrypted storage bridge as the vault
(`oxideSyncBridge*`, `sync:` messages only): start/join/answer
pairing codes, 6-digit SAS confirm/stop, Sync now, disconnect,
synced devices + Forget, Leave sync (wipes device list + session
keys), manual encrypted sync code, and Android's 8 data-type
toggles with Android defaults (History + Shield Exceptions OFF).
Passwords/extensions never sync. **Phone↔desktop cannot pair
yet**: Android uses a 24-word BIP-39 chain + `oxide-sync:` QR,
desktop uses the WebRTC pairing code — different schemes, stated
in the UI. Desktop pairing codes are shown as chunked QR parts
for the other device to scan; camera scanning is not available
on desktop (paste instead). Speed Dial / Reading List / Send to
Device / Shield Exceptions and real Shield/appearance/Home
settings now collect and apply via the native data snapshot;
TOTP sync is a visible default-off toggle with vault handoff.
Sync off in the native UI gates the background handler: nothing
leaves and nothing incoming is applied.
