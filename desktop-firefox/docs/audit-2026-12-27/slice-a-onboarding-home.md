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
