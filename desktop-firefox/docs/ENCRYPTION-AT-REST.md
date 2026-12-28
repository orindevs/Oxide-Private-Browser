# Oxide Desktop — Encryption at Rest

Instruction (Qasim, 2026-12-26, same as Android): passwords, history,
bookmarks, settings and sync data are AES-256-GCM encrypted on device
**the moment they are created/saved** — not at sync time. Sync/server
only ever receives already-encrypted blobs.

## Encrypted now (stock ESR build)

| Data | Mechanism | When |
|---|---|---|
| Vault logins/cards/notes | Random 256-bit data key, wrapped by PBKDF2-HMAC-SHA256 600k master password → AES-256-GCM, fresh IV per seal | On every save/update/delete, before returning |
| Library reading list, page watches, RSS feeds, bookmark tags, last web tab | `shared/oxide-encrypted-store.js` AES-256-GCM, AAD = key name, non-extractable device key in IndexedDB | On every write; plaintext migrated encrypt→verify→delete |
| Sync payload (Wi-Fi) | Ephemeral ECDH P-256 → HKDF-SHA256 → AES-256-GCM, SAS-confirmed | Sealed before chunking/send; no server |
| Sync export / manual code / .oxide | PBKDF2-HMAC-SHA256 600k passphrase → AES-256-GCM | Before file/code leaves device |
| Native↔vault/sync bridges | Ephemeral ECDH P-256 → AES-256-GCM blobs in storage.local | Per message; secrets never plaintext in storage |

Passwords never sync. History/shield-exceptions sync default OFF.
Export never contains Tor bridges, secrets, or vault plaintext.

## NOT encrypted yet — honest limits (stock ESR)

Firefox Places (`places.sqlite`: history + bookmarks), session restore
(`sessionstore.jsonlz4`, compression only), cookies/site data,
`permissions.sqlite`, downloads list, Spaces/container assignments,
Shield exceptions, site boosts, Home shortcuts, Identity settings/seed,
and ~70 `oxide.*` prefs are **plaintext in the profile**, protected only
by OS account permissions. Sync therefore reads plaintext Places at
sync time and encrypts in memory before sending — the wire/file is
ciphertext, the profile is not. **Oxide must not claim profile
encryption until the branded fork ships.**

## Branded-fork design (Places / whole profile)

1. **Profile DEK**: random 256-bit key generated at first run.
2. **Wrapping**: DEK wrapped twice — (a) master password
   PBKDF2-HMAC-SHA256 600k (same as vault; one password unlocks vault +
   profile), (b) OS keychain: Windows DPAPI (CurrentUser), macOS
   Keychain, Linux Secret Service — for optional quick unlock.
   Android equivalent is Keystore + fingerprint; desktop is master
   password only per Qasim.
3. **Places**: SQLCipher (AES-256, per-page IV, HMAC-SHA512) for
   `places.sqlite`, `permissions.sqlite`, cookies, downloads,
   favicons; or page-level encryption in mozStorage with DEK.
   Key supplied via `PRAGMA key` from unlocked DEK, never stored.
4. **Session/JSON stores**: every Oxide-owned JSON store goes through
   `oxide-encrypted-store.js` (already the pattern for Library);
   sessionstore sealed with DEK on each write.
5. **Encrypt-on-create**: history/bookmark rows are ciphertext in the
   DB from the insert; sync reads decrypted in memory only after
   unlock, re-seals under session key — server/peer sees ciphertext.
6. **Migration**: first branded run: checkpoint → encrypt-copy →
   verify row counts + integrity_check → secure-delete plaintext
   (overwrite + unlink) → snapshot retained encrypted for rollback.
7. **Burn/cache wipes** must cover every copy (duplicated stores found
   in audit: reading list ×2, shortcuts ×3, Identity ×2 — consolidate
   to the encrypted store; Burn deletes envelopes + rotates DEK).
8. **Locked state**: before unlock, browser shows unlock screen;
   no history/bookmark/tab titles rendered from plaintext caches.

## Known gaps to fix regardless of fork

- KDF iteration count trusted from import file/record — enforce
  600k floor / 2M ceiling everywhere (encrypted-store already does).
- Sync URL query strings (`?token=`) sync verbatim inside ciphertext —
  strip sensitive params or warn.
- Pending-save password plaintext in memory up to 5 min (never stored).
- Export envelope metadata (`exportedAt`, device name) outside cipher.
