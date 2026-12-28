# Updater

Design: `../../patches/updater.md`. Client lives in
`../../autoconfig/oxide-native.js` (`Updater`, About surface);
notify-only, Ed25519-signed manifest, GitHub `desktop-vX.Y.Z`.

- `oxide_update.py keygen|make-manifest|sign|verify` — release
  tooling, pure-Python RFC 8032 Ed25519 (stdlib only).
- `verify-installer.ps1` — Windows SHA-256 + Authenticode report.
- `tests/test_updater.py` — offline fixture tests (tamper, wrong
  version/channel, no-update, RFC 8032 vector).
