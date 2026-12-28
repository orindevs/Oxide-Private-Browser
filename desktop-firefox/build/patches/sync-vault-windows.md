# Sync transport + Vault Windows keychain — fork integration notes

Status 2026-12-26: implemented in the extension slices + a Windows
native-messaging helper, unit-tested on Linux with fakes. **Nothing
here is proven on real Windows or between two real devices yet.**
No server was built or deployed; server sync remains proposal-only.

## What landed

### Sync (`sync/`, v0.3.0)
- `sync-transport.js` (new background script): SAS-gated protocol over
  the WebRTC data channel. hello (ECDH P-256 pubkey) → both users
  confirm the 6-digit SAS on their own device → AES-GCM payloads
  under the HKDF session key bound to both DTLS fingerprints,
  chunked/acked/windowed, retransmit + resume-by-missing-chunks,
  abort, tamper-fails-closed. Payload before both confirmations is
  refused on send and receive.
- `sync-core.js`: `sanitizePayload` (caps 10k/5k/200/8 MiB, strips
  passwords/private/Tor/non-http/URL credentials, settings allowlist),
  `mergePayloads`, `planHistory`, manual sync code
  (`OXIDE-SYNC-DATA-1.…` clipboard fallback, same PBKDF2-600k
  AES-GCM envelope as the export file; no QR — too big, not faked).
- UI: SAS match/mismatch buttons, progress, open-received-tabs opt-in,
  manual code create/import. `sync:pairConfirmSas`,
  `sync:manualExport/Import` messages; `sync:pairSync` now throws
  until SAS is confirmed both sides.

### Vault (`vault/`, v0.3.0) + `build/windows/vault-keychain/`
- Record v2 (random data key wrapped by password KEK; v1 unlocks +
  migrates). `unlockWithRawKey` for OS-unwrapped keys, verifier-gated,
  keyId-bound. Password change re-wraps the same data key.
- `vault/keychain.js` native-messaging client (`nativeMessaging`
  permission added); background opt-in state stores only the
  DPAPI-wrapped blob, wipes raw key on lock, deletes blob on
  disable/create/import.
- Helper: Python stdlib ctypes DPAPI (user scope, UI-forbidden,
  keyId entropy) + Credential Manager mirror; `install.py` per-user
  registry `HKCU\Software\Mozilla\NativeMessagingHosts\oxide_vault_keychain`;
  manifest template with `allowed_extensions: ["vault@oxide.orin"]`.

## Fork / Windows integration still owed
1. **Real-Windows pass**: DPAPI wrap/unwrap round-trip, wrong-account
   failure, Credential Manager mirror/forget, native-messaging launch
   from the branded build, and the registry root the fork actually
   reads (Mozilla key above is the stock-Firefox assumption —
   `install.py: REGISTRY_KEY` is the one line to change).
2. **Helper shipping**: bundled embeddable Python vs compiled/signed
   helper exe; code signing (unsigned .bat+script will trip
   AV/SmartScreen); installer should place helper + manifest and run
   the registry step, uninstall should remove blob + credential.
3. **Windows Hello**: implement `request_hello_presence()` in a
   compiled helper (WinRT `UserConsentVerifier`) or a chrome-level
   WebAuthn platform-authenticator gate in the fork, then flip
   `helloAvailable`. Until then UI/README must keep saying DPAPI-only.
4. **Two-device sync proof**: Windows↔Windows and Windows↔Android
   pairing on real Wi-Fi (host candidates, firewall prompt), large
   profile transfer, interruption mid-transfer.
5. **Packaging**: exclude `sync/*.test.js` and `vault/*.test.js` from
   XPIs in `build-xpis.py` (not edited here — out of scope); new
   background scripts are already in both manifests.
6. Persistent pairing trust key (skip re-pairing) and unified storage
   for shortcuts/reading-list/Shield exceptions remain future work;
   per-session pairing is the current honest state.
