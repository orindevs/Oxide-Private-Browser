# Oxide Vault — wired + Windows keychain (2026-12-26)

Three providers, mirroring Android. The unlocked vault lives only in
`background.js` memory; Settings → Passwords & autofill and `vault.html`
both talk to it (Settings via cross-extension messaging, allowlisted).

## Oxide vault (local, encrypted)
- `vault-core.js`: PBKDF2-SHA256 (600k) → AES-GCM-256, WebCrypto only.
  Record **v2**: items sealed under a random 256-bit data key; the data
  key is wrapped by the password-derived key. v1 records still unlock
  and migrate to v2 on password change / enabling Windows unlock.
  `storage.local` holds ciphertext + verifier only — never the raw
  data key. Create / unlock / lock / auto-lock (default 15 min) /
  change master password (re-wraps the same data key).
- Add / edit / delete / search logins, generate password (rejection
  sampling), copy password, encrypted backup export/import (restore
  proves the password before replacing), CSV import (Chrome/Bitwarden).
- `content.js` autofill: "Oxide fill" pill on password pages, unlock in
  place, origin-bound fill (saved host fills itself + subdomains,
  https only, checked in the background against the tab's real URL).
  Auto sign-in only when enabled + exactly one match + not private/Tor;
  never submits. Save prompt: submit detection → pending save held in
  memory (5 min) + notification → review in Settings; "Always" saves
  directly, never-saved sites and private tabs never save.
- External provider = Oxide stores/fills nothing (no pill).

## Unlock with Windows (opt-in, DPAPI)
- `keychain.js` talks native messaging to the local helper in
  `build/windows/vault-keychain/` (Python stdlib ctypes →
  `CryptProtectData`/`CryptUnprotectData`, current-user scope,
  entropy bound to the vault keyId; Credential Manager mirror
  `OxideVault/<keyId>`). Oxide stores **only the DPAPI-wrapped blob**
  (`oxideVaultWindowsUnlock`); enabling re-asks the master password;
  unlock unwraps → verifier must pass → raw key wiped on lock;
  disabling/create/import deletes the blob; password change keeps it
  valid (same data key). Master password always still works.
- **No Windows Hello yet, and Oxide doesn't claim it:** presence
  verification (WinRT `UserConsentVerifier` / WebAuthn platform
  authenticator) is unreachable from stdlib Python or a WebExtension;
  the helper reports `helloAvailable: false` with a stub boundary.
  DPAPI user-scope guards against a copied profile/stolen disk, not
  malware running as the same Windows user — the UI says so.
- Linux/macOS: no helper, reported unavailable plainly, master
  password is the path. **Not yet run on real Windows** (see
  `build/windows/vault-keychain/README.md`).

## Bitwarden / Vaultwarden fetch-on-tap
- `bitwarden.js`: prelogin → PBKDF2 master key → token (2FA supported)
  → sync → decrypt user key (HKDF-expand stretch, AES-CBC+HMAC
  EncStrings) → decrypt **only** logins matching the current site.
  Master password/token/keys are wiped after the call, never stored.
- PBKDF2 accounts only; Argon2id is reported honestly. Organisation
  ciphers are counted and skipped (need RSA org keys). "Check server"
  is a real prelogin-shaped probe and requests the server host
  permission so fetch-on-tap can reach it.

## Honest limits
- Clipboard copy has no auto-clear (extension limit).
- Content script runs in top frame only; some SPA login forms that
  never submit may not trigger the save prompt.
- Bitwarden: no attachment/card/identity fetch, no org vaults, no
  Argon2id yet. Tests: `node --test vault/vault-keychain.test.js`
  (v2/v1-migration/raw-key unlock, keychain client with faked helper),
  `tests/engine-wiring.test.js` (synthetic Bitwarden server).

## Item 19 provider errors (2026-12-27)
- All three providers used to surface one "Vault unavailable" dead
  end. In this slice the causes were: errors written into hidden
  panels, no External panel at all, the page defaulting to Bitwarden
  while the stored default is Oxide, raw connection/fetch errors, and
  a stale content pill when the background was not answering.
- Now: an always-visible banner with retry, plain distinct errors per
  provider (vault locked/wrong password, Bitwarden unreachable /
  permission not granted / sign-in / 2FA type, External honest
  "Oxide fills nothing"), External selectable even if the vault part
  is not answering, controls revert when saving fails, and the vault
  page can add/replace/remove TOTP and copy the current code (the
  setup key is never shown again).
- Native host is not on this path: desktop unlock is master-password
  only and the DPAPI helper is never probed, so a missing helper
  cannot block any provider. Remaining native-side gate (all
  providers blocked on one `vault:status` in `vaultSection`) is in
  `build/autoconfig/oxide-native.js`, outside this slice.

## Findings 15-17 save bubble / tint / passwords page (2026-12-28)
- Pending save is now a Chrome-grammar bubble on the trusted vault
  page: "Save password?" / "Update password?", editable username
  with dropdown of saved usernames for the host, masked password
  with eye reveal, Save (primary) / Never (first-class, feeds
  Never Saved via `vault:neverSave`), × hides it and leaves a
  reminder row. Non-modal, page never dimmed. The pending password
  is never in `vault:status` and never sent to a web page; eye
  reveal (`vault:pendingReveal`) is extension-page + unlocked only
  and re-masks on toggle/×/save/never/lock/15s. Anchoring under an
  omnibox key icon is native chrome's slice, not this one.
- Already present and kept: autofill tint (now also inset wash so
  site backgrounds can't hide it; cleared on edit), "Search
  passwords", Copy password beside Edit/Remove, Never Saved
  empty-state sentence, auto sign-in toggle + consequence text.
  Offer-to-save keeps Ask/Always/Never with per-mode consequence
  text; list rows show a masked password; search no-match has its
  own empty sentence. Tests: `vault-save-bubble.test.js`.
