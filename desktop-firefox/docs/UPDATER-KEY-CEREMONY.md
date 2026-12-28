# Updater design + key ceremony (pre-compile prep)

Status 2026-12-27. Detail: `build/patches/updater.md`; tooling
`build/windows/updater/oxide_update.py`; client `Updater` in
`build/autoconfig/oxide-native.js`. **Keypair generated 2026-12-27
on Qasim's go-ahead; public key baked into the branded build;
private key outside this repo (chmod 600), never in chat.
Signing plan: `docs/SIGNING-PLAN.md` (unsigned Beta + Store free).**

## Design (ready, offline-tested)

- Firefox's updater stays disabled (`DisableAppUpdate`,
  `app.update.enabled=false`) — it would fetch Mozilla builds and
  erase Oxide branding.
- Channel: GitHub releases of `orindevs/Oxide-Private-Browser`
  tagged `desktop-vX.Y.Z` (Android tags ignored; drafts always
  ignored, prereleases accepted on the beta channel only —
  0.1.0 Beta is `desktop-v0.1.0` marked prerelease, installer
  `oxide-desktop-0.1.0-beta-win64.exe`) carrying the installer,
  `oxide-update.json` (manifest
  pinning installer SHA-256 + size) and `oxide-update.json.sig`
  (base64 Ed25519 over the manifest's exact bytes).
- Client checks on launch + hourly automatically (1 h throttle,
  default on, toggle in About/System), manual check in About
  Oxide. **Notify-only:** nothing
  downloads or runs without an explicit tap. Signature verified
  with WebCrypto Ed25519 in chrome (proven present in ESR 153.9;
  if a future engine drops it, verification fails closed). Then
  product/channel/version==tag/newer-than-installed/asset-URLs-
  inside-this-release/SHA-256 are validated; installer download
  re-checks size + SHA-256 before offering Run installer.
- Disclosure shown in About: a check asks GitHub for the latest
  release; GitHub sees IP + time. No account, identifier or
  telemetry; `credentials: omit`, no referrer.
  `oxide.update.enabled=false` disables automatic checks.
- **Key baked in (2026-12-27):** `oxide.update.publicKey` =
  `0fhdqrbIosskUQ3998vM3YWsZcB4rekoC9kjzMfxVUM=` in
  `build/branding/oxide/pref/firefox-branding.js`. Detection shows
  a newer release in About; in-app installer download is offered
  only when the release carries a manifest signed by the matching
  private key — unsigned/tampered manifests still fail closed.
  Tampered manifest / wrong version refused likewise
  (`build/windows/updater/tests`, 8 tests pass incl. RFC 8032 vector).
- Release tooling is pure-Python RFC 8032 Ed25519 (stdlib only —
  no `cryptography`/PyNaCl dependency). Slow, fine once per release.
- Authenticode is a separate layer chrome JS cannot check
  (`verify-installer.ps1` reports it). Until a code-signing route
  is chosen, the signed-manifest SHA-256 is what protects the
  download and SmartScreen will warn — say so in release notes.

## Key ceremony — done 2026-12-27, custody decision remains

Generated on the build VM at Qasim's direction into
`~/workspace/hidden_signing/oxide-updater/` (outside this repo,
folder 700, key chmod 600, backup instructions beside it).
**Qasim must back the private key up offline + encrypted before
the first release ships**, then decide custody: keep the VM copy
for signing here, or delete it and sign on his own machine
(Qasim-only). Never committed, never sent in chat, never in CI
unless Qasim explicitly decides otherwise (a CI secret is a copy
of the key — a security decision, not a convenience).
Rotation/regeneration command, for reference:

```
# In a private folder OUTSIDE the Oxide source tree:
python3 /path/to/oxide-firefox/build/windows/updater/oxide_update.py \
  keygen --out-prefix oxide-update-key
# oxide-update-key.key  SECRET (chmod 600) — back up like the Play
#                       keystore: offline copy + encrypted copy.
# oxide-update-key.pub  public — bake into the branded build:
#   OXIDE_UPDATE_PUBLIC_KEY=<base64>  (build/apply-branding.sh
#   writes pref("oxide.update.publicKey", "…") and verifies it)
#   OXIDE_DESKTOP_VERSION=X.Y.Z      (per release)
```

Guards enforced by the tool (tested 2026-12-27):
`keygen` **refuses to overwrite** an existing `.key`/`.pub` and
**refuses to write inside the source tree**; `sign` refuses a
private key located inside the tree. Root `.gitignore` covers
`*.key` / `oxide-update-key.*` as a second line of defence.

- **Losing the private key** = no future update can be signed for
  installed builds; users must reinstall manually from a trusted
  download. Back it up before the first release ships with the
  public key baked in — after that, the key is load-bearing.
- **Rotation:** ship a build carrying the new public key through
  another trusted path first (signed by the old key if still
  trusted), then sign with the new key. If the old key is
  compromised, the old channel cannot be trusted to deliver its
  own replacement — announce out-of-band and require manual reinstall.
- Record only the **public** key + ceremony date in release notes;
  the public key is not a secret and publishing it lets anyone
  verify manifests independently.

## Per-release checklist (desktop-vX.Y.Z)

1. Build installer (Windows route still blocked at `fxc` — route
   decision owed; not resolved here). Include Tor bundle per
   TOR-WINDOWS-BUNDLE.md and slices per EXTENSION-SIGNING.md.
2. `oxide_update.py make-manifest --version X.Y.Z --esr <esr>
   --asset windows-x64=oxide-desktop-X.Y.Z-beta-win64.exe
   --out oxide-update.json`
3. `OXIDE_UPDATE_PRIVATE_KEY_FILE=<outside-repo path>
   oxide_update.py sign --manifest oxide-update.json
   --out oxide-update.json.sig` (Qasim's machine/key).
4. `oxide_update.py verify --pubkey oxide-update-key.pub
   --manifest oxide-update.json --sig oxide-update.json.sig
   --expect-version X.Y.Z --current-version <previous>`
5. Publish GitHub release `desktop-vX.Y.Z` (prerelease while on
   the beta channel) with installer +
   manifest + signature; note Tor bundle version + ESR version.
6. ESR security cadence: rebase each ESR security release (~4
   weeks, sooner if critical) and ship on this channel; About
   states engine version + cadence.

## Blockers needing Qasim / machine

- Qasim: back up the private key (above) + custody decision.
  Authenticode route decided 2026-12-27: unsigned Beta direct
  download + Microsoft Store free later; Certum OV only if
  downloads grow (`docs/SIGNING-PLAN.md`).
- Machine: Windows build route (`fxc`) for a real installer;
  end-to-end update test (old build → notify → download → verify
  → Run installer) on a real PC before claiming updates work.
- Detection is connected and the key is baked; in-app download
  still needs a real signed release + PC end-to-end proof before
  promising it. Never promise auto-install.
