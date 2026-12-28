# Oxide Desktop — Full Control Audit (2026-12-27)

Every feature/tool/setting/button/toggle/menu item from onboarding to installer.
For each control: location, what click/enable/disable/select should do, actual wiring, status, evidence file:line.
Status: WORKING = wired end-to-end in current source (NOT PC-proven; Qasim PC is verdict) · PARTIAL · DEAD · UNVERIFIED (runtime/OS/external, needs PC).

## Totals — 1,193 controls
| Slice | Controls | Working | Partial | Dead | Unverified |
|---|---:|---:|---:|---:|---:|
| A Onboarding + Home | 231 | 125 | 79 | 2 | 25 |
| B Settings Shield/Sync/Appearance/Home/Search/Autofill | 248 | 109 | 78 | 4 | 57 |
| C Settings Performance/Downloads/Accessibility/System/General/Data/Tabs/Extensions/About | 196 | 132 | 16 | 5 | 43 |
| D Chrome/toolbar/menus/popups/pages/tools/shortcuts | 306 | 182 | 82 | 32 | 10 |
| E Private/Tor/Vault/Sync/Spaces/Extensions/Installer/About/Import | 212 | 147 | 36 | 13 | 16 |
| **Total** | **1,193** | **695** | **291** | **56** | **151** |

## Critical findings (fix first)
1. **Main menu dead in audited snapshot:** `clearStuckToolbarOpen` calls itself unconditionally (oxide-native.js:5288) → closeMainMenu recurses RangeError → every main-menu act() item throws (Screenshot/Print/PDF/Translate/Share/Find/DevTools/Quit/Settings/Shield). Source edited in parallel; verify fixed before rebuild.
2. **Two Settings surfaces, divergent storage:** native Settings (prefs) vs shipped extension Settings XPI (own storage, 56 shadow controls at best PARTIAL). Native overwrites shadow — explains dead buttons/accent partial/wallpaper no-apply. Retire/redirect shadow XPI; only native Settings.
3. **Sync enable bug:** Privacy Guide Sync toggle + Wi-Fi row set pref only, never `sync:setEnabled`; slice stays off, pairing throws, auto-enable won't recover.
4. **Vault unavailable:** native↔slice encrypted-storage bridge/activation failure, not missing code. `dist/vault@oxide.orin.xpi` + `dist/sync@oxide.orin.xpi` stale vs source; apply-branding won't rebuild — stale can ship silently. Vault keychain NSIS macro staged, never invoked.
5. **Installer:** Oxide logo/name fixes exist in source but in-tree packaging is bare mach build/package; nothing proves fixver/patch-installer ran on shipped exe. Unsigned ⇒ Unknown publisher honest. Tor native-host macro never invoked/staged — live Tor not reproducible from source.
6. **Import not found root cause:** Preview filters only on Bookmarks-file-exists (`c.found`); installed browser + profile without Bookmarks file → "not found". Opera GX/Beta uncovered. No main-menu import entry.
7. **Home:** photo wallpaper erased ~every 4.9s (frame script + early-return); Top Sites no native feed (fresh = empty, stale-merge in-session); duplicate right-click menus; Customize grips vanish; Shield chip click dead.
8. **Chrome:** tooltips never read XUL tooltiptext; red tab corner stale profile userChrome.css wins; Firefox Suggest = first-run user.js timing; media thumbnail single global probe overwritten by tabs; zoom % no observer; sheets 300–480px vs Brave ~320; Reader entry dead as shipped; Downloads page Cancel/Remove/Copy/Clear absent; Ctrl+Shift+\ split shortcut broken.
9. **Settings partials:** Identity/Sync/accent/Appearance/Home/wallpaper/favicon/Bitwarden/Privacy Guide/sticky/scroll fixes in current source but UNVERIFIED on PC (shipped Beta predates). Tor download guard checks selected tab not originating; download segments pref no consumer; VirusTotal key re-shown in input; About filter-update toast-only, version hard-coded; always-translate first language only.
10. **Dead by design (honest):** Sync with Oxide server Coming soon, Tor Bridges toast, Windows Hello removed, QR camera scan, Firefox/Safari direct import, password/cookie/extension import, Continue-in-background, info-only rows.

## How subagents use this file
- Each slice below is self-contained with tables. Fix DEAD first, then PARTIAL critical, then UNVERIFIED on PC.
- Line numbers pinned to snapshots noted per slice (source edited concurrently 2026-12-27); re-grep symbol before editing.
- No control is PC-proven until Qasim tests rebuilt installer on his laptop.

---


---

# Slice A audit — Onboarding + Home/New Tab + Customize/widgets/wallpaper/shortcuts/Top Sites

Date: 2026-12-27 (source snapshot ~15:34 Asia/Dubai). Audit only; no product code edited.
Scope read: `build/autoconfig/oxide-onboarding.js`, `build/autoconfig/oxide.cfg`,
`build/autoconfig/oxide-native.js` (Home/settings/context-menu parts only),
`onboarding/**`, `home/**`, `settings/settings.html|js` (Home panel),
`shield/background.js` (totals contract), `profile/user.js`, `tests/*` listed below.

**Important baseline:** the tree already contains post-0.1.0-Beta fix attempts for Qasim's
PC defects (comments literally say "Qasim PC: …" in `home/home.js:23`,
`home/home.css:369`, `oxide-onboarding.js:361,1112`; files touched 2026-12-27).
This audit therefore separates (a) defect on his PC build, (b) wiring in current
source, (c) proof. **Nothing below marked WORKING is PC-proven** — it means the
code path is traced end-to-end in this tree. His PC remains the verdict.

Status key: **WORKING** = complete code path traced in-repo. **PARTIAL** = known
gap/conflict/deferred-by-design. **DEAD** = click does nothing (or disabled).
**UNVERIFIED** = path leaves this slice (OS, network, media, another native
surface) and was not proven here. Count = distinct control instances/settings;
identical repeated rows (tiles, queue rows, jump rows) count once as a type,
distinct choices (engines, wallpapers, widget toggles) count individually.

## Counts

| Area | Units | WORKING | PARTIAL | DEAD | UNVERIFIED |
|---|---:|---:|---:|---:|---:|
| A. Native onboarding | 48 | 22 | 25 | 1 | 0 |
| B. Fallback onboarding slice | 10 | 0 | 10 | 0 | 0 |
| C. Home page | 52 | 27 | 4 | 1 | 20 |
| D. Customize panel | 45 | 34 | 11 | 0 | 0 |
| E. Settings > Home (native) + context menus | 61 | 42 | 15 | 0 | 4 |
| F. Settings slice Home panel (fallback) | 14 | 0 | 14 | 0 | 0 |
| G. Home toolbar button (slice background) | 1 | 0 | 0 | 0 | 1 |
| **Total** | **231** | **125** | **79** | **2** | **25** |

Tests run (node, this tree): `home-wiring` 50/50, `home-widgets` 15/15,
`home-android-exact` 15/15, `home-clean-default` 6/6,
`appearance-home-wallpapers` 30/30, `onboarding-finish` 8/8 — pass.
`onboarding` 33 pass/1 fail, `desktop-fixes-2026-12-27` 33/2,
`appearance-home-search-audit` 40/4 — failures include two stale pins against
current onboarding size/breakpoint (test expects `width:min(920px,96vw);
height:min(640px,100%)` and rail breakpoint 880px; source is 780×560 / 760px),
i.e. the tests lag the shrink, plus unrelated slices. `node --check` clean on
`home.js`, `oxide-onboarding.js`, `home/background.js`. These are mostly
static/DOM-stub tests; none proves the Windows PC build.

## Qasim PC defects — verdict in current source

| Defect | Current source | Status |
|---|---|---|
| Onboarding huge | Card `width:min(780px,94vw);height:min(560px,100%)`, rail 186px, root fills below nav-bar (`oxide-onboarding.js:189-207,766-779`). At 1366×768 @150% (≈910×512 CSS px) that is still ~86% of width and full height under the toolbar — smaller than before, still large; body scrolls internally. No compact/Brave-scale pass yet. | PARTIAL |
| Onboarding no animation | Keyframes now exist: card rise/fade `.first`, step slide by direction, staggered choices, progress transition (`:361-421`); `render()` sets `data-dir`/`.first` (`:1178-1224`). Killed entirely by `prefers-reduced-motion` (Windows animation-effects off lands there); Oxide's own animations pref is not consulted. | WORKING in code, UNVERIFIED on PC; PARTIAL re reduced-motion |
| Blank Home after onboarding | `finish()` removes overlay then, unless import/sync opens, calls `nat2.openHome` and verifies selected tab URL matches `/home.html`, retrying 10×900ms (`:1053-1168`); native `openHome` retries while Home slice registers and refuses stock gradient (`oxide-native.js:7760-7795`); frame-script paint is guarded to real Home DOM (`:8228ff`). If import/sync was chosen, Home is deliberately not landed on. | WORKING in code, UNVERIFIED on PC |
| Clock `--:--` | Placeholder in `home.html` (`#clock`), but `tick()` is now called before any widget wiring + 10s interval, and again at boot (`home.js:23-34,1117-1132,1438ff`). A throw in later top-level code can no longer strand it; only a home.html/home.js package mismatch or JS-off can. | WORKING in code |
| Greeting missing | Same `tick()` sets Good morning/afternoon/evening (+name pref); `applyHomePrefs` re-ticks when name arrives (`home.js:1093,1125-1129`). Name is only settable in native Settings, not Customize. `showGreeting=false` hides it by design. | WORKING/PARTIAL (name entry) |
| Widgets big | Compact PC scale from 760px: 2-column grid, column 980px, clock clamp 38–52px, tiles 60px, smaller cards (`home.css:369-421`), overriding the 680px phone column (`:51-56`) and 900px grid. Below 760 CSS px it is still the big single column. | PARTIAL (narrow/scaled windows) |
| Top Sites missing | Section always rendered; empty state text now exists (`home.js:790-863`). Data: native `homePrefs()` sends **no** `topSites` (`oxide-native.js:7822-7865`), so Home falls back to `browser.topSites.get` then history ranking, excluding shortcut hosts, max 8. Fresh profile / only-default-sites visited ⇒ honest empty box, no tiles — looks "missing". Stale-merge bug below can also freeze old list. | PARTIAL |
| Customize dead | Tune button now opens an in-page panel directly, no native round-trip needed to open (`home.js:88,1412-1424`); changes apply instantly, persist to Home storage, and sync to native prefs via `home-prefs:` action (`:1213-1223`, `oxide-native.js:8088ff` handleHomeAction). Panel-specific gaps below (photo, grips). | WORKING in code, UNVERIFIED on PC |

## A. Native onboarding (`build/autoconfig/oxide-onboarding.js`, loaded by `oxide.cfg:466-507`)

First run: `maybeShowFirstRun` after 700ms unless `oxide.onboarding.done`;
never in Private/Tor; re-run via `oxide://welcome` (`oxide.cfg:415-424`) or
resetting the pref (observer `:1388-1395`). 8 steps, progress persisted in
`oxide.onboarding.step`, resume on interrupt, re-run starts at Welcome (`:700-745`).

| Control (location) | Expected | Actual wiring | Count | Status |
|---|---|---|---:|---|
| Rail step buttons (left rail, visited steps) | Jump to that step | `data-goto` → `go()`; future/current steps are plain `<li>`, not clickable (`:1185-1198,1225-1226`) | 7 | WORKING |
| Skip setup (rail, hidden on Finish) | Skip all, land Home | `finish({skipSetup:true})`, still applies theme/shield/search defaults, never launches import/sync (`:1205,1330-1331,1053ff`) | 1 | WORKING |
| Back / Skip / Continue–Finish (actions row) | Prev / skip step / next or finish | `go(step±1)`, `next()` → `finish()` on last; Finish label becomes Open import / Open Sync setup / Get started (`:1208-1223,1169-1177,1325-1332`) | 3 | WORKING |
| Keyboard Enter/Esc/←/→ | Continue/skip/back | Root keydown, ignored while typing; Enter on a focused button is the button's own click (`:1336-1346`) | 4 | WORKING |
| Theme Light/Dark/Obsidian/System (step 2) | Apply live everywhere | `applyTheme` writes `oxide.appearance.theme`, restyles overlay + `OxideNative.appearance.apply/applyHome`; OS preselect + live OS follow until picked; unpicked finish stores `system` (`:470-513,1044-1052`) | 4 | WORKING |
| Shield Standard/Safer/Safest (step 3) | Set level + protections | `applyShieldLevel(value,true)` writes `oxide.security.level`, JS/JIT/WASM/WebGL/fonts map, tracking-protection/fingerprinting/GPC/cookie prefs (`:522-551`) | 3 | WORKING |
| Search engines ×9 (step 4) | Become address-bar + Home default | `applySearchEngine` writes `oxide.search.engine/default`, installs via `Services.search.addUserEngine` if policy missed it, `setDefault`, honest status text on failure (`:599-668,1248-1266`) | 9 | PARTIAL |
| Own SearXNG input + Use this search | Custom instance becomes default | HTTPS-only validation/normalisation, engine named `SearXNG (host)`, template pref; invalid input shows error + refocus (`:552-577,1269-1300`) | 2 | PARTIAL |
| Import sources ×9 (step 5) | Import bookmarks/history | Choice only stored (`oxide.onboarding.importChoice`); nothing imported here. Finish opens native Data & Transfer filtered to that browser / file importer (`:1261-1263,1088-1107`; `oxide-native.js:13768ff` openOnboardingImport) | 9 | PARTIAL |
| Sync Same Wi-Fi / home server / manual / Not now (step 6) | Pair devices | Choice only stored; Finish opens Sync preselected, Wi-Fi also sets `oxide.sync.enabled`; import-first leaves Sync pending (`:1264-1266,1108-1115`; `oxide-native.js:13795ff`) | 4 | PARTIAL |
| Sync Oxide server (step 6) | — | Rendered disabled, "Coming soon", `aria-pressed=false` always (`:920-924`) | 1 | DEAD |
| Make default / Already default (step 7) | Become OS default browser | `ShellService.setDefaultBrowser(true,false)`, status re-read, failure shown verbatim; OS may still demand its own tap (`:669-698,1301-1324`) | 1 | PARTIAL |

Finish also: writes homepage/startup/newtab prefs only if user hasn't set them,
sets `done`, `completedAt`, resets step (`:1070-1082`). Summary step is honest
about deferred import/sync and failed search apply (`:953-1042`).
Gaps: overlay size (above); choice click does not re-render, so Finish summary
is the first confirmation for import/sync; `finish()` is async with no
double-click guard (double Finish = double openHome/import attempt, dedupe is
only in native action handling, not here).

## B. Fallback onboarding slice (`onboarding/`) — not first-run

`onboarding/background.js` deliberately never opens the page; native overlay is
the real path. Page is reachable only as extension options/dev link. If opened:

| Control | Actual wiring | Count | Status |
|---|---|---:|---|
| Search engine select (5 engines only) | Stored + messaged to Home storage; native `oxide.search.*` prefs and address-bar default untouched (`onboarding.js:27-50`) | 1 | PARTIAL |
| Shield toggle | Messaged to Shield slice (whitelisted, `shield/background.js:76-78,290-296`); native tracking-protection prefs untouched | 1 | PARTIAL |
| Language select (16) | Stored + Home `lang/dir` only; no native language pref | 1 | PARTIAL |
| Accent swatches ×5 | Home accent hex only; `oxideSettings.customAccentHex` is hardcoded `#FF6B2B` whatever is picked (`onboarding.js:29`) | 5 | PARTIAL |
| Get started / Skip for now | Identical `finish()`: sets `oxideOnboarding.completed` (nothing native reads it — native onboarding will still show) and navigates tab to `about:newtab` (`:63-75`) | 2 | PARTIAL |

## C. Home page (`home/home.html`, `home/home.js`, `home/home.css`)

Boot: clock first, then tiles/weather/now-playing in guarded steps; prefs from
native frame-script event + extension storage, merged never replaced
(`home.js:982-1115,1438-1460`). Native re-applies prefs ~every 4.9s while Home
is selected and polls `oxideHomeAction` every 700ms
(`oxide-native.js:23179-23190,8214-8227`); actions deduped by click id
(`:8088-8100`). Home is the new-tab override (`home/manifest.json`
`chrome_url_overrides.newtab=home.html`, permissions storage/search/tabs/
topSites/history + Open-Meteo hosts).

| Control (location) | Expected | Actual wiring | Count | Status |
|---|---|---|---:|---|
| Shield chip (header) | Show Shield status / open Shield | `<span>`, text only (`Shield on/off` from prefs); no click handler. Shield card below is the button | 1 | DEAD |
| Customize tune button (header) | Open Customize | `toggleCustomizePanel()` in-page (`home.js:88,1412-1424`) | 1 | WORKING |
| Clock / Date | Real time/date, 12/24h | `tick()` + interval; format from `clockFormat` pref (`:1117-1132`) | 2 | WORKING |
| Greeting | Time-of-day + name | `tick()`; name only from native Settings `oxide.home.name`, no Customize field | 1 | PARTIAL |
| Weather pill + Weather card | Open city dialog / show weather | Both → `showWeatherDialog`; data Open-Meteo, opt-in typed city, 1h cache (`:395-503`) | 2 | UNVERIFIED |
| Weather dialog: city input, Turn off weather, Cancel | Type/remove/close | Input + remove clears stored city/cache + rerenders; Cancel/backdrop/Esc close sheet (`:414-501,243-264`) | 3 | WORKING |
| Weather dialog: Search + city results | Geocode, pick city, fetch | Open-Meteo geocoding → forecast → store; errors shown in sheet (`:431-488`) | 2 | UNVERIFIED |
| Search input | Type query/address/bang | Autofocus; placeholder fixed "Search or enter address" | 1 | WORKING |
| Search submit (arrow/Enter) | Search or navigate | Bangs, URL detection, `browser.search.search({engine})` with template fallback, new-tab pref honoured (`:1134-1186`); engine-name mismatch falls back silently | 1 | UNVERIFIED |
| Shortcut tiles ×8 defaults (YouTube/GitHub/X/Figma/Reddit/Twitch/Notion/Linear) | Open site | Plain `<a href>`, bundled icons, favicon/initial fallback (`:95-115,119-145`) | 8 | WORKING |
| Add tile | Add shortcut | `homeAction("add-shortcut")` → native `shortcutForm` (`oxide-native.js:12375ff`); when page is exactly full, Add is alone on next dot-page | 1 | UNVERIFIED |
| Page dots | Page through tiles | `tilePage` + rerender; rows×cols paging (9 cols ≥760px, else 4) (`:117-209`) | 1 | WORKING |
| Tile right-click menu: Open / Open in new tab / Remove | Open/remove | In-page menu (`home.js:210-242`); Remove → native pref rewrite + re-apply | 3 | WORKING |
| Tile menu: Open in Private/Tor Tab, Edit shortcut | Private/Tor/edit | `homeAction(shortcut-private/tor/edit:)` → native handlers (`oxide-native.js:8160ff`); **also** native context menu fires on same right-click (see E) — two menus, different items (native has no Tor) | 3 | UNVERIFIED |
| Tile drag-reorder | Reorder + persist | HTML5 drag, optimistic rerender, `shortcut-order:` → native validates exact same set or silently rejects (`home.js:146-186`; `oxide-native.js:8147ff`) | 1 | PARTIAL |
| Now Playing queue button | Toggle media queue | Shows/hides queue list (`home.js:711-713`) | 1 | WORKING |
| NP artwork / queue rows / prev / play-pause / next / seek | Control real tab media | All via `homeAction(np-*/media-tab:)` → native `controlHomeMedia`/tab switch; prev/next disabled unless engine `supportedKeys`; controls act on first media tab, queue row only switches tab (`:602-720`; `oxide-native.js:8008ff,8184ff`) | 6 | UNVERIFIED |
| Focus card click | Start/pause timer | Local storage timer, midnight handling, 30s refresh while running (`:506-592`) | 1 | PARTIAL |
| Focus goal sheet 1–5h ×5 + Cancel (right-click card) | Set daily goal | Stored `oxideFocusGoal`, rerender; right-click also triggers native Home context menu (duplicate) | 6 | WORKING |
| Privacy Shield card | Real counts, tap → Shield settings | Counts via external message to Shield slice totals (`home.js:721-744`; `shield/background.js:85,255,292-293`); tap → `open-shield` native panel. No native `shieldStats` in prefs, so message is the only source; re-asked on every prefs apply | 1 | UNVERIFIED |
| Jump back in rows | Switch to recent tab | Native-fed `jumpTabs` only (Tor-safe), max 3, honest empty state (`:747-788`) | 1 | UNVERIFIED |
| Top Sites tiles | Most-visited sites | `browser.topSites` → history fallback, shortcut hosts excluded, max 8, empty state (`:790-863`); stale-merge bug below | 1 | PARTIAL |
| Footer Private / Tor / Burn | Open Private/Tor window, Burn confirm | `homeAction(private/tor/burn)` → native `openPrivateWindow/openTorWindow/openBurnConfirm` (`home.js:89-91`; `oxide-native.js:8101ff`) | 3 | UNVERIFIED |
| Sheet backdrop click / Esc | Close sheet/menu/panel | Backdrop target check; Esc closes tile menu + sheet + Customize (`home.js:234-264`) | 1 | WORKING |

Cross-cutting Home bugs found in code:

1. **Photo wallpaper erased by periodic native apply.** Native frame script
   sets `body.backgroundImage` from `wallpaperCss`, which returns `"none"` for
   `photo` (`oxide-native.js:2104-2120,8228ff`), then dispatches prefs;
   `applyHomePrefs` early-returns on unchanged prefs key (`home.js:984`)
   without re-running `applyWallpaperPhoto` (`:972-980,1034`). So a photo
   wallpaper disappears at the next ~4.9s apply and stays gone until prefs
   change. Preset/custom-colour/image-URL wallpapers are unaffected.
2. **Stale merge.** `applyHomePrefs` merges into old `homePrefs`; native prefs
   never carry `topSites/shieldStats`, so once set they persist in-session
   forever (Top Sites never refreshes; `loadTopSites` skips the API when a
   list exists). Same for `sectionOrder:null` from native.
3. **Widget data load-once flags.** `weatherLoaded/focusLoaded`
   (`home.js:981,1097-1104`): toggling Weather/Focus off→on does not reload;
   stale weather/focus shown. Focus only self-refreshes while running.
4. **Duplicate right-click menus** on tiles and Focus card (in-page menu +
   native HTML context menu, `oxide-native.js:12936-12939,13073ff`).
5. Shortcut favicons for non-default tiles fetch `origin/favicon.ico`
   (`home.js:110-113`) — a network fetch from Home for every custom tile,
   including before the user visits the site.

## D. Customize panel (in-page, `home.js:1192-1424`, `home.css` `.customize-panel`)

Every change: instant apply + Home storage + `home-prefs:` to native allowlisted
`oxide.home.*` prefs (`oxide-native.js:8117ff`), so Settings and panel agree.

| Control | Expected | Actual wiring | Count | Status |
|---|---|---|---:|---|
| Done | Close panel | `closeCustomizePanel`, grips revert to pref (`:1243-1246,1419-1424`) | 1 | WORKING |
| Widget toggles: Shortcuts, Now Playing, Privacy Shield stats, Jump back in | Show/hide section | `saveHomePrefsChange({showX})` → section visibility + native pref (`:1192-1200,1327-1336`) | 4 | WORKING |
| Widget toggles: Weather, Focus, Top Sites | Show/hide + data | Visibility works; data load-once/stale bugs above | 3 | PARTIAL |
| Move up/down per widget ×7 | Reorder sections | `moveSection` swap + persist `section-order:`; end buttons not disabled, silent no-op (`:1224-1231,1318-1326`) | 14 | WORKING |
| Drag widget rows ×7 (+ section grips on Home) | Drag-reorder | Row drag + grip drag/keyboard arrows (`:885-954,1338-1360`); any panel change re-runs `applyHomePrefs` → `renderGrips(dragRearrange===true)` removes grips while panel still open, contradicting the hint text | 7 | PARTIAL |
| Extras toggles: Clock & date, Greeting, Search box, Shield status | Show/hide | Same save path, native BOOLS allowlist covers all four (`:1362-1380`) | 4 | WORKING |
| Wallpaper presets ×9 + None | Set wallpaper | `saveHomePrefsChange({wallpaper})`, bundled JPEGs in `home/wallpapers/`, selected ring (`:1201-1211,1382-1410`) | 10 | WORKING |
| Custom colour picker | Colour wallpaper | `input` event → `{wallpaper:"custom",customColor}` live (`:1262-1268`) | 1 | WORKING |
| Your photo file picker | Photo wallpaper | Raw `FileReader` data URL stored, no downscale/size guard/error (native Settings path downscales to 1920px JPEG); large photo can silently fail storage; then bug C1 erases it periodically (`:1269-1287`) | 1 | PARTIAL |

Missing from Customize (Settings-only): name/greeting text, clock format,
font size, shortcut rows/size, wallpaper dim/blur, layout, drag-rearrange
pref itself. Custom/photo wallpaper has no selected-state indicator in grid.

## E. Settings > Home (native, `oxide-native.js:17283-17590`) + context menus

Rows built with `toggleRow`/`selectRow` (`:5370ff,5415ff`): whole row clickable,
value re-read after save, locked prefs explained. Every Home row writes its
`oxide.home.*` pref then `homeChanged()` = `applyHomeAllTabs`, which now also
writes prefs into Home storage even with no Home tab open (`:8385ff`).

| Control | Expected | Actual wiring | Count | Status |
|---|---|---|---:|---|
| Wallpaper tiles ×9 | Set preset | Pref + apply + toast; thumbnails from Home extension files (`:17287-17325`) | 9 | WORKING |
| Custom wallpaper select (preset/photo/custom/image/none) | Switch wallpaper kind | Guards toast when no photo/image yet, but async photo check returns before repaint — select snaps back to old value while pref later changes; choosing "preset" resets to Ember, losing previous preset (`:17327-17356`) | 1 | PARTIAL |
| Custom wallpaper colour | Colour + switch to custom | `input` → pref + forces `wallpaper=custom` + apply (`:17357-17368` approx.) | 1 | WORKING |
| Toggles ×9: clock, shortcuts, search, greeting, Shield status, Now Playing, Shield stats, Jump back in, drag-rearrange | Show/hide on Home | Pref + apply; frame script hides elements, dispatch hides sections (`:17370ff`, `home.js:1004-1092`) | 9 | WORKING |
| Toggles ×3: weather, focus, Top Sites | Show/hide + data | Visibility fine; load-once/stale data bugs (C2/C3) | 3 | PARTIAL |
| Selects ×5: font size, shortcut size, clock format, wallpaper dim, wallpaper blur | Apply to Home | Prefs → `homePrefs()` → CSS vars/dataset/tick (`home.js:1040-1076`) | 5 | WORKING |
| Selects ×2: shortcut rows, Home layout | Rows / position | Rows only changes paging count, not visible height; layout left/bottom partially honoured by grid CSS (`home.css:51-53`) | 2 | PARTIAL |
| Your name input | Greeting name | `change` event only (blur/Enter), 40-char cap, pref + apply; typing alone does nothing | 1 | PARTIAL |
| Your own photo wallpaper file input | Photo wallpaper | Downscale 1920px → JPEG 0.85 → Home storage + pref + toast, error toast on failure; still erased by bug C1 | 1 | PARTIAL |
| Shortcut editor: Up/Down/Remove per tile, Reset, Name+URL+Add shortcut | Edit tile list | Single native list `oxide.home.shortcuts`, favicon chain, 16 cap, duplicate guard, toasts (`:17490-17590`) | 7 | WORKING |
| Home right-click: Add shortcut, Change wallpaper ×9, Settings | Add/wallpaper/settings | Native context model (`:1470-1482`), wallpaper submenu writes pref + apply (`:12758ff`) | 11 | WORKING |
| Home right-click: Customize Home… | Open Home settings | `contextAction` maps it to `openPanel(win,"settings")` — last-used category, not Home (`:12564-12565`); contrast `handleHomeAction` which opens category `home` (`:8111-8112`). Toolbar "Customize…" same path | 1 | PARTIAL |
| Home right-click: New tab / New Private / New Tor / Oxide Shield | Open those | Native handlers (`:12566ff`) | 4 | UNVERIFIED |
| Tile right-click (native menu) ×6: Open, new tab, Private, Edit, Remove, Copy clean link | Tile actions | Model `:1460-1469`; fires **in addition to** in-page tile menu (C4), and lacks Tor | 6 | PARTIAL |

## F. Settings slice Home panel (fallback HTML, `settings/settings.html:91-110`)

Not the primary surface (native Settings intercepts; `oxide://customize`
routes to native category `home`, `oxide-native.js:22860ff`), but reachable in
dev/fallback and its writes fight native prefs:

| Control | Actual wiring | Count | Status |
|---|---|---|---:|---|
| Shortcut Up/Down/Remove, Name, URL, Add shortcut, Reset | Own storage list + `dispatchHome({shortcuts})` to Home storage (`settings.js:616-690`); native `homePrefs().shortcuts` overwrites Home storage on next apply/restart — edits revert | 7 | PARTIAL |
| Wallpaper select (9 presets + none) | `dispatchHome({wallpaper,…})` (`settings.js:403-455`); same native overwrite, `oxide.home.wallpaper` never written | 1 | PARTIAL |
| Toggles: clock, greeting, shortcuts, Top Sites, search, drag-rearrange | Same dispatch; native prefs win on re-apply | 6 | PARTIAL |

## G. Toolbar Home button (slice background, `home/background.js:1-19`)

`browserAction.onClicked` → same-tab `home.html`, Private → `about:privatebrowsing`.
Native chrome intercepts first (`goHome`, `oxide-native.js:7795ff`), so slice
path is fallback only. Count 1, UNVERIFIED. Cross-extension receiver in same
file (`:21-67`) whitelists onboarding/settings/shield senders and validates
wallpaper/toggle/shortcut values before storing `oxideHomePrefs` — that storage
is then overwritten by native prefs (see F).

## Dead / partial list (ranked)

DEAD (2): onboarding Oxide-server sync card (disabled by design, labelled
Coming soon); Home Shield chip click (looks like a status pill, does nothing).

PARTIAL, user-visible first:
1. Photo wallpaper (Customize + Settings) erased by periodic native apply (C1);
   Customize photo also no downscale/error.
2. Top Sites: no native data feed, fresh-profile empty box, stale in-session list (C2).
3. Duplicate right-click menus on tiles/Focus, with different items (C4/E).
4. Settings-slice Home controls and fallback-onboarding choices revert under
   native prefs; fallback onboarding completion doesn't stop native onboarding (B/F).
5. Customize grips vanish after first panel change; drag rows vs switch click
   interference unverified (D).
6. Weather/Focus toggles show stale data on re-enable (C3).
7. Right-click/toolbar "Customize…" opens Settings at last category, not Home (E).
8. Onboarding still large at scaled laptop resolutions; animations absent
   under reduced-motion; import/sync/search/default are deferred or OS-dependent
   by design and only honestly labelled, not completed in onboarding (A).
9. Widgets still big below 760 CSS px; shortcut-rows/layout selects weak (C/E).
10. Name input saves on blur only; custom-wallpaper select snap-back + preset
    reset to Ember; Add tile stranded on its own dot-page when tiles fill a page.

## Suggested fix order (for coordinator; not done here)

1. C1 photo-wallpaper erase (skip frame-script background when `photo`, or
   re-apply photo on unchanged-prefs path) + Customize photo downscale/error.
2. Top Sites native feed or refresh-on-apply + drop stale merge keys.
3. Suppress one of the two tile/Focus context menus (keep Tor item).
4. Make Settings-slice/fallback writes either write native prefs or remove
   those surfaces from reachability.
5. Customize grips survive panel changes; reload weather/focus on re-enable.
6. Customize… context/toolbar → Settings category `home`.
7. Onboarding compact pass at 910×512 CSS px + screenshot proof; then PC
   verification of finish→Home, clock/greeting, Customize, Top Sites with
   real history.


---

# Audit slice B — Oxide Desktop Settings: Shield / Sync / Appearance / Home / Search / Autofill & Password

Date: 2026-12-27 · Source: `~/workspace/oxide-firefox/` (current tree, incl. same-day
2026-12-27 fix comments) · Audit only, no product edits. Static source audit; no PC run.
Qasim's PC verdict on 0.1.0 Beta overrides harness proof — where current source appears
to fix a PC defect but nothing here re-proved it on his PC, status says so.

## The one structural finding first: TWO Settings surfaces, divergent storage

1. **Native (primary, what the PC build shows):** `build/autoconfig/oxide-native.js`
   renders `oxide://shield`, `oxide://sync`, `oxide://settings/<category>`
   (categories `oxide-native.js:723-735`, sidebar `oxide-native.js:21143-21154`).
   Choices write engine prefs (`oxide.*`, `privacy.*`, …) and sync into slices.
2. **Extension shadow Settings (still shipped + reachable):** `settings/settings.html`
   + `settings/settings.js` + `settings/subpanels.js`, XPI `settings@oxide.orin`
   (`settings/manifest.json:5,14-17`), toolbar button opens it in-tab
   (`settings/background.js:3-6`). It writes its **own** storage
   (`oxideSettings` `settings.js:125-144`, `oxidePanels` `subpanels.js:14-31`) and
   dispatches `oxide-apply` messages to slices — it never writes native prefs.

Consequence: shadow choices are silently reverted/ignored by native, and vice versa.
Native overwrites slice state from prefs (`syncShieldSlice` `oxide-native.js:9479-9489`,
`syncIdentityStorage` `oxide-native.js:9490-9517`, Home prefs
`oxide-native.js:8385-8408`, vault provider pref-wins `oxide-native.js:15593-15597`).
Every shadow control below is therefore at best PARTIAL even when its own handler works.
This matches the failing static tests `legacy slice shadow controls disabled` and
`subpanels call vault/private-tor/burn; sync shadow retired` (see Tests).

## Status + counting rules

- **WORKING** — click/change handler exists AND a downstream consumer (engine pref,
  CSS class/var, Home apply, slice enforcement) exists in source. Not PC-verified.
- **PARTIAL** — handler persists/dispatches but consumer is missing, narrower than the
  label, racy, or shadow-overwritten.
- **DEAD** — no handler, no consumer, or intentionally disabled (labelled by-design).
- **UNVERIFIED** — wiring present end-to-end in source but depends on the encrypted
  storage bridge / SearchService / network / second device, and/or was a PC defect;
  needs a real-PC (or two-device) proof.
- One table row = one control entry. Generated repeats are one entry with ×N
  (e.g. 9 engine options ×3 pickers, 17 identity surfaces listed by name).
  Counts at the end are counted from these tables.
- Evidence is `file:line` in this tree. `N:` = `build/autoconfig/oxide-native.js`,
  `S:` = `settings/settings.js`, `P:` = `settings/subpanels.js`, `H:` = `settings/settings.html`.

## Counts (from tables below)

**248 control entries: 109 WORKING · 78 PARTIAL · 57 UNVERIFIED · 4 DEAD entries**
(generated repeats counted once per entry with ×N, e.g. 17 identity surfaces = 1 entry).

| Section | Entries | WORKING | PARTIAL | UNVERIFIED | DEAD |
|---|---:|---:|---:|---:|---:|
| 0 Shell/nav/search/scroll | 16 | 9 | 6 | 1 | 0 |
| 1 Shield native (incl. Guide/Safety/Identity/Burn) | 57 | 38 | 3 | 16 | 0 |
| 2 Sync native | 34 | 11 | 4 | 18 | 1 |
| 3 Appearance native | 16 | 14 | 2 | 0 | 0 |
| 4 Home native | 27 | 23 | 2 | 2 | 0 |
| 5 Search native | 9 | 3 | 2 | 4 | 0 |
| 6 Autofill & Password native (incl. Vault popup) | 33 | 11 | 6 | 16 | 0 |
| 7 Shadow Settings (all six categories) | 56 | 0 | 53 | 0 | 3 |

**DEAD controls (explicit):**
1. Native "Sync with Oxide server" row — DEAD **by design** (Coming soon, pointer-events none).
2. Shadow Private window search engine dropdown — persisted, dispatch dropped, no routing consumer.
3. Shadow Tor window search engine dropdown — same.
4. Shadow Security level ×3 — stored in shield slice, never enforced.
5. Shadow Tracking protection toggle — stored (`state.tracking`), never enforced (inside PARTIAL ×6 entry).
6. Shadow Site Cookies toggle — stored in panel defaults, never enforced (inside PARTIAL ×7 entry).
7. Shadow Site Pop-ups toggle — stored, never enforced (inside same entry).

## Known PC defects → current-source verdict

| PC defect | Current source | Verdict |
|---|---|---|
| Identity values not clickable | Whole-row click opens dropdown (`N:5428-5438`); choosing a value forces surface on + Custom (`N:9755-9788`); searchable pickers for city/timezone/language (`N:9794-9830`) | Appears fixed in source; **UNVERIFIED on PC** |
| Sync toggle/pairing dead | Toggle repaints immediately, whole row clickable (`N:5382-5405`), status moved to top (`N:16454-16457`), Start auto-enables (`N:16540-16548`) — **but** Wi-Fi choice row + Privacy Guide sync toggle set only the pref, never enable the slice (below), so pairing then fails `requireSyncEnabled` (`sync/background.js:25-29`) | **PARTIAL — real bug remains** |
| Accent partial | Native accent sets vars in all windows + stock chrome vars (`N:7328-7361`), Home via prefs (`N:7824`, `home/home.js:1046-1050`); shadow accent only recolours shadow page + Home (`S:183-205,222-230`) | Native WORKING (source); shadow PARTIAL |
| Appearance/Home buttons dead | Native rows are pref+`applyAppearance`/`applyHomeAllTabs` (`N:17081-17147`, `N:17376-17443`); shadow rows persist+dispatch but theme/density are dropped by Home background (below) | Native WORKING/UNVERIFIED; shadow PARTIAL/DEAD parts |
| Wallpaper no apply | Native always writes Home storage even with no Home tab (`N:8388-8408`); tiles set pref+toast (`N:17302-17306`). `image` wallpaper races frame-script vs storage apply (below) | Mostly fixed in source; **UNVERIFIED on PC**, `image` PARTIAL |
| Favicons missing / duplicate search engines | Native picker: dedupe ×2 (`N:17177-17182`, `N:5786-5791`), bundled logos (`N:2224-2233`, `N:5796`); shortcut favicons bundled→`page-icon:`→`/favicon.ico`→initial (`N:17511-17542`). Shadow: dedupe (`S:564-567`), bundled engine logos (`S:557-585`), shortcut icons (`S:624-635`) | Appears fixed in source; **UNVERIFIED on PC**; 2 logo tests still FAIL (stale expectations, see Tests) |
| Bitwarden/External dead | Native provider switch is pref-first + instant redraw, slice sync in background (`N:15542-15561`); External = honest info + Open Extensions (`N:15599-15616`) | Appears fixed in source; **UNVERIFIED** (bridge) |
| Vault unavailable | Bridge: serialized queue, 8s status/30s work deadline, explicit errors (`N:6968-7042`); vault background bridge + handlers (`vault/background.js:168-365,523-653`) | Wiring present; **UNVERIFIED** — if slice missing/off, every vault control shows unavailable by design (`N:6944-6950,15580-15591`) |
| Privacy Guide stuck | Step survives re-renders (`N:20464-20469`), 7 steps + complete screen (`N:20470-20583,20584-20625`) | Appears fixed in source; **UNVERIFIED on PC**; its Sync toggle is PARTIAL (below) |
| Sticky headings / section scroll / unpinned sidebar | Native: `.main` is the one scroller, headings/search `position:static` (`N:4982-4988`), nav `overflow-y:auto` incl. collapsed rail (`N:2833-2838,2856-2865`); shadow: whole-page scroll, static headings, scrollable unpinned rail (`settings/settings.css:246-251`) — but shadow aside itself is `position:sticky;height:100vh` (`settings.css:83,222-223`) | Fixed in source; **UNVERIFIED on PC** |

---

## 0. Shell: sidebar, search, scroll (both surfaces)

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Sidebar: Oxide Shield | Native nav top | Click | `openPanel(win,"shield")` | WORKING | `N:21143-21144` |
| Sidebar: Sync | Native nav 2nd | Click | `openPanel(win,"sync")` | WORKING | `N:21145-21146` |
| Sidebar: Appearance/Home/Search/Autofill & Password (+Performance/Downloads/Accessibility/System/General/Data & Transfer) | Native nav | Click | `openSettingsCategory` toggles section visibility only, no re-render/URL loop | WORKING | `N:723-735,21149-21154,13351-13374` |
| Sidebar: Tabs & Spaces / Extensions / About | Native nav bottom | Click | `openPanel` | WORKING | `N:743-749,21155-21164` |
| Pin / keep sidebar open | Native brand row | Click toggle | Flips `oxide.native.sidebarPinned`, `applySidebarPinned` collapses to icon rail / expands; also a General toggle (out of slice) | WORKING | `N:21314-21326,5451-5466,18352-18355` |
| Universal Settings search input | Native, top of main column | Type, pick result | Index + live-DOM results, jump+highlight; surfaces shield/settings/sync/tabs/extensions/about | UNVERIFIED | `N:762-763,13383-13724` |
| Category show/hide + scroll-to-top | Native Settings | Sidebar click | `setupSettingsCategories.show()` display toggles, `scrollTop=0`, re-enables pointer events | WORKING | `N:13287-13350` |
| Drill rows + Back (Shield sections) | Native Shield | Click | `drillify` showGroup/showList, scroll reset; Privacy Guide/Safety Check hidden from list (entry rows instead) | WORKING | `N:13179-13254,16028-16044` |
| Whole-page scroll, non-sticky headings | Native | Scroll | `.main{overflow-y:auto}`, `.body{overflow:visible}`, head/secthead/search static | WORKING | `N:4982-4988` |
| Sidebar scroll (pinned + unpinned rail) | Native | Scroll | `.nav{overflow-y:auto}`, collapsed rail absolute + overflow-y auto, hover expands 68→260px | WORKING | `N:2833-2852,2856-2865` |
| Sidebar links ×16 (Shield, Sync, General, Appearance, Search, Home, Tabs, History, Bookmarks, Passwords & autofill, Performance, Accessibility, System, Downloads, Extensions, About) | Shadow aside | Click | Hash routing `fromHash/show`; History/Bookmarks deep-link into Tabs subpanels | PARTIAL (shadow surface) | `H:12-27`, `S:316-348` |
| Pin sidebar | Shadow brand row | Click toggle | `body.sidebar-pinned`, persisted `oxideSettings.sidebarPinned` + localStorage mirror | PARTIAL (shadow) | `H:9`, `S:286-315`, `settings.css:221-234` |
| Search settings input | Shadow main top | Type | Filters all panels' rows/cards/titles by `data-search`+text; clearing re-runs `fromHash` | PARTIAL (shadow; subpanel contents not searched) | `H:33-34`, `S:352-379` |
| Nav-row chevron rows (all categories) | Shadow panels | Click / Enter / Space | Sets `#parent/sub`, `OxideSubpanels.open` swaps content in-window | PARTIAL (shadow) | `S:381-401`, `P:883-907` |
| Back button | Shadow subpanels | Click | `location.hash="#"+parent` | PARTIAL (shadow) | `P:70-80` |
| Whole-row click (toggle/dropdown) | Shadow + subpanels | Click label/desc | Focus+`showPicker()` or flip checkbox + dispatch `change` | PARTIAL (shadow) | `S:488-497`, `P:106-114` |


---

## 1. Oxide Shield — native (`oxide://shield`, `N:15703-16045`)

### 1a. Entry rows, Privacy Guide, Safety Check

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Privacy Guide entry row | Shield top card | Click | Finds drill group, hides top card, `showGroup` | WORKING | `N:15708-15726` |
| Safety Check entry row | Shield top card | Click | Same drill mechanism | WORKING | `N:15710-15726` |
| Guide Back / Next / Finish | Privacy Guide card | Click | Step state on `win.__oxideGuideStep` (survives re-render), 7 steps, progress bar | UNVERIFIED (PC: stuck) | `N:20462-20469,20616-20625` |
| Guide Review again / Done | Guide complete screen | Click | Reset step; Done reopens Shield surface | UNVERIFIED | `N:20586-20599` |
| Guide step 1: Shield protection toggle | Guide | Enable/disable | `privacy.trackingprotection.enabled`+`.pbmode`, `syncShieldSlice()` | WORKING | `N:20471-20480` |
| Guide step 2: Cookies dropdown | Guide | Select | `applyCookieMode` → `network.cookie.cookieBehavior`(+pbmode) | WORKING | `N:20488-20493,9342-9348` |
| Guide step 2: Do not sell/share toggle | Guide | Enable/disable | `privacy.globalprivacycontrol.enabled`, slice sync | WORKING | `N:20494-20498` |
| Guide step 3: Fingerprint preset ×4 (Balanced/Maximum/Custom/Off) | Guide | Click | `applyIdentityPreset(v)` (no `win` passed — preset prefs + storage sync still run) then redraw | PARTIAL | `N:20502-20514,9518-9564` |
| Guide step 4: Open (New Private window) | Guide | Click | `openPrivateWindow(win)` | WORKING | `N:20519-20527` |
| Guide step 4: Resist fingerprinting in Private toggle | Guide | Enable/disable | `privacy.resistFingerprinting.pbmode` | WORKING | `N:20528-20530` |
| Guide step 5: Default search engine dropdown (9 engines, no logos) | Guide | Select | `applySearchChoice(win,"normal",…)` pref + SearchService default | UNVERIFIED | `N:20535-20560,5585-5617` |
| Guide step 6: Site ownership lookup toggle | Guide | Enable/disable | `oxide.whois.enabled`; consumed in site sheet auto-lookup | WORKING | `N:20565-20567,22164` |
| Guide step 7: Sync on this device toggle | Guide | Enable/disable | **Only `oxide.sync.enabled` pref** (`boolRow`); never `syncSend sync:setEnabled`, so slice stays off/on opposite to label; pairing/manual then throw | PARTIAL | `N:20579-20581`, `sync/background.js:25-29,427-431` |
| Guide step 7: Open Sync button | Guide | Click | `openPanel(win,"sync")` | WORKING | `N:20572-20578` |
| Safety Check Run check / Run again | Safety Check card | Click (also auto-runs on render) | Local checks: version, Shield, fingerprint, cookies, vault (bridge), filter lists, extensions, site perms, sync (bridge) | UNVERIFIED | `N:20629-20643,20818-20820` |
| Safety Check Fix/Review buttons ×9 (one per check) | Safety Check results | Click | Drill/panel jumps: About, Tracking & cookies, Identity, Vault, Filter lists, Extensions, Site settings, Sync | WORKING | `N:20639-20642,20649-20795,20806-20814` |

### 1b. Tracking & cookies, Filter lists, DoH, Security level

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Ad blocking toggle | Tracking & cookies | Enable/disable | `oxide.shield.adblock` + `syncShieldSlice` → shield slice `state.adblock` webRequest blocking | WORKING | `N:15736-15739,9449-9489`, `shield/background.js:214-219,422` |
| Tracking protection toggle | Tracking & cookies | Enable/disable | `privacy.trackingprotection.enabled`+`.pbmode` + slice sync | WORKING | `N:15740-15745` |
| Social tracking protection toggle | Tracking & cookies | Enable/disable | `privacy.trackingprotection.socialtracking.enabled` | WORKING | `N:15746-15747` |
| Fingerprinting protection toggle | Tracking & cookies | Enable/disable | `privacy.trackingprotection.fingerprinting.enabled` + `privacy.fingerprintingProtection` + slice sync | WORKING | `N:15748-15754` |
| Cryptomining protection toggle | Tracking & cookies | Enable/disable | `privacy.trackingprotection.cryptomining.enabled` | WORKING | `N:15755-15756` |
| Secure connections only toggle | Tracking & cookies | Enable/disable | `dom.security.https_only_mode` + slice sync (slice also upgrades http→https) | WORKING | `N:15757-15761`, `shield/background.js:210-213` |
| Cookies dropdown ×3 modes | Tracking & cookies | Select | `applyCookieMode` 5/2/4 (+pbmode); other engine values read back as mode 5 without rewrite | WORKING | `N:15762-15767,1792-1797,9342-9348` |
| Remove tracking codes toggle | Tracking & cookies | Enable/disable | `privacy.query_stripping.enabled`(+`.pbmode`) | WORKING | `N:15768-15772` |
| Block bounce tracking toggle | Tracking & cookies | Enable/disable | `privacy.bounceTrackingProtection.mode` 1/0 | WORKING | `N:15773-15776` |
| Do not sell or share toggle | Tracking & cookies | Enable/disable | `privacy.globalprivacycontrol.enabled` + slice sync (Sec-GPC header in slice) | WORKING | `N:15777-15781`, `shield/background.js:223-229` |
| Auto-reject cookie banners toggle | Tracking & cookies | Enable/disable | `cookiebanners.service.mode`(+`.privateBrowsing`) 1/0 | WORKING | `N:15782-15785` |
| Block ping tracking toggle (inverted) | Tracking & cookies | Enable/disable | `browser.send_pings` inverted | WORKING | `N:15786-15787,5412-5414` |
| Video-call address privacy dropdown ×3 | Tracking & cookies | Select | `applyWebrtc` → `media.peerconnection.*` prefs; **note:** Sync pairing temporarily rewrites these (`N:16549-16560`) and restores after | WORKING | `N:15788-15794,1835-1863,9366-9373` |
| Filter lists Update now button | Filter lists | Click | Writes `oxideFilterUpdateRequest` to shield storage, polls meta ≤60s, repaints counts/date; disabled if slice storage unreadable | UNVERIFIED | `N:15806-15894` |
| Private site-address lookup toggle | DoH | Enable/disable | `oxide.doh.enabled` + `applyDoh` → `network.trr.mode` 0/2/3, `network.trr.uri` | WORKING | `N:15898-15901,9349-9365` |
| Lookup service dropdown ×13 providers | DoH | Select | `oxide.doh.provider` + `applyDoh` + full Shield re-render (scroll/drill reset risk) | PARTIAL | `N:15902-15907,1799-1812` |
| Custom lookup address input + Save (only when provider=Custom) | DoH | Type + click | Validates https/no-password/no-#; invalid shows error, Cloudflare used until valid | WORKING | `N:15909-15933,1824-1834` |
| Strict toggle | DoH | Enable/disable | `oxide.doh.strict` + `applyDoh` (mode 3) | WORKING | `N:15934-15937` |
| Security level ×3 (Standard/Safer/Safest) | Security level | Click | `applySecurityLevel` → pref map (JS/JIT/Wasm/fonts) + slice sync + re-render | WORKING | `N:15941-15957,9318-9325` |

### 1c. Identity Shield (inside Shield, `identityShieldNodes` `N:9676-10005`)

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Preset ×4 (Balanced/Maximum/Custom/Off) | Identity Shield | Click | `applyIdentityPreset` engine prefs + `syncIdentityStorage` to identity slice; rerender keeps drill+scroll | UNVERIFIED (PC: values dead) | `N:9696-9706,9518-9564,15960-15978` |
| Surface toggles ×17: Canvas noise, WebGL vendor/renderer, Audio noise, Font list, Screen size, CPU/memory, Timezone, Language, Device model/UA, Browser details, Camera/mic list, Speech voices, Hide extensions, Mock location, Motion sensors, Battery/sensors/plugins, Letterboxing | Identity Shield | Enable/disable each | `setIdentitySurface` → `oxide.identity.custom.<k>`, moves to Custom, engine side-effects, storage sync; content script mocks per preset/toggles | UNVERIFIED | `N:9707-9750,9565-9584`, `identity/content.js:13-45` |
| Resist fingerprinting in Private windows toggle | Identity Shield | Enable/disable | `privacy.resistFingerprinting.pbmode` | WORKING | `N:9747-9749` |
| Mock location place search input + pick list (235 cities, ≤60 shown) | Identity values | Type + click city | Sets place/lat/lon (+tz/language if match on), location surface on, Custom, toast | UNVERIFIED | `N:9794-9830,9831-9855` |
| Match timezone & language to city toggle | Identity values | Enable/disable | `oxide.identity.value.matchCity`, Custom | WORKING | `N:9856-9860` |
| Mock location jitter dropdown ×7 | Identity values | Select | `setVal` → pref + location surface on + Custom | WORKING | `N:9861-9864,9755-9788` |
| PC profile dropdown | Identity values | Select | Whole-profile values copied to prefs, CPU cap, surfaces on, Custom | UNVERIFIED | `N:9867-9868,9777-9784` |
| Memory dropdown ×9 / CPU cores ×8 / Screen size / Pixel ratio ×7 | Identity values | Select | `setVal` pref + surface on + Custom; CPU also `dom.maxHardwareConcurrency` | UNVERIFIED (PC defect) | `N:9869-9877,9761-9788` |
| Graphics (WebGL renderer) dropdown | Identity values | Select | `setVal` + vendor derived from name + webgl surface on | UNVERIFIED | `N:9878-9879,9771-9776` |
| Timezone search input + pick list (all IANA) | Identity values | Type + click | `setVal("timezone")` | UNVERIFIED | `N:9880-9884` |
| Language search input + pick list (50+) | Identity values | Type + click | `setVal("language")` | UNVERIFIED | `N:9885-9889` |
| Canvas/audio noise dropdown | Identity values | Select | `setVal("noise")`, canvas+audio surfaces on | WORKING | `N:9890-9891` |
| User-agent style dropdown ×4 | Identity values | Select | `setVal("uaStyle")`, device surface on | WORKING | `N:9892-9895` |
| Font set / Camera-mic profile / Speech voice set / Battery level / Touch points dropdowns | Identity values | Select | `setVal` each + matching surface on + Custom | WORKING | `N:9896-9907` |
| Burn identity button | Identity Shield | Click | New random seed pref + `syncIdentityStorage`, toast success/failure | UNVERIFIED | `N:9911-9929` |
| Per-site rule Remove buttons (per rule) | Identity for specific sites | Click | Rewrites `oxideIdentity-sites` in identity storage, redraws | UNVERIFIED | `N:9940-9973` |
| Per-site rule host input + preset dropdown ×4 + Add rule button | Identity for specific sites | Type/select/click | Host regex-validated, upserts rule in identity storage; global Off still wins (copy) | UNVERIFIED | `N:9974-10004` |

### 1d. Site settings + Burn (inside Shield)

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Customized sites rows (≤60, per host) | Site settings | Click | Sets `oxide.site.host`, opens Site surface | WORKING | `N:15982-16002` |
| All sites rows (≤60, per host) | Site settings | Click | Same | WORKING | `N:16003-16024` |
| Burn history range ×5 (24h/7d/14d/21d/Everything) | Burn | Click | `setBurnRange` pref + slice sync, status text | WORKING | `N:15243-15269,5825-5843` |
| What gets wiped toggles ×8: History, Cookies, Cache, Site data, Form data, Downloads list, Recently closed, Close tabs in scope | Burn | Enable/disable each | `oxide.burn.what.<k>` + `applyBurnOnExit` | WORKING | `N:15270-15275,1678-1687` |
| Automatically wipe on exit toggle | Burn | Enable/disable | `oxide.burn.onExit` + `applyBurnOnExit` (range ignored, copy says so) | WORKING | `N:15276-15290` |
| Burn now button (2-tap confirm, scope-labelled) | Burn | Click ×2 | `runBurn(scope)`; Tor scope honestly burns nothing, Private needs close-tabs | UNVERIFIED | `N:15291-15333,5900-6047` |

## 2. Sync — native (`oxide://sync`, `N:16378-17017`)

Bridge: `syncSend` = encrypted storage bridge to `sync@oxide.orin` (`N:7150-7153,6968-7042`);
handlers `sync/background.js:424-640`. Pairing = WebRTC host-candidates, manual codes, SAS.

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Sync with Oxide server row (Coming soon) | Sync top card | — (pointer-events none) | Intentionally disabled, aria-disabled, dimmed | DEAD (by design) | `N:16393-16403` |
| Same Wi-Fi pairing choice row | Sync top card | Click | `openOnboardingSync("wifi")`: sets `oxide.sync.enabled=true` pref + pending choice + re-render/scroll — **never enables slice**; Start then skips auto-enable (pref already on) and `pairCreate` throws sync-off | PARTIAL | `N:16404-16432,13795-13808,16540-16548`, `sync/background.js:583` |
| Your own home server choice row | Sync top card | Click | Pending choice + scroll/focus NAS section only | WORKING | `N:16428-16429` |
| Manual code/file choice row | Sync top card | Click | Pending choice + scroll/focus manual section only | WORKING | `N:16430-16431` |
| Sync on this device toggle | This device | Enable/disable | Pref first (instant repaint), then `sync:setEnabled`; on→push native data, off→pair label reset; error shown in top status | UNVERIFIED (PC: dead) | `N:16471-16482,5382-5405` |
| Device name input | This device | Type (600ms debounce) / change | `sync:setSettings{deviceName}` (slice caps 40 chars); refresh overwrites when not focused; **initial value hardcoded, not read from slice until refresh** | PARTIAL | `N:16464-16495,16975-16978`, `sync/background.js:44-52` |
| Start pairing — show my code button | Pair on same Wi-Fi | Click | Auto-enable if pref off (then demands 2nd tap), replace-pairing 2-tap guard, relaxes WebRTC prefs, `sync:pairCreate`, shows code+QR, refresh | UNVERIFIED (2-device) | `N:16531-16594` |
| Copy my code button | Pairing | Click | Clipboard via `copyText`, error if no code | WORKING | `N:16618-16624` |
| Pairing code output textarea (readonly) | Pairing | Select/copy | Filled by Start/Join | WORKING | `N:16508-16512,16589,16603` |
| Show QR code button | Pairing QR | Click | `qrChunks`+`qrSvg` part 1; error if no code | WORKING | `N:16636-16651` |
| Next QR part button | Pairing QR | Click | Cycles parts; **silent no-op when no QR parts** (no error, unlike Show) | PARTIAL | `N:16652-16654` |
| Other-device code input textarea | Pairing | Paste | Read by Join/Accept | WORKING | `N:16513-16516` |
| Join with a code button | Pairing | Click | Auto-enable path as Start, `sync:pairJoin`, answer code+QR shown | UNVERIFIED (2-device) | `N:16595-16608` |
| Accept answer code button | Pairing | Click | `needEnabled` (pref only) then `sync:pairAcceptAnswer`; if pref on but slice off (choice-row bug) throws slice error | PARTIAL | `N:16609-16617` |
| Code matches (SAS yes) button | Pairing | Click | Disabled until SAS present & not locally confirmed; `sync:pairConfirmSas{matches:true}` | UNVERIFIED | `N:16665-16669,16954-16955` |
| Doesn't match (SAS no) button | Pairing | Click | `sync:pairConfirmSas{matches:false}`, status, refresh | UNVERIFIED | `N:16670-16676,16956-16957` |
| Sync now button | Pairing | Click | Disabled until SAS confirmed; push native data + `sync:pairSync` (+TOTP if unlocked) | UNVERIFIED | `N:16677-16688,16958-16960` |
| Disconnect button | Pairing | Click | Restores WebRTC prefs, `sync:pairClose`, refresh | UNVERIFIED | `N:16689-16694,16562-16571` |
| Open tabs received toggle | Pairing | Enable/disable | `oxide.sync.openReceivedTabs` pref only; consumed at Sync now/manual import | WORKING | `N:16699-16704,16682` |
| What-syncs toggles ×9: Bookmarks, Open Tabs, Settings, Speed Dial, Reading List, Send to Device, Shield Exceptions, History, Authenticator codes | What syncs | Enable/disable each | Pref `oxide.sync.<k>` + `sync:setSettings`; slice allowlist matches; failure = saved-locally message | UNVERIFIED | `N:16706-16722,1751-1767`, `sync/background.js:4-10,44-52` |
| Synced devices Forget buttons (per peer) | Synced devices | Click | `sync:unpair{name}`, redraw peers | UNVERIFIED | `N:16911-16933` |
| Leave sync button (2-tap) | Synced devices | Click ×2 | `sync:leave`, pref off, label reset, re-render | UNVERIFIED | `N:16727-16747` |
| Server address input (NAS) | Home server | Type/change | Saved to `oxide.sync.serverUrl` on every input | WORKING | `N:16759-16777` |
| Server password input (NAS, not saved) | Home server | Type | Bearer header for NAS fetch only | WORKING | `N:16764-16766,16786-16791` |
| Sync password input (NAS) | Home server | Type | Passphrase for manual export/import via NAS; cleared after use | UNVERIFIED | `N:16767-16769,16796-16815` |
| Test server button | Home server | Click | `GET /health`, status result; no sync-enabled requirement | UNVERIFIED | `N:16792-16795` |
| Send encrypted sync to server button | Home server | Click | Requires pref on; `sync:manualExport` → `PUT /oxide-sync/blob` | UNVERIFIED | `N:16796-16803` |
| Get encrypted sync from server button | Home server | Click | `GET` blob → `sync:manualImport` → apply native+TOTP claim | UNVERIFIED | `N:16804-16815` |
| Manual sync password input | Manual code | Type | Passphrase for create/import/export/import-file; cleared after | WORKING | `N:16828-16838` |
| Encrypted sync code textarea | Manual code | Paste/select | Filled by Create, read by Import | WORKING | `N:16832-16839` |
| Create sync code button | Manual code | Click | Pref-on required; `sync:manualExport`, counts status | UNVERIFIED | `N:16841-16850` |
| Import sync code button | Manual code | Click | `sync:manualImport` + apply native/TOTP, report status | UNVERIFIED | `N:16851-16864` |
| Export sync file… button | Manual code | Click | `sync:export` then native save picker + `IOUtils.writeUTF8`; cancel honest | UNVERIFIED | `N:16868-16887` |
| Import sync file… button | Manual code | Click | Native open picker → read → `sync:import` + apply; cancel silent | UNVERIFIED | `N:16888-16909` |

Refresh/poll: status refresh on render + 2.5s poll while pairing (`N:16968-17016`);
bridge failure shows "Sync is not answering yet" and keeps local choices (`N:16996-17000`).

---

## 3. Appearance — native (`oxide://settings/appearance`, `N:17028-17147`)

Note: Interface language row is built here but appended under **General**
(`N:17031-17042` → `N:18310`), so Appearance has no language control.

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Accent swatches ×6 (Ember, Tor Violet, Cobalt, Emerald, Monochrome, White) | Appearance | Click | `oxide.accent` pref, `applyAppearance` all windows + stock vars, Home refresh, swatch repaint | WORKING | `N:17045-17069,1562-1566,7328-7361` |
| Custom accent colour input | Appearance | Pick colour (input event) | Same `pickAccent` path, live | WORKING | `N:17070-17079` |
| Theme dropdown ×4 (Light/Dark/Obsidian/System) | Appearance | Select | `oxide.appearance.theme`; classes ox-light/ox-obsidian, stock theme prefs, Home theme | WORKING | `N:17083-17087,7377-7453,8239-8245` |
| Font size dropdown ×4 (100/110/125/150%) | Appearance | Select | `oxide.a11y.textScale` → `--ox-text-zoom` + default page zoom | WORKING | `N:17088-17094,7362-7372,8532-8553` |
| Density dropdown ×3 | Appearance | Select | Class ox-density-* + `browser.uidensity` | WORKING | `N:17095-17099,7384-7397,7462-7464,3299-3302` |
| Tab shape dropdown ×3 | Appearance | Select | Class ox-tab-* tab-background radius | WORKING | `N:17100-17103,7387-7399,3306-3308` |
| Sidebar position dropdown (Left/Right) | Appearance | Select | Class ox-sidebar-right, panel row-reverse, collapsed rail side | WORKING | `N:17104-17107,7390-7400,3303-3305` |
| Bookmarks bar toggle | Appearance | Enable/disable | `TabUX.setBookmarksBar` visibility pref | WORKING | `N:17110-17113,8996-9015` |
| Vertical tabs toggle | Appearance | Enable/disable | `TabUX.setVertical` `oxide.tabs.vertical` | WORKING | `N:17114-17117,8787-8815` |
| Share with QR code toggle | Appearance | Enable/disable | `oxide.share.qr`; toolbar button visibility + menu gate | WORKING | `N:17118-17121,10498,10930` |
| Corner style dropdown ×3 | Appearance | Select | Class ox-corners-* cards/nav/buttons/sheets | WORKING | `N:17122-17126,7401-7403,3317-3333` |
| Glass effect dropdown ×3 | Appearance | Select | Class ox-glass-* nav/cards only (popups forced solid) | PARTIAL (label says panels/menus; menus excluded by solid-popup rule) | `N:17127-17131,7404-7406,3319-3328,4995-5010` |
| Animations toggle | Appearance | Enable/disable | `oxide.appearance.animations`; ox-anim-on/off, reduced-motion wins, Home dataset | WORKING | `N:17132-17137,7412-7415,3355-3356` |
| Toolbar icon size dropdown ×3 | Appearance | Select | Class ox-icon-* toolbar/urlbar icon sizes | WORKING | `N:17138-17142,7407-7411,3348-3353` |
| Media controls toggle | Appearance | Enable/disable | `oxide.media.nowplaying`; media button visibility/context menu | WORKING | `N:17143-17146,10600,10932,12814` |
| Interface language dropdown (System + 16) — shown under General | General (built in Appearance code) | Select | `intl.locale.requested`+`oxide.language`, Home refresh/RTL; menus after restart if pack installed (copy honest) | PARTIAL | `N:17029-17042,1569-1576,8253-8254` |

Locked-pref behaviour: toggle/select rows disable + note when pref is locked
(`N:5365-5381,5415-5427`); select snaps back to real value after save (`N:5439-5444`).

---

## 4. Home — native (`oxide://settings/home`, `N:17284-17606`)

All rows write `oxide.home.*` prefs then `homeChanged()` = `applyHomeAllTabs`
(storage write even with no Home tab + frame-script fast path, `N:8385-8425`);
consumer `home/home.js:982-1100` `applyHomePrefs`.

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Wallpaper tiles ×9 (Ember Hills…Rose Clouds) | Home | Click | `oxide.home.wallpaper` + Home refresh + toast; thumbnails from Home extension baseURI | UNVERIFIED (PC: no apply) | `N:17285-17322,2094-2102` |
| Custom wallpaper dropdown ×5 (preset/photo/custom colour/image/none) | Home | Select | Photo/image without source = toast + snap-back; else pref+refresh | PARTIAL | `N:17325-17359` |
| Custom wallpaper colour input | Home | Pick colour | Sets colour **and forces wallpaper=custom**, refresh | WORKING | `N:17360-17375` |
| Show clock toggle | Home | Enable/disable | Pref → Home clock/date hidden | WORKING | `N:17376-17378`, `home/home.js:1006-1009` |
| Show shortcuts toggle | Home | Enable/disable | Pref → shortcuts section visible | WORKING | `N:17379-17381`, `home/home.js:1036-1037` |
| Show search toggle | Home | Enable/disable | Pref → search box hidden | WORKING | `N:17382-17384`, `home/home.js:1038-1039` |
| Home font size dropdown ×3 | Home | Select | Pref → Home root fontSize 14/16/18 | WORKING | `N:17385-17388`, `home/home.js:1042-1044` |
| Shortcut rows dropdown ×3 | Home | Select | Pref → `--tile-rows`, re-render tiles | WORKING | `N:17389-17392`, `home/home.js:1058-1062` |
| Shortcut size dropdown ×3 | Home | Select | Pref → `dataset.tileSize` | WORKING | `N:17393-17396`, `home/home.js:1057` |
| Show greeting toggle | Home | Enable/disable | Pref → greeting hidden | WORKING | `N:17397-17399`, `home/home.js:1054-1055` |
| Clock format dropdown (12/24) | Home | Select | Pref → dataset + immediate tick | WORKING | `N:17400-17403`, `home/home.js:1067-1070` |
| Wallpaper dim dropdown ×4 | Home | Select | Pref → `--wp-dim` | WORKING | `N:17404-17407`, `home/home.js:1063-1064` |
| Wallpaper blur dropdown ×4 | Home | Select | Pref → `--wp-blur` | WORKING | `N:17408-17411`, `home/home.js:1065-1066` |
| Home layout dropdown ×3 | Home | Select | Pref → `dataset.layout` | WORKING | `N:17412-17415`, `home/home.js:1056` |
| Show Shield status toggle | Home | Enable/disable | Pref → shield chip hidden | WORKING | `N:17416-17418`, `home/home.js:1073-1074` |
| Show Now Playing toggle | Home | Enable/disable | Pref → section + real-media probe gating (never Private/Tor) | WORKING | `N:17419-17421,8263-8298`, `home/home.js:1081,1090-1092` |
| Show weather toggle | Home | Enable/disable | Pref → weather card/pill; fetch only when on + city typed | WORKING | `N:17422-17426`, `home/home.js:1077-1080,1097-1100` |
| Focus widget toggle | Home | Enable/disable | Pref → focus section | WORKING | `N:17427-17429`, `home/home.js:1082` |
| Shield stats toggle | Home | Enable/disable | Pref → shield stats section | WORKING | `N:17430-17433`, `home/home.js:1083` |
| Jump back in toggle | Home | Enable/disable | Pref → recent-tabs data built only when on | PARTIAL (visibility consumer is section order/render in Home; data gating verified) | `N:17434-17436,8299-8311` |
| Top Sites toggle | Home | Enable/disable | Pref → Top Sites section; history read only when on | WORKING | `N:17437-17439`, `home/home.js:792,860` |
| Drag to rearrange toggle | Home | Enable/disable | Pref → drag grips render | WORKING | `N:17440-17443`, `home/home.js:1089` |
| Your name input | Home | Type + change (blur/Enter) | `oxide.home.name` ≤40 chars → greeting | WORKING | `N:17444-17458,7849` |
| Your own photo wallpaper file input | Home | Pick image file | Downscale ≤1920, JPEG dataURL to Home storage, wallpaper=photo, toast; errors toast | UNVERIFIED | `N:17459-17497`, `home/home.js:972-980,1034` |
| Shortcut Up/Down/Remove buttons (per tile, ends disabled) | Home shortcuts editor | Click | Reorder/remove in `oxide.home.shortcuts` JSON, refresh, favicon chain bundled→page-icon→/favicon.ico→initial | WORKING | `N:17503-17567,7810-7821` |
| Reset shortcuts button | Home shortcuts editor | Click | Clears pref → defaults, refresh | WORKING | `N:17569-17577` |
| Add shortcut name + address inputs + Add button | Home shortcuts editor | Type + click | URL normalized, dup/16-cap toasts, appends, refresh | WORKING | `N:17578-17605` |

Wallpaper `image` (from page context menu) race: frame script paints the image
(`N:8246-8252,8321`) but storage-apply in Home treats unknown `image` as Ember
(`home/home.js:1024-1029`), so whichever lands last wins — PARTIAL.

## 5. Search — native (`oxide://settings/search`, `N:17169-17282`)

Engines ×10: DuckDuckGo, Startpage, Qwant, Mojeek, Ecosia, Google, Kagi, SearXNG,
Wikipedia, DuckDuckGo Onion (`N:2117-2128`); bundled logos + letter fallback
(`N:2224-2233`); dedupe in list build + picker (`N:17177-17182,5786-5791`).

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Search suggestions toggle | Search | Enable/disable | `browser.search.suggest.enabled` + `browser.urlbar.suggest.searches`; getter = AND of both | WORKING | `N:17189-17199` |
| Default search engine picker (9 options, logo rows) | Search | Click → expand → pick | `applySearchChoice normal`: pref + SearchService default (installs engine if missing) + Home refresh | UNVERIFIED (engine service) | `N:17201-17206,5758-5817,5585-5617` |
| Private window search engine picker (9) | Search | Pick | Pref + SearchService private default | UNVERIFIED | `N:17207-17212,5598-5616` |
| Tor search engine picker (10, incl. Onion) | Search | Pick | Pref only (`oxide.search.torEngine`); used by Tor Home/search routing; note copy still says Tor not connected yet (stale vs proven live Tor) | PARTIAL | `N:17213-17220,5587-5597,17275-17280` |
| Open searches in a new tab toggle | Search | Enable/disable | `browser.search.openintab`, clears legacy pref | WORKING | `N:17222-17227` |
| Search shortcuts (bangs) toggle | Search | Enable/disable | `oxide.search.bangs` → Home prefs; address-bar consumption not in this slice's files | PARTIAL | `N:17228-17233,7857` |
| Your own SearXNG address input | Search | Type + Enter | Enter = Use this search | WORKING | `N:17240-17254` |
| Use this search button | Search | Click | Validates, `applyCustomSearxng`: pref + SearchService engine replace + default (+private if SearXNG), Home refresh, status text | UNVERIFIED | `N:17255-17264,5682-5730` |
| Remove (SearXNG) button | Search | Click | `removeCustomSearxng`: clears instance, resets normal/private/Tor off it to DuckDuckGo | UNVERIFIED | `N:17265-17272,5731-5753` |

Reverse sync: stock Settings default change is mirrored into Oxide pref
(`N:5623-5648`); startup re-asserts stored defaults (`N:5654-5677`).

---

## 6. Autofill & Password — native (`oxide://settings/autofill`, `N:17151-17163`, vault `N:15523-15701`)

Bridge `vaultSend` (`N:7041-7042`); handlers `vault/background.js:168-365`.
Provider switch locks Oxide vault in slice (`vault/background.js:25-55`).

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Provider tabs ×3 (Oxide vault / Bitwarden / External app) | Autofill & Password | Click | Pref-first `oxide.vault.provider`, instant redraw, background `vault:setUi`, toast; pref wins over slice on every draw | UNVERIFIED (PC: dead) | `N:15533-15574,15587-15598` |
| Try again button (Vault unavailable state) | Autofill & Password | Click | Re-runs `draw()` → `vault:status`; error text shown | UNVERIFIED | `N:15580-15591` |
| Open Extensions button (External provider) | Autofill & Password | Click | `openPanel(win,"extensions")`; Oxide stores/fills nothing (copy honest) | WORKING | `N:15599-15616` |
| Bitwarden server address input | Autofill & Password | Type | Read on Save only | WORKING | `N:15624-15634` |
| Presets ×3 (Bitwarden.com / .eu / Self-hosted) | Autofill & Password | Click | Fills/clears+focus server input; not saved until Save | WORKING | `N:15629-15640` |
| Bitwarden account email input | Autofill & Password | Type | Read on Save only | WORKING | `N:15641-15646` |
| Save Bitwarden setup button | Autofill & Password | Click | `vault:setUi{provider,server,email}` + `vault:bitwardenCheck`, status saved/reachable/error | UNVERIFIED | `N:15647-15659`, `vault/background.js:358-362` |
| Open Vault button | Autofill & Password | Click | Secure in-page popup (below); pending-save note if present | UNVERIFIED | `N:15661-15693,14790-14804` |
| Save passwords dropdown ×3 (Ask/Always/Never) | Save & fill (Oxide only) | Select | `vault:setUi{saveMode}`, redraw controls; **stale after provider switch (see below)** | PARTIAL | `N:7061-7067,15694-15700` |
| Auto sign-in toggle | Save & fill | Enable/disable | `vault:setUi{autoSignin}`; content auto-fills single match only | PARTIAL (stale-after-switch) | `N:7068-7070`, `vault/content.js:295` |
| Generate strong password button + Copy button | Save & fill | Click | `vault:generate`, shows password 30s, copy + clipboard auto-clear scheduled | UNVERIFIED | `N:7071-7101`, `vault/background.js:283-288` |
| Never-save site Remove buttons (per site) | Save & fill | Click | `vault:setUi{neverSites}` filtered, redraw | PARTIAL (stale-after-switch) | `N:7102-7120` |
| Never-save site input + Add button | Save & fill | Type + click | Host validated silently (invalid = refocus, no message), upsert, redraw | PARTIAL | `N:7121-7148` |
| Save and fill addresses toggle | Autofill & Password | Enable/disable | `extensions.formautofill.addresses.enabled` (default off); no address manager UI in category | PARTIAL | `N:17154-17157` |
| Save and fill payment cards toggle | Autofill & Password | Enable/disable | `extensions.formautofill.creditCards.enabled` (default off); no card manager UI | PARTIAL | `N:17158-17161` |

**Stale save-controls bug:** `vaultSaveControls` is appended once outside
`#oxide-vault-main` (`N:15694-15700`); provider-tab click redraws only main
(`N:15542-15561`), so after switching to Bitwarden/External the Oxide
save-mode/auto-sign-in/generate/never-sites controls remain visible (and vice
versa the "handled by your provider" row remains after switching back) until the
surface is re-rendered. Hence PARTIAL above.

### 6a. Open Vault popup (`N:14790-15225`)

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Close button | Vault popup | Click | Closes + `vault:lock` | WORKING | `N:14803,14868-14876` |
| Save login / Not now (pending save) | Vault popup | Click | `vault:pendingConfirm` (disabled while locked) / `vault:pendingDismiss` | UNVERIFIED | `N:14907-14933`, `vault/background.js:341-353` |
| Master password input (+ Confirm when creating) | Vault popup locked/create | Type + Enter | Enter submits; create needs ≥8 + match | WORKING | `N:14936-14994` |
| Unlock vault / Create vault button | Vault popup | Click | `vault:unlock` / `vault:create`, errors in status | UNVERIFIED | `N:14966-14994`, `vault/background.js:171-196` |
| Lock vault button | Vault popup unlocked | Click | `vault:lock`, back to locked view | WORKING | `N:15000-15004` |
| Search saved logins input | Vault popup | Type | Filters rendered list live | WORKING | `N:15012-15015,15181-15184` |
| Add form inputs ×5 (Site name/address/Username/Password/TOTP key) | Vault popup | Type | Read on Add/Save; TOTP via `vault:setTotp` after add | WORKING | `N:15016-15024` |
| Add login / Save changes button | Vault popup | Click | `vault:add`/`vault:update` (+TOTP), list redraw | UNVERIFIED | `N:15025,15036-15047` |
| Cancel edit button | Vault popup | Click | Clears form/edit state | WORKING | `N:15026-15035` |
| Per-login Show/Hide button | Vault popup list | Click | `vault:reveal` toggles password text | UNVERIFIED | `N:15070-15091` |
| Per-login Copy button | Vault popup list | Click | Reveal + clipboard + auto-clear | UNVERIFIED | `N:15092-15103` |
| Per-login Edit button | Vault popup list | Click | Reveal + fill form, scroll to top | UNVERIFIED | `N:15104-15114` |
| Per-login Delete button (2-tap) | Vault popup list | Click ×2 | `vault:delete`, redraw | UNVERIFIED | `N:15115-15126` |
| TOTP Copy code button (per login with TOTP) | Vault popup list | Click | `vault:totpCode` fresh code + clipboard + clear; 1s countdown refresh | UNVERIFIED | `N:15127-15157` |
| Remove two-factor code button (2-tap) | Vault popup list | Click ×2 | `vault:removeTotp`, redraw | UNVERIFIED | `N:15158-15170` |
| New master password + repeat inputs | Vault security | Type | Read on Change | WORKING | `N:15185-15191` |
| Change master password button | Vault security | Click | ≥8 + match checks, `vault:changePassword`, status | UNVERIFIED | `N:15192-15206`, `vault/background.js:198-206` |
| Auto-lock vault dropdown ×5 | Vault security | Select | `vault:setUi{autoLockMinutes}` (5/15/30/60/Never) | UNVERIFIED | `N:15207-15220` |

## 7. Extension shadow Settings (`settings@oxide.orin`) — same categories, divergent storage

General shadow wiring: toggles/selects persist to `oxidePanels`/`oxideSettings`
and dispatch `oxide-apply` to a slice (`P:89-124`, `S:403-470`); dispatch failures
are swallowed (`.catch(()=>{})`, `P:101`). Native pref sync overwrites slice state,
so shadow choices below are PARTIAL unless marked DEAD. Nav/search/pin/back are in §0.

### 7a. Shield (shadow): panel + subpanels

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Nav rows ×4 (Oxide Shield / Site permissions / Private & Tor / Burn) | Shadow Shield panel | Click | Hash subpanel routing | PARTIAL | `H:122-131`, `S:381-401` |
| Clear-data time range dropdown ×5 | Shadow Shield panel | Select | Read by Clear now as `since` | PARTIAL | `H:132`, `S:698-727` |
| Clear-data checkboxes ×6 (History, Cookies & site data, Cached files, Download history, Form & search, Built-in passwords) | Shadow Shield panel | Check/uncheck (disarms confirm) | Selected types to `browser.browsingData.remove`; cookies expands to localStorage/indexedDB/serviceWorkers | PARTIAL | `S:687-730` |
| Clear now button (2-tap) | Shadow Shield panel | Click ×2 | `browsingData.remove` with range; status text | PARTIAL | `H:135`, `S:698-727` |
| Shield toggles ×6 (Ad & tracker blocking, Tracking protection, Fingerprint protection, Secure connections only, Cookie protection, Do not sell/share) | Shield subpanel | Enable/disable | Dispatch to shield slice; slice enforces adblock/https/cookies/GPC, forwards fingerprint to Identity — **`tracking` stored, never enforced** | PARTIAL (Tracking: DEAD) | `P:272-365,336`, `shield/background.js:169-242` |
| Security level ×3 (Standard/Safer/Safest) | Shield subpanel | Click | Dispatch `{securityLevel}`; slice stores it, **no enforcement read**; native level is separate pref | DEAD | `P:337-342`, `shield/background.js:169-190` |
| Identity preset ×3 (Balanced/Maximum/Custom; no Off) | Shield subpanel | Click | Dispatch `{preset}` to identity slice; native `syncIdentityStorage` overwrites | PARTIAL | `P:345-351`, `identity/background.js:141-241` |
| Identity toggles ×9 (Canvas, WebGL, Audio, Fonts, Screen size, Hardware, Timezone & language, Battery & sensors, Letterboxing) | Shield subpanel | Enable/disable | Dispatch toggle bag; content script ignores screen/timezone/letterbox in Balanced even if shown on | PARTIAL | `P:344`, `identity/content.js:30-36` |
| Custom identity dropdowns ×5 (PC profile, RAM, CPU cores, Graphics, Timezone) | Shield subpanel | Select | Persist, force Custom, dispatch single key | PARTIAL | `P:352-362` |
| Site toggles ×7 (JavaScript, Cookies, Location, Camera & mic, Notifications, Pop-ups, WHOIS) | Site subpanel | Enable/disable | Dispatch to site slice; JS-off blocks scripts, location/camera/notifications = page refusal + prompt backstop, WHOIS consumed — **Cookies + Pop-ups stored, never enforced** | PARTIAL (Cookies/Pop-ups: DEAD) | `P:366-380`, `site/background.js:49-52,137-279` |
| Open private window button | Private & Tor subpanel | Click | Slice `tor:openPrivate`, fallback `windows.create{incognito}` | PARTIAL | `P:383-450`, `private-tor/background.js:324-328` |
| Connect Tor button (conditional) / Open Tor window button | Private & Tor subpanel | Click | `tor:connect` / `tor:openTorWindow`; errors in status | PARTIAL | `P:383-450`, `private-tor/background.js:310,323` |
| I already run Tor toggle | Private & Tor subpanel | Enable/disable | `tor:setManual` | PARTIAL | `P:383-450`, `private-tor/background.js:316-322` |
| New identity / Burn Tor session buttons | Private & Tor subpanel | Click | `tor:newIdentity` / `tor:burn` | PARTIAL | `P:383-450`, `private-tor/background.js:329-365` |
| Burn range ×5 + Burn now (2-tap) | Burn subpanel | Click | Range persisted+dispatched; Burn now `browsingData.remove` (history by range, rest full) | PARTIAL | `P:451-492`, `burn/background.js:26-34` |

### 7b. Sync (shadow)

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Nav row: Sync between your devices | Shadow Sync panel | Click | Opens sync subpanel | PARTIAL | `P:735-840` |
| Sync toggle | Sync subpanel | Enable/disable | Direct `sync:setEnabled` to slice; **native `oxide.sync.enabled` pref not updated** (native UI can disagree); disabled entirely if status call fails, pairing card hidden, no retry | PARTIAL | `P:751,784-788` |
| Start pairing / Cancel pairing buttons | Sync subpanel | Click | `sync:pairCreate` / `sync:pairClose` | PARTIAL | `P:789-840` |
| Pairing code readonly input + Copy button | Sync subpanel | Select/click | Shown when code exists | PARTIAL | `P:752-783` |
| Join code input + Join button | Sync subpanel | Paste + click | `sync:pairJoin` → answer code | PARTIAL | `P:752-840` |
| Answer code input + Connect button | Sync subpanel | Paste + click | `sync:pairAcceptAnswer`; SAS row revealed only from this response (no polling) | PARTIAL | `P:752-840` |
| They match (SAS) button | Sync subpanel | Click | `sync:pairConfirmSas`; no Doesn't-match button in shadow | PARTIAL | `P:776` |
| Sync now button | Sync subpanel | Click | `sync:pairSync` without pairing-state check; error in status | PARTIAL | `P:780-840` |

No Oxide-server/NAS/manual/device-name/what-syncs controls in shadow Sync (native-only).

### 7c. Appearance + Reader (shadow)

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Accent swatches ×7 (6 presets + Custom) | Shadow Appearance | Click | Recolours shadow page, saves `oxideSettings`, dispatches `{accentHex}` to Home only; native chrome unchanged | PARTIAL | `H:61`, `S:116-124,171-230` |
| Preview toggle | Shadow Appearance | Enable/disable | Shows/hides preview element only; not persisted | PARTIAL | `H:60`, `S:245-248` |
| Custom accent colour input | Shadow Appearance | Pick colour | Same accent path as swatches | PARTIAL | `H:62-63`, `S:226-230` |
| Theme dropdown ×3 (Dark/Obsidian/Light) | Shadow Appearance | Select | Shadow page restyles; dispatched to Home but Home background whitelist drops `theme` | PARTIAL | `H:69`, `S:403-470`, `home/background.js:24-66` |
| Font dropdown ×3 | Shadow Appearance | Select | Shadow page only | PARTIAL | `H:70`, `settings/settings.css:285-296` |
| Density dropdown ×2 | Shadow Appearance | Select | Shadow page; Home dispatch dropped (not whitelisted) | PARTIAL | `H:71`, `home/background.js:24-66` |
| Corner radius / Sidebar position dropdowns | Shadow Appearance | Select | Shadow page CSS only | PARTIAL | `H:72-73`, `settings/settings.css:285-296` |
| Font size dropdown ×3 | Shadow Appearance | Select | Shadow page + Home (whitelisted) | PARTIAL | `H:74`, `home/background.js:43-61` |
| Reader appearance nav row | Shadow Appearance | Click | Opens reader subpanel | PARTIAL | `P:841-862` |
| Reader font / Text size / Background dropdowns | Reader subpanel | Select | Dispatch to reader slice → `oxideReader-*` storage, read by reader page | PARTIAL | `P:854-862`, `reader/background.js:103-116`, `reader/reader.js:153-163` |
| Reader Listen button toggle | Reader subpanel | Enable/disable | Toggle bag dispatch; reader background reads `listen` boolean | PARTIAL | `P:854`, `reader/background.js:113` |

### 7d. Search (shadow)

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Default engine radio list ×9 (bundled logos, deduped) | Shadow Search | Click | Saves `oxideSettings.searchEngine`, dispatches engine/template to **Home only**; address-bar/SearchService default unchanged; DEFAULT tag stuck on DuckDuckGo | PARTIAL | `H:84`, `S:557-613` |
| Private window search engine dropdown | Shadow Search | Select | Persists in prefs; dispatch `{privateEngine}` dropped by Home whitelist; no native/SearchService update | DEAD | `H:86`, `S:568-577,654-657`, `home/background.js:24-66` |
| Tor window search engine dropdown | Shadow Search | Select | Same: persisted, dispatch dropped, Tor routing unchanged | DEAD | `H:87`, `S:568-577,654-657` |

### 7e. Home (shadow)

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Shortcut Up/Down/Remove (per tile) | Shadow Home | Click | Persist `oxideSettings.shortcuts`, dispatch to Home; native Home-pref sync overwrites; removing all can resurrect defaults on reload (empty array ignored) | PARTIAL | `H:95`, `S:619-683`, `home/background.js:36-38` |
| Add shortcut name + URL inputs + submit | Shadow Home | Type + submit | Same persist/dispatch path | PARTIAL | `H:96-100`, `S:666-675` |
| Reset shortcuts button | Shadow Home | Click | Defaults restored, dispatch | PARTIAL | `H:100`, `S:676-678` |
| Wallpaper dropdown ×10 (9 presets + Obsidian) | Shadow Home | Select | Persist + dispatch; Home applies; native `oxide.home.wallpaper` not updated, native sync can overwrite | PARTIAL | `H:102`, `S:403-438`, `home/background.js:43-61` |
| Home toggles ×6 (Show clock/greeting/shortcuts/Top Sites/search box, Drag to rearrange) | Shadow Home | Enable/disable | Persist + dispatch, Home applies; native prefs not updated | PARTIAL | `H:103-108`, `S:406-438` |

Shadow shortcut favicons fetch `https://host/favicon.ico` directly (reveals visit
to the site) when no bundled icon (`S:624-635`) — native uses `page-icon:` cache first.

### 7f. Passwords & autofill (shadow)

| Control | Location | Action | Actual wiring | Status | Evidence |
|---|---|---|---|---|---|
| Nav rows ×2 (Password provider / Saved passwords, same subpanel) | Shadow Passwords panel | Click | Both open vault subpanel | PARTIAL | `H:139-146`, `P:495-683` |
| Provider buttons ×3 (Oxide / Bitwarden / External) | Vault subpanel | Click | Stores in `oxidePanels.vault`, tries `vault:setUi` (failure ignored), re-renders; **native provider pref not updated, native draw pushes its provider back** | PARTIAL | `P:591-597`, `N:15593-15597` |
| Vault-unavailable body (status fails) | Vault subpanel | — | "The Vault is unavailable in this build."; provider buttons still clickable, save controls absent, no retry | PARTIAL | `P:495-590` |
| Pending save Not now / Save buttons | Vault subpanel | Click | `vault:pendingDismiss` / confirm-save message | PARTIAL | `P:598-682` |
| Master password input + Unlock/Create button (no confirm field) | Vault subpanel locked | Type + click | `vault:unlock`/`vault:create` | PARTIAL | `P:598-682` |
| Search logins input + Lock button | Vault subpanel unlocked | Type/click | Live filter; `vault:lock` | PARTIAL | `P:606,598-682` |
| Add login button + form inputs ×4 (Name/Site/Username/Password) | Vault subpanel | Click/type | Reveals form | PARTIAL | `P:598-682` |
| Generate button | Vault add form | Click | Fills password field, switches it to text | PARTIAL | `P:598-682` |
| Save login button | Vault add form | Click | `vault:add` | PARTIAL | `P:598-682` |
| Export backup button | Vault subpanel | Click | Downloads encrypted export blob | PARTIAL | `P:598-682`, `vault/background.js:289-321` |
| Per-login Copy password / Delete (2-tap) buttons | Vault subpanel list | Click | Reveal+copy / `vault:delete` | PARTIAL | `P:598-682` |
| Bitwarden server + email inputs, Save + Check server buttons | Vault subpanel | Type/click | `vault:setUi` (Check saves first) + `vault:bitwardenCheck` | PARTIAL | `P:598-682` |
| External manager dropdown ×7 | Vault subpanel | Select | Records choice via `vault:setUi{externalManager}` only; user installs manager (copy honest) | PARTIAL | `P:598-682` |
| Save passwords dropdown ×3 + Auto sign-in toggle | Vault subpanel (status OK only) | Select/enable | `vault:setUi{saveMode/autoSignin}` | PARTIAL | `P:598-682` |

No TOTP/edit/show-password/change-master/auto-lock/never-sites in shadow vault (native popup has them).

---

## Cross-surface divergence (why "buttons dead" keeps recurring)

- Accent/theme/wallpaper/Home/search/Shield/Identity/Sync/Vault-provider each have
  two stores; whichever surface Qasim used last may not be the one that wins.
  Native wins on next native render/sync for Shield, Identity, Home prefs, vault
  provider; shadow wins only inside shadow page + Home storage until overwritten.
- Shadow Private/Tor search, shadow security level, shadow tracking, site
  Cookies/Pop-ups: persisted/dispatched but **no consumer** — truly DEAD.
- Native Guide Sync toggle + Wi-Fi choice row: pref-only enable, slice stays off —
  pairing/manual/NAS then fail. This is the remaining native Sync bug.
- Native save-controls stale after provider switch (visible wrong-provider controls).

## Tests run (static, this audit)

`node tests/<name>.test.js` — string-presence suites, not PC proof:

- `privacy-guide-safety`: 12 passed, 0 failed
- `search-engines`: 24/24
- `appearance-home-search-audit`: 40 passed, **4 failed** — glass translucent on
  sheets/menus/cards; Tor/segments/EXIF/VirusTotal honesty; **legacy slice shadow
  controls disabled**; subpanels groups/SAS gate
- `shield-burn-passwords-audit`: 20 passed, **1 failed** — provider select sends
  `vault:setUi`; switch locks vault
- `search-engine-logos`: 6/8 — Settings logo picker rows (expectations vs current picker)
- `settings-active`: 41 passed, **1 failed** — **subpanels call vault/private-tor/burn;
  sync shadow retired**
- `desktop-fixes-2026-12-27`: 33 pass, **2 fail** — installer version/icon;
  onboarding smaller/responsive (outside this slice)

## Fix priority (recommendation only, no edits made)

1. Retire or hard-disable shadow Settings XPI (or make it write native prefs);
   until then every fix must be made twice and users see two truths.
2. Native Sync enable paths: Guide toggle + Wi-Fi choice row must call
   `sync:setEnabled` (or Start must check slice state, not just pref).
3. Vault save-controls: re-render on provider switch (move inside `#oxide-vault-main`).
4. Shadow DEAD consumers if shadow stays: Private/Tor search routing, security
   level, tracking, site Cookies/Pop-ups; Home whitelist theme/density.
5. Wallpaper `image` single-writer; Tor search copy update; Next-QR error feedback;
   device-name initial read; never-save/add-rule invalid-host message.
6. PC re-proof list: Identity dropdowns, Sync pairing 2-device, accent everywhere,
   wallpaper apply, engine logos/dedupe, Bitwarden/External switch, Vault
   unavailable cause, Privacy Guide flow, sticky/scroll/sidebar.



---

# Audit slice C — Oxide Desktop Settings (2)

Date: 2026-12-27. Source-only audit, no product edits, no PC run.

**Snapshot warning:** `build/autoconfig/oxide-native.js` was being edited by
other work during this audit (23,173 → 23,268 lines). Line numbers below are
from a frozen copy taken 2026-12-27T11:32Z, SHA-256
`e11416450a96764b825494841240287c42e3a22732031b6bbeab91f378eefed4`.
Re-check lines against the live file before patching; they may have shifted.

**Primary surface audited:** the native Settings in
`build/autoconfig/oxide-native.js` (below: `ON`). All Settings categories are
rendered into one body (`ON:17536-18656` approx.) and
`setupSettingsCategories` (`ON:13234-13297`) shows one category at a time by
toggling `display` on section groups. A second, older Settings implementation
exists in `settings/` (extension) — see Appendix; it is a likely source of
"dead control" reports if reached.

**Status key:** WORKING = complete wiring in source (pref/API write plus a
consumer); PARTIAL = wired but flawed, misleading, conditional or incomplete;
DEAD = no action possible; UNVERIFIED = wiring exists but depends on
OS/engine/external service and was not run on Qasim's PC in this audit.
WORKING here is **not** PC proof — the 2026-12-27 PC defects were on the
shipped 0.1.0 Beta, and several fixes below post-date it.

**Counting:** one row per distinct control; repeated per-item templates
(tab row, extension card, group colour…) counted once and marked †.
Conditional controls (only shown in some states) counted and marked ‡.

## Counts

| Section | Controls | WORKING | PARTIAL | DEAD | UNVERIFIED |
|---|---:|---:|---:|---:|---:|
| Performance | 12 | 10 | 0 | 0 | 2 |
| Downloads (+ Privacy & speed) | 10 | 6 | 3 | 0 | 1 |
| Accessibility | 18 | 14 | 1 | 1 | 2 |
| System (+ Developer tools, Reset) | 30 | 24 | 0 | 3 | 3 |
| General (+ On startup, Translate & PDF) | 30 | 24 | 4 | 0 | 2 |
| Data & Transfer | 33 | 22 | 3 | 0 | 8 |
| Tabs & Spaces | 26 | 16 | 3 | 0 | 7 |
| Extensions | 15 | 9 | 1 | 0 | 5 |
| About Oxide | 9 | 3 | 1 | 1 | 4 |
| Universal search + sidebar nav | 13 | 4 | 0 | 0 | 9 |
| **Total** | **196** | **132** | **16** | **5** | **43** |

Shared helpers: `toggleRow`/`boolRow` (`ON:5276-5320`) — whole row clickable,
repaints from the real getter after set, disabled with an explanatory note if
the pref is locked; `selectRow` (`ON:5321-5355`) — whole row opens the
dropdown, value re-read after save so a refused choice snaps back. These
helpers are why most rows below are WORKING in source even though they felt
dead on the PC build.

---

## 1. Performance (`ON:17536-17618`)

| Control | Action on click/enable/select | Wiring | Status | Evidence |
|---|---|---|---|---|
| Memory saver (toggle) | On: engine unloads tabs under memory pressure | `browser.tabs.unloadOnLowMemory` | WORKING | ON:17551 |
| Sleep inactive tabs after (select Never–2h) | Sets sleep timer; syncs engine unloader clock + tabs slice | `oxide.sleep.minutes`, `browser.tabs.min_inactive_duration_before_unload`, `syncSleepSlices()`; consumer `sleepInactiveTabs` | WORKING | ON:17555, ON:8494 |
| Keep pinned tabs awake | Pinned tabs exempt from sleep | `oxide.sleep.keepPinned`, read in sleep logic | WORKING | ON:17568, ON:8483 |
| Keep playing tabs awake | Audible tabs exempt | `oxide.sleep.keepAudible` | WORKING | ON:17571, ON:8484 |
| Sleep now (button) | Sleeps inactive tabs immediately, reports count in status line | `sleepInactiveTabs(win, true)` | WORKING | ON:17542 |
| Preload pages | Prefetch-next on/off | `network.prefetch-next` | WORKING | ON:17580 |
| Prepare site addresses | DNS prefetch on/off (inverted pref) | `network.dns.disablePrefetch` | WORKING | ON:17583 |
| Prepare connections | Speculative connections 6/0 | `network.http.speculative-parallel-limit` | WORKING | ON:17586 |
| Guess pages you may open | Predictor on/off | `network.predictor.enabled` | WORKING | ON:17591 |
| Temporary files (select Automatic–2 GB) | Disk-cache size / smart-size | `browser.cache.disk.capacity`, `…smart_size.enabled` | WORKING | ON:17595 |
| Tab separation (select 4/8/16) | Content process count, restart to apply (copy says so) | `dom.ipc.processCount` | UNVERIFIED | ON:17605 |
| Energy saver (select Off/On battery/Always) | Stills Oxide animations, sleeps tabs sooner; battery via `navigator.getBattery` | `oxide.performance.energySaver`, consumer `energySaverOn` | UNVERIFIED | ON:17610, ON:7727 |

Known defect "Performance dead": in current source every control writes a
real pref with a consumer. Not reproduced in source; needs PC re-test on a
build containing the whole-row-click + repaint helpers.

## 2. Downloads (`ON:17755-17860`)

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Download location → Change ‡ | Folder picker, sets custom download dir | `nsIFilePicker`, `browser.download.dir` + `folderList=2`; picker failure only logged, no user message | UNVERIFIED | ON:17766 |
| Download location → Reset ‡ (custom only) | Back to system Downloads folder | clears `browser.download.dir`, `folderList=1` | WORKING | ON:17792 |
| Ask where to save each file | Prompt per download | `browser.download.useDownloadDir` (inverted) + `syncDownloadsSlice()` | WORKING | ON:17803 |
| Show downloads when a download starts | Opens downloads panel on start | `browser.download.alwaysOpenPanel` | WORKING | ON:17810 |
| Open PDFs in Oxide instead of downloading | Built-in PDF viewer on/off | `pdfjs.disabled` (inverted) | WORKING | ON:17814 |
| **Privacy & speed:** Block downloads from Tor tabs | Cancels downloads started in Tor | `oxide.downloads.torFailClosed`; guard `installDownloadGuards` — **but it checks the currently selected tab / window, not the tab that started the download**, so a background Tor download can slip through and a normal download can be cancelled if a Tor tab is selected | PARTIAL | ON:17839, ON:15286-15310 |
| Download speed (connections) (6/12/24) | Parallel connections per server | `network.http.max-persistent-connections-per-server` is real; the also-written `oxide.downloads.segments` has **no consumer anywhere** — this is not segmented downloading despite the name | PARTIAL | ON:17842 |
| Remove photo location | Strips JPEG APP1 (EXIF+XMP) after download finishes | `oxide.downloads.stripExif`, `stripJpegExif` | WORKING | ON:17849, ON:15367 |
| VirusTotal check | SHA-256 hash lookup after download, toast verdict | `oxide.downloads.virusTotal`, `virusTotalLookup` (hash only) | WORKING | ON:17853, ON:15408 |
| VirusTotal API key (password input) | Saves on change, toast confirms | `oxide.downloads.vtKey` — **the saved key is written back into the input value on every render** (`inp.value = getStr(...)`), so it is re-shown (masked) and readable in the DOM, unlike the vault's never-reshow rule | PARTIAL | ON:17825-17838 |

Known defect "Downloads Privacy & speed not-available": no "not available"
state exists in current source for this card; all five controls render and
the enforcement guard is installed at startup (`ON:23137`). The Tor-guard
selected-tab flaw above is the real remaining defect. PC re-test owed.

## 3. Accessibility (`ON:17619-17754`)

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Reduce motion | `prefers-reduced-motion` for Oxide + sites; forces smooth scroll off, repaints General row | `ui.prefersReducedMotion`, `general.smoothScroll`, `applyAppearance` | WORKING | ON:17622 |
| Strong focus outline | Thick focus outline + always-underlined links | `oxide.a11y.focusStrong`, `layout.css.always_underline_links` | WORKING | ON:17636 |
| Zoom text only | Text-only zoom | `browser.zoom.textOnly` | WORKING | ON:17655 |
| Remember zoom for each site | Per-site zoom memory | `browser.zoom.siteSpecific` | WORKING | ON:17658 |
| Minimum font size (select) | Minimum text size, all font groups | `font.minimum-size.*` loop | WORKING | ON:17661 |
| Default font (Sans/Serif) | Default font, all groups | `font.default.*` loop | WORKING | ON:17668 |
| Allow websites to choose their fonts | Document fonts on/off | `browser.display.use_document_fonts` | WORKING | ON:17675 |
| Reader text size (select) | Reader font size | `oxide.reader.fontSize` + writes `oxideReader-font-size` into reader extension storage; reader slice also writes that key (`reader/background.js:112`) — two writers, precedence unproven | PARTIAL | ON:17680 |
| Website colours (Automatic/Always/Never) | High-contrast colour override | `browser.display.document_color_use` | WORKING | ON:17695 |
| Animated images (Normal/Once/Never) | GIF animation mode | `image.animation_mode` | WORKING | ON:17702 |
| Keyboard text cursor (F7) | Caret browsing | `accessibility.browsewithcaret` | WORKING | ON:17710 |
| Tab through links and form fields | Tab-focus scope 7/3 | `accessibility.tabfocus` | WORKING | ON:17713 |
| Find as you type | Typeahead find | `accessibility.typeaheadfind` | WORKING | ON:17719 |
| Warn before closing a window with several tabs | Close warning | `browser.tabs.warnOnClose` | WORKING | ON:17722 |
| Keyboard shortcuts list (78 rows, 6 groups) | Display only — rows are not clickable/editable; Oxide-action shortcuts dispatch via `shortcutAction`, engine keys pass through | `OxideCore.SHORTCUTS` | DEAD (display-only, by design) | ON:17726, ON:2365 |
| Captions on videos | Shows site-provided captions, applies to all tabs | `oxide.a11y.captions`, `applyCaptionsAllTabs` | UNVERIFIED | ON:17740, ON:8486 |
| Caption text size (select) | Caption size | `oxide.a11y.captionSize` | UNVERIFIED | ON:17745 |
| Block autoplaying video with sound | Autoplay policy | `media.autoplay.default` | WORKING | ON:17750 |

Known defect "Accessibility dead": not reproduced in source; PC re-test owed.

## 4. System (`ON:17861-18234`, incl. Developer tools + Reset)

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Use graphics chip for pages | Hardware acceleration, restart (copy says so) | `layers.acceleration.disabled` (inverted) | UNVERIFIED | ON:17997 |
| Proxy (select No/System/Auto-detect/Manual/Automatic) | Proxy mode; contextual fields repaint | `network.proxy.type` | WORKING | ON:17915 |
| PAC address input ‡ + Save address ‡ | Validates http(s), saves autoconfig URL | `network.proxy.autoconfig_url` | WORKING | ON:17940 |
| Manual proxy type select ‡ (HTTP/SOCKS) | Chooses field set on save | read at Save | WORKING | ON:17962 |
| Manual proxy host input ‡ | Host, validated/normalised | `OxideCore.normalizeProxyHost` | WORKING | ON:17973 |
| Manual proxy port input ‡ | Port 1–65535 validated | save handler | WORKING | ON:17978 |
| Save proxy ‡ | Writes HTTP+SSL or SOCKS5+remote-DNS, clears the other family | `network.proxy.*` | WORKING | ON:17984 |
| Bypass list input ‡ + Save list ‡ | Sites skipping proxy, saved exactly as typed | `network.proxy.no_proxies_on` | WORKING | ON:18010 |
| Certificates (row) | Display only — no button, no certificate manager | static text | DEAD (info-only) | ON:18028 |
| Trust certificates installed by your computer | Enterprise roots on/off | `security.enterprise_roots.enabled` | WORKING | ON:18040 |
| Where developer tools open (select) | Toolbox host bottom/right/left/window | `devtools.toolbox.host` | WORKING | ON:18057 |
| Developer tools follow Oxide theme | DevTools theme follows Oxide/accent | `oxide.devtools.followTheme`, consumer in appearance | WORKING | ON:18064 |
| Rulers and measure buttons | Both command buttons together | `devtools.command-button-*.enabled` | WORKING | ON:18070 |
| Turn off cache while developer tools are open | DevTools cache disable | `devtools.cache.disabled` | WORKING | ON:18079 |
| Keep Console and Network logs between pages | Persist logs (warning copy present) | `devtools.webconsole.persistlog`, `…netmonitor.persistlog` | WORKING | ON:18084 |
| Include page content in network exports | HAR response bodies (warning copy) | `devtools.netmonitor.har.includeResponseBodies` | WORKING | ON:18093 |
| Advanced: debug Oxide itself / remote debugging | Chrome debugging + remote, forced off otherwise; Private/Tor stay off | `oxide.devtools.advanced`, `enforceDevToolsPrivacy` | UNVERIFIED | ON:18100 |
| This computer (row) | Display only: CPU threads / memory / platform | `navigator.*` | DEAD (info-only) | ON:18120 |
| Update type (Stable/Beta) | GitHub update channel | `oxide.update.channel`, updater reads it | WORKING | ON:18155 |
| Check for updates automatically | Launch + hourly GitHub check, notify only | `oxide.update.enabled` | WORKING | ON:18159 |
| Keep a crash record on this computer | Local crash log; turning off deletes it | `oxide.crash.localLog`, `oxide.crash.log` | WORKING | ON:18163 |
| Clear record ‡ (only if entries) | Deletes crash log, repaints | `clearPref("oxide.crash.log")` | WORKING | ON:18140 |
| Continue running in background | **Disabled toggle**, copy: "Not available yet. Oxide closes fully…" | none; stale pref cleared on render | DEAD (honest, unavailable) | ON:18148 |
| Use graphics chip for video | Hardware video decoding, restart | `media.hardware-video-decoding.enabled` | UNVERIFIED | ON:18170 |
| Reset settings (button) | Reveals confirm row, disables itself | inline confirm | WORKING | ON:18205 |
| Yes, reset ‡ | Clears settings prefs only, re-syncs slices, re-renders, toast with count | `resetSettingsPrefs()` | WORKING | ON:18212, ON:20325 |
| Cancel ‡ | Hides confirm, re-enables Reset | inline | WORKING | ON:18209 |

Known defect "System dead": not reproduced in source except the three
honest DEAD rows above. Note the old duplicate `oxide.updates.*` prefs are
migrated to `oxide.update.*` on render (`ON:17865`) — if the PC build
predated that, update controls there wrote prefs nothing read.

## 5. General (`ON:18235-18656`, incl. On startup, Translate & PDF)

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Interface language (select, 16 + System) | App language; Home direction now, menus after restart if pack installed | `intl.locale.requested`, `oxide.language`, `homeChanged()` | UNVERIFIED | ON:16900 (row built in Appearance block, appended in General) |
| Preferred language for websites | Accept-Language first entry, fallbacks preserved | `intl.accept_languages`, `mergeAcceptLanguages` | WORKING | ON:18242 |
| Spell checking (On/Off select) | Underline misspellings | `layout.spellcheckDefault` | WORKING | ON:18255 |
| Spell-check language (select) ‡ | Dictionary choice; **if no dictionaries installed it renders as a dimmed display-only row** ("nothing to pick") | `spellchecker.dictionary`; `spellDictionaryRow` | PARTIAL | ON:18259, ON:5469 |
| Smooth scrolling | Glide scrolling; turning on clears Reduce motion | `general.smoothScroll` ⇄ `ui.prefersReducedMotion` | WORKING | ON:18270 |
| Open bookmarks in a new tab | Bookmarks open in new tab | `browser.tabs.loadBookmarksInTabs` | WORKING | ON:18280 |
| Keep sidebar open | Pins sidebar, applies immediately | `oxide.native.sidebarPinned`, `applySidebarPinned` | WORKING | ON:18283 |
| Default browser → Make default / Already default | Sets Oxide as default; honest fallback copy if OS must confirm | `defaultBrowserState()`, `makeDefaultBrowser()` | UNVERIFIED | ON:18298, ON:20274 |
| Check on startup (default browser) | Startup default-browser prompt | `browser.shell.checkDefaultBrowser` | WORKING | ON:18322 |
| Email links (Ask/System/Ignore) | mailto handler | `oxide.handlers.mailto` + real protocol-handler prefs via `handlerPrefWrites` | WORKING | ON:18338 |
| Phone links (Ask/System/Ignore) | tel handler | same pattern | WORKING | ON:18342 |
| Torrent links (Ask/System/Ignore) | magnet handler; Oxide never downloads torrents | same pattern | WORKING | ON:18346 |
| Ask before opening external apps | Warn-external default + per-scheme for Ask schemes | `network.protocol-handler.warn-external*` | WORKING | ON:18350 |
| On startup (select Startup pages/Restore/Blank) | Startup behaviour | `browser.startup.page` (+ remembers pre-restore choice) | WORKING | ON:18372 |
| Startup page row → delete † | Removes that startup page | `browser.startup.homepage` serialise/parse | WORKING | ON:18400 |
| Add a page (input) + Add page (button) | Adds startup page, switches mode to Startup pages; invalid address → status message | `normalizeStartupUrl`, `savePages` | WORKING | ON:18415 |
| Use current page | Adds current tab URL as startup page; internal pages rejected with message | `gBrowser.selectedBrowser.currentURI` | WORKING | ON:18432 |
| Restore previous tabs and windows | Session restore toggle; re-renders Settings | `TabUX.restoreOn/setRestore` | WORKING | ON:18455 |
| Recover tabs after a crash | Crash session restore | `browser.sessionstore.resume_from_crash` | WORKING | ON:18460 |
| Load restored tabs only when opened | Restore on demand | `browser.sessionstore.restore_on_demand` | WORKING | ON:18464 |
| Translation (Google/Offline select) | Chooses translate engine | `oxide.translate.engine`, read by translate paths | PARTIAL — interacts confusingly with the next two toggles: engine=Google + Google toggle off, or engine=Offline + Offline toggle off, leaves no working translator and no copy explaining the combination | ON:18595 |
| Google Translate (toggle) | Allows Google Translate, normal windows, on tap | `oxide.translate.google` | WORKING | ON:18600 |
| Offline translation (toggle) | Built-in Bergamot translator on/off | `browser.translations.enable` | WORKING | ON:18603 |
| Translate into (select) | Target language | `oxide.translate.target` | WORKING | ON:18606 |
| Always translate… language select | Picks source language; repaint only | local state | PARTIAL — only the **first** always-translate language is ever shown/controlled; others in the pref are invisible and cannot be turned off here | ON:18515 |
| Always translate… toggle | Adds/removes chosen language | `browser.translations.alwaysTranslateLanguages` | PARTIAL (same first-only limit) | ON:18535 |
| PDF default zoom (select) | Viewer zoom on open | `pdfjs.defaultZoomValue` | WORKING | ON:18610 |
| Allow interactive PDF forms | PDF scripting, off default | `pdfjs.enableScripting` | WORKING | ON:18617 |
| Screenshot tools | Shows/hides screenshot in menus | `oxide.screenshot.enabled`, read by menu builders | WORKING | ON:18622 |

Known defect "General dead": not reproduced in source; PC re-test owed.
Interface-language row is constructed in the Appearance block and appended
under General — if category grouping ever splits construction from append,
this row is the first to vanish; currently appended correctly (`ON:18240`).

## 6. Data & Transfer (`ON:14035-14732`, `dataTransferSection`)

Export .oxide:

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Open Sync setup ‡ (only after onboarding chose both) | Opens Sync preselected | `openOnboardingSync` | UNVERIFIED | ON:14060 |
| Bookmarks / History / Open tabs / Settings / Vault (5 toggles) | Include in export; any change invalidates preview | local `ex` state, defaults bookmarks/tabs/settings on, history/vault off | WORKING | ON:14094 |
| Preview export | Builds preview via sync slice, shows counts; vault record fetched if included | `sync:transferPreviewExport`, `vault:export` | UNVERIFIED | ON:14112 |
| Export password + Repeat password (2 inputs) | ≥8 chars, must match, cleared after use | validated in Download handler | WORKING | ON:14089 |
| Download .oxide file | Requires preview first; encrypts exact previewed snapshot; save picker; writes file | `sync:transferExport`, `nsIFilePicker` modeSave, `IOUtils.writeUTF8` | UNVERIFIED | ON:14122 |

Restore from a file:

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Drop a .oxide file here (drop zone) | Drag-drop loads file text, resets preview | `dataTransfer.files[0].text()` | WORKING | ON:14205 |
| Restore bookmarks / history / tabs / settings / vault (5 toggles) | Choose what to restore | local `im` state | WORKING | ON:14225 |
| File password + Vault master password (2 inputs) | Decrypt file / vault record | passed to sync/vault slices, cleared after | WORKING | ON:14178 |
| Choose .oxide file… | Open picker (*.oxide;*.json), reads file | `nsIFilePicker`, `readTextFile` | WORKING | ON:14185 |
| Preview import | Decrypts + previews, nothing restored | `sync:transferPreviewImport` | UNVERIFIED | ON:14198 |
| Restore (backup first) | Requires preview; vault replace needs second tap; snapshot taken; applies via sync slice, vault record imported, report shown | `sync:transferImport`, `vault:importRecord`, `applyPendingSyncNative` | UNVERIFIED | ON:14245 |
| Undo: file password input | Password for rollback snapshot | local | WORKING | ON:14295 |
| Undo last restore | Rolls back bookmarks/history/tabs/settings; vault only if master password also entered above | `sync:transferRollback` | UNVERIFIED | ON:14300 |
| Delete backup | Discards snapshot | `sync:transferDiscardSnapshot` | UNVERIFIED | ON:14325 |

Import from other browsers:

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Show all browsers ‡ (onboarding filter only) | Clears filter, re-renders Settings | `oxide.onboarding.pendingImport` | WORKING | ON:14395 |
| Import bookmarks (toggle) | Bookmarks on by default; **disabled for Firefox/Safari filter** with honest copy | local `br` state | PARTIAL (conditional disable) | ON:14409 |
| Also import history (toggle) | History opt-in; disabled for Safari | local state | PARTIAL (conditional) | ON:14416 |
| Also apply settings (toggle) | Homepage + bookmarks bar only; disabled for Safari | local state | PARTIAL (conditional) | ON:14423 |
| Preview browser import | Detects profiles, parses bookmarks/history/settings, shows per-browser preview | `importProfileCandidates()` filtered by **`c.found` = Bookmarks file exists** | PARTIAL — see defect below | ON:14445 |
| Import (merge) | Merges bookmarks (≤2,000/browser, dedupe), history with original dates, homepage/bookmarks-bar from first profile per browser | `importBookmarks`, Places insert, prefs | WORKING | ON:14530 |

Bookmarks file:

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Drop a bookmarks file here | Parses dropped HTML, previews count + first titles | `parseBookmarksHtml` | WORKING | ON:14610 |
| Choose bookmarks file… | Picker (*.html;*.htm), preview | `nsIFilePicker`, `readTextFile` | WORKING | ON:14640 |
| Import these bookmarks | Disabled until a file with bookmarks is previewed; merges, dedupes, reports added/skipped | `importBookmarks` | WORKING | ON:14658 |

**Known defect "Import browsers not found" — root cause in source:**
`importProfileCandidates()` (`ON:13777-13931`) computes `installed`
(registry App Paths / profile dir), `profileFound` and `state` per browser,
but Preview filters on `c.found` only (`ON:14447`), where `found` means the
Chromium `Bookmarks` file (or Firefox Profiles dir) exists (`ON:13920`).
A browser that is installed with a real profile but no `Bookmarks` file yet
(never bookmarked, fresh profile, non-standard profile name) is therefore
reported as "No Chrome, Edge, Brave, Opera, Vivaldi or Firefox found" even
though detection knew it was installed. The `state`/`installed` data is
computed and then unused by the preview. Also not covered: Opera GX and
Chrome/Edge Beta/Dev/Canary profile paths. Fix direction (not applied):
preview should list installed/profile-found browsers with their state label
and only require `found` for the actual bookmark read.

## 7. Tabs & Spaces (`ON:18946-19404`)

Tabs section:

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Vertical tabs | Tab list down the side | `TabUX.verticalOn/setVertical` | WORKING | ON:18970 |
| Bookmarks bar | Bookmarks toolbar on/off | `TabUX.bookmarksBarOn/setBookmarksBar` | WORKING | ON:18974 |
| Restore previous tabs and windows | Session restore | `TabUX.restoreOn/setRestore` | WORKING | ON:18978 |
| Group name input † | Renames group on change, redraws + re-renders | direct `group.label =` mutation | PARTIAL — persistence depends on TabUX group storage; no explicit save call here | ON:19000 |
| Group colour swatches † | Recolours group | direct `group.color =` | PARTIAL (same) | ON:19010 |
| Collapse/Expand † | Folds group | direct `group.collapsed =` | PARTIAL (same) | ON:19022 |
| Ungroup † | Removes group, keeps tabs | `TabUX.ungroup` | WORKING | ON:19030 |
| New group name input | Name for group being created | local | WORKING | ON:19042 |
| New group colour swatches | Colour choice, repaints | local state | WORKING | ON:19048 |
| Group ticked tabs | Creates group from ticked tabs; status carried across re-render; pinned tabs refused with message | `TabUX.createGroup` | WORKING | ON:19062 |
| Open-tab tick checkbox † (not on pinned) | Ticks tab for grouping, doesn't switch tab | local `ticked` set, stopPropagation | WORKING | ON:19095 |
| Open-tab row click † | Switches to tab, uncollapses its group | `gBrowser.selectedTab =` | WORKING | ON:19118 |
| Close tab (×) † | Closes tab, removes row | `gBrowser.removeTab` | WORKING | ON:19110 |
| Reopen tab † (recently closed, ≤15) | Reopens closed tab; row click = button | `TabUX.reopenClosedTab` | WORKING | ON:19140 |
| Reopen window † (≤5) | Reopens closed window, re-renders | `TabUX.reopenClosedWindow` | WORKING | ON:19155 |

Split view section:

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Open split / Close split | Toggles in-window split | `Split.toggle` | UNVERIFIED | ON:19185 |
| Reopen split view on startup | Restores right page + divider | `oxide.split.restore`, consumer at startup | WORKING | ON:19192, ON:8763 |
| Pick-a-tab row † | Loads that tab on the right (opens split if needed) | `Split.open/loadRight` | UNVERIFIED | ON:19205 |
| Tile windows (fallback) | Two-window tiling, labelled as not split view | `Split.tileFallback` | UNVERIFIED | ON:19220 |

Spaces section:

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| New tab in <Space> † | Opens Home tab in that container | `gBrowser.addTrustedTab(oxideHomeUrl(), {userContextId})` | WORKING | ON:19265 |
| Rename Space input † ‡ (not Personal/Tor) | Renames container identity | `ContextualIdentityService.update` | UNVERIFIED | ON:19285 |
| Space colour swatches † ‡ | Recolours identity | `CIS.update` | UNVERIFIED | ON:19298 |
| Delete space † ‡ (two-tap arm) | Warns, closes its tabs, removes identity (logins/cookies gone) | `CIS.remove` | UNVERIFIED | ON:19312 |
| New space name input | Name; empty and "Tor" rejected with message | local validation | WORKING | ON:19335 |
| New space colour swatches | Colour choice | local state | WORKING | ON:19342 |
| Create space | Creates container identity; **if CIS failed to load, click throws into the catch and reports "Could not create space"** — no upfront unavailable state | `CIS.create` | UNVERIFIED | ON:19355 |

## 8. Extensions (`ON:19405-19830`)

Oxide's own slices are filtered out (`partitionExtensions`); only user
extensions list.

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Install extension from file (toggle, developer mode) | Shows/hides Install button + Reload; re-renders surface | `oxide.extensions.developerMode` | WORKING | ON:19418 |
| Install extension… ‡ (developer mode only) | .xpi picker → AddonManager install with progress status | `nsIFilePicker`, `AM.getInstallForFile`, install listener | UNVERIFIED | ON:19445 |
| Cancel install ‡ (during install) | Cancels in-flight install | `install.cancel()` | UNVERIFIED | ON:19465 |
| Get extensions | Opens Mozilla Add-ons in a tab; honest copy that Oxide has no store | `gBrowser.addTrustedTab(addons.mozilla.org…)` | WORKING | ON:19432 |
| Extension card on/off toggle † | Enable/disable, re-renders; failure → status message | `a.enable()/a.disable()` | WORKING | ON:19755 |
| Manage † | Opens in-page details (hides list, back row returns) | inline page swap; deep-link via `oxide.extensions.openManageId` with retry | WORKING | ON:19605 |
| Back (Extensions) ‡ | Returns to list, clears deep-link | re-render | WORKING | ON:19612 |
| Enabled (details toggle) ‡ | Enable/disable from details | `a.enable()/a.disable()` | WORKING | ON:19645 |
| Allow in Private windows ‡ | Private-browsing permission | `a.privateBrowsingAllowed =` | UNVERIFIED | ON:19652 |
| Optional permission toggles † ‡ | Grant/revoke exact permission | `ExtensionPermissions.add/remove`, granted state loaded async + repaint | UNVERIFIED | ON:19680 |
| Optional site-access / file-access toggles † ‡ | Grant/revoke origin pattern | same | UNVERIFIED | ON:19695 |
| Extension options ‡ (if optionsURL) | Opens extension's options page in tab | `addTrustedTab(a.optionsURL)` | WORKING | ON:19555 |
| Homepage ‡ (if homepageURL) | Opens homepage in tab | `addTrustedTab` | WORKING | ON:19568 |
| Remove extension † (two-tap arm) | Uninstalls, re-renders | `a.uninstall()` | WORKING | ON:19580 |
| Reload extension ‡ (temporarily installed) | Reloads extension | `a.reload()` — shown for any temporarily-installed extension **even with developer mode off**, contradicting the toggle's copy | PARTIAL | ON:19725 |

## 9. About Oxide (`ON:18587-18945`)

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Set as Default Browser / Oxide is your default browser | Sets default; disabled when already default | `defaultBrowserState/makeDefaultBrowser` | UNVERIFIED | ON:18615 |
| Automatic update notifications | GitHub check on open + hourly, notify only | `oxide.update.enabled` (same pref as System) | WORKING | ON:18655 |
| Check for updates | Runs updater check, status row with result | `Updater.check(win, true)` | UNVERIFIED | ON:18670 |
| Get update / Download update ‡ | Unsigned: opens GitHub releases; signed: downloads + verifies | `openUrl`, `Updater.downloadAndVerify` | UNVERIFIED | ON:18685 |
| Install update ‡ | Launches downloaded installer; fallback copy if launch fails | `Updater.launchInstaller` | UNVERIFIED | ON:18705 |
| Protection info rows (Shield On/Off, Tor Active/Off, App License) | Display only; Shield/Tor read prefs at render, not live | `privacy.trackingprotection.enabled`, `oxide.tor.active` | DEAD (info-only) | ON:18745 |
| Check for filter updates | **Toast only** — "Shield lists keep themselves up to date"; no check is performed | `oxideToast` | PARTIAL | ON:18765 |
| Privacy Policy (expand) | Expands/collapses inline policy text | `expand()` toggle | WORKING | ON:18770 |
| Licenses (expand) | Expands/collapses licence list incl. MITNC-1.0 | `expand()` toggle | WORKING | ON:18785 |

Also: version badge is hard-coded `v0.1.0 · Beta` (`ON:18605`), not read
from the build — PARTIAL as display, will silently go stale next release.

## 10. Universal search + sidebar navigation

Search (`ON:13325-13760`, index `ON:770-925`):

| Control | Action | Wiring | Status | Evidence |
|---|---|---|---|---|
| Search settings input | Live results (≤12): curated index + headings/taglines + live rows of current surface, scored and deduped | `collectSettingsSearchResults`, `settingsSearchScore` | WORKING | ON:13558, ON:13405 |
| Clear search (×) | Clears query/results, refocuses input | `closeSettingsSearch` | WORKING | ON:13645 |
| Result row † (click) | Jumps to category/surface, reveals + highlights exact section/row for 3.2s; pending reveal retried at 120/500/1200ms across re-renders | `jumpSettingsSearchResult`, `revealSettingsTarget` | WORKING | ON:13512 |
| Keyboard: ↑/↓/Enter/Escape | Move active result / jump / close | keydown handler, combobox ARIA | WORKING | ON:13630 |

Limits: live-row indexing only covers the **current** surface (other
surfaces rely on the curated index/headings, which must be hand-maintained —
new settings copy not added there is unfindable from elsewhere); results cap
at 12; row titles over 90 chars are skipped.

Sidebar category buttons for this slice (Performance, Downloads settings,
Accessibility, System, General, Data & Transfer, Tabs & Spaces, Extensions,
About — 9 controls): click sets `oxide.settings.category`, toggles section
visibility + active state, repaints head title and URL display
(`openSettingsCategory`, `ON:13298-13324`).

**Known defect "URL jitter system/appearance":** current source contains an
explicit anti-jitter fix — category switch no longer rebuilds nav or
repaints the URL beyond `updateOxideUrlDisplay`, which itself guards with
`__oxideUrlKey` + `urlBarShouldRewrite` (never fights user-typed text,
rewrites stale internal names) (`ON:13305-13320`, `ON:21300-21370`,
`ON:647`). Status: **UNVERIFIED on PC** — the fix is in source, the shipped
Beta Qasim tested predates or lacks it; only a new build on his PC settles
it. All 9 sidebar buttons counted UNVERIFIED for this reason.

## Appendix — duplicate Settings extension (`settings/`)

`settings/settings.html` + `settings.js` + `subpanels.js` is a second,
older Settings UI, still reachable via its toolbar button
(`settings/background.js:3-5`, opens `settings.html` in the same tab) and
`options_ui` (`settings/manifest.json`). Its slice-C controls are largely
persist-only: e.g. Performance hardware acceleration, preload, Accessibility
reduce-motion/contrast, System rows save to `oxideSettings.prefs` and at best
dispatch to a slice extension (`settings/settings.js:405-470`); several
(browserSettings-backed) depend on `browser.browserSettings` existing.
Downloads Privacy & speed there dispatches to `downloads@oxide.orin`
(`settings.js:445-455`). If Qasim's PC test ever landed on this surface,
"Performance/Accessibility/General/System dead" is exactly what it would
look like. Recommendation: remove or hard-redirect this surface to the
native Settings so only one Settings exists. (Not counted in totals above.)

## Dead / partial summary for the parent

DEAD (5): System Certificates row, System This computer row, System
Continue running in background (honest unavailable), Accessibility shortcut
list (display-only), About Protection rows (info-only).

PARTIAL (16) — the ones that matter:
1. Import browsers preview filters on Bookmarks-file existence, ignoring
   installed/profile detection → "browsers not found" (Data & Transfer).
2. Tor download guard checks selected tab, not download source tab.
3. Download speed writes an unconsumed `oxide.downloads.segments` pref.
4. VirusTotal key re-shown in the input on every render.
5. About "Check for filter updates" is a toast, performs no check; version
   badge hard-coded.
6. Always-translate only exposes the first language.
7. Translation engine vs Google/Offline toggles can combine into no
   working translator with no explanation.
8. Reader text size dual-writer storage; spell-check language display-only
   when no dictionaries; Firefox/Safari import toggles conditionally
   disabled (honest); group rename/colour/collapse direct-mutation
   persistence; extension Reload shown without developer mode.

UNVERIFIED (43) is dominated by sidebar/URL-jitter (9), Data & Transfer
sync-slice round-trips (8), Spaces/Split (7) and Extensions install/
permissions (5) — all need a current build on Qasim's PC; source wiring
exists for every one.


---

# Slice D audit — Oxide Desktop chrome, menus, popups, pages, page tools

Date: 2026-12-27. Static source audit only; no product edits, no live-PC run.

## Snapshot and method

Source was being edited in parallel during this audit (the native file grew
95 lines in the first minute), so line numbers refer to a frozen snapshot
taken 2026-12-27T11:32:17Z:

- `build/autoconfig/oxide-native.js` — 23,268 lines,
  sha256 `e11416450a96764b825494841240287c42e3a22732031b6bbeab91f378eefed4`
- `build/autoconfig/oxide.cfg` — sha256 `50127893…c6777`
- `profile/chrome/userChrome.css` — sha256 `16ad6fa2…f4bb2c`
- `profile/user.js`, `distribution/policies.json` — as snapshotted

Extension slices (`spaces/panel.js`, `reader/background.js`, manifests,
toolbar SVGs) were read live; they were not changing. Evidence below is
`file:line` in the snapshot unless a path is given. `N:` = oxide-native.js.

Status meanings:

- **WORKING** — complete wiring in source and no known PC defect for it.
  Not a claim it was re-proven on Qasim's PC.
- **PARTIAL** — wired, but a known PC defect, a misleading label/action,
  a missing state, or a code-level limit applies.
- **DEAD** — unreachable, no-op, blocked by a bug, or present only as a
  duplicate that can never show.
- **UNVERIFIED** — stock-engine behaviour Oxide relies on but does not
  wire itself; cannot be proven from this source (needs the real build).

Qasim's PC verdicts supplied with the task override source optimism:
Home/Burn grey, grey-boxed toolbar, red tab corner, Firefox Suggest leak,
screenshot/print/PDF/find/translate broken, stale zoom label, transparent
tall sheets, wrong media thumbnail, missing tooltips/hover, too big vs
Brave. Anything in that list is at best PARTIAL below, even where a fix
attempt is already in the snapshot — it is unproven on his PC.

Counting: one table row = one audited control. Where the identical action
is offered on several surfaces (context menus, shortcuts), the row lists
every surface it appears on. Counts are computed from the tables at the
end of this file.

## Critical findings first

1. **Main menu is dead in this snapshot — infinite recursion.**
   `clearStuckToolbarOpen` calls itself unconditionally at the end
   (`N:5288`, function at `N:5267`). It only returns early while a sheet
   is open. `closeMainMenu` removes the menu, then calls it (`N:10904`),
   so it recurses until `RangeError`. Every main-menu pill/row/bottom
   button goes through `act()` = close-then-`setTimeout(fn)`
   (`N:10924`), so the throw happens **before** the action is scheduled:
   New tab/Window/Private/Tor/Space, all Your Oxide rows, Screenshot/
   Print/PDF/Translate/Share/Find, Developer-tools subitems, Quit/
   Settings/Shield are all DEAD. Zoom −/+/reset and the Developer-tools
   expand toggle do not use `act()` and still work. Outside-click close
   also throws (caught by the click intercept's try, `N:22855ff`), which
   swallows that click's real target. Still present in the live file at
   11:32:54Z, where a second call site had also appeared in the 700 ms
   poll — that would throw every poll tick. Fix: delete the self-call;
   add a test that `closeMainMenu` returns.
2. **Two three-dot menus exist; one is unreachable dead code.**
   The HTML menu (`openMainMenu`, `N:10915`) is what clicks open. A full
   duplicate XUL menu is also built into the stock app-menu
   (`ensureAppMenuEntries`, `N:11317`, ~28 items + its own zoom row),
   but `appMenu-popup` `popupshowing` is suppressed
   (`N:22972ff`, `N:22988ff`) so it can never display. It also lacks the
   Developer-tools submenu and its zoom % is painted once at build time
   (a stale-label source). Delete it or make it the one menu.
3. **Reader has no reachable entry point.** Stock reader button is
   CSS-hidden (`N:5124`), the Oxide Reader slice button is not in
   `TOOLBAR_LAYOUT` (`N:22243`), there is no menu/context item, and
   `oxide://reader` routes to Settings appearance, not the article view.
   Only F9 (stock `about:reader`, Firefox-branded) or unpinning via
   toolbar customisation (itself unreachable, §2) could reach reading
   view. The extractor in `reader/background.js:78` is orphaned.
4. **Tooltips miss exactly the stock buttons.** `installTooltips`
   (`N:15388`) labels from `title`/`aria-label`/textContent and never
   reads XUL `tooltiptext`, so Back/Forward/Reload/New tab/List-all-tabs
   (icon-only, `tooltiptext`-labelled) get no Oxide tooltip, while every
   text button (menu rows included) gets a tooltip repeating its label.
   That matches "tooltips missing" on PC. Hover CSS itself exists
   (`N:4865`, `N:5135`) but loses to a stale profile `userChrome.css`
   (see 5) and to stock `[open]` grey-box state when sheets close
   without clearing it — `closeSheets` does clear (`N:5290`), the
   recursion in (1) breaks the main-menu path.
5. **Red/ember tab corner: fix is in the wrong layer.**
   Selected-tab top inset is set in `profile/chrome/userChrome.css:37`
   (and light theme `N:4628`); native CSS removes it (`N:4898`,
   `N:5118`) but the comment at `N:5099` admits author rules lose to a
   stale profile `userChrome.css`, and claims the var is "neutralised
   inline per tab in `tidyToolbarIcons()`" — it is not; `tidyToolbarIcons`
   (`N:22322`) contains no such code. Existing profiles keep the old
   template (first-run copy only, `oxide.cfg:43ff`), so PC keeps the
   corner. Same layering problem affects grey-box/hover/compact rules.
6. **Firefox Suggest leak root cause is first-run timing + thin policy.**
   QuickSuggest prefs are off in `profile/user.js:130-147` and branding
   prefs, but `user.js` is copied on first run and only applies from the
   next launch (`oxide.cfg:43ff`); `distribution/policies.json:166`
   locks only `suggest.quicksuggest.sponsored`, not nonsponsored/
   quicksuggest.enabled/trending. CSS hides sponsored/quickSuggest rows
   and group labels (`N:4941`, `N:5127`) but a row with another
   `type` (e.g. trending/weather) still shows. Lock the full set in
   policy and/or set defaults in native before first urlbar use.
7. **Media thumbnail/time race.** One global `win.__oxideHomeMedia`
   (`N:7923`) is overwritten by whichever tab probed last;
   `updatePageActions` probes up to 24 tabs per poll (`N:10860`).
   The media sheet only uses it if the URL matches (`N:10578`), so it
   often falls back to no art / `--:--`, and `controlMediaTab` seek uses
   the global duration regardless of tab (`N:8068`). Per-tab state
   already exists (`__oxideMediaState`); the sheet should read that.
8. **Zoom % is paint-on-open only.** Main-menu zoom paints on open and
   60/250 ms after its own buttons (`N:11026ff`); there is no
   `FullZoom` observer, so Ctrl+±/Ctrl+0 or a tab switch while the menu
   is open leaves it stale — the reported defect. Shield "Text zoom"
   cycles steps by exact `indexOf` (`N:21724`), so a non-step zoom
   (e.g. 110%) jumps to 100% instead of the next step.
9. **Sheets too big / tall.** Main menu 400 px wide, pills 56 px, rows
   ≥36 px (`N:4278ff`); menu sheet 340 px (`N:3622`); Shield/site
   332 px but content is header+stats+seg+8 tiles+blocked+2 buttons
   with internal scroll capped `min(620px, 100vh-120px)` (`N:4950`);
   cert pop 480 px (`N:3608`); context menu 300 px, rows ≥34 px
   (`N:4345`). Brave's menu is ~320 px. Solid-surface CSS is present
   (`N:4996ff`) but glass settings + stale userChrome can still make
   sheets transparent on an existing profile (finding 5).
10. **Home/Burn grey has no source cause yet.** Icons are ember SVGs
    (`home/toolbar-home.svg`, `burn/toolbar-flame.svg`), nothing sets
    `disabled`. The only grey mechanisms are
    `.toolbarbutton-1[disabled]{opacity:.38}` (`N:2827`,
    `userChrome.css:73`) and stuck `[open]` state. Needs PC inspection
    of the buttons' `disabled`/`open` attributes; do not guess-fix.

## 1. Toolbar, tab strip, address bar, suggestions

Layout is seeded once (`oxide.toolbar.layout.v1`, `N:22251`); after that
user moves/hides are kept. Seeded order: Back, Forward, Stop/Reload,
Home, urlbar, Identity, Burn, Library(bookmark), Downloads, Extensions
(`N:22243`); Media + three-dot sit right of Extensions by insertion
(`N:10837`). Stock Home/FxA/reset-PBM/springs/duplicate Shield slice are
removed (`N:22271`).

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Back | Stock engine; no Oxide handler | UNVERIFIED | N:22244 |
| Forward | Stock engine | UNVERIFIED | N:22244 |
| Stop/Reload | Stock engine | UNVERIFIED | N:22244 |
| Oxide Home | Click intercepted → `goHome` (Private/Tor land on own Home); grey on PC | PARTIAL | N:22351, N:7789 |
| Address input | Stock urlbar; typed `oxide://` intercepted on Enter; bangs; Tor fail-closed | WORKING | N:22658ff, N:22705ff |
| Lock (left of urlbar) | Opens site sheet; secure/insecure icon+title; hidden on internal pages. A `<span>`, not keyboard-focusable | PARTIAL | N:22457, N:22519 |
| Shield logo (right of urlbar) | Opens Shield sheet; stays visible on Home/internal | WORKING | N:22473, N:22508 |
| Share/QR urlbar icon | Only on web, non-Private/Tor, pref on; opens QR sheet | WORKING | N:10813, N:10886 |
| Translate urlbar icon | Only when detected page lang ≠ UI lang; broken on PC (see §5) | PARTIAL | N:10815, N:10887 |
| Star / bookmark star | CSS-hidden; bookmarking moved to toolbar icon | DEAD | N:5124 |
| Stock reader button | CSS-hidden, no replacement entry (finding 3) | DEAD | N:5124 |
| Stock PiP button | CSS-hidden; PiP only via media sheet/context | DEAD | N:5124 |
| Stock translations button | CSS-hidden; Oxide translate sheet replaces it | DEAD | N:5125 |
| Identity/permission/tracking boxes | CSS-hidden; lock+Shield replace them; permission prompts lose their urlbar anchor state | PARTIAL | N:5126, N:22500 |
| Search-mode pill / one-offs | CSS-hidden; engine switching from suggestions impossible | DEAD | N:4943, N:5125 |
| Identity Shield (fingerprint) | Click → Identity sheet; command swallowed | WORKING | N:22876, N:22945 |
| Burn (flame) | Click → Burn confirm sheet; grey on PC; hidden in Private/Tor by CSS but shortcut still opens scope sheet | PARTIAL | N:22883, N:3105 |
| Library/bookmark icon | Click → Add-bookmark sheet (not Library); ember when bookmarked | WORKING | N:22894, N:22334, N:6450 |
| Downloads | Click → Downloads sheet (max 5); stock panel suppressed incl. auto-open | WORKING | N:22900, N:22958ff |
| Pinned user extensions | Reordered between Downloads and puzzle; click = extension's own | WORKING | N:22291 |
| Extensions (puzzle) | Click → Extensions sheet; stock panel suppressed | WORKING | N:22904, N:22988ff |
| Media (music note) | Shown only while a tab has media; opens media sheet; thumbnail race | PARTIAL | N:10821, N:10888 |
| Three-dot menu button | Opens HTML main menu; toggle-close throws (finding 1); grey-box `[open]` | PARTIAL | N:22860, N:10915 |
| Overflow (») button | Stock; not seeded/handled; Oxide buttons can land there on narrow windows with no tooltip fix | UNVERIFIED | N:22243 |
| Tab (select) | Stock; Oxide root visibility + lock/page-actions refresh on TabSelect | WORKING | N:23112ff |
| Tab close × | Stock | UNVERIFIED | — |
| New tab + | Stock; opens Home via newtab override | UNVERIFIED | N:11188ff |
| List-all-tabs (⌄) | Stock menu, unthemed items, no Oxide wiring; mode/space badges anchor beside it | PARTIAL | N:11632, N:11717 |
| Tab sound/mute icon | Stock | UNVERIFIED | — |
| Tab group chip | Stock chip + Oxide CSS; click collapse/expand + editor are stock | PARTIAL | N:4368, userChrome.css:245 |
| Tab group editor (name/colour/delete) | Stock panel, Oxide CSS only | UNVERIFIED | N:4382 |
| Pinned tab | Stock; vertical list shows pin icon | UNVERIFIED | N:8889 |
| Private/Tor mode badge | Status only, not clickable; replaces stock indicator | WORKING | N:11605 |
| Space badge | Status only (dot+name), not clickable — no switcher door in chrome | PARTIAL | N:11674 |
| Bookmarks bar items | Stock Places toolbar; hover CSS; right-click = Oxide bookmark menu | WORKING | N:4528, N:13051 |
| Bookmarks bar empty state | Hidden by CSS | WORKING | userChrome.css:113 |
| Vertical tabs: row select | Selects tab, expands group | WORKING | N:8902 |
| Vertical tabs: row close | `removeTab` | WORKING | N:8895 |
| Vertical tabs: group head | Collapse/expand group | WORKING | N:8918 |
| Vertical tabs: New tab (+ and footer) | `addTrustedTab(Home)` | WORKING | N:8813, N:8820 |
| Vertical tabs: turn off | `setVertical(false)` | WORKING | N:8809 |
| Vertical tabs: resize grip | Drag + arrow keys, persisted width | WORKING | N:8827ff |
| Suggestion rows (history/bookmark/search) | Stock urlbar; Oxide rewrites title→domain, favicon via `page-icon:`, observer+poll | PARTIAL | N:22391 |
| Suggestion favicons | Generic globe replaced; on error opacity 0 (blank, not globe) | PARTIAL | N:22415 |
| Firefox Suggest / sponsored rows | Prefs off + CSS hide, but leak on PC (finding 6) | PARTIAL | user.js:130, N:4941 |
| Search suggestions (engine) | Off by default; Settings toggle sets both prefs | WORKING | N:17118 |
| Internal-page urlbar display | Empty+placeholder for Home/History/etc.; `oxide://settings/<cat>` for Settings; focus refill rewritten | WORKING | N:21299ff, oxide.cfg:264ff |
| Status-bar link preview | `moz-extension://` rewritten to `oxide://`/empty | WORKING | oxide.cfg:340ff |
| Toolbar right-click → Customize… | Opens Settings, not toolbar customisation (mislabelled) | PARTIAL | N:12498, N:13070 |
| Toolbar right-click → Hide this button | `removeWidgetFromArea` or display:none | WORKING | N:12593 |
| Toolbar right-click → Settings | Opens Settings | WORKING | N:1517 |

Slice toolbar buttons **not** seeded and with no other door: Reader,
Vault, Tools, Tabs, Spaces (sidebar instead), Sync, Settings, Site,
Profiles, Private/Tor, Shield (hidden duplicate). If a user pins one via
stock customisation, clicks navigate to the slice page and are
intercepted to the native surface (`N:22773ff`) — except Reader/Tools
page-actions. As shipped they are unreachable: **DEAD** as entry points
(manifests `*/manifest.json`; layout `N:22243`).

## 2. Three-dot (main) menu

HTML menu `openMainMenu` (`N:10915`), anchored under toolbar right edge,
Esc/arrows, focus first pill. **All `act()` items DEAD in this snapshot**
(finding 1); wiring shown is what they would do once that is fixed.

| Item | Action / wiring | Status | Evidence |
|---|---|---|---|
| New tab pill | `addTrustedTab(Home)` | DEAD | N:10933 |
| Window pill | `OpenBrowserWindow({})` | DEAD | N:10934 |
| Private pill | `openPrivateWindow` | DEAD | N:10935 |
| Tor pill | `openTorWindow` | DEAD | N:10936 |
| Space pill | Opens Tabs & Spaces page (not a new Space) | DEAD | N:10937 |
| Your Oxide Sync — Encrypted | Opens Sync; label shows pair state | DEAD | N:10946 |
| History (Ctrl+H) | Opens History page | DEAD | N:10947 |
| Downloads (Ctrl+Shift+Y) | Opens Downloads page | DEAD | N:10948 |
| Bookmarks | Opens Bookmarks page | DEAD | N:10949 |
| Library | Opens Library page | DEAD | N:10950 |
| Passwords | Opens Vault/Passwords surface | DEAD | N:10951 |
| Extensions | Opens Extensions page | DEAD | N:10952 |
| Burn | Opens Burn settings surface (not confirm sheet) | DEAD | N:10953 |
| Screenshot | PageActions.screenshot sheet; hidden if pref off | DEAD | N:10956 |
| Print… (Ctrl+P) | PageActions.print; broken on PC | DEAD | N:10959 |
| Save as PDF… | Print with PDF printer preselected; broken on PC | DEAD | N:10960 |
| Translate page | Translate sheet; broken on PC | DEAD | N:10961 |
| Share (QR code) | QR sheet | DEAD | N:10962 |
| Find in page (Ctrl+F) | `openFindInPage`; broken on PC | DEAD | N:10963 |
| Developer tools expand | Toggles submenu inline; absent in Private/Tor | WORKING | N:10978ff |
| DevTools: Inspect/Console/Network/Responsive/Accessibility/View source | `openDevTool(tool)` via act() | DEAD | N:10987, N:2514 |
| Zoom − / + / reset | `FullZoom.reduce/enlarge/reset`, repaint 0/60/250 ms | PARTIAL | N:11026ff |
| Zoom % label | Paint-on-open only; stale after keyboard zoom/tab switch | PARTIAL | N:11022 |
| Quit | `goQuitApplication` fallback startup quit | DEAD | N:11042 |
| Settings | Opens Settings | DEAD | N:11045 |
| Oxide Shield | Opens Shield surface | DEAD | N:11046 |
| Menu Esc / arrows | Esc calls closeMainMenu (throws after remove); arrows move focus | PARTIAL | N:11068ff |
| Duplicate XUL app-menu (28 items + zoom) | Built but popup suppressed; never shows; no DevTools submenu | DEAD | N:11317, N:22972 |

Missing vs Chrome/Brave: no Edit row (cut/copy/paste), no Cast, no
"More tools" (save page/shortcut), no Help/About door (About is in
Settings sidebar), no profile/Space switcher row. Print/PDF/Translate/
Share/Screenshot show even on internal/Home pages where they then error
or toast — no disabling by context (`N:10955ff`).


## 3. Popups: Shield, lock/site, certificate

Shield sheet `openShieldSheet` (`N:21569`), anchored to Shield logo,
toggle-close, Esc/outside-click close (`N:22682`, `N:22922`).

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Shields big toggle | ContentBlockingAllowList add/remove + reload + redraw | WORKING | N:21647, N:21557 |
| Blocked stat | Opens Shield surface | WORKING | N:21653 |
| Secure/Not secure stat | Opens site sheet | WORKING | N:21651 |
| Route stat (Direct/Proxy) | Opens Private & Tor surface (not proxy settings) | PARTIAL | N:21655 |
| Site controls / Boosts seg | Switches tile grid | WORKING | N:21819ff |
| JavaScript tile | Per-site perm DENY/clear + reload | WORKING | N:21682 |
| Cookies & site data tile | Clear cookies + clear-data service, shows count | WORKING | N:21688, N:21505 |
| Location tile | Geo perm ALLOW/DENY; forces `geo.enabled` on | PARTIAL | N:21696 |
| Autoplay tile | `autoplay-media` perm | WORKING | N:21704 |
| Pop-ups tile | `popup` perm | WORKING | N:21709 |
| Desktop site tile | Per-host UA override pref (Firefox 153 UA) + reload | PARTIAL | N:21713 |
| Delete data on tab close tile | `oxide.shred.<host>`; TabClose handler clears when last tab closes | WORKING | N:21719, N:23028ff |
| Text zoom tile | Cycles fullZoom 100/125/150/85; non-step values jump to 100 | PARTIAL | N:21724 |
| Darken page boost | Per-site pref + frame-script style, reapplied on navigation | WORKING | N:21748, N:21485 |
| Widen layout boost | Same | WORKING | N:21749 |
| Sticky bars boost | Same (position:static) | WORKING | N:21751 |
| Images tile | `image` perm DENY/clear + reload | WORKING | N:21760 |
| Font size tile | Cycles textZoom 100/115/130/90 | PARTIAL | N:21765 |
| Hide element picker | Frame-script picker → selector stored per site, reapplied | WORKING | N:21771, N:22997ff |
| Hidden elements tile | Shows count; click clears all + reload (no per-item undo) | PARTIAL | N:21802 |
| Cookie banners tile | Global `cookiebanners.service.mode` (+private) — not per-site, label implies site | PARTIAL | N:21808 |
| Site Settings button | Opens Shield surface | WORKING | N:21661 |
| Site not working? Fix it | Shields down + JS clear + cookies clear + reload; toggles back | WORKING | N:21668ff |
| Recently blocked list | Real content-blocking log, top 5 hosts, display only | WORKING | N:21622, N:21527 |

Site sheet `openSiteSheet` (`N:21969`), anchored to lock.

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Close × (main + subviews) | Removes sheet | WORKING | N:22100, N:22003 |
| Connection is secure row | Drill to Security view | WORKING | N:22104 |
| Back arrow (subviews) | Reopens main view | WORKING | N:22000 |
| Certificate details row | Opens cert pop | WORKING | N:22036 |
| Cert pop Close | Removes pop; Esc also closes | WORKING | N:21898, N:22680 |
| Granted permission toggle (camera/mic/geo/notifications) | Sets DENY (not back to Ask); row then disappears | PARTIAL | N:22112ff |
| Granted permission Reset | Clears perm (Ask) | WORKING | N:22121 |
| Domain registration row | Drill to WHOIS view; hidden for IP/localhost | WORKING | N:22125 |
| Look up domain registration | RDAP fetch, 7-day cache; off in Private; Tor check uses global `oxide.tor.active`, not `isTorWindow` — possible Tor-window leak | PARTIAL | N:22082, N:21924 |
| Cookies and site data row | Drill: count + clear + site settings | WORKING | N:22128 |
| Clear cookies and site data | `clearSiteData` + redraw | WORKING | N:22051 |
| Site settings row | Opens Site surface | WORKING | N:22130 |
| Oxide Shield settings row | Opens Shield surface | WORKING | N:22133 |

Cert data comes from `securityUI.secInfo` (`N:21833`); fields that the
engine does not expose show "Not available" honestly. No copy buttons
for fingerprints. Sheet is 332 px solid in snapshot CSS (`N:4950`) but
tall/transparent on PC per known defects (findings 5, 9).

## 4. Popups: Burn, Identity, Bookmark, Downloads, Extensions, Media, Spaces

### Burn confirm (`openBurnConfirm`, N:6038)

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Range seg 24h/7d/14d/21d/All | Persists burn range, updates copy; standard scope only | WORKING | N:6063ff |
| History/Cookies/Site data facts | Display of what-toggles; not clickable here | WORKING | N:6085ff |
| Burn now | `runBurn(scope)`; honest toasts for Tor/private-still-open/errors | WORKING | N:6095ff |
| Burn settings | Opens Burn surface | WORKING | N:6123 |
| Cancel | Closes sheet | WORKING | N:6129 |

### Identity sheet (`openIdentitySheet`, N:6140)

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Preset seg Balanced/Maximum/Custom/Off | `applyIdentityPreset`, redraw facts, reload hint | WORKING | N:6182ff |
| Device dropdown | Sets profile values + surfaces on + Custom preset | WORKING | N:6240 |
| Memory dropdown | Sets RAM value + hardware surface | WORKING | N:6244 |
| CPU cores dropdown | Sets cores + `dom.maxHardwareConcurrency` | WORKING | N:6247 |
| Screen dropdown | Sets screen value + surface | WORKING | N:6250 |
| All Identity settings | Shield drill to Identity Shield | WORKING | N:6256 |

Facts row claims screen/timezone/language from custom values even in
Balanced, where several surfaces are not mocked — display can overstate
what sites see (`N:6162ff`): PARTIAL overall for the facts, controls
themselves wired.

### Add-bookmark sheet (`openAddBookmarkSheet`, N:6307)

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Name field | Prefilled page title / existing bookmark title | WORKING | N:6341 |
| Folder dropdown | Real Places folders with paths; defaults Other bookmarks | WORKING | N:6345, N:6270 |
| + New folder toggle + field | Shows/hides new-folder name | WORKING | N:6355ff |
| Save bookmark / Save changes | Places insert/update, creates folder if named | WORKING | N:6398ff |
| Remove (existing only) | Places remove | WORKING | N:6430ff |
| All bookmarks | Opens Bookmarks page | WORKING | N:6327 |
| Non-bookmarkable state | Honest note + All bookmarks only | WORKING | N:6334 |

### Downloads sheet (`openDownloadsSheet`, N:6479)

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Download row click | Launches file if succeeded; no-op otherwise (no feedback) | PARTIAL | N:6648 |
| Show in folder (hover) | `nsIFile.reveal()` | WORKING | N:6612 |
| More ⋮ menu toggle | Opens/closes per-row menu | WORKING | N:6619ff |
| Menu: Open | Launch file | WORKING | N:6633 |
| Menu: Show in folder | Reveal | WORKING | N:6634 |
| Menu: Cancel download | `d.cancel()`, row updates | WORKING | N:6635 |
| Menu: Copy download link | Clipboard helper | WORKING | N:6641 |
| Menu: Remove from list | Downloads list remove, row removed | WORKING | N:6646 |
| Show all downloads | Opens Downloads page | WORKING | N:6490 |
| Progress bar / status | Snapshot at open; no live update while sheet open | PARTIAL | N:6575ff |

Private/Tor see only PRIVATE list, normal only PUBLIC (`N:6553`) — good.
No Pause/Resume, no retry for failed, no clear-all.

### Extensions sheet (`openExtensionsSheet`, N:6681)

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Extension row click / Enter / Space | Options page if active+has one, else Manage page | WORKING | N:6866, N:6726 |
| Pin / unpin | CustomizableUI placement between Downloads and puzzle; disabled if no widget or off | WORKING | N:6790ff |
| More ⋮ menu | Toggle per-row menu | WORKING | N:6816ff |
| Menu: Extension settings | Options page (only when active+options) | WORKING | N:6833 |
| Menu: Manage extension | Extensions page with manage id | WORKING | N:6834 |
| Menu: Turn off / Turn on | AddonManager disable/enable, row repaints | WORKING | N:6835 |
| Menu: Remove from Oxide | Confirm + uninstall | WORKING | N:6850 |
| Manage extensions footer | Extensions page | WORKING | N:6701 |
| Get extensions footer | AMO in new tab (Firefox store branding) | PARTIAL | N:6706 |

Oxide slices + system add-ons are filtered out (`N:6763`); a user
extension with no toolbar widget shows pin disabled with tooltip
(`N:6793`) — honest. Clicking a row never opens the extension's own
popup/action, unlike Chrome; settings/manage only.

### Media sheet (`PageActions.media`, N:10542)

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Seek slider | `controlMediaTab seek`; disabled without duration | PARTIAL | N:10608, N:8068 |
| Position / duration labels | 1 s tick from global probe; wrong-tab race (finding 7) | PARTIAL | N:10708ff |
| Mute / Unmute | `tab.toggleMuteAudio` | WORKING | N:10641 |
| Previous track | MediaController.prevTrack; disabled unless key supported | WORKING | N:10646 |
| Play / Pause | Frame-script toggle first/unpaused media element | PARTIAL | N:10650, N:10298 |
| Next track | MediaController.nextTrack; gated as prev | WORKING | N:10655 |
| Picture in picture | Frame-script `requestPictureInPicture` on largest video | PARTIAL | N:10659, N:10289 |
| Switch to tab | Selects tab, closes sheet | WORKING | N:10664 |
| Also playing row | Switches sheet selection | WORKING | N:10684ff |
| Artwork thumbnail | MediaSession→og→poster→YouTube thumb; global-probe race, wrong on PC | PARTIAL | N:10596, N:7959ff |

### Spaces panel (`spaces/panel.html`, `spaces/panel.js`)

Sidebar/popup switcher; native badge is display-only (§1).

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Space row click / Enter / Space | Focus/open Space window, migrate tabs+groups | WORKING | panel.js:307, panel.js:212 |
| New tab in Space (+) | Open Space window + new tab there | WORKING | panel.js:310 |
| New tab in current Space | Same for active Space | WORKING | panel.js:99ff |
| Desktop shortcut (monitor) | Storage request → native creates shortcut+icon; result note | PARTIAL | panel.js:267, N:11977ff |
| New Space button | Shows create form | WORKING | panel.js:341 |
| Colour swatches (8) | Radio select create colour | WORKING | panel.js:330ff |
| Create Space submit | contextualIdentities.create + open new tab; Tor name refused | WORKING | panel.js:351ff |
| Create Cancel | Hides form | WORKING | panel.js:346 |
| Manage Spaces | Opens spaces.html tab (intercepted to Tabs & Spaces) | WORKING | panel.js:300 |
| Close panel × | sidebarAction.close or window.close | PARTIAL | panel.js:322 |

No rename/delete/reorder in the panel (Manage page only); tab counts
include all windows. Shortcut creation is Windows-oriented and
unverified on PC in this audit.

## 5. Page tools: screenshot, share, translate, print/PDF, find, zoom, reader, inspect

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Screenshot: Visible page | drawSnapshot → PNG in Downloads, deduped name; broken on PC | PARTIAL | N:10422, N:10102ff |
| Screenshot: Full page | Full-height capture, capped, truncation stated | PARTIAL | N:10427 |
| Screenshot: Copy image | ClipboardItem PNG; honest error if unavailable | PARTIAL | N:10432, N:10155 |
| Screenshot in Private/Tor | Items disabled + note | WORKING | N:10400, N:10437 |
| Screenshot pref off | Note pointing to Settings | WORKING | N:10403 |
| Share: QR code | Local QR ≤106 bytes, honest too-long note | WORKING | N:10466ff |
| Share: Copy link | Clipboard helper + status | WORKING | N:10476 |
| Share in Private/Tor/non-web | Blocked with reason | WORKING | N:10454ff |
| Translate seg Google/Offline | Persists engine, redraws note | WORKING | N:10498ff |
| Translate language select | Persists target on Translate | WORKING | N:10511ff |
| Translate button (Google) | Injects Google widget script in page; broken on PC; CSP-strict pages will block it silently (success claimed immediately) | PARTIAL | N:10529, N:10180ff |
| Translate button (Offline) | TranslationsParent actor; needs detected lang + pack; broken on PC | PARTIAL | N:10208ff |
| Translate in Private/Tor | Button disabled + note | WORKING | N:10531 |
| Print… | PrintUtils.startPrintWindow on effective web tab; broken on PC, grey line CSS attempted | PARTIAL | N:10243ff, N:4933 |
| Save as PDF… | Same + preselect Save-to-PDF printer by constant | PARTIAL | N:10268ff |
| Print on internal page | Switches to last web tab or toasts | PARTIAL | N:10252ff |
| Find in page (menu/Ctrl+F) | getFindBar().startFind, fallback cmd_find; broken on PC | PARTIAL | N:22372 |
| Find bar controls (next/prev/match case/highlight/close) | Stock findbar, Oxide CSS only | UNVERIFIED | N:4330, N:5155 |
| Zoom −/+/reset (menu) | FullZoom; label stale (finding 8) | PARTIAL | N:11026ff |
| Zoom keyboard Ctrl+±/0 | Stock; menu label does not follow | PARTIAL | N:2434 |
| Reader view entry | No reachable Oxide entry; F9 = stock reader | DEAD | N:5124, reader/background.js:78 |
| Inspect (menu/context/F12) | gDevToolsBrowser.selectToolCommand / gContextMenu.inspectNode; blocked Private/Tor | WORKING | N:7553ff, N:12508 |
| Console / Network / Accessibility | selectToolCommand(tool) | WORKING | N:7583ff |
| Responsive design | ResponsiveUIManager.toggle | WORKING | N:7570 |
| View source | `view-source:` tab | WORKING | N:7566 |
| DevTools shortcuts in Private/Tor | Intercepted, toolbox closed, toast | WORKING | N:22673ff |
| DevTools theme/branding paint | Injected CSS + label rewrite, data surfaces excluded | PARTIAL | N:7630ff |

Screenshot capture uses `drawSnapshot` on the selected browser
(`N:10125`); on an Oxide internal tab the native root is chrome DOM,
not page content, so Shield/Settings screenshots capture the underlying
`about:blank` — a likely PC failure mode the code comment claims to
handle (`N:10103`) but does not. Print has the same internal-tab
problem and works around it by switching tabs.


## 6. Right-click menus

Model `OxideCore.contextMenuModel` (`N:1350`), actions `contextAction`
(`N:12357`), submenus `submenuItems`/`contextSubAction`
(`N:12613`, `N:12658`), install `installContextMenus` (`N:13004`).
Web content keeps the XUL popup with Oxide items (spellcheck preserved,
`N:12871`); Home/Home-tile/image and chrome surfaces use the HTML cursor
menu (`N:13014`, `N:12771`). Private/Tor: no share/QR/translate/
screenshot/Inspect/view-source/reading-list/send (`N:1355ff`).

Surfaces: L=link, I=image, M=media, T=text selection, E=editable,
HT=home tile, H=home, TB=tab, BM=bookmark bar, U=urlbar, TL=toolbar,
R=history/bookmark/download row, B=blank page.

| Item (surfaces) | Action / wiring | Status | Evidence |
|---|---|---|---|
| Open (L,HT,BM,R) | openUrl current | WORKING | N:12364 |
| Open in new tab (L,HT,BM,R) | openUrl tab | WORKING | N:12365 |
| Open in new window (L) | OpenBrowserWindow + load | WORKING | N:12366, N:11546 |
| Open in Private (L,HT,BM) | Private window with URL | WORKING | N:12367 |
| Open in Tor (L) | Tor window/container, fail-closed | WORKING | N:12368 |
| Open in container/Space ▸ (L,I) | Submenu: Personal + containers (Personal deduped) | WORKING | N:12635ff |
| Save link/media as… (L,M,image-link) | saveUrlAs picker | WORKING | N:12369 |
| Copy clean link (L,HT,TB,BM,U,R) | Strips utm/fbclid/gclid/etc. | WORKING | N:1340, N:12370 |
| Copy link/image/media address (L,I,M) | Clipboard | WORKING | N:12371 |
| Copy link text (L) | Disabled without link text | WORKING | N:12373 |
| Share / QR code (L,I,HT,TB,BM,R,B) | For non-page links copies clean link but QR sheet still shows the page — misleading | PARTIAL | N:12374ff |
| Add to reading list (L,B) | oxide.readingList pref, deduped in Library | WORKING | N:12380, N:12291 |
| Send to device (L,I,B) | Queues in sync sendQueue; only shown when sync on; no delivery proof | PARTIAL | N:12382ff, N:12763 |
| Open image in new tab/window/Private/Tor (I) | openUrl imageURL | WORKING | N:12396ff |
| Save image as… ▸ Original/PNG/JPG/WebP (I) | Original = save-as; convert via canvas, cross-origin taint fails silently (no fallback despite comment) | PARTIAL | N:12687ff |
| Copy image (I) | cmd_copyImageContents (needs gContextMenu node) | PARTIAL | N:12418 |
| Bookmark image (I) | Places insert to Other bookmarks | WORKING | N:12402ff |
| Set as Home wallpaper (I) | Sets wallpaper pref to image URL + reapplies Home | PARTIAL | N:12419ff |
| Open link in new tab/window/Private (I+link) | openUrl linkURL | WORKING | N:12410ff |
| Play/Pause, Mute/Unmute (M) | Frame-script on first media element (not necessarily clicked one) | PARTIAL | N:12424, N:12281 |
| Picture in picture (M) | Largest video PiP | PARTIAL | N:12426 |
| Fullscreen (M) | requestFullscreen on first media | PARTIAL | N:12428 |
| Loop (M) | Toggles loop, label shows state | WORKING | N:12431 |
| Playback speed ▸ 0.5–2× (M) | playbackRate via frame script | WORKING | N:12652, N:12705 |
| Now Playing (M) | Media sheet | WORKING | N:12432 |
| Copy (T,E,U) | cmd_copy | WORKING | N:12433 |
| Search engine for selection (T) | Chosen engine, Tor scope respected | WORKING | N:12440ff |
| Translate selection (T) | Google: translate.google.com tab; Offline: just opens page-translate sheet (does not translate selection) | PARTIAL | N:12445ff |
| Read aloud (T) | speechSynthesis, 4000-char cap, no stop control | PARTIAL | N:12457ff |
| Undo/Redo/Cut/Paste/Paste as readable/Select all (E,U) | Stock edit commands | WORKING | N:12434ff |
| Fill password (Oxide vault) (E) | Opens Passwords surface; does not fill anything | PARTIAL | N:12465 |
| Spellcheck suggestions (E) | Engine items preserved at top | WORKING | N:12871ff |
| Edit shortcut… (HT) | Shortcut form edit | WORKING | N:12499 |
| Remove shortcut (HT) | Home tile script remove | WORKING | N:12502 |
| Customize Home… (H,TL) | Opens Settings (not Home category) | PARTIAL | N:12498 |
| Add shortcut… (H) | Shortcut form add | WORKING | N:12497 |
| Change wallpaper ▸ (H) | Presets + None, applies to Home | WORKING | N:12655, N:12706 |
| New tab / Private / Tor (H) | As main-menu pills | WORKING | N:12504ff |
| Settings / Oxide Shield (H,U,TL) | Open surfaces | WORKING | N:12498 |
| Reload / Duplicate / Pin / Mute tab (TB) | gBrowser ops; duplicate falls back to openUrl | WORKING | N:12510ff |
| Add tab to group ▸ New/existing (TB) | createGroup (engine editor for new) / group.addTabs | WORKING | N:12614ff, N:12659ff |
| Remove from group (TB, grouped only) | ungroupTab, group kept | WORKING | N:12527ff |
| Move to Space/container ▸ (TB) | Reopens URL in container, closes old tab (state/history lost) | PARTIAL | N:12678ff |
| Reopen closed tab (TB) | SessionStore undoCloseTab(0) | WORKING | N:12534 |
| Close tab / others / to right (TB) | removeTab; pinned kept for others/right; no confirm | WORKING | N:12535ff |
| Delete bookmark (BM) / Delete (R) | onDelete if provided else Places fetch+remove by URL (first match) | PARTIAL | N:12546ff |
| Paste and go / Paste and search (U) | Clipboard read, URL-vs-search heuristic, Tor scope | WORKING | N:12557ff |
| Hide this button (TL) | removeWidgetFromArea | WORKING | N:12593 |
| Back / Forward / Reload (B) | gBrowser nav, disabled states from canGoBack/Forward | WORKING | N:12466ff |
| Add to bookmarks (B) | Places insert, no folder choice/toast | PARTIAL | N:12470ff |
| Save page as… (B) | saveBrowser, fallback saveUrlAs | WORKING | N:12478 |
| Print… (B) | PageActions.print; broken on PC | PARTIAL | N:12481 |
| Screenshot (B) | Screenshot sheet; broken on PC | PARTIAL | N:12482 |
| Translate page (B) | Translate sheet; broken on PC | PARTIAL | N:12483 |
| View source (B) | view-source tab | WORKING | N:12484 |
| Shield for this site (B) | Shield sheet | WORKING | N:12488 |
| Site settings (B) | Site surface | WORKING | N:12489 |
| Inspect (L,I,M,T,E,B) | Inspector at clicked node; absent Private/Tor | WORKING | N:12490ff |

Missing vs Chrome: no "Open link in split view", no tab "Add to
reading list"/"Send tab", no bookmark Edit/Rename, no history-row
"Remove from history" distinct from Delete, no image "Search image"
(deliberate, no upload), no media "Copy video URL at current time",
no editable "Password manager" beyond the non-filling vault door.
HTML menu: submenus expand inline (not flyout), no type-ahead, focus
starts on first item (`N:12838`).

## 7. History / Bookmarks / Downloads / Library pages

Full-window native surfaces; empty urlbar + placeholder; reached from
three-dot menu, shortcuts, typed `oxide://`, Library Open buttons.
No sidebar except History's own (`N:21023ff`).

### History (`SURFACES.history`, N:15979)

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Clear browsing history (sidebar) | Clear popup: presets + calendar custom range, Sanitizer history only | WORKING | N:21055, N:21100ff |
| Range buttons Last 24h/7d/21d/All | Sets range, re-renders; sidebar spacing fixed in CSS, compact on PC per known defects | PARTIAL | N:21058ff, N:4914 |
| Search history | Filters loaded items (max 300 queried, 120 shown) | PARTIAL | N:15990, N:16018 |
| History row click | Opens in current tab | WORKING | N:16037 |
| Row delete (trash) | Direct SQL delete visits+place (bypasses Places observers; bookmarked places kept) | PARTIAL | N:16025ff |
| Sidebar pin (collapse) | Keep-sidebar-open toggle | WORKING | N:21240ff |

No favicons in rows, no grouping by day, no "open in new tab" except
right-click row menu. Private/Tor: History shortcut blocked
(`N:22583`), but typed `oxide://history` in a Private window is not
blocked by the route handler — check on PC.

### Bookmarks (`SURFACES.bookmarks`, N:16042)

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Search bookmarks | pageSearch filters rows/cards (folder heads stay visible) | PARTIAL | N:16044, N:13205 |
| Import info (i) | Toggles per-browser detection list | WORKING | N:16090ff |
| Import found browsers | Chromium profiles direct import, dedupe, status | PARTIAL | N:16100ff |
| Import Bookmarks file… | File picker, Netscape HTML parse, dedupe | WORKING | N:16128ff |
| Bookmarks bar toggle | visibility pref via setToolbarVisibility | WORKING | N:16192, N:8995 |
| Add to bar (current page) | Places toolbar insert; on Bookmarks page the "current page" is the internal tab, so it errors | PARTIAL | N:16175ff, N:9020 |
| Folder sections | One section per real folder incl. empty (mobile hidden if empty) | WORKING | N:16215ff |
| Bookmark row click | Opens in current tab | WORKING | N:16252 |
| Row delete | Places remove + re-render, no confirm/undo | PARTIAL | N:16245ff |

No edit/rename/move/new-folder on the page (sheet has folder choice),
no export, no sort, 600-item cap (`N:16202`).

### Downloads page (`SURFACES.downloads`, N:16259)

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Search downloads | pageSearch filter | WORKING | N:16262 |
| Row click / Open file | Launch file | WORKING | N:16292ff |
| Show in folder | Reveal | WORKING | N:16293 |
| (missing) Cancel/Remove/Copy link/Clear all | Present in sheet, absent on full page | DEAD | N:16259ff |

80-item cap, no live progress, state is text only. Private list
scoping as sheet (`N:16269`).

### Library (`SURFACES.library`, N:18845)

| Control | Action / wiring | Status | Evidence |
|---|---|---|---|
| Search library | pageSearch across sections | WORKING | N:18850 |
| Open (Bookmarks/History/Downloads) | Opens full page | WORKING | N:18897ff |
| Recent item rows (5 each) | Open in current tab (downloads rows with file path do not open) | PARTIAL | N:18922 |
| Reading list row | Opens URL | WORKING | N:18922 |
| Reading list delete | Removes from pref + re-render | WORKING | N:18912ff |
| Section counts | Shows loaded count (≤5) as "items", not true totals | PARTIAL | N:18892ff |

## 8. Keyboard shortcuts

Registry `OxideCore.SHORTCUTS` (`N:2365`), dispatch `runShortcutAction`
(`N:22533`), handler `N:22658ff`. `null` action = stock engine key,
listed in Settings but not wired by Oxide.

Oxide-handled (string action):

| Keys | Action | Status | Evidence |
|---|---|---|---|
| Ctrl+Shift+N, Ctrl+Shift+P | Private window | WORKING | N:2370 |
| Alt+Shift+N | Tor window | WORKING | N:2372 |
| Ctrl+M | Mute/unmute tab | WORKING | N:2380 |
| Ctrl+Shift+\ | Split view — `event.key` is `\|` with Shift on US layouts, parser wants `\`, so it never fires | DEAD | N:2381, N:2476 |
| Ctrl+Shift+Q | Quit | WORKING | N:2383 |
| Ctrl+K, Ctrl+E | Focus+select urlbar (not search-mode) | PARTIAL | N:2391 |
| Ctrl+D | Add-bookmark sheet | WORKING | N:2422 |
| Ctrl+B | Bookmarks page (overrides stock sidebar) | WORKING | N:2424 |
| Ctrl+H, Ctrl+Shift+H | History page; blocked Private/Tor with toast | WORKING | N:2426 |
| Ctrl+J, Ctrl+Shift+Y | Downloads sheet | WORKING | N:2428 |
| Ctrl+Shift+Delete | Burn drill in Shield (not confirm sheet) | PARTIAL | N:2430, N:22561 |
| Ctrl+Shift+O | Oxide Shield surface | WORKING | N:2433 |
| Ctrl+Shift+S | Shield sheet | WORKING | N:2434 |
| Alt+Shift+I | Identity sheet | WORKING | N:2435 |
| Alt+Shift+B | Burn confirm | WORKING | N:2436 |
| Alt+Shift+V | Autofill settings category | WORKING | N:2437 |
| Alt+Shift+S | Spaces sidebar toggle, fallback Tabs page | PARTIAL | N:2438, N:22602ff |
| Alt+Shift+M | Media sheet | WORKING | N:2439 |
| Alt+Shift+P | Screenshot sheet; broken on PC | PARTIAL | N:2440 |
| Alt+Shift+Y | Sync surface | WORKING | N:2441 |
| Ctrl+, | Settings | WORKING | N:2442 |
| Ctrl+Shift+A | Extensions sheet | WORKING | N:2443 |
| Ctrl+P (listed null, actually intercepted) | Oxide print; broken on PC | PARTIAL | N:22660 |
| Ctrl+F (listed null, actually intercepted) | Oxide find; broken on PC | PARTIAL | N:22667 |
| Esc | Closes cert/sheets/context menu; does not stop loading first | PARTIAL | N:22682ff |
| Alt+Shift+K / Alt+Shift+T (Tools palette/tools) | Extension commands, not in registry/Settings list; Tools button unreachable | PARTIAL | tools/manifest.json |

Stock-reliant (null action, UNVERIFIED as a group; each listed in
Settings): Ctrl+T, Ctrl+N, Ctrl+W, Ctrl+Shift+W, Ctrl+Shift+T,
Ctrl+Tab, Ctrl+Shift+Tab, Ctrl+PageDown, Ctrl+PageUp, Ctrl+1-8,
Ctrl+9, Ctrl+Q, Alt+Left, Alt+Right, Alt+Home (stock Home button
removed — target unclear), Ctrl+L, Alt+D, Ctrl+R, F5, Ctrl+Shift+R,
F11, Ctrl+U, Ctrl+S, Ctrl+O, F9 Reader (stock, branded), Ctrl+G,
Ctrl+Shift+G, F3, Shift+F3, Ctrl++, Ctrl+-, Ctrl+0, Ctrl+A/C/X/V,
Ctrl+Shift+V, Ctrl+Z, Ctrl+Y, Ctrl+Shift+D (bookmark all tabs, stock
dialog), Ctrl+Shift+B (bookmarks bar), F12, Ctrl+Shift+I/J/E/M,
F7, F6, Shift+F6. Evidence `N:2365-2455`. None of these were proven
on the Windows build in this audit; several open stock Firefox
surfaces (bookmark-all dialog, reader, sidebar) that Oxide elsewhere
suppresses.

## 9. Counts and dead list

306 audited control rows in the tables above:

| Status | Rows |
|---|---|
| WORKING | 182 |
| PARTIAL | 82 |
| DEAD | 32 |
| UNVERIFIED | 10 |

DEAD rows understate dead items: the main-menu rows and duplicate-menu
row each cover many items (see list below), and the stock-shortcut
group in §8 is counted in prose, not rows.

DEAD controls (explicit):

1. Every main-menu `act()` item — 5 pills, 8 Your Oxide rows,
   Screenshot/Print/PDF/Translate/Share/Find, 6 DevTools subitems,
   Quit/Settings/Shield (finding 1, recursion).
2. Duplicate XUL app-menu, ~28 items + zoom row (never displays).
3. Stock star, reader, PiP, translations, search-mode/one-offs
   urlbar buttons (CSS-hidden, no replacement for reader/PiP/one-offs).
4. Reader entry point as shipped (slice button unseeded).
5. Unseeded slice toolbar buttons as entry points: Vault, Tools, Tabs,
   Sync, Settings, Site, Profiles, Private/Tor, Shield duplicate.
6. Downloads page Cancel/Remove/Copy-link/Clear-all (absent).
7. Ctrl+Shift+\ split-view shortcut (key parsing).

## 10. Verification done / not done

Done: full static read of the chrome/menu/popup/page-tool code paths
above; existing node suites run against the live tree —
context-menus 32/32, keyboard-shortcuts 18/18, toolbar-icons 29/29,
inspect-devtools 25/25, extensions-popup 11/11, history-clear 10/10,
every-menu-fixes 7/7, flat-menus 13/13, urlbar-focused 10/10 pass;
media-controls 16/18 (playing-state colour, seek/live) and
desktop-fixes 33/35 (installer fixver, onboarding — outside this
slice) fail. Those suites are largely string/model checks; they do not
prove PC behaviour and did not catch finding 1.

Not done: no live Windows/ESR run, no screenshots, no PC attribute
inspection for Home/Burn grey or `[open]` grey-box, no Tor/Private
typed-route check, no print/find/translate reproduction. Every
WORKING above still needs Qasim's PC verdict; every PARTIAL tied to a
known defect needs re-test after the fix slices land.


---

# Slice E audit — Private/Tor, Vault/TOTP/Bitwarden, Sync, Spaces/tab groups, Extensions, Installer/branding/UAC, About/update, Default browser, Import

Date: 2026-12-27. Scope: `~/workspace/oxide-firefox/` source + `build/`. No product edits.
Method: static wiring trace of every control/action (native chrome, extension slices, fallback pages, installer scripts) + targeted unit tests (below). No live Windows run in this slice — PC verdicts already known are folded in and marked.

Status key:
- **WORKING** — control → handler → real engine/extension API, end-to-end in source (unit-tested where noted). Not a PC pass unless stated.
- **PARTIAL** — wired but incomplete, gated, fallback-only, known-broken on PC, or a sub-path missing.
- **DEAD** — visible control with no effect, disabled with no working route, or honest "not available" placeholder.
- **UNVERIFIED** — wired in source but depends on engine/OS/external service behaviour not proven here.

Abbreviations: `N` = `build/autoconfig/oxide-native.js`, `PT` = `private-tor/`, `V` = `vault/`, `S` = `sync/`, `SP` = `spaces/`, `T` = `tabs/`, `PR` = `profiles/`, `L` = `library/`. Line numbers are source lines at audit time.

## Headline findings (read first)

1. **Vault unavailable on PC is a bridge/activation failure, not missing vault code.** The vault slice is complete (crypto, TOTP, Bitwarden, autofill: `V/background.js:165-487`), but the primary native Passwords surface reaches it only through an encrypted storage-queue bridge (`N:6925-7042` ↔ `V/background.js:536-656`). If the slice is missing/inactive or never publishes `oxideVaultBridgePub`, every native vault control collapses to "Vault unavailable" (`N:15512-15520`, popup `N:14856`). Fresh-profile slice activation is still the owed check (`build/patches/extension-signing.md`, route ii caveat). Also `dist/vault@oxide.orin.xpi` and `dist/sync@oxide.orin.xpi` are **stale vs source** (built 11:00, `background.js` differs) — a package built from `dist/` without rebuilding ships older vault/sync than the source audited here. `build/apply-branding.sh:140-157` only rebuilds XPIs if vault XPI missing or `home.js` newer, so this staleness passes silently.
2. **Installer Firefox logo / "Unknown publisher" (known PC defect): source now contains the fixes, shipped build predates or bypassed them.** Oxide icon/version stamping exists (`build/windows/pullback-0.1.0-beta/fixver.py:112-349`, `build/patch-installer.py:61-147`, `setup.ico` byte-identical to Oxide `firefox.ico`), but packaging scripts in-tree are bare `./mach build` / `./mach package` (`build-inner.sh`, `package-inner.sh`) — nothing in-tree proves `fixver.py`/`patch-installer.py` ran on the shipped exe. Unsigned ⇒ SmartScreen "Unknown publisher" is expected and honest (`build/branding/oxide/branding.nsi` CertName empty); no source fix exists short of signing/MSIX.
3. **Tor/Vault native-host installer macros are never invoked.** `OxideTorInstall`/`OxideVaultInstall` (`build/windows/tor/installer-tor.nsh:19`, `build/windows/vault-keychain/installer-vault.nsh:16`) have no `!insertmacro` caller anywhere in `build/`; `apply-branding.sh:164-171` stages only the vault fragment, Tor fragment is not even staged. Live Tor was proven on Windows (prior report), so registration happened by hand/out-of-tree — it is **not reproducible from this source**. A clean rebuild risks Tor helper + vault keychain silently absent.
4. **Import exists and is wired; "not found" is discoverability.** Full import lives in Settings → Data & Transfer (`N:734`, `N:14088-14780`) + onboarding (`build/autoconfig/oxide-onboarding.js:1096`) + Library bookmarks import (`L/library.js:560-595`). There is no main-menu Import entry. Firefox bookmarks direct-read and Safari direct-read are honestly absent (HTML file route only).
5. **Bitwarden via the primary native surface likely cannot fetch**: native "Save Bitwarden setup" never requests the optional host permission (`N:15580-15605`), while the fallback page does (`V/vault.js:238-248`). Background fetch (`V/bitwarden.js:94-146`) needs that grant. Argon2id accounts are also unsupported (`V/bitwarden.js:110`).
6. **One failing test in this slice's set**: `tests/tor-private-window.test.js` 23/24 — "mode badge: right of tab bar left of arrow, ember, Tor label, stock hidden" FAILS. All other targeted suites passed (tor-home, private-home, native-vault, vault-totp, totp-autofill, sync-oxide-server, space-group-migration, spaces-panel, extensions-popup, github-updates, default-reset-about, data-transfer, tor-core, sync-transport, vault-keychain: 32 pass / 1 fail at file level in the combined run).

---

## A. Private / Tor windows

Primary surface is native (`N` tor-home/private-home + window openers); `PT/private-tor.html` is the blocked/fallback landing and the slice background owns Tor routing. Both traced.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| A1 | New Private window (menu, Home footer, app-menu, shortcut Ctrl+Shift+N/P, Settings→Private & Tor Open) | `openPrivateWindow` → `OpenBrowserWindow({private:true})`, optional URL load after 600ms | WORKING | N:12034-12055, N:10835, N:11257, N:22465, N:20290-20304 |
| A2 | New Tor window (same entries, Alt+Shift+N) | `openTorWindow` → new window, Tor container ensured, landing in container, URL only if Tor ready else blocked landing+toast | WORKING | N:12072-12120, N:12137-12160 |
| A3 | Open link/image/page in Private (context menus) | `openUrl(...,"private")` / `openPrivateWindow(win,url)` | WORKING | N:12273, N:12305, N:12323, N:11468 |
| A4 | Open link/image/page in Tor (context menus) | `openInTor` → new Tor window or in-window fail-closed navigate | WORKING | N:12161-12180, N:12274, N:12307 |
| A5 | Open in container/Space (context submenu) | container submenu → reopen in container | WORKING | N:1380, N:12682-12740 |
| A6 | Private Home search box + Go | private engine template / URL detect → loadURI in private window | WORKING | N:20102-20160 (submit/goBtn) |
| A7 | Private Home speed dials (open) | bundled logos, `go(url)` | WORKING | N:20162-20185 |
| A8 | Private dial right-click remove; Add tile (prompt title+https URL, max 4) | `oxide.private.shortcuts` pref, re-render | WORKING | N:20178-20200 |
| A9 | Private Home Burn Private | `openBurnConfirm` (scope=private, closes private windows) | WORKING | N:20157, N:5801-5870 |
| A10 | Private Home "Open Tor window" | `openTorWindow` | WORKING | N:20160 |
| A11 | Tor Home Connect Tor / Disconnect Tor | storage command bridge → slice `helperCommand(start/stop)` → native host `oxide_tor`; progress poll 1.5s×120 | PARTIAL | N:19990-20030, N:12163-12180; PT/background.js:140-200,230-256. Works when helper registered (proven live on Windows per prior report) but installer macro unwired (Headline 3) |
| A12 | Tor Home status/progress/note paint | `oxideTorStatus` snapshot poll | WORKING | N:20040-20095; PT/background.js:201-228 |
| A13 | Tor Home New identity (disabled until verified) | command bridge → `tor:newIdentity`: helper newnym + clear Tor cookies + reload Tor tabs | WORKING | N:20115-20122; PT/background.js:329-349 |
| A14 | Tor Home Bridges button | toast "not available in this version yet" only; bridge plumbing exists in slice (`oxideTorBridges` → helper) but no UI writes it | DEAD | N:20105-20110; PT/background.js:165-180 (comment: UI not shipped) |
| A15 | Tor Home "I already run Tor" checkbox | manualOn/manualOff → container + `manualTor` state; routing via user Tor, unverified label | WORKING | N:20123-20128; PT/background.js:238-245 |
| A16 | Tor security level Standard/Safer/Safest | `applySecurityLevel` → real engine prefs + shield sync | WORKING | N:20129-20136, N:9360-9375 |
| A17 | Tor speed dials (DDG onion, Tor Project, Proton onion, Wikipedia) | `navigateTorTab` fail-closed | WORKING | N:19792-19805, N:20137-20140, N:12182-12215 |
| A18 | Address-bar / typed navigation inside Tor window | `torNavigationDecision` gate; blocked → Tor Home + toast, never clearnet | WORKING | N:12182-12215, N:705-720 |
| A19 | Tor proxy routing + request guard (container tabs) | `proxy.onRequest` SOCKS + `webRequest` cancel/redirect when Tor down | WORKING | PT/background.js:89-120, PT/tor-core.js |
| A20 | Leak guards (WebRTC disable_non_proxied_udp, prediction off) | `browser.privacy.network` set at startup, failure swallowed (fork pref fallback) | PARTIAL | PT/background.js:124-139 |
| A21 | Settings → Private & Tor: Open Private / Open Tor rows | same openers as A1/A2 | WORKING | N:20290-20310 |
| A22 | Resist fingerprinting in Private toggle | `privacy.resistFingerprinting.pbmode` boolRow | WORKING | N:20304-20308 |
| A23 | Fallback landing: primary Connect/Open Private/Open Tor | message → slice handlers | WORKING | PT/private-tor.js:180-196; PT/background.js:309-328 |
| A24 | Fallback: Disconnect, manual-Tor checkbox | `tor:disconnect`/`tor:setManual` (setManual does not ensure container — native bridge path does) | PARTIAL | PT/private-tor.js:163-179; PT/background.js:311-321 vs 238-245 |
| A25 | Fallback: secondary Burn private / New identity | `tor:burnPrivate` closes incognito windows; newIdentity as A13 | WORKING | PT/private-tor.js:197-211; PT/background.js:329-371 |
| A26 | Fallback: switch-mode (Open Private/Tor window), search submit | new window of other mode; Tor search blocked until connected; private search opens private window (falls back to same-tab navigation on error — leak into normal tab possible) | PARTIAL | PT/private-tor.js:91-113,212-242 |
| A27 | Slice toolbar button (Private/Tor) | opens Settings privacy/private-tor panel or fallback page | WORKING | PT/background.js:389-405 |
| A28 | Private/Tor mode badge in tab bar | CSS/JS badge; stock indicator hidden | PARTIAL | N:3111-3115; tests/tor-private-window.test.js mode-badge case FAILS (23/24) |
| A29 | Burn/Bookmark toolbar icons hidden in Private/Tor; downloads scoped private | CSS hide + Downloads.PRIVATE selection | WORKING | N:3097-3110, N:6382-6450 |
| A30 | Tor helper process start/stop/newnym/health (native host) | python host, bootstrap streaming, fail-closed on disconnect | UNVERIFIED | PT/native-host/oxide-tor-host.py; PT/background.js:140-164. Unit-tested with fake Tor (PT/tests/), live-proven once on Windows, not reproducible from installer source (Headline 3) |

## B. Vault / TOTP / Bitwarden

Primary surface: native Passwords (`vaultSection` + secure popup) over encrypted bridge to slice. Fallback: `V/vault.html`. Content script: autofill pill.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| B1 | Provider tabs Oxide / Bitwarden / External (native) | pref `oxide.vault.provider` instant switch + background `vault:setUi` sync (errors swallowed) | PARTIAL | N:15463-15495. Tab switches even if slice dead; slice provider may stay stale |
| B2 | Native vault status load / "Vault unavailable" + Try again | `vault:status` via bridge, 8s deadline, retry redraws | PARTIAL | N:15525-15545, N:6970-7042. Known PC defect: this is the failure the user sees |
| B3 | Open Vault (secure popup) | `openVaultPopup`, blur/lock on focus loss, Esc, click-outside | PARTIAL | N:15610-15630, N:14780-14860. Blocked by same bridge failure as B2 |
| B4 | Create vault (master + confirm) / Unlock | `vault:create`/`vault:unlock` → AES-GCM seal/unseal in slice | WORKING | N:14890-14935; V/background.js:171-187; V/vault-core.js. Unit-tested (vault-keychain.test.js, native-vault) |
| B5 | Lock vault (popup + fallback) | `vault:lock`, key/items dropped, raw key zeroed | WORKING | N:14945-14955; V/background.js:66-70,197 |
| B6 | Pending save prompt Save login / Not now (popup + fallback) | `vault:confirmSave`/`dismissSave`, 5-min expiry | WORKING | N:14860-14890; V/background.js:342-353 |
| B7 | Search logins (popup + fallback) | client filter over `vault:list` | WORKING | N:14955-14970; V/vault.js:83-95,138 |
| B8 | Add login (title/url/user/password/notes/TOTP secret) | `vault:add`, TOTP parsed+sealed, secret never reshown | WORKING | N:14970-15000; V/background.js:216-221,237-245 |
| B9 | Edit login (blank password keeps old) / Cancel edit | `vault:update` | WORKING | N:15045-15065; V/background.js:222-229 |
| B10 | Delete login (two-tap arm) | `vault:delete` | WORKING | N:15060-15075; V/background.js:278-282 |
| B11 | Show password (15s auto-hide) | `vault:reveal` | WORKING | N:15015-15035; V/background.js:210-215 |
| B12 | Copy password (clipboard clear 30s) | reveal + copyText + scheduled clear | WORKING | N:15035-15045 |
| B13 | TOTP code display + Copy code (countdown) | `vault:totpCode`, code only, never secret | WORKING | N:15075-15105; V/background.js:230-236. Tests: vault-totp 15/15 |
| B14 | Remove two-factor code | `vault:removeTotp` | WORKING | N:15105-15120; V/background.js:246-254 |
| B15 | Set/replace TOTP on existing login | via edit form `totpInput` → `vault:setTotp` path in update | WORKING | N:14985-14995; V/background.js:237-245 |
| B16 | Change master password | `vault:changePassword` re-seal, data key kept | WORKING | N:15135-15155; V/background.js:198-206 |
| B17 | Auto-lock select (Never/5/15/30/60) | `vault:setUi autoLockMinutes`; 30s idle tick locks | WORKING | N:15155-15165; V/background.js:90-99 |
| B18 | Export backup (encrypted record) | `vault:export` → file download (fallback page); native popup has no export button | PARTIAL | V/vault.js:171-181; V/background.js:289-295. Native-only user cannot export from Passwords popup (Data & Transfer vault export exists, §H) |
| B19 | Import backup… (encrypted record + password) | `vault:importRecord` | WORKING | V/vault.js:182-210; V/background.js:296-309 |
| B20 | Import CSV… (Chrome/Bitwarden) | `vault:importCsv` parse+merge | WORKING | V/vault.js:186-200; V/background.js:310-321 |
| B21 | Generate password (popup/settings/content) + Copy | `vault:generate`/`content:generate` | WORKING | N:7125-7150; V/background.js:283-288; V/content.js:257-264 |
| B22 | Save passwords mode Ask/Always/Never | `vault:setUi saveMode`, honoured in saveCandidate | WORKING | N:7095-7110; V/background.js:450-487 |
| B23 | Auto sign-in toggle (single match, never Private/Tor, never submit) | `autoSignin` → content matches flag | WORKING | N:7110-7120; V/background.js:389-402; V/content.js:295-300 |
| B24 | Never-save sites list add/remove | `neverSites` setUi, host-normalised, honoured on save | WORKING | N:7150-7190; V/background.js:41-48,457-458 |
| B25 | Bitwarden presets Bitwarden.com/.eu/Self-hosted (native) | fills server input only | WORKING | N:15565-15580 |
| B26 | Save Bitwarden setup (native) + server check | setUi + `vault:bitwardenCheck` fetch; **no host-permission request** | PARTIAL | N:15580-15605; V/bitwarden.js:189-213. See Headline 5 |
| B27 | Check server (fallback page) | requests optional origins permission, then check | WORKING | V/vault.js:238-259; V/manifest.json optional_permissions https://*/* |
| B28 | Bitwarden server/email inputs (fallback, change-persist) | setUi with validation (https, email shape) | WORKING | V/vault.js:224-226; V/background.js:25-55 |
| B29 | External manager: Open Extensions button | `openPanel(win,"extensions")` | WORKING | N:15545-15565 |
| B30 | Autofill pill on password pages (show/hide panel) | content script, shadow DOM | WORKING | V/content.js:104-118,270-300 |
| B31 | Fill login item tap (origin-matched) | `content:fill`, background re-checks origin | WORKING | V/content.js:172-179; V/background.js:403-411 |
| B32 | Unlock from autofill panel (password + TOTP variants) | `content:unlock` → matches refresh | WORKING | V/content.js:200-216; V/background.js:443-449 |
| B33 | Bitwarden Fetch & fill (+2FA code prompt, choose-login list, TOTP code fill) | `vault:bitwardenFetch` → prelogin/token/sync/decrypt, secret→code in background | PARTIAL | V/content.js:217-256; V/background.js:362-388; V/bitwarden.js:94-188. PBKDF2 only, Argon2id refused (bitwarden.js:110); permission gap B26 |
| B34 | TOTP autofill item tap + countdown (OTP fields, single/split boxes) | `content:totpMatches`/`totpFill`, private/Tor refused | WORKING | V/content.js:148-199; V/background.js:412-442. Tests totp-autofill 23/23 |
| B35 | Save-on-submit candidate detection | submit listener → `content:saveCandidate` → pending/always/never + notification | WORKING | V/content.js:309-318; V/background.js:450-487 |
| B36 | Save notification click → Passwords panel | notifications.onClicked | WORKING | V/background.js:134-140,159-164 |
| B37 | Vault toolbar button | Settings passwords/vault or fallback page | WORKING | V/background.js:115-133 |
| B38 | Windows Hello / fingerprint unlock | deliberately removed: status always unavailable, legacy DPAPI blob deleted, helper never probed | DEAD | V/background.js:71-89,188-196. By design (master-only, Qasim 2026-12-26); keychain host code still shipped but unused |
| B39 | Safety check vault row | `vault:safetyCheck` via bridge | PARTIAL | V/background.js:322-340; N:20700-20740. Same bridge dependency as B2 |
| B40 | TOTP sync export/import (encrypted exception) | `vault:exportTotpForSync`/`importTotpSync` via sync flow | WORKING | V/background.js:255-277; N:7288, totpForSync |


## C. Sync pairing

Primary surface native Sync (`N:16360-17010`); slice background is engine; `S/sync.html` is a retired pointer page. Bridge dependency as Vault (B2) applies to every `syncSend`.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| C1 | Sync with Oxide server row (Coming soon, aria-disabled) | no handler, disabled by design | DEAD | N:16370-16385. Honest placeholder per Qasim direction |
| C2 | Choice rows Same Wi-Fi / Home server / Manual code | scroll/focus section; Wi-Fi also enables sync pref | WORKING | N:16385-16430, N:13792-13810 |
| C3 | Sync on this device toggle | pref + `sync:setEnabled` (off resets pairing) | WORKING | N:16450-16465; S/background.js:427-432 |
| C4 | Device name input (input+change save) | `sync:setSettings deviceName` | WORKING | N:16465-16480; S/background.js:35-51 |
| C5 | Start pairing — show my code | ensure-enabled + WebRTC host-candidate unhide → `sync:pairCreate` offer code | PARTIAL | N:16520-16575; S/background.js:342-356. Depends on bridge + LAN WebRTC; phone pairing explicitly not yet (N:16478-16482) |
| C6 | Join with a code — make my answer | `sync:pairJoin` answer code | PARTIAL | N:16575-16590; S/background.js:367-386 |
| C7 | Accept answer code | `sync:pairAcceptAnswer` | PARTIAL | N:16590-16600; S/background.js:357-366 |
| C8 | Copy my code | clipboard copy of offer/answer | WORKING | N:16600-16610 |
| C9 | Show QR code / Next QR part | chunked QR render of pairing code | WORKING | N:16610-16645 |
| C10 | Scan QR with camera | explicitly not available, paste instead | DEAD | N:16635-16645 |
| C11 | SAS Code matches / Doesn't match (disabled until SAS) | `sync:pairConfirmSas`, payload gated on both confirm | WORKING | N:16645-16660, N:16930-16940; S/sync-transport.js:94-118 |
| C12 | Sync now (disabled until SAS confirmed) | push native data + `sync:pairSync` both-ways encrypted | PARTIAL | N:16660-16675; S/background.js:594-603. Bridge+WebRTC dependent |
| C13 | Disconnect pairing | restore WebRTC prefs + `sync:pairClose` | WORKING | N:16670-16680; S/background.js:619 |
| C14 | Open received tabs toggle | pref honoured on apply | WORKING | N:16680-16690; S/background.js:196-202,234-242 |
| C15 | What-syncs toggles (bookmarks/tabs/settings/shortcuts/reading list/send-to-device/shield exceptions/history/TOTP) | pref + `sync:setSettings` per type, defaults history/TOTP/shield-exc off | WORKING | N:16690-16705; S/background.js:10-20,66-145 |
| C16 | Synced devices list + Forget (unpair) per peer | `sync:unpair` removes peer record (does not revoke already-synced data) | WORKING | N:16900-16915; S/background.js:635-639 |
| C17 | Leave sync (two-tap arm) | `sync:leave` disconnect+wipe peers+disable; bridge keys reset | WORKING | N:16705-16730; S/background.js:620-634 |
| C18 | NAS server address input (persisted), token + sync password (not saved) | pref for URL only | WORKING | N:16745-16775 |
| C19 | Test server (NAS) | `GET /health` with optional Bearer | UNVERIFIED | N:16775-16785. Needs user-run server; no server in this repo slice |
| C20 | Send encrypted sync to server | `sync:manualExport` → `PUT /oxide-sync/blob` | UNVERIFIED | N:16785-16795; S/background.js:604-610 |
| C21 | Get encrypted sync from server | `GET blob` → `sync:manualImport` + apply native/TOTP claims | UNVERIFIED | N:16795-16810; S/background.js:611-618 |
| C22 | Create sync code (manual, passphrase 8+) | `sync:manualExport` encrypted code | WORKING | N:16820-16835; S/sync-core.js:418-421 |
| C23 | Import sync code | `sync:manualImport` apply+record peer | WORKING | N:16835-16850; S/background.js:611-618 |
| C24 | Export sync file… / Import sync file… | native file picker + `sync:export`/`sync:import` | WORKING | N:16850-16900; S/background.js:453-475 |
| C25 | Pairing status / peer label refresh (poll) | `sync:status` → label pref cache for menu | WORKING | N:16950-17000; S/background.js:424-426 |
| C26 | Send to device (context menu item) | queue in native data, delivered at next sync, opens background tab | PARTIAL | N:1361,1390,7220; S/background.js:234-242. Only fires when a sync actually happens |
| C27 | Sync toolbar button | Settings sync panel / pointer page | WORKING | S/background.js:657-675 |
| C28 | Retired sync.html page | pointer text only, no controls | DEAD | S/sync.html:1-9, S/sync.js:1-3. Intentional single-surface |
| C29 | Collect exclusions (Private/Tor tabs, passwords) | container/incognito filter in collect | WORKING | S/background.js:95-115 |
| C30 | Apply payload (bookmarks merge, history, tabs, settings, native claim, TOTP claim) | dedupe plans + pending-native storage claim | WORKING | S/background.js:146-260,438-447; N:7235-7300 |

## D. Tab groups / Spaces (+ Profiles/containers, sleeping tabs)

Primary: native Tabs & Spaces (`N:19019-19475`) + Spaces sidebar panel (`SP/panel.js`). Fallbacks: `SP/spaces.html`, `T/tabs.html`, `PR/profiles.html`.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| D1 | Vertical tabs toggle; Bookmarks bar toggle; Restore-on-startup toggle (Tabs & Spaces) | TabUX pref appliers | WORKING | N:19040-19060 |
| D2 | Group rename input (change) | `group.label = normalizeGroupName` | WORKING | N:19070-19080 |
| D3 | Group colour swatches | `group.color = cname` | WORKING | N:19080-19095 |
| D4 | Group Collapse/Expand | `group.collapsed` toggle | WORKING | N:19095-19105 |
| D5 | Ungroup (keep tabs) | `TabUX.ungroup` → `gBrowser.ungroupTab` per tab | WORKING | N:19100-19105, N:8984-8995 |
| D6 | Create group: name + colour + Group ticked tabs | `TabUX.createGroup` → `addTabGroup`, pinned refused with message | WORKING | N:19110-19160, N:8946-8985 |
| D7 | Tick tab for grouping (checkbox), row click switch, cross close | ticked set; selectedTab; removeTab | WORKING | N:19160-19210 |
| D8 | Recently closed tab Reopen / window Reopen | SessionStore lists, real reopen | WORKING | N:19210-19255 |
| D9 | Split Open/Close, pick right-side tab, Tile windows fallback, restore-on-startup | Split.toggle / tileFallback | WORKING | N:19255-19310 |
| D10 | Space row Open (switch to Space window) | `openSpaceWindow` gather tabs into Space window | WORKING | N:19335-19370, N:11702-11860 |
| D11 | Space rename input | `CIS.update(userContextId,…)` | WORKING | N:19385-19400 |
| D12 | Space recolour swatches | `CIS.update` colour | WORKING | N:19400-19415 |
| D13 | Delete space (two-tap, warns tabs close) | close Space tabs + `CIS.remove` | WORKING | N:19415-19440 |
| D14 | Create space name+colour+Create | `CIS.create(name,color,"circle")` | WORKING | N:19440-19475 |
| D15 | Spaces panel: Space card click / Enter (switch window, migrate tabs+regroup) | panel `switchTo` → windows.create/move/group restore | WORKING | SP/panel.js:131-266,307-320. Test space-group-migration passes |
| D16 | Panel new-tab (+) per Space; header New tab in current | `newTabIn` | WORKING | SP/panel.js:96-110,264,311 |
| D17 | Panel desktop-shortcut button per Space | storage action → native creates shortcut+icon, result via storage | UNVERIFIED | SP/panel.js:267-300; N:12030-12135. Windows shortcut creation not proven in this slice |
| D18 | Panel New Space form: name, colour swatches, Cancel, Create (Tor name reserved) | `contextualIdentities.create` + open window | WORKING | SP/panel.js:330-373 |
| D19 | Panel Manage Spaces; Close panel | opens spaces.html; sidebarAction.close/window.close | WORKING | SP/panel.js:302-328 |
| D20 | Fallback Spaces page: Space list select (view only, does not switch window) | local state re-render | PARTIAL | SP/spaces.js:192-200 |
| D21 | Fallback: filter, New tab in Space, New Space (prompt, orange/circle) | tabs.create cookieStoreId; identities.create | WORKING | SP/spaces.js:219-245 |
| D22 | Fallback: New group (auto-groups first 3 ungrouped inactive tabs, no picker) | `tabs.group` + title | PARTIAL | SP/spaces.js:246-256 |
| D23 | Fallback: group collapse, Sleep group, Ungroup | tabGroups.update; discard; tabs.ungroup | WORKING | SP/spaces.js:192-218 |
| D24 | Fallback: tab Sleep/Wake/Close; Sleep inactive; Wake all | discard/update+reload/remove | WORKING | SP/spaces.js:92-110,220-232 |
| D25 | Fallback Spaces sleep-after select + keep-pinned/audio toggles | `disabled` in HTML; click handlers exist but disabled buttons never fire; values only synced from native Performance | DEAD | SP/spaces.html:65,75,79; SP/spaces.js:287-293. By-design read-only, but presented as toggles |
| D26 | Auto-sleep engine (background alarm 1min + native discard) | spaces alarm reads synced prefs; native `discardBrowser` | WORKING | SP/background.js:6-24; N:8479-8530. Dead duplicate timer left in SP/spaces.js:297-307 (comma expression, never runs — harmless, misleading) |
| D27 | Tabs page: nav Groups/Sleeping, filter | panel switch + filter | WORKING | T/tabs.js:249-265 |
| D28 | Tabs page: select checkboxes + New group from selected (disabled until selection/engine support) | `tabs.group` + title/colour; honest hint if tabGroups absent | PARTIAL | T/tabs.js:38,104,134,171-230 |
| D29 | Tabs page group rename/colour/collapse/sleep/ungroup | tabGroups.update / discard / ungroup | WORKING | T/tabs.js:110-125,193-215 |
| D30 | Tabs page tab sleep/wake/close; Sleep inactive; Wake all | discard/reload/remove | WORKING | T/tabs.js:167-248 |
| D31 | Tabs page sleep-after/keep-pinned/keep-audible | `disabled` in HTML (Set in Settings>Performance); change handlers unreachable | DEAD | T/tabs.html:46,54,56; T/tabs.js:149-163 |
| D32 | Profiles: New Personal tab / New Work tab; container Open/Delete | container tab create; identities.remove | WORKING | PR/profiles.js:72-102 |
| D33 | Profiles: create container name/colour/icon | identities.create | WORKING | PR/profiles.js:103-123 |
| D34 | Profiles: assign site→container + Assign, auto-open toggle, remove assignment | storage + background tabs.onUpdated redirect-reopen | WORKING | PR/profiles.js:124-160; PR/background.js:10-35 |
| D35 | Profiles split arranger: left/right select, swap, layout seg, ratio, Arrange, Bring back | two real windows sized/positioned (not in-window split) | PARTIAL | PR/profiles.js:187-253. Superseded by native split (D9); fallback only |
| D36 | Move tab to Space/container (tab context submenu) | reopen in container, close old | WORKING | N:1492, N:12731-12760 |
| D37 | Add tab to group (tab context submenu, existing/new) | `group.addTabs` / createGroup | WORKING | N:1488, N:12695-12730 |

## E. Extensions install / manage

Native Extensions surface (`N:19478-19845`) + toolbar extensions sheet (`N:6685-6900`). Oxide slices hidden from both lists.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| E1 | Install-extension-from-file developer toggle | pref gates Install button + Reload visibility, re-render | WORKING | N:19490-19500 |
| E2 | Install extension… (file picker .xpi) | `AddonManager.getInstallForFile` + install listener, status/errors | PARTIAL | N:19520-19575. Unsigned files accepted only because signature enforcement is off (packaging/oxide-signing-prefs.js); no permission-confirm prompt of Oxide's own before install |
| E3 | Cancel install (during install) | `install.cancel()` | WORKING | N:19540-19550 |
| E4 | Get extensions (store) | opens addons.mozilla.org in tab; honest no-Oxide-store note | WORKING | N:19500-19520 |
| E5 | Your extensions cards (icon/name/version/on-off) | `getAddonsByTypes(["extension"])`, slices partitioned out | WORKING | N:19575-19630, N:1205-1230 |
| E6 | Card enable/disable toggle | `a.enable()/a.disable()` + re-render | WORKING | N:19800-19820 |
| E7 | Manage → details page; Back | in-surface details, deep-link openManageId retry | WORKING | N:19685-19800, N:19820-19845 |
| E8 | Details Enabled toggle | enable/disable (no re-render; toggleRow repaint) | WORKING | N:19725-19735 |
| E9 | Allow in Private windows toggle | `a.privateBrowsingAllowed = v` | UNVERIFIED | N:19735-19745. Engine property write, not PC-proven here |
| E10 | Optional permission toggles (per permission) | `ExtensionPermissions.add/remove` exact grant | WORKING | N:19745-19785 |
| E11 | Optional site-access / file-access toggles | same, per origin pattern | WORKING | N:19780-19795 |
| E12 | Extension options button (if optionsURL) | addTrustedTab optionsURL | WORKING | N:19645-19660 |
| E13 | Homepage button (if https homepageURL) | addTrustedTab | WORKING | N:19660-19670 |
| E14 | Remove extension (two-tap arm) | `a.uninstall()` + re-render | WORKING | N:19670-19685 |
| E15 | Reload extension (temporarily installed only) | `a.reload()` | WORKING | N:19795-19805 |
| E16 | Permissions list ("What it can access") | userPermissions labels, read-only | WORKING | N:19630-19645, N:1242-1260 |
| E17 | Toolbar sheet: open extension (options or Manage), pin/unpin, more menu (manage/on-off/remove), gear | CustomizableUI widget area; AddonManager ops | WORKING | N:6685-6900 |
| E18 | Bundled slices hidden from unified extensions panel + lists | CSS + partitionExtensions | WORKING | N:3120-3123 |
| E19 | Extension update check / auto-update control | no Oxide UI; `extensions.update.enabled=true` pref only | PARTIAL | build/branding/oxide/pref/firefox-branding.js (extensions.update.enabled). Engine may update AMO extensions silently; user has no per-extension update control |
| E20 | Blocklisted/disabled-by-engine state display | card shows On/Off only; no appDisabled/blocklist reason surfaced | PARTIAL | N:19615-19630 |


## F. Installer / branding / UAC

No installer UI code in-tree beyond patch scripts + branding assets; stock NSIS wizard is upstream. Audited: patch scripts, branding overlay, packaging scripts, native-host fragments.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| F1 | SFX outer exe icon (Firefox logo defect) | `fixver.py` replaces RT_ICON frames with Oxide ico, verifies byte-match, fails loudly | PARTIAL | build/windows/pullback-0.1.0-beta/fixver.py:112-349. In source; shipped exe showed Firefox logo ⇒ not run/not effective on that build; packaging scripts don't call it |
| F2 | SFX title "Oxide Browser Setup" (app.tag) | patch-installer rewrites Title; fixver verifies | PARTIAL | build/patch-installer.py:49-59; fixver.py:22-24,330-349 |
| F3 | Version resources Company/Product/OriginalFilename (Orin Developers) | NSIS VIAddVersionKey rewrite + fixver stamp | PARTIAL | build/patch-installer.py:100-112; fixver.py:190-270. Version info ≠ signature |
| F4 | Publisher / SmartScreen "Unknown publisher" | unsigned, CertName empty by design | DEAD | build/branding/oxide/branding.nsi (CertNameDownload ""); build/windows/updater/verify-installer.ps1:1-41. No cert/MSIX in source — honest, unresolved |
| F5 | NSIS wizard icon (MUI_ICON/MUI_UNICON) | rewritten to branding `firefox.ico` (= Oxide icon, setup.ico identical md5) | WORKING | build/patch-installer.py:113-119; md5 build/branding/oxide/firefox.ico == setup.ico |
| F6 | Wizard artwork wizHeader/wizWatermark (Oxide on obsidian) | assets present 150×57 / 164×314 24-bit BMP; overlay replaces unofficial seed | UNVERIFIED | build/branding/oxide/wizHeader.bmp, wizWatermark.bmp; branding.nsi colour defines. Not seen in a built wizard here |
| F7 | Wizard colours obsidian/white/ember progress | branding.nsi COMMON_* defines | UNVERIFIED | build/branding/oxide/branding.nsi |
| F8 | No UAC: NONADMIN_ELEVATE removed, RequestExecutionLevel user, UAC::RunElevated/runas stripped | regex patch, idempotent | PARTIAL | build/patch-installer.py:61-80. Regex-only: elevation paths not matching patterns survive; no built-installer proof in-tree |
| F9 | Per-user install dir %LOCALAPPDATA%\Programs\Oxide | PROGRAMFILES path rewrite | PARTIAL | build/patch-installer.py:81-88. Only known Brand/Firefox path shapes rewritten |
| F10 | Registry HKCU writes/deletes, HKLM reads kept; INSTDIR_REG_KEY HKCU; SetShellVarContext current | regex patch | PARTIAL | build/patch-installer.py:82-99 |
| F11 | Brand strings Oxide/Oxide Browser/Orin Developers (ftl/dtd/properties, confvars vendor/app-id/basename, MAR channel) | overlay + apply-branding patches, fail-loud greps | WORKING | build/branding/oxide/locales/en-US/brand.*; build/apply-branding.sh:95-135 |
| F12 | About logo/wordmark, app icons (default16-512, document, private_browsing, newwindow) | assets in branding overlay | UNVERIFIED | build/branding/oxide/*.png,*.ico, content/about-logo.*. Visual check owed on built package |
| F13 | Distribution staging: policies.json + 17 XPIs + signing prefs, count verified | apply-branding copies + count check | PARTIAL | build/apply-branding.sh:137-162. Count checked, freshness not (Headline 1 stale dist) |
| F14 | Tor bundle + native host install/registration (HKCU) | NSIS macro exists, **never invoked, not staged** | DEAD | build/windows/tor/installer-tor.nsh:19-49; no caller in build/ (grep). Headline 3 |
| F15 | Vault keychain host install/registration (HKCU) | staged by apply-branding, macro **never invoked**; host unused anyway (B38) | DEAD | build/apply-branding.sh:164-171; build/windows/vault-keychain/installer-vault.nsh:16-42 |
| F16 | Uninstall (Tor kill+reg delete, vault reg delete) | macros exist, same unwired state; stock uninstaller patched HKCU | PARTIAL | installer-tor.nsh:42-49; installer-vault.nsh:40-42; patch-installer candidates include uninstaller.nsi |
| F17 | Default-browser / protocol registration at install | no Oxide installer code; relies on stock NSIS + ShellService at runtime (§G) | UNVERIFIED | absence in build/patch-installer.py + branding.nsi |
| F18 | Stub/downloader URLs, help/about links | GitHub releases/issues URLs in branding.nsi | WORKING | build/branding/oxide/branding.nsi URL* defines |
| F19 | Packaging pipeline reproducibility (build→package→fixver→verify) | in-tree scripts are bare mach build/package; fixver/patch steps manual | PARTIAL | build/windows/pullback-0.1.0-beta/build-inner.sh, package-inner.sh, README.md |

## G. About / update / default browser

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| G1 | About identity (logo, name, version pill 0.1.0 Beta) | baked prefs oxide.desktop.version/Label, engine fallback | WORKING | N:18659-18685, N:9145-9155; branding prefs |
| G2 | Set as Default (About) | ShellService.setDefaultBrowser(true,false), re-check, toast incl. Windows-settings fallback message | UNVERIFIED | N:18680-18705, N:20335-20365. Windows often refuses programmatic default; fallback is words only, no deep-link to Settings |
| G3 | Default browser row (Settings General/System) + check-on-startup toggle | same ShellService; `browser.shell.checkDefaultBrowser` | UNVERIFIED | N:18365-18410 |
| G4 | Already-default state (button disabled, label) | isDefaultBrowser() | WORKING | N:18683-18690, N:18378-18382 |
| G5 | Check for updates automatically toggle (About + System, synced pref) | `oxide.update.enabled`, launch+hourly check, 1h throttle | WORKING | N:18730-18745, N:18237-18242, N:9186-9192 |
| G6 | Update channel Beta/Stable select (System) | `oxide.update.channel`, prerelease gating in pickRelease | WORKING | N:18229-18237, N:65-88 |
| G7 | Check for updates (manual) | GitHub releases API, desktop-vX.Y.Z pick, status paint | WORKING | N:18745-18810, N:9186-9210. Test github-updates passes |
| G8 | Get update (unsigned/no-manifest route) | opens GitHub release page | WORKING | N:18760-18770, N:18815-18830 |
| G9 | Download update in-app (signed manifest route) | Ed25519 manifest verify → asset SHA-256+size verify → save to Downloads | UNVERIFIED | N:9210-9290. No signed release exists yet to prove against; key baked in branding prefs |
| G10 | Run installer (after verified download) | nsIProcess launch on Windows, else leave in Downloads | UNVERIFIED | N:18785-18800, N:9290-9305. SmartScreen still applies (F4) |
| G11 | Known-update banner on About open | cached oxide.update.available vs current | WORKING | N:18810-18830 |
| G12 | Protection summary row (tracking/adblock state) | live pref read | WORKING | N:18830-18855 |
| G13 | Privacy Policy expand | static text incl. update-check disclosure | WORKING | N:18855-18875 |
| G14 | Licenses expand | static text (MITNC + engine licences) | WORKING | N:18875-18905 |
| G15 | Filter lists row / Check for filter updates (About actions card) | shield slice storage state + update trigger | PARTIAL | N:18835-18860; shield bridge dependency |
| G16 | Reset settings (adjacent, System) | clears user setting prefs only, keep-list incl. version/update key | WORKING | N:18260-18305, N:20365-20400. Test default-reset-about passes |

## H. Import (browsers, bookmarks file, .oxide transfer, Library)

Primary: Settings → Data & Transfer. Known defect "import not found" = no menu entry; category exists in sidebar + universal search.

| # | Control / action | Wiring | Status | Evidence |
|---|---|---|---|---|
| H1 | Discoverability: sidebar Data & Transfer + settings search entries | category + search index rows | PARTIAL | N:734, N:815, N:851-857. No main-menu/bookmarks-menu Import entry |
| H2 | .oxide export toggles Bookmarks/History(off)/Tabs/Settings/Vault-encrypted(off) | selection state, preview invalidation | WORKING | N:14140-14165 |
| H3 | Preview export | `sync:transferPreviewExport` counts | WORKING | N:14165-14180; S/background.js:482-488 |
| H4 | Download .oxide file (passphrase ×2, 8+, preview required) | `sync:transferExport` of previewed snapshot + file picker write | WORKING | N:14180-14220; S/background.js:489-505 |
| H5 | Restore: choose file / drag-drop .oxide | file picker + drop, read text | WORKING | N:14220-14280 |
| H6 | Preview import (passphrase) | `sync:transferPreviewImport` dedupe-aware counts | WORKING | N:14245-14265; S/background.js:506-521 |
| H7 | Restore toggles + Restore confirm (vault master if vault on) | `sync:transferImport` snapshot-first + vault record replace | WORKING | N:14280-14340; S/background.js:522-563 |
| H8 | Undo last restore (file password, optional vault master) | `sync:transferRollback` removes added/closes tabs/restores settings+vault | WORKING | N:14340-14385; S/background.js:570-579 |
| H9 | Discard snapshot; snapshot status line | `sync:transferDiscardSnapshot`/`SnapshotStatus` | WORKING | N:14375-14400; S/background.js:564-582 |
| H10 | Browser import toggles Bookmarks/History(off)/Settings(off) | selection, Safari/Firefox honest labels | WORKING | N:14455-14495 |
| H11 | Preview browsers (detect Chrome/Edge/Brave/Opera/Vivaldi/Firefox/Safari, all profiles) | profile candidate scan (LocalAppData/Roaming, registry App Paths), parse Bookmarks/Preferences/prefs.js | UNVERIFIED | N:13830-13985, N:14495-14585. Parser unit-tested; real Windows profile scan not proven here |
| H12 | Import found browsers (confirm) | bookmarks merge dedupe, history insert, homepage/bookmarks-bar settings apply | UNVERIFIED | N:14585-14645, N:13985-14020. Search-engine setting preview-only, not applied (N:14575-14585) |
| H13 | Firefox direct bookmarks import | explicitly not read; HTML file route only (history/settings direct) | DEAD | N:14435-14455, N:14545-14560 |
| H14 | Safari direct import | nothing read; HTML file route only | DEAD | N:14440-14460, N:14540-14550 |
| H15 | Passwords/cookies/extensions import from other browsers | not offered anywhere | DEAD | absence in N:14403-14645 (bookmarks/history/settings only) |
| H16 | Bookmarks HTML file: choose/drop, preview, Import | Netscape parser + dedupe merge into folder | WORKING | N:14645-14745; L/import-parse.js |
| H17 | Onboarding import choice (browser/html/skip) → finish imports or routes to Data & Transfer | choice mapping + direct Chromium import on finish | PARTIAL | N:1032-1100, N:16110-16235; oxide-onboarding.js:1096 |
| H18 | Library Import bookmarks (file) | file input → parse (HTML/Chrome JSON) → store merge | WORKING | L/library.js:560-595; L/import-parse.js:1-94 |
| H19 | Library Export bookmarks | JSON blob download | WORKING | L/library.js:457-467 |
| H20 | Vault CSV/backup import (cross-ref B19/B20) | slice handlers | WORKING | V/vault.js:182-210 |

---

## Counts

| Area | Rows | WORKING | PARTIAL | DEAD | UNVERIFIED |
|---|---:|---:|---:|---:|---:|
| A Private/Tor | 30 | 23 | 5 | 1 | 1 |
| B Vault/TOTP/Bitwarden | 40 | 32 | 7 | 1 | 0 |
| C Sync | 30 | 19 | 5 | 3 | 3 |
| D Spaces/groups | 37 | 30 | 4 | 2 | 1 |
| E Extensions | 20 | 16 | 3 | 0 | 1 |
| F Installer/branding/UAC | 19 | 3 | 9 | 3 | 4 |
| G About/update/default | 16 | 11 | 1 | 0 | 4 |
| H Import | 20 | 13 | 2 | 3 | 2 |
| **Total** | **212** | **147** | **36** | **13** | **16** |

Counts verified programmatically against the tables above (212 rows, numbering contiguous per area).

## DEAD list (all 13)

1. A14 Tor Bridges button — toast only, no UI writes bridge lines.
2. B38 Windows Hello/fingerprint vault unlock — removed by design, host still shipped.
3. C1 Sync with Oxide server — Coming-soon placeholder by design.
4. C10 QR camera scanning — paste-only.
5. C28 Retired sync.html — pointer only by design.
6. D25 Spaces fallback sleep toggles/select — disabled, handlers unreachable.
7. D31 Tabs fallback sleep settings — disabled, handlers unreachable.
8. F4 Code signing / publisher identity — unsigned, SmartScreen Unknown publisher.
9. F14 Tor native-host installer registration — macro never invoked/staged.
10. F15 Vault keychain installer registration — staged, macro never invoked.
11. H13 Firefox direct bookmarks import — HTML route only.
12. H14 Safari direct import — HTML route only.
13. H15 Password/cookie/extension import from other browsers — not offered.

## Top PARTIAL risks (fix order suggestion)

1. B2/B3/C5/C12 bridge dependency + stale `dist/` XPIs (Headline 1) — rebuild XPIs in packaging, fail on stale, prove fresh-profile slice activation.
2. F1/F8/F14 installer reproducibility (Headline 2/3) — wire patch-installer + fixver + Tor macro into one packaging script with verification gate.
3. B26 Bitwarden host-permission request in native surface.
4. H1 Import menu entry (main menu / bookmarks) for discoverability.
5. A28 mode-badge failing test; A26 private-search same-tab fallback; D25/D31 disabled toggles presented as controls.

## Verification performed

- Static trace of all surfaces above (native, slices, fallbacks, installer scripts); grep for macro callers, disabled attributes, permission requests.
- `node --test` targeted set (16 files): 32 pass, 1 fail (`tests/tor-private-window.test.js` mode badge, 23/24 in-file).
- `dist/*.xpi` content-hash vs slice source: vault + sync stale, private-tor/spaces/tabs/profiles/library current.
- Icon md5: `firefox.ico` == `setup.ico` (Oxide icon in both slots).
- Not done: live Windows install/run, real Bitwarden server, real NAS server, signed update release, fresh-profile activation — rows depending on these are UNVERIFIED/PARTIAL above.
