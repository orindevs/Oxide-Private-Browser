# Oxide Browser — Firefox ESR 153.9 build prep

Branding, profile and packaging prep for building Oxide Desktop on the
Firefox ESR 153.9 codebase. **Windows first, Linux next** (Qasim,
2026-12-26; see `../docs/PLAN.md`). This folder is everything needed
*except* the compile itself: no build has been run from these files yet,
and nothing here is proof a branded build works until the checklist at
the bottom passes on a real package.

## Layout

```
build/
  mozconfig.linux            Linux x86_64 release config
  mozconfig.windows          Windows x86_64 (native VS build) config
  apply-branding.sh          seeds + overlays branding, patches confvars.sh
  generate-icons.py          regenerates branding icons from the Oxide logo
  branding/oxide/            overlay for browser/branding/oxide/ in the ESR tree
    configure.sh             display name Oxide, bundle/distribution id
    moz.build                branding-common template
    locales/en-US/           brand.ftl / brand.properties / brand.dtd
    pref/firefox-branding.js compiled-in default prefs (telemetry/AI off…)
    branding.nsi             Windows installer strings
    updater.ini              updater strings (updater itself is disabled)
    *.png / *.ico            exact-geometry icons from ../home/oxide-logo.svg
    content/                 about logo/wordmark, about-dialog CSS
  autoconfig/                oxide.cfg + autoconfig.js (oxide:// addresses)
  patches/oxide-scheme.md    real oxide: protocol handler fork plan
  distribution/
    policies.json            -> <install>/distribution/policies.json
    extensions/              bundled .xpi (Oxide slices; no uBlock)
../profile/
  user.js                    profile defaults (privacy/AI/account/Tor notes)
  chrome/userChrome.css      ember glass chrome
```

## The three privacy layers (they must agree)

1. **Branding prefs** (`branding/oxide/pref/firefox-branding.js`) — compiled
   defaults, present even in a bare package.
2. **`profile/user.js`** — shipped as the profile template; re-applied at
   every startup.
3. **`distribution/policies.json`** — enterprise policies; locks the
   critical prefs (telemetry, AI, Pocket, account) so they cannot be
   flipped back by a stray pref or a future upstream default change.

Telemetry, studies/Normandy, crash submission, Pocket, Firefox
account/Sync UI, Firefox View, Mozilla VPN/Relay promos, sponsored
content, and all AI features (chat, link preview, PDF alt-text, smart tab
groups) are off in all three. DuckDuckGo is the default search engine
(policy); there is no Brave Search. uBlock Origin is **not**
included in Oxide Desktop — Shield uses its own EasyList/
EasyPrivacy lists (About/Shield copy says so); a user-installed
uBlock is theirs. Oxide slices start enabled on a fresh profile
(`extensions.autoDisableScopes=0`). Tor prefs are documented in
`user.js` but **not** enabled globally — Tor is per-tab code (slice 3)
that sets SOCKS/DNS/WebRTC prefs for Tor contexts only.

## Get the source

1. Download the Firefox ESR **153.9** source tarball from Mozilla's
   archive (`archive.mozilla.org`, Firefox releases → 153.9.0esr →
   source). Verify the published checksum/signature before building —
   this becomes the browser people trust with passwords.
2. Confirm `browser/config/version.txt` says `153.9.x`.
   `apply-branding.sh` refuses anything else: branding asset names and
   pref names change between ESRs, and a silent mismatch ships Firefox
   strings or dead prefs.
3. Keep the pristine tarball + this `build/` folder together; every ESR
   security point release is a re-apply + rebuild (see Cadence).

## Apply branding

```sh
cd oxide-firefox
./build/apply-branding.sh /path/to/firefox-esr-153.9-source
```

This seeds `browser/branding/oxide/` from `browser/branding/unofficial/`
(so un-replaced installer/stub assets still exist and the build cannot
break on a missing file), overlays `build/branding/oxide/`, patches
`browser/confvars.sh` (vendor `Orin`, basename `Oxide`, permanent Oxide
app-id, MAR channel `oxide-release`; original saved as
`confvars.sh.oxide-orig`), and stages `distribution/policies.json`.
It fails loudly if an expected confvars line is missing.

## Build — Linux

```sh
cp build/mozconfig.linux /path/to/src/.mozconfig
cd /path/to/src
./mach bootstrap --application-choice browser   # clang, Rust, Node, etc.
./mach build
./mach package
```

Budget: ~1.1 h machine time measured for a Linux ESR build on the heavy
VPS (16 vCPU / 55 GiB); disk needs are tens of GB. Lower
`MOZ_MAKE_FLAGS` in the mozconfig if the link step runs out of RAM.

## Build — Windows (native; the supported route)

On a Windows machine/RDP/VPS with Visual Studio (C++ workload), the
Windows SDK, and MozillaBuild:

```sh
# inside the MozillaBuild shell
./build/apply-branding.sh /path/to/src
cp build/mozconfig.windows /path/to/src/.mozconfig
cd /path/to/src
./mach bootstrap --application-choice browser
./mach build
./mach package        # then the NSIS installer target for a setup .exe
```

**Cross-compiling Windows from Linux is not the route right now.** The
2026-12-26 VPS attempt cleared xwin/MSVC/ATL and then blocked at
configure on `Cannot find fxc` (DirectX shader compiler, only in the
Microsoft.Windows.SDK.CPP NuGet, would need Wine). That download was not
approved or extracted. Reviving it needs Qasim's explicit go-ahead;
native Windows also gives MIDL (accessibility stays on) and a real NSIS
installer. Unsigned installer = SmartScreen warning; signing decision
(Store MSIX / SignPath OSS / Certum) is still owed — say so in release
notes, never ship silently unsigned as if it were signed.

## Package the distribution + profile pieces

Scripted route (CRIT-01, do not hand-copy):
`python3 build/stage-package.py --package <package-dir>` rebuilds
all XPIs fresh, stages autoconfig/native/onboarding, fonts,
wallpapers, `defaults/pref/autoconfig.js`, the profile template,
policies, the exact bundled XPI set and Tor/vault host files, then
hash-verifies every file against source (`--verify <dir>` re-checks
an existing package; `--require-tor-bundle` fails without the
fetched Tor bundle). `apply-branding.sh` stages the same payload
into `browser/installer/windows/nsis/oxide-payload/` and
`patch-installer.py` Files it plus invokes the Tor/Vault native-host
macros (HKCU) in the installer/uninstaller.

Manual reference for what the script stages, after `mach package`:

1. Copy `build/distribution/policies.json` to
   `<package>/distribution/policies.json` (Windows: beside `oxide.exe`;
   Linux: in the install dir). `apply-branding.sh` stages it in the
   source tree, but **verify it is in the final package** — that is the
   copy that counts.
2. Put the bundled XPIs in `<package>/distribution/extensions/` named by
   extension ID: `home@oxide.orin.xpi`,
   `shield@oxide.orin.xpi`, and further slices as they are packaged.
   See `distribution/extensions/README.md`.
3. Ship `../profile/user.js` + `../profile/chrome/` as the new-profile
   template (or bake the same values into first-run code). A profile
   created without them still gets branding prefs + policies, but not
   userChrome or the full user.js set.
4. Copy `build/autoconfig/oxide.cfg`, `oxide-native.js`,
   `oxide-onboarding.js`, `build/autoconfig/fonts/` AND
   `build/autoconfig/wallpapers/` (Private/Tor landing wallpapers)
   beside the binary and
   `build/autoconfig/autoconfig.js` to `<package>/defaults/pref/` --
   without them internal pages show `moz-extension://<uuid>/...`
   instead of `oxide://bookmarks` etc. (see `patches/oxide-scheme.md`)
   and native first-run onboarding does not appear
   (see `patches/native-onboarding.md`).
5. Regenerate icons any time with `python3 build/generate-icons.py`
   (exact stroked-arc geometry of `../home/oxide-logo.svg`; variant
   icons + version/installer prep in `../docs/BRANDING-INSTALLER.md`.
   First release: 0.1.0 Beta).

## Branding completeness checklist (before any public build)

Applying these files is **not** proof no Firefox/Mozilla branding
survived — upstream strings live outside `browser/branding/` too. On the
built package, verify each of these and patch source where needed:

- [ ] `about:buildconfig` shows Oxide branding dir, `--disable-updater`,
      `--disable-crashreporter`; binary is `oxide` / `oxide.exe`, profile
      dir is Oxide's (not `~/.mozilla/firefox` or `%APPDATA%\Mozilla`).
- [ ] Window title, taskbar/dock icon, Start-menu tile, installer name,
      uninstall entry, default-browser prompt: all Oxide / Orin Developers.
- [ ] `about:` dialog, `about:preferences`, `about:policies` (no policy
      errors!), `about:config` spot-checks: telemetry/AI/Pocket/account
      prefs off and locked where policy says so.
- [ ] Grep the unpacked `omni.ja` + installer resources for `Firefox`,
      `Mozilla`, `Nightly`, `Pocket`, `mozilla.org` URLs. Expected
      survivors: the MPL/trademark disclaimer, engine credits, and
      extension-compat identifiers. Anything user-visible is a bug:
      default bookmarks, welcome/whats-new pages, VPN/Relay promos,
      "More from Mozilla", support links, search-engine descriptions.
- [ ] Fresh profile: Oxide Home on new tab, DuckDuckGo default search,
      Shield lists **actually blocking** (test page; no uBlock bundled), no
      account/Pocket/AI buttons anywhere, no sponsored tiles.
- [ ] No telemetry/study/crash traffic on first run (watch outbound
      connections; `about:telemetry` should show nothing to send).
- [ ] Widevine/DRM video test (Netflix etc.) — Google may refuse the CDM
      to a non-Firefox-branded build. Report the real result.
- [ ] Private window + (when slice 3 lands) Tor tab: real exit IP in
      Identity Shield, DNS through Tor, WebRTC off, no translation.

## Cadence and obligations

- **ESR security rebuilds:** each ESR point release = re-apply branding,
  rebuild, re-run the checklist, publish. With the updater disabled,
  users only get fixes by installing a new Oxide build — release notes
  must say that plainly until an Oxide updater + signing exist.
- **Trademark:** Oxide is not affiliated with or endorsed by Mozilla;
  that disclaimer ships in `brand.ftl`/`brand.properties`. Never use
  Firefox name/logo for Oxide builds (that is exactly what this branding
  directory exists to avoid).
- **MPL:** Firefox ESR is MPL-2.0. Shipping Oxide binaries means offering
  the corresponding source (our patches + upstream ESR) — link it from
  the release page.
- **App-id is permanent:** `{2eab4f4e-9cef-49b1-a8b8-fa61abeffa93}`.
  Changing it after shipping orphans profiles and extensions.

## Packaging notes (2026-12-27)
`apply-branding.sh` now: rebuilds bundled XPIs if stale, stages all 17
unsigned XPIs into `distribution/extensions/` (count-verified against
`packaging/bundled-extensions.json`), stages `distribution/policies.json`
and `packaging/oxide-signing-prefs.js` (signatures not required,
autoDisableScopes 0, enabledScopes 15, installDistroAddons true,
userChrome stylesheets on), stages the Vault native host into
`browser/installer/windows/nsis/oxide-vault/`, and runs
`patch-installer.py` for the per-user no-UAC Oxide Browser Setup
installer. After packaging the SFX exe, run `fixver.py` with the Oxide
ICO (see docs/BRANDING-INSTALLER.md). Unsigned = SmartScreen
"Unknown publisher", stated plainly.

## Staging gaps found 2026-12-27 (Qasim PC 0.1.2 defects 18/19/21/25)
Shipped 0.1.0 zip vs source: engine-logos/, browser-logos/,
defaults/pref/oxide-signing-prefs.js and tor/python were present
only by MANUAL copy; vault/ was absent entirely. Scripted route
now stages all of them: stage-package.py TREES/FILES include
engine+browser logos and signing prefs, embeddable Python
(build/windows/python-embed/python, packaging-time) goes to
tor/python + vault/python, apply-branding.sh stages it into the
oxide-tor/oxide-vault NSIS dirs, installer-tor.nsh Files it, and
OXIDE_REQUIRE_TOR_BUNDLE=1 makes missing Tor bundle/Python fatal.
patch-installer.py verifies both host macros + payload File are
actually invoked (marker-only detection repaired) and fails
otherwise. Uninstall survey: branding.nsi URLUninstallSurvey=""
plus survey calls commented out in the NSIS tree (no Mozilla
qsurvey page, nothing opens on uninstall). Search engines:
policy Add now carries each engine's original favicon as a local
data-URI IconURL (hash-verified against engine-logos/ in
stage-package verify) and RemoveAll=true -- duplicates were the
policy Add set listing beside stock built-ins of the same name.
