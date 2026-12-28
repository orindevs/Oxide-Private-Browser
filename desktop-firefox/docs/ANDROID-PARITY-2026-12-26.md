# Android → Desktop parity audit — 2026-12-26

Read-only audit. No code was edited.

- Android: `~/workspace/code-reviews/oxide-browser/fixed/oxide-browser-reviewed/`
  (`lib/screens/settings_screen.dart`, `burn_settings_screen.dart`, `vault_screen.dart`,
  `lib/models/settings_model.dart`, `lib/services/{identity_shield,filter_lists,sync_*}.dart`,
  `lib/state/burn_scope.dart`)
- Desktop: `~/workspace/oxide-firefox/build/autoconfig/oxide-native.js` (8,630 lines; the
  user-facing native surfaces) plus the extension slices (`shield/ identity/ sync/ vault/ burn/`),
  which the native header says are **internal fallback only** — so a feature that exists only in a
  slice is marked ◐, not ✅, because no user-facing entry point opens it.
- Screenshots: `~/workspace/your_files/oxide-every-menu-2026-12-26/` 11/13/14/15, looked at directly.

Legend: ✅ present in native desktop · ◐ partial / slice-only / stored-but-unwired ·
❌ missing, possible on desktop · 🚫 impossible or not applicable on desktop (reason given) ·
⚠️ present but misleading/broken.

## Two direction notes from Qasim (2026-12-26) — current desktop violates both

1. **History / Bookmarks / Downloads / Library: three-dot menu only, never the sidebar.**
   Main (three-dot) menu must have rows for **all four, Library included**.
   - ❌ Sidebar still lists all four: `NAV_GROUPS` group 2 is
     `["history","bookmarks","downloads","library"]` (oxide-native.js ~1562) — visible in every
     screenshot audited. Remove that group from the sidebar.
   - ❌ Main menu is missing **Library**: both the HTML main-menu sheet (~3340: Sync, History,
     Downloads, Bookmarks, Passwords, Extensions, Burn) and the legacy app-menu entries (~3715)
     have History/Downloads/Bookmarks but no Library row. Add Library to both (or delete the
     legacy path so there is one menu to keep correct).
   - The four surfaces themselves exist and read real Places/Downloads data; only their
     entry points are wrong. Typed `oxide://history` etc. can stay.
2. **Toolbar Burn flame = actionable Burn, Android behaviour.** Clicking the flame burns
   immediately per the Burn settings (range + what), with a brief confirm and a result
   toast; the Burn *settings page* is where range/what are chosen.
   - ❌ Today the flame only opens the Burn page (`#burn_oxide_orin-browser-action` →
     `openPanel(win,"burn")`, ~8417), same as the menu/sidebar rows. It never burns.
   - Fix shape: flame click → small anchored confirm stating scope+range (Android
     `burnConfirmBody` copy) → run Sanitizer with stored `oxide.burn.range` + stored
     what-to-clear → toast with real result ("Burned · …"). Long-press/right-click or a
     "Burn settings…" line in the confirm opens the page. Burn page keeps range/what
     pickers + Burn-on-exit; it is no longer the only way to burn.

## 1. Oxide Shield

Android (`_ShieldsSettings` + shield popover + `filter_lists.dart`):

| Android option | Desktop | Notes / mechanism |
|---|---|---|
| Global shield level Aggressive / Standard / Disabled | ◐ | No level picker. Desktop has separate toggles + Tor-style Security level (Standard/Safer/Safest, JS/JIT/Wasm/fonts) — different axis. Map Aggressive≈all toggles on+strict, Disabled≈all off, or add the 3-way. Possible via prefs. |
| Blocked count / Last-7-days stats, filter-reload-failed warning | ❌ | No stats in native Shield. Possible: content-blocking log aggregation (already used for sheet) + stored totals. |
| Site exceptions (Shields down) list, reset per site | ◐ | Shield sheet per-site + Sites list exist; no dedicated "Shields down" exceptions list/reset. Possible via ContentBlockingAllowList enumeration. |
| uBlock Origin status row; "Let uBlock handle blocking" (Shield stands down) | ⚠️ | Native Shield only notes "uBlock stays on in the full build"; no status, no stand-down toggle, uBlock not in policies/dist. Possible: bundle uBlock XPI + read its state; stand-down = disable native tracking prefs. |
| EasyList toggle | ❌ | No filter-list engine UI on desktop; relies on engine tracking-protection lists + (future) uBlock. Possible only inside uBlock's own dashboard — decide: expose uBlock lists there, don't rebuild. |
| EasyPrivacy toggle | ❌ | Same as above. |
| uBlock Filters & Badware toggle | ❌ | Same. (Core set also: uBO Privacy, Quick Fixes, Unbreak; Oxide Unbreak/Specific/Social/Android-Specific/First-Party — Android-Specific is 🚫 desktop-irrelevant.) |
| Fanboy's Annoyance & Cookie Banner Blocker | ◐ | Desktop auto-reject cookie banners (engine `cookiebanners.service.mode`) covers part; no Fanboy list toggle. |
| Phishing.Database active domains | ◐ | Engine Safe Browsing/hash lookups remain (known limit); no Phishing.Database list. Possible via uBlock custom list. |
| Peter Lowe's list | ❌ | uBlock list only. |
| Core filter lists (each toggleable) | ❌ | As above — one decision covers all list rows: ship uBlock + link its dashboard from Shield. |
| Update filter lists daily | ❌ | uBlock auto-update pref once bundled. |
| Regional & language lists (de/fr/it/nl/es/ru/zh) | ❌ | uBlock regional lists. |
| Add custom filter list URL (https, tap to remove) | ❌ | uBlock custom lists. |
| Custom rules (one per line, all levels) | ❌ | uBlock "My filters". |
| Force update all lists / Reload bundled lists | ❌ | uBlock update button. |
| Cookie blocking: Block all third-party (default) / Block all / Only cross-site trackers | ◐ | One toggle "Block third-party cookies" (`cookieBehavior` 5↔0). Missing Block-all (2) and trackers-only modes. Easy: 3-way seg writing 5/2/4-ish values. |
| Auto-reject cookie banners | ✅ | Engine cookie-banner reject, incl. private mode pref. |
| Strip tracking URL parameters (utm_…) | ❌ | Possible: engine query-stripping prefs (`privacy.query_stripping.*`) — verify ESR pref names, then toggle. |
| Block CNAME-cloaked trackers | ❌ | Possible: uBlock CNAME uncloaking (needs DNS API permission) or engine pref if present in ESR. |
| Block bounce tracking (clear redirect-tracker storage) | ◐ | Engine bounce-tracking protection exists in Gecko (`privacy.bounceTrackingProtection.*`); no Oxide toggle. Add toggle after pref check. |
| Block local network access | ❌ | Possible: `network.lna.*` / blocklist prefs in ESR; needs verification. Android blocks LAN from web pages. |
| Auto-Shred sites (clear cookies/data when last tab closes) | ❌ | Possible: tab-close listener + ClearData per host; slice/native both lack it. |
| Identity Shield entry + preset from Shield page | ◐ | Identity is its own sidebar surface; not linked from Shield. Add row. |
| HTTPS-Only mode (Strict/Balanced/Off, set in Privacy) | ◐ | Desktop: single HTTPS-Only toggle (`dom.security.https_only_mode`), no Strict/Balanced split (`https_only_mode_pbm`/upgrade prefs can approximate). |
| Per-site Shield popover (on/off, blocked list, Boosts) | ✅/◐ | Shield sheet anchored under URL bar exists; verify Boosts parity separately (site sheet). |
| Tracker report (Last 7 days domains) | ❌ | Possible from content-blocking log; Android has `_TrackerReportScreen`. |

Desktop-only Shield extras (keep): Privacy Guide, Safety Check, social-tracking,
cryptomining, fingerprinting-script, GPC, ping-blocking toggles, Sites list, Security level.

## 2. Burn

Android (`burn_settings_screen.dart`, `burn_scope.dart`, `burn_delay.dart`):

| Android option | Desktop | Notes |
|---|---|---|
| **Centre/flame button burns** (confirm → progress → toast, scoped to Standard/Private/Tor) | ❌ | Flame only opens Burn page (see direction note 2). Highest-priority Burn fix. |
| Centre button action: Burn vs Settings (standard only; Private/Tor always Burn) | 🚫/❌ | No dock on desktop 🚫 as-is; desktop analogue ❌: flame action choice Burn vs Open Burn page, for accident-avoidance. Possible, cheap. |
| History range: 24h / 7d / 14d / 21d / Everything (range limits history+recently-closed; cookies/cache/site-data/logs always whole; Private/Tor always whole) | ◐ | Desktop ranges are Last hour / Last day / Last week / All time, and range applies to *everything* Sanitizer clears — different semantics and different choices. Align to Android's five + copy. Sanitizer range supports it. |
| What to clear (implicit whole-scope on Android; desktop page offers History / Cookies & site data / Cache / Everything buttons) | ◐ | Desktop "what" is four separate Burn buttons, not a stored choice the flame can use. Convert to stored checkboxes (history, cookies/site data, cache, form data, downloads list, recently closed) + one Burn action. |
| Scoped burn: Standard closes standard tabs only; Private closes private only; Tor closes Tor + NEWNYM circuit | ❌ | Desktop Burn clears data but closes no tabs, has no scope, no Tor circuit rotation (Tor not live yet). Possible: close tabs of scope (private = private windows), Sanitizer, Tor host NEWNYM when Tor lands. |
| Burn progress sheet with real stages + counts; failure notice with error tags | ❌ | Desktop: button text "Burning…/Burned" + status line, no counts, failure only "see browser console" ⚠️. Possible: Sanitizer result + history count query. |
| Burn Session on Exit (close/Recents) | ❌ | Possible: `privacy.sanitize.sanitizeOnShutdown` + clear-on-shutdown prefs; no Oxide toggle. |
| Clear After delay: Immediately / 1 min (default) / 5 min after backgrounding | 🚫 | Android background/Recents concept; desktop has no equivalent state. Desktop analogue = burn on window close / on quit, no delay needed. Don't port delay. |
| Auto-Clear Data on Exit (same setting, Privacy page) + Clear Browsing Data entry | ◐ | Burn page is the clear-data entry; no on-exit toggle (above). |
| Burn clears: history, cookies, cache, site data, archived tabs, tracker/network logs, shield totals, debug logs, thumbnails, private speed dials | ◐ | Desktop Sanitizer items: history/cookies/cache/formdata/downloads/offlineApps. Missing: recently-closed/session, shield totals, logs. Add session + Oxide stores. |
| Launcher shortcut Burn / notification returns to app | 🚫 | Android launcher/notification surfaces; desktop analogue is taskbar jump-list — optional, not parity-required. |
| New Tor identity (fresh onion tab first, burn old, rotate) | ❌ | Blocked on live Tor host; design exists. |

## 3. Sync

Android (`_SyncSettings`, `sync_service.dart`): same-Wi-Fi, no account, 24-word BIP-39 chain.

| Android option | Desktop | Notes |
|---|---|---|
| Start new sync chain (24 words + QR `oxide-sync:`) | ◐ | Slice has pairing codes (ECDH/HKDF/AES-GCM, paste-code flow) but native Sync page has no pairing at all — only "Sync on this device" toggle + "Not paired" + honest note "pairing transport ships with fork". User cannot pair from native UI. |
| Scan QR to join chain | 🚫/◐ | Desktop has no camera-QR flow expected 🚫; paste 24 words / paste pairing code is the desktop equivalent ◐ (slice has paste-code, native doesn't expose it). Show QR on desktop for phone to scan — possible and desirable. |
| Replace-chain confirmation | ❌ | With pairing UI. |
| Sync Now (both devices tap, same Wi-Fi, ~1 min window) + outcome summary (peers, added counts, rejected peers) | ◐ | Slice "Sync both ways now"; native: nothing. Transport not wired in native. |
| Data types: Bookmarks ✅-toggle | ◐ | Native toggle exists (`oxide.sync.bookmarks`) but nothing syncs. |
| Open Tabs | ❌ | No native toggle. Slice mentions tabs from other devices. |
| Settings | ◐ | Native toggle only. Note Android syncs container names/colours with Settings, site rules stay local — desktop must state same. |
| Speed Dial (Home shortcuts) | ❌ | No toggle. Slice: Home shortcuts. |
| Reading List (article text stays local) | ❌ | No toggle. Slice: reading list. |
| Send to Device (delivered at sync, inbox cap 50) | ❌ | No toggle/inbox. Slice: send a page. |
| Shield Exceptions (off by default) | ❌ | No toggle. Slice: shield site exceptions. |
| History (off by default) | ⚠️ | Native toggle exists but **defaults ON** (`oxide.sync.history`, true) — Android defaults history OFF. Privacy-default regression; flip default. |
| Passwords/extensions never sync (stated) | ✅ | Native note says passwords never sync. Add extensions to the sentence. |
| Synced/open tabs from other devices list; received-tabs inbox | ❌ | Native: none. |
| Leave sync chain (wipes local keys) | ❌ | No leave/forget in native; slice has Forget/Disconnect. |
| Encrypted export/import file (passphrase) | ◐ | Slice has encrypted export/import; Android equivalent is backup/transfer. Native: none. Possible via file picker. |
| Per-profile sync namespace | ◐ | Desktop profiles slice exists; sync not profile-scoped in native. |

Verdict: Sync is the largest parity gap — native page is a placeholder with 3 toggles
(one wrongly defaulted), while the slice already implements pairing/transport/types.
Port slice flow into native surface; don't rebuild protocol. Interop check owed:
Android BIP-39 chain vs desktop ECDH pairing code are **different pairing schemes** —
a phone and desktop cannot pair today even if both UIs existed. Decide one scheme.

## 4. Identity / Privacy

Android (`_IdentityShieldSettings`, `_PrivacySecuritySettings`, `identity_shield.dart`):

| Android option | Desktop | Notes |
|---|---|---|
| Identity Shield on/off master switch | ◐ | No master off; preset seg Balanced/Maximum/Custom only. Balanced still mocks. Add Off. |
| Presets Balanced / Maximum / Custom (any switch → Custom) | ◐ | Seg exists; Maximum = `privacy.resistFingerprinting` ✅ real. Balanced/Custom claim canvas/WebGL/audio/font/hardware mocking in the subtitle ⚠️ — native code only stores `oxide.identity.preset`; no mocking layer reads it in oxide-native.js. Identity slice has PC-profile mocking ◐ but isn't the native surface. Either wire slice content-script to preset pref or correct the copy. |
| Phone model (11 presets: Pixel 8/7/6a, Galaxy S24/S23/A54/A15, Redmi Note 13, OnePlus 12, Nothing Phone 2, Generic) | 🚫 | Phone identity on desktop is wrong/incoherent (window size, fonts, GPU contradict it). Desktop equivalent: PC profile (Common Windows laptop / Linux / Mac) — slice has it ◐, native doesn't. Port PC profiles, not phones. |
| Browser identity Firefox-style vs Chrome-style UA | ◐ | Possible via UA override prefs; native: none. Slice may do it. Keep Firefox-style default. |
| Custom screen W×H×DPR | ◐ | Letterboxing ✅ (desktop-better) covers size; custom exact screen ❌ and mostly unnecessary with letterboxing. |
| Language (67 locales) | ❌ | Possible: `intl.accept_languages` (Settings has website-language row ◐ — that's real preference, not mock). Identity language mock missing. |
| Screen drawing / canvas noise | ◐ | Engine FPP/RFP canvas protection ✅-ish; per-surface toggle stored (`oxide.identity.custom.canvas`) but unwired ⚠️. |
| Graphics card (WebGL vendor/renderer match device) | ◐ | "Hide exact GPU renderer" toggle ✅; spoof-to-profile ❌ native, slice ◐. Custom toggle unwired ⚠️. |
| Audio details noise | ◐ | RFP/FPP covers; custom toggle unwired ⚠️. |
| Font list hidden | ◐ | RFP + downloadable-fonts off in Safer/Safest ✅; custom toggle unwired ⚠️. |
| Processor & memory normalize | ◐ | RFP normalizes; custom toggle unwired ⚠️. |
| Browser details (platform/plugins/touch) | ❌ | No native row/toggle at all (not even in Custom list). |
| Battery (hidden; Chrome-style shows plugged/full) | ◐ | Custom toggle unwired ⚠️; engine hides battery API largely. |
| Hide extensions from sites | ❌ | No row. Possible partially (sites can't enumerate WebExtensions normally; page-drawn traces remain — Android copy admits this). |
| Camera & microphone list (one generic each) | ❌ | No row. RFP spoofs media-device labels partially. |
| Speech voices (one generic) | ❌ | No row. |
| Show timezone as UTC (always on in Onion) | ◐ | Maximum/RFP does UTC ✅; custom toggle unwired ⚠️; Tor-tab guarantee pending live Tor. |
| fingerprintStrict / strict mode flag | ◐ | ≈ Maximum/Safest; no separate row needed if mapped. |
| Location: Block all (default) / Ask every time / Fake location | ◐ | Per-site Location Ask/Allow/Block ✅ in Site controls; global Block-all default ❌; Fake location ❌ (below). |
| Fake location: place presets + custom lat/long/timezone + random offset km + timezone-match | ❌ | Possible: geolocation override via privileged API/content script is hard in stock ESR (no clean pref); fork-level. Mark fork-only, don't fake it. |
| Block motion & orientation sensors | ❌ | Possible: `device.sensors.enabled` pref toggle. Easy. |
| Identity Self-Test (what sites can detect) | ◐ | Slice has "What sites can see now / Re-check" ◐; native: none. Port read-only checks. |
| Never mock IP/cookies/network/mouse (stated) | ✅ | Native subtitle states IP/cookies/network never mocked. Add mouse. |
| Encrypted DNS on/off (default on), Strict fail-closed, provider list (13: Cloudflare default, Quad9, Mullvad ×2, AdGuard ×2, Control D ×2, NextDNS, Google, OpenDNS, Wikimedia, Custom) + custom URL validation | ❌ | No DoH UI in native at all. Possible: `network.trr.mode/uri` prefs (2=on, 3=strict). Big, easy win. Paused-in-Tor rule must carry over. |
| Open Android Private DNS settings | 🚫 | OS-specific; desktop analogue: note system DNS / link OS settings — optional. |
| RDAP WHOIS lookup (opt-in, off default, never Private/Tor) | ✅ | Site/lock sheet + Settings WHOIS row, off by default. |
| Tor: status, routing mode (Tor tabs only/all private/always), prewarm on launch, bridges (obfs4/Snowflake/custom lines), auto-redirect .onion, circuit reuse limit, security level | ◐ | Security level ✅ (in Shield). Rest blocked on live Tor host (design fail-closed, no binary). Private & Tor surface honestly says not engine-wired. All possible in fork; none in stock ESR. |
| WebRTC video-call IP leak protection (policy choices) | ❌ | Possible: `media.peerconnection.ice.*` prefs (disable / default-address-only / proxy-only). Easy toggle set. |
| Block screenshots & Recents preview in Private | 🚫 | Android FLAG_SECURE/Recents; desktop OS screenshot blocking isn't available to a normal app (Windows capture-exclusion is per-window and fragile). Don't promise. |
| Global Privacy Control & Do-Not-Track | ◐ | GPC ✅; DNT (`privacy.donottrackheader.enabled`) ❌ — add or state GPC replaces DNT. |
| Lite Mode (Data Saver) | ❌ | Possible partially: block images/media prefs; Android lite is broader. Decide scope before porting. |
| De-AMP (original page instead of AMP) | ❌ | Possible: URL rewrite rule in native/webRequest. |
| Disk cache for standard tabs on/off | ❌ | Possible: `browser.cache.disk.enable`. Easy. |
| Containers (5 named, colour/icon, domain rules) | ◐ | Spaces = contextual identities ✅-ish (cookies/logins separate); no rename/colour/icon editing, no domain auto-rules, count not 5. Possible via ContextualIdentityService. |
| Site settings defaults: location/camera/mic/notifications/clipboard-read/sensors/JavaScript/pop-ups/autoplay/DRM/desktop-site/background-play | ◐ | Per-site: camera/mic/location/notifications/pop-ups/autoplay/install-add-ons ✅. Missing global defaults and per-site: clipboard, sensors, JavaScript, DRM (Ask-first), desktop-site 🚫 (desktop is desktop), background-play 🚫/◐ (desktop media keeps playing; PiP/Now Playing separate). JS per-site possible via permissions/prefs; DRM via `media.eme.enabled` + per-site. |
| Clear browsing data / Network, security & permissions (data meter, network log, warnings, permission expiry) | ◐ | Burn = clear ✅-ish; data meter/network log ❌ (possible: counters from blocking log); permission expiry ❌ (engine has temporary permissions). |
| VirusTotal download check + own API key (hash only, never in Tor) | ❌ | In Download settings on Android; desktop: none. Possible: hash + API call, key in vault/pref. Optional parity. |

## 5. Passwords / Vault

Android (`_PasswordsSettings`, `vault_screen.dart`):

| Android option | Desktop | Notes |
|---|---|---|
| Provider: Oxide vault / Bitwarden / External autofill | ✅ | Native seg Oxide vault / Bitwarden / External app. |
| Bitwarden server (cloud US/EU or Vaultwarden) + account email; fetch-on-tap, master password (+2FA) never stored, fills once, wiped | ✅/◐ | Native server+email setup ✅ via vault bridge; fetch-on-tap in slice/bridge ◐ — verify 2FA + wipe live on Windows. |
| Save Passwords mode (Ask / Always / Never) | ◐ | Desktop: "Built-in password saving" + "Offer to save" engine toggles; no Ask/Always/Never for Oxide vault save prompt (pending-save Save/Not now exists ✅). Align wording/modes. |
| Never Saved Sites list | ◐ | Slice has never-saved sites; native Passwords surface: no list/editor ❌. |
| Auto Sign-in (exactly one login, never Private/Tor, never submits) | ◐ | Slice has Auto sign-in; Settings "Autofill logins" is engine autofill, not same guarantee ⚠️. Native vault: no auto-sign-in toggle. |
| Saved Logins list: search, count, copy password, delete | ✅ | Native list+search+copy+delete (two-tap confirm). Edit login ❌ (slice has Edit; native only add/delete). |
| Add login (site/username/password) | ✅ | Native add form. |
| Vault lock: fingerprint + master password; set/change/remove master; fingerprint quick-unlock on/off; require master every time; 3-min inactivity auto-lock; lock now; reset vault | ◐ | Master create/unlock/change ✅, lock now ✅, auto-lock choices 5/15/30/60/Never ✅ (Android fixed 3 min — desktop better, keep). Fingerprint 🚫/◐: no fingerprint on most desktops; Windows Hello/DPAPI design exists, stub only — native honestly says master-only ✅. Remove-master (fingerprint-only) 🚫 without Hello. Reset vault ❌ native (delete-all with confirm). |
| Biometric Tab Lock (standard→Private/Tor switch) | ◐ | Desktop analogue: Windows Hello/master prompt on opening Private window. Possible in fork; not present. Don't claim fingerprint. |
| Passkeys (via Android, provider-held, never synced) | ◐ | Desktop WebAuthn is engine/OS (Windows Hello/security key) ✅ engine-level; no Oxide passkey row explaining it ❌. Gmail allowlist issue is Android-package-specific 🚫 desktop. |
| Password Generator (length, upper/numbers/symbols, clipboard cleared 30 s) | ◐ | Slice/bridge `vault:generate` + "Generate strong password" ◐; native surface: no generator UI ❌, no clipboard auto-clear stated. Port UI; clipboard clear possible via timer. |
| Export logins encrypted (passphrase file) / Import encrypted / Import CSV (Chrome/Brave/Firefox/Bitwarden) | ❌ | Native: none. Slice: Export backup ◐. Possible: file picker + existing vault crypto/CSV parser (Android `vault_csv.dart` logic portable). High value for migration. |
| Payment cards (add/list) + Addresses (add/list) in vault | ◐ | Desktop Settings: engine address/card autofill toggles (off default) — that's engine store, not Oxide vault ⚠️ copy says "Oxide has no address book" which contradicts Android parity. Decide: vault cards/addresses (encrypted, master-locked) vs engine autofill. Currently neither is Oxide-vault-backed. |
| Password health check (pwned/reused/weak) | ❌ | Android vault has Password health; desktop none. Possible: local weak/reused + k-anonymity pwned check opt-in. |
| Autofill Service (Android system autofill for other apps) | 🚫 | Android-only OS role; desktop browsers don't autofill other apps. External provider = use Bitwarden/1Password extension instead — state that. |
| Encrypted local data (KeyStore AES-GCM) | ◐ | Vault encrypted with master password ✅; whole-profile/local-store encryption ❌ (DPAPI design only). State honestly. |

## Screenshot defects — 11 tabs, 14 split, 13 site controls, 15 extensions

Common to all four:
- Sidebar shows History/Bookmarks/Downloads/Library — violates three-dot-only rule (above).
- Thick card/pill row backgrounds everywhere (`card` #1C1C1F + border) — Qasim's rule is
  one flat surface, transparent rows, hover-only highlight.
- Content column ~680 px pinned left; right half of window empty black. No max-width
  centring, looks unfinished at desktop widths.
- Address bar: "Not Secure" + `oxide://…` with broken-lock icon on Oxide's own pages ⚠️ —
  internal pages must not look insecure. Real `oxide://` protocol handler is fork work;
  until then suppress identity box on internal surfaces (CSS already hides it for
  `oxide-internal` — screenshots show it failing).
- Yellow "security sandbox is disabled" banner + leftover "Problem loading page" tab —
  test-harness artefacts in review screenshots; retake clean (sandbox on, no test tab).
- Mouse cursor baked into shots; bottom content cut mid-card (11, 13, 15) with no scroll
  affordance except 15's detached thin scrollbar.

11-tabs:
- **Colour swatches broken**: giant semicircles (~90 px) clipped by card bottom edge, only
  7 of 9 colours visible, no labels/selected ring visible. Cause in code: swatch button
  gets `background:hex` while later CSS expects an inner `<i>` 38 px circle inside a flex
  column button — button itself balloons. Fix swatch markup/CSS, show all 9 + name.
- Primary content buried: Open tabs list is below the fold; first screen is 3 toggles +
  empty-groups card. Tabs page should lead with tabs.
- "Bookmarks bar" toggle ON but no bookmarks bar visible under address bar (empty-bar
  hidden rule vs toggle state contradiction — show bar or explain empty state).
- Vertical tabs / Bookmarks bar / Restore session duplicated from Settings with no
  cross-reference; two places to change same pref.
- New-group name input narrow (200 px) vs full-width card; "Group ticked tabs" button
  below fold, flow undiscoverable.

14-split-view:
- Only split candidate is the test tab "Problem loading page http://127.0.0.1:8799/…" —
  fake/test data presented as the feature; no favicon, orange error title. Retake with
  real tabs; also split should exclude internal/error pages or label them.
- Split view itself not shown — page describes it, screenshot proves nothing about the
  actual two-pane UI, divider, or right-pane chrome.
- "Reopen split view on startup" default ON ⚠️ privacy/surprise: restores right-side page
  next launch without opt-in. Default off.
- "Two-window tiling" fallback card confuses the model (two split concepts on one page);
  hide fallback unless in-window split unavailable.
- Keyboard hint `Ctrl+Shift+\` rendered literally with backslash — verify it works and
  format as kbd.

13-site-controls:
- **No site named**: subtitle "Site settings for this site" — host is empty because the
  current tab is `oxide://site`. User cannot tell which site they're changing; worse,
  `permState/setPerm` act on `effectiveBrowser(win).contentPrincipal` (last web tab),
  so dropdowns may silently write permissions for a different site than displayed ⚠️.
  Fix: require a host (from Shield Sites list or current web tab), show favicon+host in
  heading, disable controls with explanation when no site.
- Dropdowns look like plain buttons "Ask (default)" with no chevron — affordance missing;
  all seven identical, no indication any override exists.
- Missing Android site controls above the fold and likely below: JavaScript, clipboard,
  sensors, DRM, cookies/Shields on-off for this site. Shield/WHOIS/cert are "Open sheet"
  buttons below fold — site page should contain, not bounce to sheets.
- Breadcrumb "‹ Oxide Shield · Sites" uses right-chevron rotated/flipped inconsistently
  (icon is chevR) — check rendering.

15-extensions:
- **Internal Oxide slices listed as user extensions with working toggles** (Oxide Burn,
  Downloads, Home, Identity Shield, Library, Onboarding, Private/Tor, Profiles, Reader…)
  — user can disable core features (Burn/Home/Identity) and break the browser; versions
  0.1.0/0.2.0 look unfinished. Hide `*@oxide.orin` slices from this list (or a locked
  "Built into Oxide" section, no toggles).
- No icons, descriptions, permissions, details, remove, or update state per extension;
  no "Get extensions"/AMO entry; uBlock not present in list (ad-blocking layer absent).
- Last row (Oxide Reader) cut mid-row at viewport bottom; scrollbar floats far right of
  content column, disconnected from the card it scrolls.
- Toggle-off has no confirmation and no explanation of consequence.

## Priority order (parity impact)

1. Flame = actionable Burn + stored range/what + confirm/toast; align ranges to Android.
2. Sidebar: remove History/Bookmarks/Downloads/Library; main menu: add Library row.
3. Sync: port slice pairing/transport into native, one pairing scheme with Android,
   all 8 data-type toggles, history/shield-exceptions default OFF, leave chain.
4. Shield: bundle uBlock + dashboard link (covers all filter-list rows), cookie 3-way,
   query-stripping, bounce-tracking, DoH provider UI (Identity/Privacy), WebRTC policy.
5. Identity: wire or reword Balanced/Custom (unwired toggles ⚠️), PC profiles, Off preset,
   self-test; remove/implement each Custom toggle — no stored-but-dead switches.
6. Vault: generator UI, encrypted export/import + CSV import, never-saved list, edit login,
   reset vault, cards/addresses decision.
7. Screenshot fixes: swatches, site-controls host binding, extensions hiding internals,
   internal-page "Not Secure", flat rows, content width; retake clean screenshots.

## Encryption at rest + Data & Transfer (2026-12-26)
- Vault AES-256-GCM encrypt-on-save (PBKDF2 600k master). Library reading list/page watches/RSS/tags encrypt-on-write via shared encrypted store, non-extractable device key in IndexedDB, plaintext migrated encrypt-verify-delete.
- Places history/bookmarks, session, cookies, prefs plaintext in stock ESR profile — NOT encrypted; branded-fork SQLCipher/profile-DEK design in docs/ENCRYPTION-AT-REST.md. Sync/export sealed before leaving device; passwords never sync.
- Data & Transfer: .oxide encrypted export/restore passphrase, preview both ways, snapshot/rollback, history opt-in off, vault encrypted-record opt-in only, never Tor bridges/secrets/vault plaintext; browser import preview+merge.
