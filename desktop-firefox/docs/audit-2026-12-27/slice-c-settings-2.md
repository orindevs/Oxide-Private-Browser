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
