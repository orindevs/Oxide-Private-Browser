# Oxide Desktop — Pre-Compile Checklist (Windows v1)

Date: 2026-12-27. No compile started. Known blocker: Windows
cross-compile on the heavy Linux VPS stopped at configure —
`Cannot find fxc` (DirectX shader compiler). Linux ESR build is
proven (153.9.0esr, 61 min build / ~63 min total, 16 vCPU/55 GiB).

## 1. Compile route — decision needed

### Route A: native Windows build (RECOMMENDED)

Build on a Windows machine (Qasim's RDP/VPS or a rented Windows VPS)
with Visual Studio 2022 + Windows SDK installed natively.

- `fxc.exe` and the full MSVC/SDK/ATL toolchain are present and
  supported — this is Mozilla's own Windows build path.
- Installer (NSIS), signing, SmartScreen behaviour, Widevine CDM,
  DPAPI/Hello stubs, and default-browser registration can all be
  tested on the same class of machine users run.
- Cost: Windows VPS/RDP time; first build setup (VS + SDK + Mozilla
  build deps) is a few hours of setup, then ~1–2 h per build
  (estimate — Windows build time unmeasured).
- Needs: admin rights on that machine, ~100 GB free disk (source +
  objdir + artifacts; verify before starting), SSH/RDP access via
  key where possible, no chat-shared passwords passed to helpers.

### Route B: Wine + `fxc.exe` on the Linux VPS

Extract `fxc.exe` from the Microsoft.Windows.SDK.CPP NuGet package
and run it under Wine so the Linux cross-compile can proceed.

- Keeps everything on the already-proven Linux VPS; no Windows
  machine needed for the compile itself.
- Risks: that download previously failed an execution-risk check
  and was **not** extracted/run — needs Qasim's explicit approval
  to proceed this way. Wine-shimmed shader compilation is fragile,
  may break on ESR updates, and shader output correctness would
  need visual verification on a real Windows PC anyway. Licensing
  of redistributing/using SDK binaries outside Windows should be
  checked, not assumed.
- Even if it compiles, a real Windows PC test is still mandatory
  before calling anything done — Route B saves a machine, not the
  test.

### Not recommended

- GitHub Actions / free CI Windows runners: Firefox-scale builds
  exceed typical time/disk limits and signing secrets would live
  in CI. Revisit only for small checks, not release builds.

**Recommendation: Route A.** Route B only if no Windows machine is
available and Qasim approves the Wine/`fxc` approach explicitly.

## 2. Machine & cost decisions (Qasim)

- [ ] Compile route A or B (above).
- [x] Heavy hourly Vultr VPS deleted by Qasim 2026-12-26 (RDP
      also switched off) — a new machine is needed to compile.
- [ ] Which Windows machine for Route A (existing RDP/VPS vs new
      rental), its disk/RAM, and how long it stays up.
- [ ] Rotate any passwords previously shared in chat for VPS/RDP;
      SSH-key-only access from here on.
- [ ] Signing route (see §3) — affects installer work before compile.
- [ ] Profile-encryption stance for v1 (`PROFILE-ENCRYPTION-DECISION.md`):
      stock profile + honest copy (recommended) vs hold for SQLCipher.

## 3. Signing, distribution & platform blockers

- [ ] **Code signing**: unsigned installer = SmartScreen warning on
      every install. Options from PLAN.md: Microsoft Store MSIX
      (free signing, Store rules/review), SignPath (OSS), Certum
      (paid cert). Decide before building the installer; do not
      promise users a warning-free install until signed.
- [ ] **Extension signing**: 17 Oxide slices are unsigned XPIs —
      installable on ESR with the unsigned-extension pref, not on
      release Firefox. Branded build must either keep that pref
      (fork decision) or get AMO signing. Decide + document; uBlock
      Origin bundling follows the same route.
- [ ] **Updater**: Firefox updater stays `--disable-updater`;
      Oxide GitHub detection (`desktop-vX.Y.Z`, beta prereleases,
      launch + hourly) is connected, in-app download needs the
      Ed25519 signed manifest (key generated + public key baked
      2026-12-27, UPDATER-KEY-CEREMONY.md; Qasim backup/custody
      owed). Never promise auto-install.
- [ ] **Widevine/Netflix**: branded forks commonly fail Widevine
      CDM licensing/attestation. Test on first Windows build;
      until proven, do not claim Netflix/DRM playback.
- [ ] **Tor**: host design is fail-closed; Expert Bundle fetch/
      verify + installer fragment prepped (TOR-WINDOWS-BUNDLE.md,
      candidate 16.0.4) but no binary bundled or live-tested yet.
      Fetch + live-test on Windows, or ship 0.1.0 Beta with Tor
      honestly marked not-yet-available. Never ship a Tor toggle
      that silently routes clearnet.
- [ ] **AutoConfig delivery**: native panel/onboarding/URL sheets
      ride AutoConfig in the stock build — confirm the branded
      build carries it (or move to proper fork patches) so v1
      doesn't lose the native surfaces.
- [ ] Branding patches ready before compile: `browser/branding/oxide/`,
      `--with-branding`, app name/basename, Oxide icon set (real
      Android app icon), no Firefox/Mozilla strings, Pocket/AI/
      Sync-account/Firefox View removed, `oxide://` display layer.
- [x] Version locked: **0.1.0 Beta** (`desktop-v0.1.0`
      prerelease, `oxide-desktop-0.1.0-beta-win64.exe` —
      BRANDING-INSTALLER.md). Release notes still to draft;
      no fake data in any
      screenshot; screenshots from the real Windows build only.

## 4. Source-freeze checks before compile

- [ ] Settings/menus final per Qasim 2026-12-26 direction (flat
      surfaces, drill-in categories, compact main menu) — compile
      once on the approved UI, not before.
- [ ] Encryption must-fixes from the decision doc §"Option A"
      (duplicate-store consolidation, Burn coverage, KDF floor,
      stale DPAPI docs) — or explicitly defer with honest copy.
- [ ] Full test suite green on Linux build; settings tests pass.
- [x] `profile/user.js` reviewed: telemetry/studies/Pocket/AI off,
      Safe Browsing hash lookups disclosed (they remain in stock ESR).
      (Security audit 2026-12-27: reviewed; hardening defaults also
      added to branding prefs for existing profiles.)
- [x] No secrets/keys in tree; signing material stays off build
      machines except at signing time, deleted after.
      (Security audit 2026-12-27: grep found no private keys/tokens;
      build-xpis.py now refuses secret-like files and symlinks.)

## 5. PC test checklist (Qasim's PC is the verdict)

Install & first run:
- [ ] Installer runs; SmartScreen behaviour matches signing decision;
      install location, Start-menu/desktop shortcuts, Oxide icon.
- [ ] First launch: onboarding, Home shows only "Shield on", no
      Firefox/Mozilla branding anywhere (menus, About, dialogs,
      default-browser prompt wording).
- [ ] Set as default browser works; links from other apps open in Oxide.
- [ ] Uninstall leaves no broken default-browser state; profile
      retention/removal behaves as labelled.

Core browsing:
- [ ] Tabs: open/close/reorder, groups, sleeping tabs, restore after
      crash and after normal restart; Private and Tor windows
      (Tor only if bundled — verify exit IP actually changes).
- [ ] URL bar: search (DuckDuckGo default, no Brave), Shield icon
      states, green-lock/site sheet, reader, translate (Google
      default ON, never in Private/Tor).
- [ ] Shield: uBlock actually blocking (test page), exceptions
      persist, fingerprint Balanced/Maximum/Custom, letterboxing.
- [ ] Downloads (real file, progress, open folder), PDF viewing,
      media playback incl. YouTube; Widevine/Netflix verdict recorded.
- [ ] Bookmarks/history/Spaces, split view on Windows, bookmarks
      bar show/hide, import from Chrome/Firefox.

Oxide features:
- [ ] Vault: create master password, save/autofill login, lock/
      unlock, auto-lock timing; Bitwarden fetch-on-tap live test.
- [ ] Burn: range burn actually removes history/session/downloads
      copies (check after restart); clear-data paths.
- [ ] Sync same-Wi-Fi with a second device (bookmarks/history/
      settings; passwords and Private/Tor never sync).
- [ ] Settings: every category + drill-in opens in-window, search
      works, toggles persist after restart; 16 languages spot-check
      incl. one RTL.
- [ ] Performance sanity vs stock ESR/Chrome on same PC: startup,
      heavy sites, many tabs; RAM/CPU noted, not guessed.

Failure honesty:
- [ ] Anything stubbed (Hello/DPAPI unlock, Tor, Widevine, updater)
      says so in UI — no dead buttons presented as working.
- [ ] Screenshots of every surface reviewed by Muse before sending
      to Qasim (overlap, cropping, icon size, popup spacing).

## 6. After v1 compiles

- [ ] Archive build + symbols; keep only latest installer locally,
      old builds to Drive archive + verify before deleting.
- [ ] On Qasim's approval: commit + push source to GitHub under
      orindevs, no Muse mention.
- [ ] ESR security-rebuild cadence scheduled (~biweekly, ~1.1 h
      machine time); stop build machines when idle.
