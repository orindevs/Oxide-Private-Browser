# Oxide Vault — Windows keychain helper

Opt-in **Unlock with Windows** for the Oxide local vault. The vault
data key gets a second wrapped copy protected by Windows DPAPI
(current-user scope); Oxide stores only that wrapped blob. The master
password always still works, and turning the feature off deletes the
blob and the Credential Manager mirror.

## Pieces

- `oxide_vault_keychain.py` — native-messaging host, Python standard
  library only (`ctypes` → `crypt32.CryptProtectData` /
  `CryptUnprotectData`, `advapi32.CredWriteW` / `CredDeleteW`). No
  PowerShell, no network. DPAPI flags: `CRYPTPROTECT_UI_FORBIDDEN`,
  deliberately **not** `CRYPTPROTECT_LOCAL_MACHINE` (user scope, so a
  copied profile cannot be unwrapped by another account/machine).
  Optional entropy is bound to the vault `keyId`, so blobs are not
  interchangeable between vaults. A mirror of the wrapped blob is
  kept in Credential Manager as generic credential
  `OxideVault/<keyId>` (best-effort; the profile blob is authoritative
  for unwrap).
- `install.py` — per-user install: writes the host manifest + a `.bat`
  launcher next to itself and registers
  `HKCU\Software\Mozilla\NativeMessagingHosts\oxide_vault_keychain`
  (no admin). `--uninstall`, `--check`. The branded fork may read a
  different registry root — `REGISTRY_KEY` is the one line to change.
- `oxide_vault_keychain.json.template` — manifest shape
  (`allowed_extensions: ["vault@oxide.orin"]`); `install.py` generates
  the real one with an absolute path.
- Extension side: `vault/keychain.js` (client), `vault/background.js`
  (opt-in state, wipe on lock), `vault/vault-core.js` (v2 records).

## Protocol

Firefox native messaging: 4-byte little-endian length + JSON, 1 MiB
cap. Ops: `status`, `wrap {keyId, key}`, `unwrap {keyId, wrapped}`,
`forget {keyId}`. Errors are plain language; the extension falls back
to the master password on any failure.

## Honest limits (read before shipping)

- **No Windows Hello yet.** Presence verification needs WinRT
  `UserConsentVerifier` or a WebAuthn platform-authenticator ceremony;
  neither is reachable from Python stdlib or a WebExtension. The host
  reports `helloAvailable: false` and `request_hello_presence()` is a
  stub boundary that raises — it is never faked. Until a compiled
  helper or fork chrome code implements it, "Unlock with Windows"
  means: anyone/anything running as this Windows user can unwrap.
  That protects against a copied profile or stolen disk, **not**
  against malware in the same account. The UI says so.
- **Not yet run on real Windows.** Developed and unit-tested on Linux
  with DPAPI mocked/absent (`test_host.py`). The ctypes signatures
  follow the documented Win32 APIs but need a real-Windows pass:
  wrap/unwrap round-trip, wrong-account failure, Credential Manager
  mirror, native-messaging launch from the browser, registry root in
  the branded fork.
- **Python runtime shipping is undecided.** The launcher tries a
  bundled `python\python.exe` beside the helper, then `python` on
  PATH. A shipped Oxide should bundle the embeddable Python or a
  compiled/signed helper exe — decision + code signing owed. An
  unsigned `.bat`+script host will look suspicious to AV/SmartScreen.
- Linux/macOS: no helper; the extension reports it unavailable and
  the master password is the unlock path. (A future Linux build could
  use Secret Service / KWallet the same way; not built.)
