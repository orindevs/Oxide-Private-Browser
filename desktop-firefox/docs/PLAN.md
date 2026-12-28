# Oxide Desktop on Firefox ESR — plan (Qasim, 2026-12-26)

Order: **Windows first, Linux next**, macOS later (needs Mac + $99/yr).
No Firefox branding left. Features same as Oxide Android.
Licence: Oxide's own code is MITNC-1.0, the MIT No Claude License
(MIT-style, commercial use allowed; Claude AI use/training/derivatives
prohibited; see `../LICENSE` for the full text). The Firefox/Gecko engine and other
third-party components remain under their own licences (engine: MPL-2.0).
Compile deferred by Qasim 2026-12-26 (heavy VPS deleted, RDP off);
first release 0.1.0 Beta, pre-compile freeze — see
BRANDING-INSTALLER.md / PRE-COMPILE-CHECKLIST.md.

## Slice 1 (done, source)
- `home/` — Oxide Home new-tab extension: ember glass, wallpaper, real clock,
  DuckDuckGo search/address bar, shortcut tiles (real sites), Shield/no-account/
  no-telemetry chips, pineapple signature. No fake data (no weather/stats yet).
- `profile/user.js` — telemetry/studies/Pocket/Firefox-account/AI off,
  tracking protection + GPC + HTTPS-only on, sponsored suggestions off.
- `profile/chrome/userChrome.css` — ember tab/URL bar, glass menus.
- Screenshot: headless Firefox in sandbox fails (SWGL framebuffer) — screenshot
  owed from the Windows build on RDP/Qasim PC. Do not fake it.

## Branding removal (needs recompile patches, next VPS run)
- `browser/branding/oxide/` (from unofficial): name Oxide, Orin Developers,
  oxide icon set, about/home URLs, no Mozilla/Firefox strings.
- mozconfig: `--with-branding=browser/branding/oxide`,
  `--with-app-name=oxide`, `--with-app-basename=Oxide`,
  `--disable-updater` until Oxide updater, `--disable-crashreporter`,
  `--enable-release`, Windows target `x86_64-pc-windows-msvc`.
- Remove: Firefox View, Pocket, Sync/account UI, AI chat, sponsored tiles,
  Mozilla VPN/Relay promos, default-browser nag wording.
- Installer: NSIS Oxide-branded, first release 0.1.0 Beta (see
  BRANDING-INSTALLER.md); signing decision owed (Store MSIX free /
  SignPath OSS / Certum paid). Unsigned = SmartScreen warning, say so.

## Feature parity (Android -> desktop, in order)
1. Home/new tab, search engines (DDG default, no Brave), shortcuts, customize
2. Shield: uBlock Origin bundled default ON + tracking protection UI
3. Private tabs + Tor tabs (tor process + SOCKS prefs, circuit UI)
4. Burn (history range), clear data — in Settings → Privacy & security
5. Spaces/containers, tab groups, sleeping/inactive tabs, favicons
6. Vault + Bitwarden/Vaultwarden fetch-on-tap + external autofill
7. Identity Shield, fingerprint protections, per-site controls
8. Reader, Translate (Bergamot offline + Google opt-in, never private/Tor)
9. Downloads/media sniffing, PDF, extensions (AMO), userscripts
10. Sync same-Wi-Fi first; E2E server only if Qasim approves
11. 16 languages, accent picker, update check (no alternate app icons / dock centre button — Android-only, removed 2026-12-26)
Limits: Widevine/Netflix may refuse (test early), extension signing
(AMO-signed or ESR unsigned), own updater/signing infra.

## Cadence
ESR security rebuild ~1.1 h machine time on heavy VPS (Linux measured
61 min build). Windows cross-compile time being measured now.

## Windows compile status 2026-12-26 ~02:24 Dubai
Cross-compile on heavy VPS progressed through: xwin MSVC/SDK/ATL splat
(sdk 10.0.22621, --include-atl), WINSYSROOT layout, llvm-ml64/rc,
Rust windows-msvc target, --disable-accessibility (no MIDL).
Blocked at configure: `Cannot find fxc` (DirectX shader compiler).
fxc.exe is in Microsoft.Windows.SDK.CPP NuGet and would run under Wine,
but that download failed an execution-risk check — NOT extracted/run.
Needs Qasim approval to proceed that way, or build natively on Windows
RDP/VPS with Visual Studio + Windows SDK (cleaner, recommended).
That VPS was deleted by Qasim 2026-12-26; a new heavy/Windows
machine is needed to compile.
