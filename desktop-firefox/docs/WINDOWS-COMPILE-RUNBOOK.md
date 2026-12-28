# Oxide Desktop 0.1.0 Beta — Windows compile + packaging runbook

Date: 2026-12-27. Audit of `build/README.md`, `build/mozconfig.windows`,
`docs/PRE-COMPILE-CHECKLIST.md`, `docs/BRANDING-INSTALLER.md`,
`docs/SIGNING-PLAN.md`, `docs/TOR-WINDOWS-BUNDLE.md`,
`docs/EXTENSION-SIGNING.md` against upstream Firefox installer/MSIX docs.
**No compile, signing, or publish has happened.** Route: native Windows
only (Route A). Linux cross-compile stays blocked on `Cannot find fxc`
and needs Qasim's explicit go-ahead to revive (Wine + SDK NuGet).

## Audit verdict — read before renting a machine

The mozconfig and branding overlay are sound, but **three packaging gaps
mean a compile today would produce a branded Firefox shell, not yet a
complete Oxide installer.** Fix/verify these first, on the source tree,
before paying for build hours:

1. **`mach package` already builds the NSIS installer.** Upstream:
   on Windows, `./mach package` creates the zip package *and* the full
   NSIS installer in `$OBJDIR/dist` (stub installer only if
   `MOZ_STUB_INSTALLER=1` / official channel — we never set it).
   `build/README.md` says copy distribution/autoconfig/profile pieces
   *after* `mach package` — that is too late: the `.exe` would not
   contain them. There is no separate "installer target" step.
2. **No fork packaging patches exist yet.** `build/patches/` holds only
   `.md` plans. `apply-branding.sh` overlays branding, patches
   `browser/confvars.sh`, and stages `distribution/` in the *source
   root* — whether upstream packaging picks that up is unverified.
   Unknown files dropped into `dist/bin` are **not** guaranteed into
   the zip/installer; `browser/installer/package-manifest.in` decides.
   Before the release build, on the ESR tree:
   - grep `package-manifest.in` for `distribution`, `defaults/pref`,
     `defaults/profile`; add entries (fork patch) for everything Oxide
     ships: `distribution/policies.json`,
     `distribution/extensions/*.xpi` (17 slices), `oxide.cfg` +
     `oxide-native.js` + `oxide-onboarding.js` + `fonts/` +
     `wallpapers/` beside `oxide.exe`, `defaults/pref/autoconfig.js`,
     and the profile template (`profile/user.js`, `profile/chrome/` →
     `defaults/profile/` or first-run code).
   - Tor is installer-side, not package-side: patch upstream
     `browser/installer/windows/nsis/installer.nsi` to `!include`
     `installer-tor.nsh` and call `OxideTorInstall` /
     `OxideTorUninstall`, with HKCU variant for per-user installs
     (fragment is HKLM-only today). Same for the vault native host
     when it lands.
   - Prove it on the *installer*, not the package dir: install on a
     clean VM/PC and check every file above exists under the install
     dir. A file present in `obj-*/dist/` but absent after install is
     a packaging bug, full stop.
3. **Unsigned-XPI prefs live only in `profile/user.js`**
   (`xpinstall.signatures.required=false`,
   `extensions.autoDisableScopes=0`, `extensions.enabledScopes=15`).
   If the profile template doesn't ship (gap 2), the 17 unsigned
   slices won't activate on a fresh profile. Bake these into
   `build/branding/oxide/pref/firefox-branding.js` (the
   `make-distribution.py` snippet `oxide-signing-prefs.js` is the
   source) so they hold even in a bare package, and fresh-profile
   verify every slice is *active*, not merely installed.

Smaller mozconfig fixes to make in `build/mozconfig.windows` before
the build (verify each flag exists in ESR 153.9 via
`./mach configure -- --help` on the tree; do not carry dead flags):

- **Add `ac_add_options --with-redist`** — upstream installer docs:
  required if you intend to distribute the build to others (bundles
  the MSVC redistributables). Missing today.
- **Add `ac_add_options --disable-default-browser-agent`** — docs
  promise "no default-browser agent" but nothing disables it;
  `--disable-maintenance-service` alone may not cover it.
- **Cap parallelism.** `MOZ_MAKE_FLAGS="-j$(nproc)"` overrides mach's
  RAM-aware job count; the final link is the usual OOM. On <32 GB RAM
  use `-j8` or drop the line and let mach decide. Keep `AUTOCLOBBER=1`
  knowing any mozconfig change = full rebuild.
- **sccache for the biweekly ESR cadence:** after bootstrap installs
  it, `ac_add_options --with-ccache=sccache`. First build is cold
  either way; rebuilds on the same machine get much cheaper. Do not
  add before bootstrap proves the binary exists.
- Keep: `--enable-eme=widevine` (test, see §6 — not a promise),
  accessibility enabled (native SDK gives MIDL; never copy the Linux
  cross-compile `--disable-accessibility`), `--disable-updater`,
  `--disable-crashreporter`, `--disable-maintenance-service`,
  telemetry/crashreporter exports off. No `MOZ_STUB_INSTALLER`, no
  official-branding flags, no Mozilla endpoints anywhere.

## 1. Machine

- Windows 10/11 x64, admin rights, short path with no spaces
  (e.g. `C:\oxide\`), SSH-key/RDP access re-shared securely by Qasim;
  never pass chat-shared passwords to helpers; rotate old ones.
- Visual Studio 2022, "Desktop development with C++" workload +
  Windows SDK (provides `fxc.exe`, MIDL, `makeappx.exe`, `signtool`).
- MozillaBuild (provides the bash shell mach expects; all commands
  below run inside it unless marked PowerShell).
- Disk: **≥100 GB free** if VS/SDK not yet installed (VS+SDK
  30–50 GB, source ~5–10 GB unpacked, objdir tens of GB, sccache,
  artifacts). 60 GB can work with VS preinstalled; verify first.
- RAM/cores: 16 cores / 32–64 GB is the comfortable class (Linux
  reference: 16 vCPU / 55 GiB, 61 min build). 8 cores / 16 GB will
  build but slower with link-OOM risk — cap `-j` (above).

Expected time (estimates; Windows build unmeasured):
first-time setup VS+SDK+MozillaBuild+bootstrap **2–4 h** (mostly
downloads); `./mach build` **~1–2 h** on 16-core/32 GB+, **2–4 h** on
8-core/16 GB; `./mach package` **2–10 min**; MSIX repackage **minutes**
once the zip exists. ESR point-release rebuilds ~1.1 h machine time
plus re-apply branding + checklist; stop the machine when idle.

## 2. Source (verify, then brand)

```powershell
# PowerShell: download + verify against Mozilla's published sums.
# Tarball ~805 MB. Verify SHA-256 against the SHA256SUMS file in the
# same archive directory, not against this runbook.
Invoke-WebRequest https://archive.mozilla.org/pub/firefox/releases/153.9.0esr/source/firefox-153.9.0esr.source.tar.xz -OutFile C:\oxide\firefox-153.9.0esr.source.tar.xz
Get-FileHash C:\oxide\firefox-153.9.0esr.source.tar.xz -Algorithm SHA256
```

```sh
# MozillaBuild shell. Extract to C:\oxide\src (tarball root is
# firefox-153.9.0/; rename or cd accordingly), then:
cat /c/oxide/src/browser/config/version.txt        # must say 153.9.x
cd /path/to/oxide-firefox
./build/apply-branding.sh /c/oxide/src             # refuses non-153.9
cp build/mozconfig.windows /c/oxide/src/.mozconfig
python3 build/windows/signing/verify-xpis.py dist  # 17 XPIs, unsigned, ids match
python3 build/windows/signing/make-distribution.py --out /c/oxide/staging
```

Then apply the §Audit packaging patches (package-manifest entries,
installer.nsi Tor include, branding-prefs XPI snippet) and fetch Tor
(§5) **before** `mach package`. Keep the pristine tarball + this repo
together; every ESR point release is re-apply + rebuild.

## 3. Bootstrap, build, package (exact commands)

```sh
cd /c/oxide/src
./mach bootstrap --application-choice browser   # NOT artifact mode:
                                                # branded fork needs a
                                                # full C++/Rust build
./mach configure -- --help | grep -E 'redist|default-browser-agent|eme'
./mach build                                    # uninstaller lands in
                                                # obj-oxide-windows/dist/bin/uninstall/
./mach package                                  # zip + full NSIS installer
                                                # in obj-oxide-windows/dist/
ls obj-oxide-windows/dist/
```

Expected outputs (names derive from branding/version; record actuals):
a `*.win64.zip` package and a `*.installer.exe`. Rename the installer
to the locked release name and hash it:

```powershell
Rename-Item <actual>.installer.exe oxide-desktop-0.1.0-beta-win64.exe
Get-FileHash .\oxide-desktop-0.1.0-beta-win64.exe -Algorithm SHA256
# Unsigned by decision (SIGNING-PLAN.md): expect SmartScreen
# "unknown publisher". Publish SHA-256 in release notes AND in the
# Ed25519-signed oxide-update.json; never promise warning-free.
.\build\windows\updater\verify-installer.ps1 .\oxide-desktop-0.1.0-beta-win64.exe
```

Post-build identity checks (BRANDING-INSTALLER.md): `oxide.exe`
Properties → Details and Apps & Features must show **0.1.0 Beta /
Orin Developers**, not 153.9/Mozilla — if they show the engine
version, patch the version-resource/installer defines on this machine
(do not blindly add an `AppVersion` define to `branding.nsi`;
duplicate-define failure). Profile path `%APPDATA%\Orin\Oxide`;
app-id `{2eab4f4e-9cef-49b1-a8b8-fa61abeffa93}` permanent.
Run the full branding grep checklist in `build/README.md` on the
*installed* package (omni.ja + installer resources: Firefox/Mozilla/
Pocket/mozilla.org survivors only where expected).

## 4. MSIX prep (later/parallel Store channel — not 0.1.0 direct)

Upstream repackaging exists; do not hand-roll a manifest. From the
zip produced by `mach package` (which must already contain the Oxide
distribution/autoconfig files — gap 2 applies equally):

```sh
cd /c/oxide/src
./mach repackage msix --help    # confirm flag names on ESR 153.9 first
./mach repackage msix \
  --input obj-oxide-windows/dist/<actual>.win64.zip \
  --channel unofficial \
  --arch x86_64 \
  --vendor Orin \
  --identity-name Oxide \
  --publisher "CN=<Store publisher id>" \
  --publisher-display-name "Orin Developers" \
  --output /c/oxide/oxide-desktop-0.1.0-beta-win64.msix \
  --verbose
```

Blockers/decisions before any Store submission: Store developer
account + identity reservation (the `--publisher` CN comes from
Partner Center; a self-signed test MSIX needs a matching test cert
and is **not** submittable), listing/screenshots/privacy policy,
browser-policy review (default-browser registration under MSIX
sandboxing, Tor native messaging + helper process, profile location
virtualisation, extension rules), GitHub in-app installer download
must stay off in Store packaging, side-by-side test vs the NSIS
install (profile/install dirs must not fight). Microsoft re-signs
Store MSIX (no SmartScreen warning for Store installs); the direct
GitHub `.exe` stays unsigned per the 2026-12-27 decision. Certum OV
(~EUR 209/yr) only if direct downloads grow.

## 5. Tor bundle (before packaging the installer)

```powershell
cd build\windows\tor
.\Fetch-TorExpertBundle.ps1 -Version 16.0.4 -DryRun
# Import Tor Browser signing key first, fingerprint checked on
# torproject.org; re-check for a newer stable at fetch time.
.\Fetch-TorExpertBundle.ps1 -Version 16.0.4 -RequireGpg -RequireAuthenticode
```

Pinned candidate 16.0.4 (tor 0.4.9.18); Windows bundle SHA-256
`a604c095282582fb7a466a47c945715f0ea148cbe8bbfe71a070970c702dbbd9`
per the signed sums. Still owed: embeddable-Python vs compiled-host
decision (never rely on user Python), HKCU per-user registration,
bridges UI, WebRTC-in-Tor decision from Qasim (global
`media.peerconnection.enabled=false` vs fork patch — until decided,
do not claim "WebRTC off in Tor"). `tor.exe` keeps Tor Project
Authenticode; never strip/re-sign. If Tor isn't ready, ship 0.1.0
Beta with Tor honestly marked not-yet-available — never a toggle
that silently routes clearnet.

## 6. Tor / Widevine / media test checklist (Qasim's PC is the verdict)

Install the actual `oxide-desktop-0.1.0-beta-win64.exe` (SmartScreen
behaviour recorded), fresh profile, then:

Tor (full list: `build/patches/tor-live.md`):
- [ ] Connect: bootstrap % climbs to 100, "circuit ready"; before
      100 Tor tabs show blocked page, subresources cancelled, nothing
      loads direct (fail-closed at every stage).
- [ ] check.torproject.org says Tor; exit IP ≠ real IP; DNS leak
      test shows Tor exits only; WebRTC leak test result recorded
      against the §5 decision; known `.onion` loads in Tor tab and
      is blocked/redirected in a normal tab.
- [ ] Disconnect mid-session → Tor tabs block. New identity → exit
      IP changes. Kill `tor.exe` in Task Manager → error/blocked,
      no direct loads. Close Oxide → no `tor.exe` left.
- [ ] Port 9050 already taken (Tor Browser running) → plain-language
      refusal + manual-mode offer (labelled unverified).
- [ ] Antivirus/SmartScreen behaviour for `tor.exe`, `lyrebird.exe`,
      helper launcher noted. Uninstall stops Tor, removes native-host
      registration, keeps profile/Tor state unless remove-data chosen.

Widevine / DRM (expect possible refusal — branded forks commonly
fail Google CDM licensing/attestation on Windows; a setting cannot
fix a missing licence):
- [ ] `about:addons` → Plugins: Widevine CDM present, version noted,
      not disabled; `media.eme.enabled` + `media.gmp-widevinecdm.enabled`
      true; DRM prompt flow on first protected site works.
- [ ] Netflix (real account, normal window — not Private) actually
      plays; record resolution and any error code verbatim. Also one
      more service (Disney+/Prime/Spotify web) if available.
- [ ] If refused: record exact failure, do not claim Netflix/DRM in
      release notes or Store listing, tell users the honest route
      (another browser / Store app) until a licence exists. Never
      bundle a CDM binary copied from Chrome/Firefox.

Media (non-DRM):
- [ ] YouTube playback incl. AV1/VP9/H.264, hardware-acceleration
      on/off, fullscreen, PiP/background audio behaviour, media keys.
- [ ] H.264/AAC/MP3 test files + a local MP4; `about:support` codec
      section sane; no missing-codec prompts pointing at Mozilla.
- [ ] WebRTC call in a normal tab (per §5 decision), camera/mic
      permission prompts say Oxide; screen-share picker works.
- [ ] PDF viewing, downloads (real file, progress, open folder),
      Shield actually blocking on a test page, DuckDuckGo default
      search, translate Google-default-ON never in Private/Tor.
- [ ] Performance sanity vs stock ESR/Chrome on same PC: cold start,
      heavy sites, many tabs; RAM/CPU noted, not guessed.
- [ ] Screenshots of every surface reviewed by Muse before sending
      to Qasim (overlap, cropping, icons, popup spacing); real
      Windows build only, no fake data.

## Blockers summary

- **Machine:** heavy VPS deleted + RDP off (2026-12-26); new Windows
  machine + secure access re-share + password rotation owed (Qasim).
- **Packaging patches (gap 2/3)** must land before the release
  compile or the installer ships without slices/autoconfig/Tor.
- **Decisions owed (Qasim):** WebRTC-in-Tor, embeddable Python vs
  compiled host, Desktop-shortcut default, PDF association,
  variant-icon approval, Ed25519 private-key backup/custody,
  profile-encryption v1 stance, Store account/MSIX timing.
- **Unproven until real PC:** Widevine licence, live Tor bootstrap,
  SmartScreen/AV behaviour, exe version resource, default-browser
  flow, Spaces shortcut, media metadata.
- Licence MITNC-1.0 legal text still missing before publishing;
  MPL-2.0 source offer must accompany shipped binaries.
