# Updater — signed, notify-only, GitHub channel

Firefox's own updater stays disabled (`DisableAppUpdate` policy,
`app.update.enabled=false`): it would fetch Mozilla builds and erase
Oxide branding. Oxide has its own channel instead.

## Channel design

- **Source:** GitHub releases of `orindevs/Oxide-Private-Browser`
  tagged **`desktop-vX.Y.Z`** (Android tags in the same repo are
  ignored by the picker; drafts always ignored, prereleases
  accepted on the beta channel only — 0.1.0 Beta ships as
  `desktop-v0.1.0` marked prerelease).
- **Release assets:** `oxide-desktop-X.Y.Z-beta-win64.exe` on
  the beta channel (first release:
  `oxide-desktop-0.1.0-beta-win64.exe`; stable drops `-beta`),
  `oxide-update.json` (manifest pinning each installer's SHA-256 +
  size), `oxide-update.json.sig` (base64 **Ed25519** signature over
  the manifest's exact bytes).
- **Client** (`Updater` in `build/autoconfig/oxide-native.js`):
  detection connected to GitHub 2026-12-27 — automatic check on
  launch + hourly (1 h throttle, default on, toggle in About/
  System, toast once per new version), manual check anytime in
  **About Oxide**. Detection needs no signing key: a newer
  `desktop-vX.Y.Z` shows in About with **Get update** opening the
  GitHub release. Nothing
  downloads or runs without an explicit tap, ever. The manifest
  signature is verified with WebCrypto Ed25519 in chrome (proven
  present in ESR 153.9 by the split harness; if a future engine
  drops it, verification fails closed). Manifest contents are then
  validated: product, channel, version == tag, newer than installed,
  every asset URL inside this exact release, SHA-256 present.
  Installer download re-checks size + SHA-256 against the signed
  manifest before saving to Downloads and offering **Run installer**
  (Windows `nsIProcess` handoff; other platforms just save the file).
- **Disclosure (shown in About):** a check asks GitHub for the latest
  release; GitHub sees the device's IP address and the time. No
  account, no identifier, no telemetry payload, unauthenticated,
  `credentials: omit`, no referrer. `oxide.update.enabled=false`
  (About/System toggle) turns automatic checks off.
- **Fail closed (download only):** with no `oxide.update.publicKey`
  baked into the build (today's state) or no signed manifest on
  the release, detection still works but in-app installer download
  is not offered — Get update opens the GitHub release instead. A
  tampered manifest or wrong version is refused likewise
  (unit-tested offline, Python + Node, fixture manifests).

## Crypto, honestly

- Browser: WebCrypto `Ed25519` — available, no fork patch needed.
- Release tooling: Python stdlib has **no** Ed25519 (no
  `cryptography`/PyNaCl here), so `build/windows/updater/oxide_update.py`
  carries a compact pure-Python RFC 8032 implementation (hashlib
  only), validated against the RFC test vector. Slow, fine for one
  manifest per release.
- Windows Authenticode is a separate layer chrome JS cannot check;
  `build/windows/updater/verify-installer.ps1` reports it. Until a
  code-signing route is chosen (Microsoft Store MSIX free / SignPath
  free OSS / Certum paid — researched, **no purchase or account
  made**), installers are unsigned and SmartScreen will warn. The
  signed-manifest SHA-256 check is what protects the download today.

## Key ceremony (Qasim, once)

```
python3 build/windows/updater/oxide_update.py keygen --out-prefix oxide-update-key
# oxide-update-key.key  -> secret, keep offline, never commit (chmod 600)
# oxide-update-key.pub  -> bake into branded build default prefs:
#   pref("oxide.update.publicKey", "<base64>");
#   pref("oxide.desktop.version", "X.Y.Z");   (per release)
```

Losing the private key means no future update can be signed for
installed builds — back it up like the Play keystore. Rotating it
requires shipping a build with the new public key through some other
trusted path first.

## Release checklist (per desktop-vX.Y.Z)

1. Build installer (Windows route still blocked at `fxc` — SDK-under-
   Wine vs native Windows RDP/VS decision owed; not resolved here).
2. `oxide_update.py make-manifest --version X.Y.Z --esr <esr> \
     --asset windows-x64=oxide-desktop-X.Y.Z-beta-win64.exe \
     --out oxide-update.json`
3. `OXIDE_UPDATE_PRIVATE_KEY_FILE=… oxide_update.py sign \
     --manifest oxide-update.json --out oxide-update.json.sig`
4. `oxide_update.py verify --pubkey oxide-update-key.pub \
     --manifest oxide-update.json --sig oxide-update.json.sig \
     --expect-version X.Y.Z --current-version <previous>`
5. Publish GitHub release `desktop-vX.Y.Z` (prerelease while on
   the beta channel) with installer +
   `oxide-update.json` + `oxide-update.json.sig`.

## ESR security cadence

Oxide rebases on each Firefox ESR security release (roughly every
4 weeks; sooner for critical fixes) and ships it as a `desktop-vX.Y.Z`
update on this channel. The About surface states the engine version
and this cadence so users can see how current their build is.
