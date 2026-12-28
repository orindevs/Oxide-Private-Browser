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
