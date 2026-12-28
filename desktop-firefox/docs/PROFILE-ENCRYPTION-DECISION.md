# Oxide Desktop — Profile Encryption Decision

Date: 2026-12-27. Status: **recommendation, awaiting Qasim's decision.**
Sources: `ENCRYPTION-AT-REST.md` (current state + fork design),
`ENCRYPTION-AUDIT-DRAFT.md` (pre-fix audit baseline — its "only the Vault
is encrypted" headline predates the Library encrypted store; treat the
audit as the inventory of plaintext stores, `ENCRYPTION-AT-REST.md` as
current state).

## Recommendation

**Ship v1 on the stock-ESR profile format with honest limits. Do not
block the first Windows build on profile encryption. Do the deep
SQLCipher/DPAPI work as a branded-fork phase 2, after v1 runs on
Qasim's PC.**

Why: profile encryption is the single riskiest patch in the fork —
it touches Places/mozStorage (history, bookmarks, favicons, cookies,
permissions, downloads), session restore, and every ESR security
rebase (~biweekly rebuild, ~1.1 h machine time each) must re-apply
and re-test it. A bug there corrupts or locks the user's whole
profile, not one feature. v1's job is proving the branded build,
installer, and Android-parity UI on a real PC; encryption-at-rest
for Places does not change any of that, and delaying v1 for it
delays every other verdict (Widevine, Tor, split, signing).

## Option A — v1 stock-ESR profile (recommended for v1)

Encrypted now, on write (not at sync time):

- **Vault** logins/cards/notes: random 256-bit data key, wrapped by
  master password (PBKDF2-HMAC-SHA256, 600k) → AES-256-GCM.
- **Library** reading list, page watches, RSS, bookmark tags, last
  web tab: `oxide-encrypted-store.js`, AES-256-GCM, non-extractable
  device key in IndexedDB. Honest caveat: device-key mode stops
  casual file-reading of the store, but anyone who copies the whole
  profile and runs Oxide can decrypt — it is **not** password
  protection. Do not describe it as such.
- **Sync/export**: sealed before send (ECDH/HKDF or PBKDF2 600k →
  AES-256-GCM). Passwords never sync. Wire/file is ciphertext.

Plaintext in the profile (OS account permissions only): Places
history + bookmarks + favicons, session restore, cookies/site data,
`permissions.sqlite`, downloads list, Spaces assignments, Shield
exceptions, site boosts, Home shortcuts, Identity settings **and
seed**, ~70 `oxide.*` prefs. Sync reads plaintext Places at sync
time and encrypts in memory — endpoints are plaintext, wire is not.

This is the same posture as stock Firefox/Brave without a profile
password. It is defensible for v1 **only** with honest copy:

- ✅ "Vault encrypted with your master password. Sync is
  end-to-end encrypted. Your browsing data stays on your device,
  protected by your Windows account."
- ❌ "Encrypted browser", "profile encrypted", "history encrypted
  at rest" — all false until phase 2 ships.
- Settings/privacy page should say plainly what is and isn't
  encrypted, and recommend Windows disk encryption (BitLocker /
  device encryption) + a Windows sign-in password as the v1
  at-rest protection. That is real protection, honestly framed.

### Must-fix before v1 regardless (cheap, no fork needed)

1. **Consolidate duplicated stores** (reading list ×2, Home
   shortcuts ×3, Identity ×2, `localStorage` mirrors) into the
   encrypted store — duplicates widen exposure and can survive Burn.
2. **Burn/clear coverage test**: every copy above deleted, verified
   by test, including sessionstore backups and `prefs.js` content
   prefs (`oxide.readingList`, `oxide.split.rightUrl`, WHOIS cache).
3. KDF floor/ceiling (600k–2M) enforced on every import path, not
   just encrypted-store.
4. Strip sensitive query params (`?token=`) from synced URLs or warn.
5. Fix stale DPAPI docs (`vault/README.md`, `vault/keychain.js`):
   code is master-password-only and deletes the legacy DPAPI blob.
6. Export metadata (`exportedAt`, device name) inside the cipher,
   or disclose it sits outside.

## Option B — branded-fork profile encryption (phase 2)

Design already drafted in `ENCRYPTION-AT-REST.md`; summary:

- Random 256-bit **profile DEK** at first run, wrapped by (a) master
  password PBKDF2 600k — one password unlocks vault + profile — and
  optionally (b) OS keychain (Windows DPAPI CurrentUser / macOS
  Keychain / Linux Secret Service) for quick unlock.
- **SQLCipher** (AES-256, per-page IV, HMAC-SHA512) for Places,
  permissions, cookies, downloads, favicons; key via `PRAGMA key`
  from the unlocked DEK, never stored. Session/JSON stores sealed
  with DEK on each write.
- Encrypt-on-create: rows are ciphertext from insert; sync decrypts
  in memory after unlock and re-seals — peer/server sees ciphertext.
- Locked state: unlock screen before any history/bookmark/tab
  titles render.

Costs/risks to accept explicitly before starting:

- **Forgotten master password = profile unrecoverable** (by design).
  Needs a clear setup warning + optional encrypted recovery/export
  prompt. No reset backdoor, or the feature is theatre.
- **DPAPI decision owed**: vault is master-password-only per Qasim.
  A DPAPI wrap of the profile DEK means anyone signed into that
  Windows account (or malware running as the user) unlocks without
  the password — convenient, but then "password-protected profile"
  is only true if DPAPI wrap is opt-in/off by default. Recommend:
  master password default; DPAPI quick-unlock as an explicit opt-in
  toggle labelled with that trade-off. Windows Hello can gate the
  DPAPI unwrap later; it is a stub today — do not claim it.
- **Rebase tax**: mozStorage/Places patches re-applied + migration
  re-tested every ESR security release, forever. Budget it.
- **Performance/corruption**: SQLCipher page crypto on Places is
  proven tech, but Oxide must test large profiles (100k+ history
  rows), FTS/bookmark search, favicon writes, crash-during-write
  recovery, and profile downgrade (older Oxide opening encrypted
  profile must fail closed with a clear message, not corrupt it).
- Firefox Sync / external tools reading Places will break — fine
  (no accounts), but import-from-Firefox must read plaintext source
  profiles and write encrypted, one-way.

## Migration & Burn implications

- **v1 → phase 2 migration** (first encrypted run): checkpoint →
  encrypt-copy → verify row counts + `integrity_check` → overwrite
  + unlink plaintext → keep an **encrypted** rollback snapshot only.
  Never keep a plaintext backup "just in case" — that silently
  defeats the feature. Migration must be resumable after crash/
  power loss and must not run until the user has set/confirmed the
  master password.
- **Downgrade**: once migrated, stock-ESR/v1 builds cannot open the
  profile. Version-gate it and say so in release notes.
- **Burn** in phase 2: delete envelopes/stores **and rotate the
  DEK** (re-wrap/re-encrypt), so burned data isn't recoverable from
  leftover ciphertext copies. In v1, Burn is deletion of plaintext
  copies — honest limit: deletion on SSD is not guaranteed erasure;
  don't claim forensic wipe.
- **Sync import** lands decrypted only in memory, then writes
  through the encrypted stores — after phase 2 there is no
  plaintext landing zone. Until then, imported history/bookmarks
  sit plaintext in Places (disclose in sync UI copy if asked).

## Decision needed from Qasim

1. Approve: **v1 stock profile + honest copy; SQLCipher/DPAPI as
   phase 2** (recommended), or hold v1 until profile encryption?
2. DPAPI quick-unlock: opt-in toggle (recommended) or never
   (master-password-only everywhere)?
3. Forgotten-password stance for phase 2: unrecoverable with
   warnings (recommended) vs recovery key the user stores offline?
