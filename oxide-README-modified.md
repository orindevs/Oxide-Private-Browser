<p align="center"><img src="docs/assets/logo.png" alt="Oxide Browser — private browser by Orin Developers" width="128"></p>

<p align="center">
  <img src="docs/screenshots/android-home.svg" width="270" alt="Oxide Android Home">
  <img src="docs/screenshots/android-identity.svg" width="270" alt="Oxide Identity Shield">
  <img src="docs/screenshots/android-tor.svg" width="270" alt="Oxide Tor tab">
</p>

<h1 align="center">Oxide</h1>

<p align="center"><strong>Private browser with ad &amp; tracker blocking, Tor tabs and no account.</strong></p>

<p align="center">
  Android · Desktop (Windows / Linux) · No account · No telemetry · No ads · No AI · No VPN · No crypto
</p>

Oxide is a local-first private browser by **Orin Developers**. Everything
that can stay on your device does: no accounts, no analytics, no crash
reporting to us, no server sync, and no sponsored content. Sync works only
between your own devices on the same Wi-Fi network, paired with a 24-word
phrase and encrypted in transit.

- **Android** — Flutter/Dart UI + Kotlin, GeckoView engine, in-process Tor.
- **Desktop** — Rust core + CEF (Chromium) shell, same branding and privacy
  rules, Chrome Web Store extensions in an Oxide tab.

## Screenshots

| Home | Identity Shield | Tor | Shields |
|---|---|---|---|
| <img src="docs/screenshots/android-home.svg" width="200" alt="Home"> | <img src="docs/screenshots/android-identity.svg" width="200" alt="Identity Shield"> | <img src="docs/screenshots/android-tor.svg" width="200" alt="Tor"> | <img src="docs/screenshots/android-shields.svg" width="200" alt="Shields"> |

| Private &amp; Burn | Media Queue | Desktop Home | Desktop Identity Shield |
|---|---|---|---|
| <img src="docs/screenshots/android-private.svg" width="200" alt="Private and Burn"> | <img src="docs/screenshots/android-media.svg" width="200" alt="Media Queue"> | <img src="docs/screenshots/desktop-home.svg" width="320" alt="Desktop Home"> | <img src="docs/screenshots/desktop-identity.svg" width="320" alt="Desktop Identity Shield"> |

## Privacy features

### Identity Shield
A dedicated section (Settings → Identity Shield) that controls what websites
can read about your device, with **Balanced / Maximum / Custom** presets:

- Device model presets (Pixel, Galaxy, Redmi, OnePlus, Nothing, and desktop
  machines on Desktop) with a consistent user agent, screen, cores, memory,
  touch and GPU story.
- Custom screen size and a searchable language picker (page language,
  `Intl` defaults and `Accept-Language` follow your choice).
- Canvas, WebGL, font-measurement and audio (including
  `OfflineAudioContext`) fingerprint protection.
- Battery, browser details, media-device list, speech voices, motion
  sensors and extension-trace hiding.
- **Mock location lives here too**: Block / Ask / Fake, with city presets
  and custom coordinates.
- A built-in Identity Self-Test page shows exactly what a site can see.
- Never mocked, by design: your **IP address, cookies, network and
  mouse/touch behaviour**. Use Tor tabs (or your own VPN) for the IP part.

### Blocking
- **Oxide Shield** — Brave's adblock-rust engine with cosmetic filtering
  and scriptlets, daily filter-list updates, per-site exceptions and a
  compact Site Controls | Boosts sheet (JavaScript, cookies, location,
  autoplay, pop-ups, desktop site, shred-on-close, text zoom, force-dark
  page, hide element, cookie-banner auto-reject, and more).
- **uBlock Origin on by default** (Android, from Mozilla Add-ons;
  uBlock Origin Lite on Desktop from the Chrome Web Store). Shield stands
  down while uBlock is active so the two never double-block. Turn it off
  any time and Shield takes over.
- Encrypted DNS (DNS-over-HTTPS) on by default with a choice of providers
  or a custom endpoint; HTTPS-only mode; Global Privacy Control and
  Do Not Track; third-party cookie blocking; tracking-parameter stripping;
  bounce-tracker protection; WebRTC leak protection.
- Local phishing list, optional password-breach check (hash-prefix only,
  tap-only) and optional VirusTotal download check (your own key,
  hash-only, off by default).

### Tor
- Real Tor tabs with .onion support, fail-closed routing, circuit view and
  New Circuit / New Identity. The Tor status bar appears only on Tor tabs;
  normal tabs keep a one-tap "Open Current Page in Tor Tab".
- Tor prewarm is opt-in and off by default, because your network provider
  can see that you connect to Tor.

### Private browsing &amp; Burn
- Private tabs with biometric lock, never recorded in history, favicons or
  suggestions.
- **Burn Now** wipes private-session data with a flame progress sheet —
  without killing background media playing in a normal tab.

### Profiles &amp; Spaces
- Separate profiles with their own tabs, history, bookmarks, downloads and
  settings.
- Spaces each keep their own tabs; switching a Space shows only its tabs,
  and tabs can be moved between Spaces.

### Vault
- Local encrypted password/card/address vault protected by device
  biometrics, exact-origin autofill, passkey support where the platform
  allows it. Nothing leaves the device.

### Sync (same Wi-Fi only)
- Bookmarks, history, tabs, reading list and settings sync between your
  own Android and Desktop devices on the same Wi-Fi network. Pairing uses
  a 24-word phrase with mutual challenge-response; there is no sync
  server and no account. Send a tab to your other device with one tap.

## Everyday browsing

- Calm Home with HD wallpapers (plus your own photo), customisable
  widgets, real clock, opt-in weather (Open-Meteo, city you choose — no
  device location), shortcuts with crisp favicons on frosted-glass tiles,
  and a Now Playing card that controls media from any standard tab.
- Media Queue, background audio with notification / dynamic-island
  controls, and download-media detection on video sites (direct media
  only; no DRM bypass).
- Tabs with groups, pinning, archive, search-in-tabs, split view on
  tablets/foldables (Android) and desktop, vertical tabs (Desktop).
- Reader mode with listen-aloud, Reading List, notes/clippings, RSS,
  page translation (Google Translate tap-only by default, never in
  private/Tor tabs; offline Bergamot models for full privacy).
- Extensions and userscripts: Firefox Add-ons on Android ("Add to Oxide" /
  "Remove from Oxide" right on the store page), Chrome Web Store in an
  Oxide tab on Desktop, developer mode with load unpacked/packed.
- Downloads with pause/resume, waiting-for-connection parking that keeps
  partial files, plain-language errors and auto-reload when you are back
  online.
- Alternate app icons (Ember / White / Black), ember-glass themes,
  command palette, QR share, full-page screenshots, data meter, network
  log, and plain-language settings throughout — no technical jargon in
  the normal UI.

## Repository layout

```
android/    Oxide for Android — Flutter/Dart + Kotlin/GeckoView
  lib/        Dart UI, state and services
  android/    Kotlin native layer, Tor, Shield bridge, Rust adblock crate
  assets/     fonts, wallpapers, bundled modules and filter data
  test/       unit and widget tests
desktop/    Oxide Desktop — Rust + CEF Chromium
  crates/     oxide-core, oxide-shield, oxide-app, spikes
  ui/         browser chrome UI (HTML/CSS/JS, Lucide icons)
  extensions/ bundled Getrix companion extension
  packaging/  Windows installer, Linux AppImage, brand assets
  scripts/    build, packaging and test scripts
docs/       screenshots and the privacy policy page
privacy.html  Oxide privacy policy (also in docs/ for GitHub Pages)
binary-assets/  icons/fonts/wallpapers/native libs, base64-encoded
tools/      restore-binary-assets.py
```

## Building

Binary assets (icons, fonts, wallpapers, native libraries, the Bergamot
WASM module and the Gradle wrapper jar) are stored base64-encoded under
`binary-assets/` so this repository could be published through a
text-only route. Restore them once after cloning:

```bash
python3 tools/restore-binary-assets.py
```

### Android

Requirements: Flutter 3.50 / Dart 3.14, JDK 17, Android SDK
(compileSdk 37, targetSdk 36, minSdk 26).

```bash
cd android
flutter pub get
flutter analyze
flutter test
flutter build apk --release --split-per-abi   # arm64-v8a, armeabi-v7a, x86_64
flutter build appbundle --release -PoxideBundle=true
```

Release signing fails closed: provide your own `android/keystore.properties`
and upload keystore (never commit them — see `.gitignore`). Package name:
`com.oxide.orin`. The Rust adblock library in
`android/android/rust/oxide_adblock` builds the `liboxide_adblock.so`
files under `android/android/app/src/main/jniLibs/`.

### Desktop

Requirements: Rust (see `desktop/rust-toolchain.toml`); CEF is downloaded
by the build scripts into `desktop/cef/` (not committed).

```bash
cd desktop
. scripts/env.sh
cargo test -p oxide-core -p oxide-shield
bash scripts/package-linux.sh      # Linux bundle / AppImage
```

Windows builds use the prepared script under `desktop/packaging/windows/`
on a Windows machine. Known platform limits: stock CEF has no H.264/AAC
or Widevine, so some streaming sites will not play; the installer is
unsigned, so Windows SmartScreen shows "More info → Run anyway".

## Privacy policy

The full policy is in [`privacy.html`](privacy.html) and published with
GitHub Pages from this repository. Short version: we collect no personal
data, run no accounts/analytics/ads/AI/VPN/server sync, and every feature
that talks to a third party (encrypted DNS, uBlock Origin, translation,
weather, filter lists, SponsorBlock, safety checks) is named in the
policy with its default and its off switch.

## What Oxide will never have

No AI features, no VPN, no crypto wallet, no ads or sponsored content, no
news feed, no accounts, no telemetry, and no server your browsing passes
through.

## License

GPL-3.0 — see [`LICENSE`](LICENSE). Third-party components (GeckoView,
Tor, adblock-rust, uBlock Origin, Bergamot, filter lists) remain under
their own licenses.

<p align="center">🍍 Made in Love with Pineapple<br>© 2026 Orin Developers</p>
