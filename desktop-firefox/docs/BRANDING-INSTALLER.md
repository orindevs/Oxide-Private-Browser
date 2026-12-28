# Oxide Desktop — branding, version, installer prep (0.1.0 Beta)

Status 2026-12-27: prep only. **No compile, signing, or publish has
happened.** Windows first, Linux next. First release is **0.1.0 Beta**
(Qasim, 2026-12-27) — not 1.0.0.

## Version scheme (locked for first release)

| Surface | Value |
|---|---|
| Display version (About, installer, release title) | `0.1.0 Beta` |
| Machine version (`oxide.desktop.version`, manifest) | `0.1.0` |
| Display label pref (`oxide.desktop.versionLabel`) | `0.1.0 Beta` |
| Update channel (`oxide.update.channel`, manifest) | `beta` |
| GitHub tag | `desktop-v0.1.0`, marked **prerelease** |
| Installer file | `oxide-desktop-0.1.0-beta-win64.exe` |
| Engine shown separately in About | Firefox ESR `153.9.x` |

Rules: machine version/tag stay plain `X.Y.Z` — the updater picker
(`desktopTagVersion`, `parseVersion` in `oxide-native.js`) rejects
suffixes, so `desktop-v0.1.0-beta` would never be offered as an
update. "Beta" lives in the label, the beta channel, and the GitHub
prerelease flag (beta channel accepts prereleases; stable does not).
`apply-branding.sh` defaults `OXIDE_DESKTOP_VERSION=0.1.0`;
`oxide_update.py` defaults `--channel beta`. Later releases bump
`X.Y.Z`; dropping "Beta" = label without suffix + `stable` channel +
non-prerelease tag, a Qasim decision at that time.

**Unverified on a real build:** Windows exe version resource and
uninstall `DisplayVersion` may still show the engine version
(`153.9.x`) because upstream derives them from `MOZ_APP_VERSION`.
On the Windows build machine, check `oxide.exe` Properties →
Details and Apps & Features; if they show 153.9/Mozilla, patch the
version-resource/installer defines there so users see
`0.1.0 Beta` / Orin Developers, with the engine version only in
About. Do not add an `AppVersion` define to `branding.nsi` blindly
(upstream may define its own — duplicate-define build failure).

## Identity (ready in source)

- App name **Oxide** (`MOZ_APP_DISPLAYNAME`, brand strings),
  full name **Oxide Browser**, binary `oxide.exe` / `oxide`.
- Publisher **Orin Developers** (`CompanyName` in `branding.nsi`,
  vendor strings in `brand.ftl/.properties/.dtd`). Note
  `MOZ_APP_VENDOR=Orin` (confvars, set by `apply-branding.sh`) —
  profile path will be `%APPDATA%\Orin\Oxide`; publisher display
  stays Orin Developers. Changing vendor later orphans profiles.
- Bundle/distribution id `com.oxide.orin`; permanent app-id
  `{2eab4f4e-9cef-49b1-a8b8-fa61abeffa93}` — never change after ship.
- Support/release URLs point at
  `github.com/orindevs/Oxide-Private-Browser`; trademark disclaimer
  (not affiliated with Mozilla) in all three brand files.
- Remaining Firefox/Mozilla strings in the overlay are only
  comments, the MPL header, `FirefoxBranding()` (upstream function
  name), legacy filenames (`firefox.ico`, `firefox-wordmark.svg`,
  `firefox.VisualElementsManifest.xml` — chrome/installer reference
  them by name; contents are Oxide), and the trademark disclaimer.
  Full-package grep checklist: `build/README.md`.

## Icons (regenerated 2026-12-27, visually checked)

Source: real two-arc mark (`home/oxide-logo.svg`, identical to
Android `ic_oxide_logo.svg`; #FF6B2B/#E04F16, stroke 24/200).
`build/generate-icons.py` now rasterises the exact stroked-arc
geometry at 8× (previous version approximated with guessed
`ImageDraw.arc` angles and produced a narrower, shifted mark).
Contact sheet: `docs/branding-icons-contact.png` (looked at:
crisp at 16/24/32 on light, correct arcs at 256, variants distinct).

- `default16/22/24/32/48/64/128/256/512.png`, `mozicon128.png`,
  `about-logo.png`, `content/about-logo.png/.svg` — transparent mark.
- `firefox.ico` (app), `newwindow.ico` (+ badge),
  `private_browsing.ico` (mark on charcoal tile),
  `document.ico` / `document_pdf.ico` (page + mark; PDF ember band)
  — each a real multi-size ICO: 16/24/32/48/64/128/256, each frame
  rendered at its own size. Previously all five were byte-identical.
- `VisualElements_70/150.png` Start tiles (charcoal),
  `privatebrowsing_150.png` private tile.
- Wordmark: real Android lockup with outlined text
  (`build/branding-src/logo_lockup_on_dark.svg`, copied from Android
  brand assets) → `content/about-wordmark.svg` +
  `content/firefox-wordmark.svg`. Previously generic sans-serif
  `<text>`. Light variant kept in `branding-src/` for light surfaces.
- **Qasim visual approval owed:** private/document/PDF/newwindow
  variant designs, and whether the app icon should stay transparent
  arcs (current, matches Android mark) vs a charcoal/ember tile.
- Not yet: macOS `.icns` (mac later), Linux hicolor/AppStream set
  (`default512.png` is the master when that slice starts).

## Installer decision: NSIS now, MSI no, MSIX later maybe

- **NSIS (chosen):** upstream Firefox Windows installer; branded via
  `build/branding/oxide/branding.nsi` + `firefox.ico`; supports
  per-user/per-machine, custom fragments (Tor:
  `build/windows/tor/installer-tor.nsh`), shortcuts, registry,
  uninstaller. Build route: native Windows (VS + SDK +
  MozillaBuild), `mach package` + installer target — see
  `build/README.md`. No standalone installer script lives in this
  repo; upstream `browser/installer/windows/nsis/` is the script,
  which is why several items below are verify-on-machine.
- **MSI:** not upstream-supported; would mean maintaining a parallel
  WiX installer + upgrade logic. Rejected for 0.1.0 Beta.
- **MSIX/Store:** possible later channel (Store signing), but
  sandboxing complicates Tor native messaging, profile location,
  and default-browser registration. Not for first beta.
- Stub/online installer: no — full offline installer only (no
  Mozilla download endpoints, works offline, hash-pinnable by the
  signed update manifest).

### Installer must do (verify each on the Windows build)

1. Install to `%ProgramFiles%\Oxide` (per-machine, admin) or
   `%LOCALAPPDATA%\Oxide` (per-user, no admin) — upstream choice UI;
   record which default ships. No maintenance service
   (`--disable-maintenance-service`), no default-browser agent.
2. Shortcuts: Start Menu **Oxide** + **Oxide Private Browsing**
   (`-private-window`, `private_browsing.ico`); Desktop shortcut
   only if user opts in (Qasim confirm default); taskbar pin offered
   by Windows, never forced. Jump-list tasks (New window / Private
   window) if upstream registers them — check they say Oxide.
3. File associations + default browser: register Capabilities
   (`StartMenuInternet\Oxide`, `RegisteredApplications`), ProgIDs
   for `http`/`https`/`.htm`/`.html` (and `.pdf` only if Qasim
   wants Oxide as PDF handler — decision owed), open commands
   `oxide.exe -osint -url "%1"`, `DefaultIcon` = `firefox.ico` /
   `document.ico` / `document_pdf.ico` as appropriate. Installer
   must **not** silently set default browser (Windows 10/11 require
   user choice via Settings; `browser.shell.checkDefaultBrowser`
   is off — Settings → "Make default" deep-link is the route,
   verify it opens the Windows default-apps page for Oxide).
4. Native-messaging hosts: Tor (`installer-tor.nsh`, HKLM vs HKCU
   must match per-machine/per-user choice — fragment currently
   HKLM) and vault helper when it lands; manifests written with the
   real install path.
5. Uninstall entry: **Oxide**, publisher **Orin Developers**,
   version **0.1.0 Beta**, icon, help/update URLs (above).
   Uninstaller: close Oxide first (`ProfileCleanupPrompt`), remove
   program files, shortcuts, registry/capabilities, native-host
   registrations; stop bundled Tor; **keep profile by default**,
   offer explicit "remove my Oxide data" checkbox (profile, Tor
   state, vault blobs/credentials) — never delete silently.
   If Oxide was default browser, Windows falls back; do not
   reassign defaults ourselves.
6. Upgrade in place over a previous Oxide (same app-id/profile);
   downgrade warning if profile is newer. Silent flags documented
   for testers (`/S`, `/D=` if upstream supports — verify).
7. Bundle: `distribution/policies.json`, distribution XPIs,
   autoconfig files, Tor bundle + embeddable Python decision
   (`build/patches/tor-live.md`) — packaging list in
   `build/README.md`; verify each lands in the final installer,
   not just the package dir.

## Signing / SmartScreen (decided 2026-12-27, docs/SIGNING-PLAN.md)

Qasim accepted the recommendation: **0.1.0 Beta ships unsigned**
for direct GitHub download (SmartScreen "unknown publisher"
warning — release notes must say so plainly, SHA-256 published,
More info -> Run anyway), **Microsoft Store MSIX free** as the
later/parallel signed channel, **Certum OV (~EUR 209/yr) only if
direct downloads grow**. No EV, no Azure (US/Canada individuals).
Ed25519 updater keypair generated 2026-12-27, public key baked
into branding prefs, private key outside this repo (chmod 600,
Qasim backup/custody owed — UPDATER-KEY-CEREMONY.md). AMO keys
still owed if extension signing goes that route. **No private
keys/certs are in this repo and none should ever be committed.**

## Ready vs owed

Ready (source, this repo): identity/brand strings, exact-geometry
icon set + ICOs + tiles + real wordmark, version 0.1.0 Beta wiring
(prefs, apply script, About label, beta channel, manifest default),
NSIS branding defines, Tor installer fragment, updater tooling.

Owed — Qasim: variant-icon + app-icon-tile approval; Desktop
shortcut default; PDF association yes/no; signing route + identity/
private-key backup/custody; Store account/MSIX; AMO keys (if that route).

Owed — Windows build machine: compile + NSIS installer build;
verify branding.nsi define names against ESR 153.9 tree; exe
version resource / DisplayVersion = 0.1.0 Beta; shortcuts,
associations, default-browser flow, uninstall (keep-data and
remove-data), upgrade-in-place, SmartScreen behaviour; full
`build/README.md` branding checklist on the built package.

## Per-user installer implemented (2026-12-27)
`build/patch-installer.py` (run by `build/apply-branding.sh`) patches the
ESR installer tree: 7z stub `Title="Oxide Browser Setup"`, NSIS
FileDescription/ProductName/InternalName `Oxide Browser Setup`,
CompanyName `Orin Developers`, OriginalFilename
`oxide-desktop-0.1.0-beta-win64.exe`, Oxide `firefox.ico` for
MUI_ICON/MUI_UNICON, obsidian NSIS background, `RequestExecutionLevel
user`, `NONADMIN_ELEVATE`/elevate removed (no UAC), install dir
`$LOCALAPPDATA\Programs\Oxide`, registry writes HKCU (reads keep HKLM so
old per-machine installs are detected). Post-build, packaging must run
`build/windows/pullback-0.1.0-beta/fixver.py <installer.exe>
build/branding/oxide/firefox.ico` to stamp version strings + replace the
SFX icon frames; it fails loudly if no icon frame can be replaced.
The installer is UNSIGNED: SmartScreen shows "Unknown publisher" — that
is honest and must be stated wherever the download is offered.
Native-messaging hosts register HKCU to match: Tor
(`installer-tor.nsh`) and Vault (`build/windows/vault-keychain/
installer-vault.nsh`, host `.py` + `.bat` launcher installed to
`$INSTDIR\vault`, optional staged embeddable Python). Desktop vault
unlock remains master-password only; no Windows Hello claim.
Not yet proven on a real Windows machine / real SFX exe — next step.
