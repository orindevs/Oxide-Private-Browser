# Oxide Desktop signing plan (Qasim decision, 2026-12-27)

Recommendation accepted by Qasim: **ship 0.1.0 Beta unsigned for
direct download, pursue Microsoft Store (free) in parallel/later,
buy an OV certificate only if direct downloads grow.** No EV
certificate (no longer instant SmartScreen trust since 2024), no
Azure Artifact Signing (individuals: US/Canada only).

## Two different signatures — do not confuse them

1. **Updater manifest signature (done, free):** Ed25519 keypair
   generated 2026-12-27. Public key baked into the branded build
   (`oxide.update.publicKey` in
   `build/branding/oxide/pref/firefox-branding.js`):
   `0fhdqrbIosskUQ3998vM3YWsZcB4rekoC9kjzMfxVUM=`
   Private key lives outside this repo (chmod 600) with backup
   instructions beside it; never committed, never in chat.
   This proves an update manifest + installer SHA-256 came from
   Orin Developers. It does **not** stop SmartScreen warnings.
2. **Authenticode code signing (not bought):** the paid Windows
   certificate that names the publisher to SmartScreen. Deferred.

## 0.1.0 Beta direct download (GitHub, unsigned)

- Installer `oxide-desktop-0.1.0-beta-win64.exe` ships unsigned.
- SmartScreen will warn ("Windows protected your PC", unknown
  publisher). Release notes must say plainly, before the download
  link: this Beta is not code-signed yet; verify the SHA-256 below,
  then More info -> Run anyway. Never promise a warning-free install.
- Publish installer SHA-256 in the release notes AND in the signed
  `oxide-update.json` (+ `.sig`) so in-app update download verifies
  size + hash before offering Run installer.
- Sign every release manifest with the Ed25519 private key
  (`docs/UPDATER-KEY-CEREMONY.md` per-release checklist). An
  unsigned manifest = in-app download refuses, Get update only.

## Microsoft Store (free signing, later/parallel channel)

- Store MSIX: Microsoft re-signs the package, no SmartScreen
  warning for Store installs, no certificate cost.
- Work owed before submission: MSIX packaging of the branded
  build, Store developer account + identity reservation, listing/
  screenshots/privacy policy, browser-policy review (default
  browser, Tor bundle, extension rules), certification pass.
- Store builds update through the Store: the GitHub in-app
  installer download must stay off in Store packaging (detection
  may still tell the user, or point to the Store). Decide at
  packaging time; never offer a GitHub installer inside a Store
  install without checking Store policy first.
- Direct-download and Store builds must not fight over profile/
  install dirs; test side-by-side on Qasim's PC.

## Paid OV certificate (only if direct downloads grow)

- Cheapest realistic route found 2026-12-27: Certum OV about
  EUR 209/year with cloud signing included (SSL.com OV $129/year
  plus token/cloud extra). Identity validation required;
  SmartScreen reputation still builds over downloads/time, so
  warnings fade, not vanish on day one.
- If bought: sign installer + oxide.exe + uninstaller/helpers +
  Tor host, RFC 3161 timestamp, verify with
  `build/windows/updater/verify-installer.ps1`, keep the Ed25519
  manifest signing as the update-integrity layer regardless.

## Custody warning

The Ed25519 private key currently sits on the build VM
(`~/workspace/hidden_signing/oxide-updater/`, outside this repo,
chmod 600) so manifests can be signed here. Qasim must back it up
offline + encrypted before the first release (instructions beside
the key). Qasim-only custody (delete VM copy, sign on his machine)
remains available on his word — that is a security decision, not
a convenience default.
