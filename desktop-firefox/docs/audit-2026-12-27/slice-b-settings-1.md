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

