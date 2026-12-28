# Oxide Firefox desktop — packaging + Linux proof (2026-12-26)

Windows compile excluded from this task (see `docs/PLAN.md` for its status).

## What was proven

Real full browser window, not a fake page and not a headless content crop:
compiled stock Firefox ESR 153.9.0 (tarball
`your_files/oxide-firefox-esr-2026-12-26/firefox-153.9.0.en-US.linux-x86_64.tar.xz`,
SHA-256 `4fb7f298f332a1d84c14f91edb46112288b310777496a6353725af049ab703a1`,
matching its REPORT.md) extracted to `/tmp`, run under Xvfb 1600×1000 (no
window manager, so no OS titlebar — tabs/URL bar/toolbar are the real Firefox
chrome), as user `nobody` with the content sandbox left enabled, full X root
grabbed with `ffmpeg -f x11grab`. Screenshot inspected visually at full size
and toolbar zoom:

- `your_files/oxide-firefox-real-chrome-2026-12-26/real-chrome.png`
  (1600×1000, 1,023,054 B, SHA-256
  `b9bf9382308765bac29a19cdb5ac38fa6cca334bf58c2cad24e75fd8b01d740a`)
- Visible: single "Oxide" tab with ember top border, back/forward/refresh,
  ember **home** extension button, pill URL bar ("Search with DuckDuckGo or
  enter address"), star, ember **shield** + **flame (Burn)** extension
  buttons, extensions puzzle, hamburger. No Firefox/Nightly branding, no
  Firefox-account or Firefox-View button in the chrome. Oxide Home new-tab
  page with real clock/date, Shield/No-account/No-telemetry chips, shortcut
  tiles, Private/Tor/Burn footer, pineapple signature.

Method, honestly: profile = `profile/user.js` verbatim +
`profile/chrome/userChrome.css` (`toolkit.legacyUserProfileCustomizations.stylesheets=true`)
+ test-only prefs appended by `.linux-test/capture.sh` (dark theme, no
first-run/default-browser prompts, updates off, bookmarks toolbar hidden,
software WebRender, extension buttons pinned via `browser.uiCustomization.state`,
`extensions.autoDisableScopes=0`). `distribution/policies.json` (new, in repo)
was copied into the extracted install's `distribution/` — that is what makes
DuckDuckGo the real default search engine (the `browser.search.defaultenginename`
pref alone was ignored; Google showed until policies loaded). Home/shield/burn
XPIs sideloaded into `profile/extensions/`. First launch installs them; the
new-tab override only applies from the next launch, and opening `about:newtab`
from the command line bypasses the override (stock page showed) — so the
capture launches `about:blank`, sends a real Ctrl+T via XTest
(`.linux-test/sendkeys.py`), clicks "Keep Changes" on Firefox's
new-tab-changed doorhanger, and closes the initial blank tab, as a user would.
Reproduce: `python3 build-xpis.py && .linux-test/capture.sh <out.png>`
(needs the tarball extracted at `/tmp/oxide-ff/firefox`, Xvfb, ffmpeg).

All **11 XPIs install and report `active=true`** in this Firefox
(`extensions.json`, checked after sideloading every dist XPI into the test
profile). `signedState=0` for all: **unsigned**.

## XPIs (`dist/`, built by `build-xpis.py`)

Deterministic zips (sorted entries, fixed 1980 timestamp); README.md and
`reader/prefs.js` (profile prefs) excluded. Verified per XPI: zip CRC,
`manifest.json` at root and identical to source, manifest fields + gecko id,
every manifest-referenced file present, every local html/css `src`/`href`/`url()`
resolves inside its slice (fixed `../home/...` escapes in private-tor/reader/sync
by copying the assets in), JS syntax via `node --check`.

| XPI | Bytes | SHA-256 |
|---|---:|---|
| burn@oxide.orin.xpi | 8,558 | bad931b6684579835916953c61593ae931c6b55cd9fe6f684304388fa6f04a1a |
| downloads@oxide.orin.xpi | 7,687 | aab53bc4c0d4e500e535ba039a6c9d8d7b8358a69ab77270d001d44bfa3674d2 |
| home@oxide.orin.xpi | 105,015 | 4f3c63d879e601da34e8bfb4527fc1104bb5abbf6890e30ca63b212b3b54f643 |
| identity@oxide.orin.xpi | 8,035 | 69b4f9d0591dc06076696272e541127fbb1337edeabc7042f8c8ef3cd83986e5 |
| private-tor@oxide.orin.xpi | 102,908 | 0f75a94af3cb7ca4528d1ad5c65d9cda42ca938cf061a6cd0c2490eed9fd8f1d |
| reader@oxide.orin.xpi | 11,856 | b69e793e54407327e40891874142ff9929ce44050fd2741ebdba4318a5d97253 |
| settings@oxide.orin.xpi | 12,177 | 082fa393f0c2048e719aba16d8acdd232818a2e8e777cf52e29f5f9f5b6db42e |
| shield@oxide.orin.xpi | 101,180 | 45cb42d61be53019f4d75d662f2e95bff0df2e757fb2acb01d9e690aca8a02e6 |
| spaces@oxide.orin.xpi | 9,595 | 6a5f9abce61466ddb4f5667bea3fd313d77f04c28c89afc38b7b672e419b7c11 |
| sync@oxide.orin.xpi | 7,920 | f2f1a5ee0d06e7150752d6694f1d2f2a5b9af4936d98222f2240906a64452813 |
| vault@oxide.orin.xpi | 7,449 | 4c623ff5e23c9e8b9c5f34828ae8dda5ad895843f57bcedfb5887421f0352c27 |

Also `dist/SHA256SUMS`. Note: sources were being edited by parallel slice
agents during this task (icons, manifests, pages); hashes above are the final
rebuild, and the screenshot was recaptured from that same final dist. The two
stale XPIs in the repo root (`home@oxide.orin.xpi`, `shield@oxide.orin.xpi`)
predate `dist/` — use `dist/` only.

## Changes made for packaging/chrome

- Added missing `manifest.json` to downloads/identity/private-tor/reader/sync
  (minimal MV2, options page; downloads gets `downloads`+`management`).
- Real toolbar icons: glyph-only ember `toolbar-home.svg` / `toolbar-shield.svg`
  / `toolbar-flame.svg` as `browser_action.default_icon` (the 48px tile
  `icon.svg` glyph renders ~8px in the toolbar — too small); home gained a
  toolbar button + background script opening a new tab.
- `profile/chrome/userChrome.css` expanded: ember tab/nav/URL bar, text/icon
  colours, menus/panels, notification bars styled (never hidden), Firefox
  account/View buttons hidden (also pref-disabled), new-tab identity-chip
  label hidden (icon kept).
- `distribution/policies.json`: DuckDuckGo default (Google/Bing/Amazon/eBay
  removed), telemetry/accounts/Pocket/app-update off, no first-run page.

## Honest limits

- **Unsigned XPIs**: install only because ESR + `xpinstall.signatures.required=false`
  + sideload. Release Firefox will refuse them; shipping needs AMO signing or
  the branded ESR build with bundled extensions. First run still shows
  Firefox's "Your new tab has changed" doorhanger — a fork must suppress it
  in chrome code, userChrome cannot.
- **Stock Firefox, not Oxide-branded**: `application.ini` still says
  Vendor=Mozilla / Name=Firefox / CodeName=Nightly. No Firefox branding is
  *visible in the captured chrome*, but About pages, menus deeper in, the
  extensions puzzle page, and the identity chip icon are still Firefox's.
  Branding removal needs the recompile patches in `docs/PLAN.md`.
- Only home/shield/burn were exercised in the window; the other 8 XPIs are
  proven to install/activate, not that every page/control works. Several
  slices are UI-only by their own READMEs (Tor engine, sync transport, media
  sniffing/userscript engine, vault fetch not wired) — packaging does not
  change that.
- Sandbox: running as root showed the "security sandbox is disabled" banner;
  final capture ran as `nobody` with sandbox enabled, but the container still
  logs `CanCreateUserNamespace() unshare(CLONE_NEWPID): EPERM`, so this is not
  proof of sandboxing on a real Linux desktop. No window manager, software
  rendering, no GPU/Widevine/media test, no real browsing session.
- Search: DuckDuckGo default proven in the URL bar placeholder via policies;
  no live search was performed (sandbox network not used).
- Windows: not compiled or tested here at all.

## Oxide colors matched to Android (2026-12-26, Qasim)
Desktop was using warm amber #F5A524 / warm surfaces #1C1B19/#121216 /
cream text #F5F1EA (Getrix palette). Remapped 33 files (all 11 slices,
userChrome.css, branding about CSS/wordmarks, toolbar + tile icons) to
Android `oxide_colors.dart` OLED Matte tokens: bg #121214, card #1C1C1F,
elevated #242428, borders #2C2C32/#34343B, ember accent #FF6B2B
(hover #E55A1F, gradient #FF8533->#E04F16), text #F4F4F6/#9E9EA8/#686873,
success #22C55E, onion #A855F7, burn #FF4D2A. Brand shortcut icons keep
brand colors. Palette doc: `docs/COLORS.md`. Grep clean for old palette.
All 11 XPIs rebuilt (`build-xpis.py`, dist/SHA256SUMS updated).
Real-window recapture (compiled ESR, Xvfb, same method as above; home/
shield/burn active=true): ember-orange search button, toolbar icons,
chips and tab border; neutral obsidian chrome.
`your_files/oxide-firefox-colors-2026-12-26/real-chrome-oxide-colors.png`
(1600x1000, inspected visually). Headless Settings/Shield page captures
hung on network fetch in sandbox and were abandoned — not claimed.
Remaining, unchanged: Windows compile blocked at fxc (decision owed),
branding recompile, Tor/sync/vault engine wiring, Widevine test.

## Identity Shield fingerprint presets + full Custom (2026-12-26, Qasim approved mocking rest)
Presets renamed Android-parity Balanced (default: canvas/WebGL/audio/fonts/hardware/battery mocked, real screen/timezone/language) / Maximum (all surfaces) / Custom (per-surface toggles + full customization: PC profile laptop/desktop/Linux/Mac, RAM 4-32GB, CPU 2-16 cores, screen 1366x768-3840x2160, pixel ratio, GPU renderer Intel UHD/Iris Xe/NVIDIA RTX 4060/AMD/Apple M1, timezone, language, canvas/audio noise low/high). Old standard/strict values migrate. New identity/content.js (document_start, all frames) mocks canvas noise, WebGL vendor/renderer+debug ext hidden, audio analyser noise, fonts.check common-only, screen/DPR/colorDepth, hardwareConcurrency/deviceMemory/maxTouchPoints/platform, language/languages + Intl timezone, battery/plugins/mimeTypes hidden. Never IP/cookies/network/mouse. Per-site preset exceptions honoured. profile/user.js: privacy.resistFingerprinting.pbmode=true (private windows engine-level), webgl.enable-debug-renderer-info=false, dom.maxHardwareConcurrency=4; FPP already on. XPIs rebuilt OK (identity 0.2.0). Screenshot (real compiled ESR headless render of identity page, inspected): your_files/oxide-firefox-fingerprint-presets-2026-12-26/identity-presets-custom.png.
Honest limits: content-script mocks can race a page's first script (storage read) and inline injection can be CSP-blocked on some sites — shipped fork must set RFP/FPP prefs at chrome level for Maximum/Tor (noted in user.js); JS-level mocks are detectable in principle (toString/prototype checks), engine RFP is the strong layer; timezone mock covers Intl, not Date offset; fonts mock covers fonts.check, not canvas measureText enumeration. Not live-tested against fingerprint sites; Windows compile untouched.

## Rest features/tools/screens (2026-12-26, Qasim: continue, real screenshots, same Android font)
7 new slices: library, tabs, tools, site, profiles, onboarding, appearance.
Total 18 XPIs in dist/ (build-xpis.py OK, unsigned). GoogleSansFlex
(Regular/Medium/SemiBold/Bold + OFL, copied from Android assets) bundled in
every slice incl. original 11, Android fallback stack for Arabic/Devanagari/
CJK/Urdu/Bengali. 24 real full-window screenshots (1600x1000, compiled ESR,
Xvfb, ffmpeg x11grab) in your_files/oxide-firefox-rest-2026-12-26/{library,
tools,site,onboarding}/, each visually inspected by its builder; coordinator
spot-checked tab-groups/media/site-controls/onboarding.
Real wiring highlights: bookmarks/history/tabGroups/discard, media detection,
management list, site webRequest rules + cert capture, contextualIdentities,
browsingData clear, search.get list. Honest limits per slice README:
per-extension storage isolation, no default-engine setter, Bergamot via
about:translations, split = window tiling, containers not profiles,
WHOIS opt-in off, update check no channel. Windows compile still fxc-blocked.

## oxide:// scheme, no moz/Firefox visible (2026-12-26, Qasim)
Bookmarks screenshot showed moz-extension://<uuid>/library.html#bookmarks.
Fix: build/autoconfig/oxide.cfg (AutoConfig chrome layer, loader
build/autoconfig/autoconfig.js) shows every Oxide internal page as
oxide://<name> in address bar/status bar, identity chip "Oxide", maps
about:preferences/addons/config/translations to oxide://settings/
extensions/config/translate, resolves typed oxide://<name>+Enter to the
real page, never touches web addresses. NoDefaultBookmarks policy added
to both policies.json (default "Mozilla Firefox" bookmarks folder gone).
Proof screenshot (real full window, compiled ESR, Xvfb, inspected):
your_files/oxide-scheme-2026-12-26/bookmarks-oxide-scheme.png --
"Oxide" chip + oxide://bookmarks, empty bookmarks, no moz/Firefox text.
Reproduce: .linux-test/capture-oxide-scheme.sh <out.png>.
Honest limits: underlying URI is still moz-extension:// (scheme is
hard-coded in Gecko ExtensionProtocolHandler; no pref/policy/extension
can rename it) until the fork registers a real oxide: protocol handler
-- plan in build/patches/oxide-scheme.md. Typed-oxide:// Enter resolver
is code-reviewed but not live-typed in sandbox (no libXtst); deeper
About/menu Firefox strings still need the branded recompile.

## One Settings + Android-only removals (2026-12-26, Qasim)
Removals: App icon picker (Android launcher aliases), Burn centre/dock
button + dock mockup (Android bottom dock), Drag-to-rearrange switch
(Android Home sections), whole separate Appearance slice (duplicate
accent/language; folded into Settings, slice+XPI trashed recoverable),
Extensions/Userscripts/Media panels inside Downloads (Tools duplicates),
fake dead href="#" side-navs in Burn/Vault/Sync, extra Private/Tor chips
(only Shield on), "few taps" wording. Android-only checked absent:
biometric private lock, dock, tab-grid popup, swipe, widget, dynamic
island/Now Playing, PiP, share sheet, Play update. Flagged not removed:
Reader sample article, Spaces/Tabs/Profiles overlap, Tools surface,
Onboarding duplicate choices.
One Settings like Chrome/Brave/Firefox: left nav (General, Appearance,
Search, Home, Tabs, Privacy & security, Passwords & autofill, Downloads,
Extensions, Sync, About) + Search settings + hash categories; simple
settings inline (language, accent, search engine, shortcuts, clear
data), feature surfaces open from rows via management optionsUrl.
Old oxide://appearance/about/clear-data/customize/search-engines route
into Settings sections. build-xpis.py OK 17 XPIs. Real-window screenshots
inspected: your_files/oxide-one-settings-2026-12-26/settings-general.png
+ settings-privacy.png (oxide://settings in address bar). Report:
your_files/oxide-one-settings-2026-12-26/REPORT.md. Limits: still
extension HTML not native XUL until branded recompile; per-extension
storage isolation; new section text English pending x15; Open buttons
not click-tested in capture; Windows fxc untouched.

## Settings rows, no Open buttons (2026-12-26, Qasim)
All 17 Settings feature rows (Reader, Tabs, Spaces, Profiles, Library,
Shield, Identity, Site, Private/Tor, Burn, Vault x2, Downloads, PDF,
Extensions, Tools, Sync) lost their "Open" buttons. Whole row is now
the link (chevron affordance, hover/focus, Enter/Space, role=link),
like Chrome/Brave/Firefox settings sub-pages, and navigates the SAME
tab/window via tabs.update (was tabs.create = new tab); Back returns
to Settings. build-xpis.py OK 17 XPIs. Real-window proof, inspected:
your_files/oxide-settings-rows-2026-12-26/settings-privacy-rows.png
(chevron rows, oxide://settings) and -after-click.png: clicked the
Shield row itself in the live window, same single tab landed on
oxide://shield with Back enabled. Capture:
.linux-test/capture-settings-rows.sh + click-shield-row.py.

## Everything same window (2026-12-26, Qasim)
Audit: every toolbar button used openOptionsPage()/tabs.create() = a NEW
tab each click (Burn, Downloads, Sync, Reader, Vault, Identity, Private/Tor,
Settings, Home, Library, Tabs, Site, Profiles, Tools, Onboarding, Shield
popup settings link, Tools translate/PDF-open, onboarding finish).
Fix: all navigate the CURRENT tab via tabs.update (same window, Back
returns), like Chrome/Brave/Firefox. Engine prefs: browser.link.
open_newwindow=3 + restriction=0 (web popups/links never open a new
window), loadBookmarksInTabs=false, search.openintab=false (user.js +
branding pref mirror).
Remaining tabs.create are only explicit/intrinsic: "New tab" palette
command, Spaces/Profiles container tab (cookieStoreId cannot change on an
existing tab), container redirect (create+remove, net same tab), no-tab
fallback. windows.create only Split view tiling (two live tabs cannot
share one Firefox window via extension; native split needs fork patch).
Private/Tor remains a separate Firefox private window by engine design.
Proof: build-xpis.py OK 17 XPIs; real window (compiled ESR, Xvfb) started
on oxide://settings, clicked Burn flame toolbar button, same single tab
landed on oxide://burn with Back enabled, inspected:
your_files/oxide-same-window-2026-12-26/after-burn-toolbar-click.png
(+ settings-before-toolbar-click.png).

## Everything inside the Settings window (2026-12-26, Qasim)
Chrome/Brave/Firefox pattern, corrected: clicking Shield/History/etc.
no longer navigates to a separate HTML page (even in the same tab).
The Settings window itself contains everything: left nav stays, only
the right-hand content panel swaps in place, with a back arrow to the
category. Hashes are #privacy/shield, #tabs/history, #tabs/bookmarks,
#privacy/burn, #passwords/vault, #downloads/list, #extensions/tools,
#sync/sync, #appearance/reader, #privacy/identity, #privacy/site,
#privacy/private-tor, #tabs/groups|spaces|profiles|library.
New settings/subpanels.js renders all 16 panels with real data
(history/bookmarks search+delete, downloads pause/resume/erase, open
tabs + sleep via tabs.discard, containers, extensions enable/disable
via management, Burn via browsingData) and persisted choices (Shield,
Identity preset + full Custom PC/RAM/CPU/GPU/timezone, site, vault
provider, sync, reader). History + Bookmarks added to the left nav.
Settings manifest 0.3.0 (+history/bookmarks/downloads/
contextualIdentities/cookies). Toolbar buttons (burn, downloads,
sync, reader, vault, identity, private-tor, library, tabs, site,
profiles, tools, shield popup settings) and typed oxide:// routes now
land on the matching Settings panel instead of a separate page;
fallback to own page only if Settings is missing. Spaces toolbar
popup switcher kept (quick switcher; oxide://spaces goes to panel).
Proof, real window compiled ESR Xvfb, inspected:
your_files/oxide-in-window-2026-12-26/shield-inside-settings.png
(clicked Shield row: sidebar stays, Shield panel inside, oxide://shield),
history-inside-settings.png (clicked History in left nav: real seeded
history entries inside the same Settings window, oxide://history),
burn-inside-settings.png (clicked Burn flame in toolbar: Burn panel
inside Settings, oxide://burn). Capture:
.linux-test/capture-in-window.sh. build-xpis.py OK 17 XPIs.
Honest limits: panels are extension UI inside stock Firefox, not
native XUL until branded recompile; panel choices persist in the
Settings extension storage (per-extension isolation until fork);
Private window remains a separate Firefox window by engine design;
Tor/sync transport/vault unlock still full-build wiring.

## Collapsed side menu inside Settings panels (2026-12-26, Qasim)
Inside a Settings sub-panel (Shield, History, Burn, Identity, Vault…)
the side menu collapses to a 76px icon rail (labels become tooltips)
and expands back to the full 264px menu automatically on mouse hover
(or keyboard focus-within), overlaying the panel so content never
shifts; moving the mouse away collapses it again. The "Settings"
heading and Search settings bar now belong to the main Settings
screen only and hide inside panels (body.in-subpanel, set by
subpanels.js open(), cleared by settings.js show()/search; back arrow
returns to main with heading/search/full menu). RTL-safe
(inset-inline-start/margin-inline-start, mirrored shadow),
prefers-reduced-motion respected.
Proof, real window compiled ESR Xvfb, clicked/hovered live, inspected:
your_files/oxide-collapsed-settings-2026-12-26/main-settings.png
(full menu + Settings heading + Search settings, oxide://settings),
shield-collapsed.png (clicked Shield row: icon rail only, no heading/
search, oxide://shield), shield-hover-expanded.png (mouse on rail:
full menu expanded over the Shield panel), history-collapsed.png
(clicked History in expanded menu: History inside, rail collapsed
again, oxide://history). Capture: .linux-test/capture-collapsed-settings.sh
(+ move-at.py hover). build-xpis.py OK 17 XPIs.

## Engine wiring: Vault / Private-Tor / Sync (2026-12-26)
Vault wired: local encrypted vault (PBKDF2-SHA256 600k -> AES-GCM-256,
ciphertext only in storage, unlock/lock/auto-lock/change password,
add/edit/delete/search/generate, encrypted backup export/import, CSV
import), autofill content script (Oxide fill pill, origin-bound fill
checked in background, unlock in place, auto sign-in exactly-one +
never private/Tor + never submits, save prompt via pending-in-memory +
notification, never-saved sites), Bitwarden/Vaultwarden fetch-on-tap
(prelogin/token+2FA/sync, PBKDF2 only, decrypt matching site only,
wipe, nothing stored; Argon2id + org ciphers honest). External =
Oxide fills/stores nothing. Engine in vault/background.js; Settings
panel + vault.html drive it (cross-extension messaging, allowlist).
Sync wired: direct Wi-Fi pairing = real WebRTC data channel, no
STUN/TURN/server, manual offer/answer codes, 6-digit SAS from DTLS
fingerprints, chunked payload, sync both ways, real peer/last-synced
records; encrypted export/import (.oxide-sync.json, PBKDF2+AES-GCM,
bookmark merge with dedupe, history/tabs/settings per switches).
Passwords/private/Tor never sync. Pairing per-session, codes are text
(not QR); shortcuts/reading-list/Shield exceptions await unified
storage (per-extension isolation).
Private/Tor wired: real private window + burn; Tor container routed
via browser.proxy SOCKS 127.0.0.1:9050 proxyDNS, fail-closed (Tor
tabs never direct), .onion outside container redirected, native
helper oxide_tor (private-tor/native-host/, starts bundled Tor,
bootstrap %, NEWNYM) + manual mode for user's own Tor, New identity
+ Burn Tor (cookies/tabs). No Tor binary bundled/helper registered
yet and NO live Tor connection made in sandbox — Connect honestly
reports helper missing. WebRTC leak in Tor tabs needs fork pref.
Proof: node --test tests/engine-wiring.test.js 9/9 (vault crypto +
origin rules + CSV, Bitwarden synthetic-server matching-only decrypt
+ 2FA + Argon2/wrong-password, sync export/code/SAS/merge, Tor
fail-closed decisions, helper unavailable path). node --check all
changed JS. build-xpis.py OK 17 XPIs. Real-window screenshots
inspected: your_files/oxide-engine-wiring-2026-12-26/
vault-inside-settings.png (oxide://vault, create-vault form),
sync-inside-settings.png (oxide://sync, pairing card),
private-tor-inside-settings.png (oxide://private, honest Tor state).
Capture: .linux-test/capture-vault-sync-tor.sh. Not click-tested:
create/unlock flow, pairing between two devices, autofill on a live
login page, helper with a real Tor binary.

## Settings sidebar pin — keep sidebar open (2026-12-26, Qasim)
Pin button (Lucide pin, ember when pinned, aria-pressed, tooltip
"Keep sidebar open"/"Unpin sidebar") in the sidebar header; visible
in the collapsed icon rail too (stacked under the logo). Pinned: the
side menu stays fully open inside sub-panels, no collapse; heading/
search still main-screen only. Unpinned: collapse to 76px rail +
hover/focus expand as before. Persisted in storage.local
(oxideSettings.sidebarPinned) with a synchronous localStorage mirror
applied before subpanels.js runs, so deep-linked panels do not flash
collapsed; storage.local corrects the mirror on load. RTL-safe,
prefers-reduced-motion respected.
Proof, real window compiled ESR Xvfb, clicked live, inspected:
your_files/oxide-sidebar-pin-2026-12-26/main-settings-pin.png (pin in
header, oxide://settings), shield-pinned-open.png (pinned, sidebar
fully open inside the panel, ember pin, oxide://shield),
shield-unpinned-collapsed.png (unpinned, icon rail, pin under logo),
shield-pinned-after-reload.png (re-pinned, page reloaded, sidebar
still open — persistence). Capture: .linux-test/capture-sidebar-pin.sh.
Note: hovering the rail expands it, so the pin click lands on the
expanded header pin (same button). HTML Settings is the fallback
surface; the native chrome panel is primary (Qasim, same day).

## Oxide Shield rename + merge + top of sidebar (2026-12-26, Qasim)
"Privacy & security" renamed "Oxide Shield" and moved to the TOP of
the Settings sidebar (first item, above General, expanded and rail).
Shield and Identity Shield merged into ONE Oxide Shield panel:
Shield toggles (ad/tracker, tracking, fingerprint, HTTPS-only,
cookies, Global Privacy Control) first, then an Identity Shield
section (Balanced/Maximum/Custom + full custom PC/RAM/CPU/GPU/
timezone) in the same panel — no separate Identity row/panel. Site
permissions & controls, Private & Tor, Burn and Clear data live
under the Oxide Shield category. Internal hash stays #privacy/*
(#privacy/shield, #privacy/identity) so oxide://shield and
oxide://identity keep working unchanged; identity lands scrolled to
the Identity section of the merged panel. Search keywords keep
privacy/security/shield/identity finding it. Row-click same window,
collapsed rail + pin unchanged. HTML fallback surface; native panel
primary.
Proof, real window compiled ESR Xvfb, inspected:
your_files/oxide-shield-merge-2026-12-26/oxide-shield-category.png
(Oxide Shield top of sidebar, category rows, pin visible,
oxide://settings), oxide-shield-merged-panel.png (merged panel,
Shield section + Identity Shield below, shield icon top of rail,
oxide://shield), oxide-shield-identity-section.png (Identity
toggles + Custom identity in the same panel). Capture:
.linux-test/capture-oxide-shield.sh. build-xpis.py OK 17 XPIs.

## Engine wiring: Shield/Reader/Library/Home/Tools/Site/Tabs/Burn/Downloads (2026-12-26)
Audit first: tools (media sniffing, userscripts), site (per-site
webRequest rules, boosts, cert capture, WHOIS opt-in), tabs/spaces/
profiles (groups, discard, containers, split tiling), burn
(browsingData+history+sessions) and downloads (pause/resume/open/show)
were already really wired. Persist-only/dead surfaces found and fixed:
- **Shield engine (new shield/background.js)**: toggles were persist-only.
  Now adblock = webRequest blocking of a bundled 143-suffix ad/tracker
  list (subresources only), tracking = privacy.trackingProtectionMode,
  fingerprint = privacy fingerprintingProtection + Identity preset via
  external message, HTTPS-only = http->https webRequest upgrade
  (localhost/IP/.onion exempt), cookies = thirdPartyCookiesAllowed=false
  + third-party Set-Cookie stripping, GPC = Sec-GPC header. Master switch
  is per-site (exception list); popup shows real per-tab blocked/upgraded/
  cookie counts. Honest limit: bundled list is not EasyList/uBlock.
- **Reader**: sample article + fake Urdu dictionary removed. Toolbar
  click extracts the real article from the active tab (own scorer, loaded
  content only, gated-note when sign-in wall detected), held in
  background memory only (never disk, Private-safe); honest empty state
  with Read-current-page; translate = built-in Bergamot surface or opt-in
  Google, never for Private source. Appearance prefs live-apply from
  Settings panel via external message.
- **Cross-extension wiring** (per-extension storage isolation): Settings
  subpanels now dispatch choices to the owning slice by
  runtime.sendMessage to its id (sender-whitelisted onMessageExternal in
  shield/identity/site/tools/reader/tabs/home/burn). Identity panel
  toggles now reflect saved state; preset/Custom PC/RAM/CPU/GPU/timezone
  map onto the exact storage keys identity/content.js reads. Onboarding
  fallback page pushes Shield/Home choices the same way (native
  onboarding below supersedes it for first run).
- **Library**: bookmark import (Netscape HTML folders preserved + JSON
  Oxide/Chrome formats, dedupe, node-tested parser), RSS discovery from
  current site (advertised feed links, subscribe buttons), 6h background
  RSS auto-refresh where permission already granted.
- **Home**: search via browser.search.search with chosen engine, accent/
  language/Shield chip/shortcuts apply from onboarding/Settings messages.
- **Tools**: Settings master switches gate media detection, userscript
  injection and Translate view; new userscripts are off by default.
- **Site**: Settings panel defaults enforced (JS-off blocks scripts,
  location/camera/notifications off = Block policy, WHOIS opt-in key).
- **Tabs/Spaces**: sleeping toggle sets auto-sleep, groups-off ungroups;
  Spaces auto-sleep moved to a background alarm (was popup-only).
- **Burn/Downloads**: Settings range syncs to Burn slice, fuller
  browsingData set; downloads gain cancel/retry/remove, honest PDF/ask-
  where notes (extension cannot set those engine prefs).
Proof: node --check all changed JS; node unit tests for Shield host
matching, bookmark import parsers, userscript glob; build-xpis.py OK
17 XPIs. Real window (compiled ESR, Xvfb, local test article):
your_files/oxide-engine-wiring-2026-12-26/article-tracker-test.png
("TRACKER BLOCKED BY SHIELD" on the page itself),
reader-empty-state.png, reader-extracted-article.png (real extracted
title/byline/standfirst/paragraphs, oxide://reader),
shield-inside-settings-wired.png. All inspected visually.
Honest limits: Settings panel initial toggle state cannot read another
slice's storage (dispatch on change only); split view is still window
tiling; containers are not full profiles; update check still has no
channel; WHOIS remains opt-in/off and Private-refused.

## Native onboarding, no HTML (2026-12-26, Qasim: "Real native onboarding no HTML")
Audit: onboarding was an extension HTML page in a tab
(moz-extension://<uuid>/onboarding.html under an oxide://welcome
display), opened by runtime.onInstalled, choices in extension storage,
search engine unsettable from an extension. Full table in
build/patches/native-onboarding.md.
Now: build/autoconfig/oxide-onboarding.js, loaded by a minimal hook in
oxide.cfg (loadSubScriptWithOptions allowUnsafeURL from beside the
binary; plain loadSubScript rejects file:// as untrusted — proven in
sandbox). Privileged chrome code injects a Welcome/Shield/Search/
Finish overlay directly into the browser window DOM below the address
bar: no tab, no navigation, no onboarding URL (bar shows oxide://home
underneath), no moz-extension, no HTML page. First run only
(pref oxide.onboarding.done), never in Private/Tor. Choices write real
prefs (tracking protection, fingerprinting protection, GPC, cookie
behaviour, homepage/new-tab) and set the default search engine via
Services.search (installed engines only). Skip = defaults. Finish
closes the overlay and lands on Home in the same tab/window; re-run via
oxide://welcome + Enter (intercepted, overlay, no navigation) or
resetting oxide.onboarding.done (Settings > About > Run setup again).
Onboarding extension slice removed from the first-run path (background
opens nothing, toolbar button removed, page = dev fallback only).
Proof: fresh-profile real window, clicked through all 4 steps,
your_files/oxide-native-onboarding-2026-12-26/onboarding-native-
{welcome,shield,search,finish}.png + onboarding-finished-home.png,
inspected; prefs.js shows oxide.onboarding.done=true,
oxide.shield.enabled=true, tracking protection + GPC on.
Honest limits: chrome-overlay native in stock ESR via AutoConfig
(oxide.cfg + oxide-onboarding.js must ship beside the binary; missing
file = no onboarding, browser still starts); in the branded fork the
same code ships built into the chrome package. Sideloaded first-run
profile still shows stock Nightly new-tab after finish (Home override
registers after first run; bundled distribution preinstalls it).
Shield extension toggle state is separate storage; defaults agree (on),
single pref source of truth is fork work. System font in chrome until
GoogleSansFlex is registered chrome-wide in the fork.

## Native chrome UI, Shield sheet, green lock site sheet (2026-12-26, Qasim)
"No cheap HTML anywhere native" + "URL shield sheet Android screenshot
match" + "Green lock Android site sheet WHOIS cert." New privileged
build/autoconfig/oxide-native.js (~1,650 lines, node --check OK),
loaded last by oxide.cfg (loadSubScriptWithOptions allowUnsafeURL,
onboarding loader preserved). Native overlay panel/drawer in the
browser chrome DOM (no tab/URL change/moz-extension page), Android
colours, Lucide SVG, Shield at top of nav, pin/keep-open drawer,
Esc/outside close. Surfaces with real data: Shield (engine prefs),
Identity presets, History/Bookmarks (Places query/search/delete),
Downloads (Downloads API, open/reveal), Burn (Sanitizer+cookies/
cache), Passwords provider, Sync honest status, Library/Tabs/Spaces/
Extensions/Site/Settings (language/accent/startup/WHOIS/search
engine)/Private-Tor/About (pineapple signature). Entry points: typed
oxide://<name>+Enter intercepted at window capture, toolbar/slice
navigation to extension pages (and about:preferences etc.) caught +
page restored + native surface opened, Ctrl+Shift+O panel,
Ctrl+Shift+S Shield sheet. Extension HTML slices remain fallback/
internal only; Home/Reader/onboarding not opened from here.
Shield sheet under URL bar matches Android refs (ember glass, ember
toggle via ContentBlockingAllowList, real blocked count/hosts from
getContentBlockingLog, Secure/Route chips, Site controls|Boosts
segmented, 8+8 tiles wired to permission manager/UA pref/shred/
fullZoom/frame-script Darken-Widen-Sticky-hide-picker/image perm/
textZoom/cookie-banner pref, green/amber/ember/grey states, Site
Settings button). Green lock in URL bar (amber open lock insecure,
Oxide chip internal); click opens Android site sheet (cert card from
nsITransportSecurityInfo, Certificate details popup with real
serial/fingerprints/dates/covers, missing = Not available; WHOIS
RDAP switch off by default + tap-to-consent, registrable domain only,
7-day cache, never Private/Tor; Camera/Mic/Location/Notifications
permission selects; no duplicate Shields toggle).
Proof, real window compiled ESR Xvfb, every screenshot inspected:
your_files/oxide-native-ui-2026-12-26/{web-page-green-lock,
native-shield-panel (typed oxide://shield over example.com, address
bar still example.com), native-history-panel (real Places entries),
url-shield-sheet, url-shield-sheet-boosts, green-lock-site-sheet,
green-lock-site-sheet-cert, green-lock-site-sheet-whois}.png via
.linux-test/capture-native-ui.sh. Sandbox limits: egress proxy MITMs
TLS (cert shown is sandbox CA's real example.com cert, imported into
test profile only; Route chip honestly reads Proxy), RDAP lookup
attempted but sandbox network did not return within timeout
(consent + looking-up states captured, result not claimed), window
1400x895 in Xvfb (not maximized). XHTML innerHTML is XML (<br>/bare
attrs/<button> break it; buttons built via DOM), Places wrapper
rejects literal LIKE. Plan/limits: build/patches/native-ui.md.

## Missing Windows features + every-setting-active + Brave/AI removal (2026-12-26)
Tor live host (bootstrap-gated, fail-closed, no failover; binary not
bundled, no live Tor), sync transport (SAS-gated E2E chunked/resume +
manual code), vault DPAPI keychain (Hello stub, never faked), native
in-window split (harness 21/21), extension signing scripts (17 XPIs
unsigned; AMO needs Qasim keys, fork distribution route preferred),
signed notify-only updater (needs Qasim key ceremony). Brave/AI:
policy SearchEngines.Remove Brave/Perplexity/ChatGPT/Copilot/Gemini,
GenerativeAI policy locked off, extra ml prefs, native/onboarding/
fallback/Home engine lists filtered + stored Brave migrates to DDG.
Every-setting-active: tests/settings-active.test.js 31/31; fallback
Settings now dispatches language/accent/engine/shortcuts/wallpaper/
clock/font to Home and ask-where to Downloads (were persist-only).
build-xpis excludes tests/native-host. Rebuilt 17 XPIs; node tests
29/29, tor python 23/23. Unproven: live Tor, real DPAPI/Hello,
two-device pairing, Windows split, AMO signing, updater key.

## Letterbox + security levels + site-broken + page watch + tags (2026-12-26)
Letterboxing (200x100 buckets, Maximum/Private, Identity toggle,
engine prefs + content viewport mock), Tor-style security levels
Standard/Safer/Safest (real prefs; Safest JS off), one-tap
"Site not working? Fix it" in Shield sheet + popup, bookmark tags
(chips, filter bar with counts, search, export), Page Watch
(Library panel, 15m/1h/6h/1d, background alarm, change
notification, context menu; first check is baseline, never
notifies; per-site fetch permission asked, never blocks the list).
tests/new-features.test.js 36/36; settings-active 31/31;
engine-wiring pass; 17 XPIs rebuilt. Screenshots (real ESR window,
local seed pages, inspected): your_files/
oxide-letterbox-security-watch-tags-2026-12-26/ — letterbox page
reports 1400x800, tags #work/#travel saved via real form, watch
added via real form. Honest limit: watch baseline check in the
capture still awaited the per-site permission prompt (prompt not
visible under Xvfb; seeded grant not honoured), so baseline/
change proof is unit tests, not the screenshot. About now says
"Gecko ESR" (no Firefox name). /tmp was 100% full mid-capture
(quota errors); removed regenerable test dirs.

## Native panel URL-bar overlap fix (2026-12-26)
Qasim: security-level screenshot "looking so disturbing" — panel top
slid under the address bar, clipping the Oxide logo and pin/close.
Cause: root is position:fixed inset:0 in browser.xhtml (starts at
window top) and panel height was min(780px,93vh) of the full window.
Fix in build/autoconfig/oxide-native.js: panel sized to the root
(height:min(780px,100%), pinned height:100%, root padding 18px) and
positionRoot() measures navigator-toolbox bottom and shifts the root
below it (re-applied on resize). Proof screenshot (real ESR window,
local page, inspected — logo/pin/close fully clear of the URL bar):
your_files/oxide-panel-overlap-fix-2026-12-26/
native-shield-panel-fixed.png. settings-active now 33/33 with two
regression pins (no vh panel sizing; toolbox shift present).

## Desktop feature batch A+B+C (2026-12-26, Qasim "Keep adding desktop features")
No Windows compile/VPS/publish; local ESR harness, seed pages only.
A: vertical tabs (native sidebar, persisted), desktop tab groups
(engine groups, rename/recolour/collapse/ungroup), bookmarks bar
toggle + add-current, session restore/crash recovery (user.js pin
removed, branding default Home), recently closed reopen; Spaces
"Personal" twice merged with whole counts. tests/batch-a 34/34.
Screenshots your_files/oxide-desktop-batch-a-2026-12-26/ (6).
B: native Page tools surface: screenshot visible/full/copy
(drawSnapshot, Downloads, Private/Tor blocked), QR share (local
encoder, copy link), translate UI (Google default ON normal-only,
Bergamot offline, both refused Private/Tor), PDF print/save +
viewer/zoom/JS-off defaults, Now Playing (mute/PiP/play-pause/
switch); Shield duplicate Fingerprinting rows merged; site-sheet
bottom cut fixed. tests/batch-b 47/47. Screenshots
your_files/oxide-desktop-batch-b-2026-12-26/ (7 + captured PNGs).
C: accent picker live (6 + custom, --ox-accent), Home customization
native (wallpaper/custom colour/clock/shortcuts/search/font),
startup pages manager, Burn ranges hour/day/week/all (range proof:
2-day-old history survived hour burn), performance/memory saver +
sleep timeout enforced, accessibility (reduce motion, larger text
real zoom, strong focus), language picker completed to 16.
tests/batch-c 31/31. Screenshots
your_files/oxide-desktop-batch-c-2026-12-26/ (7).
Integration: all tests re-run by coordinator: batch-a 34, batch-b 47,
batch-c 31, new-features 36, settings-active 33, engine-wiring pass;
node --check oxide-native.js OK; build-xpis.py OK 17 XPIs rebuilt
(unsigned). Limits: Now Playing audible proof needs real audio device;
Bergamot invoke best-effort; QR 106-byte cap; vertical tabs no
drag-reorder/width-drag; startup pages pref-level proof; native
strings English until language packs; Windows compile fxc, Tor binary
live proof, signing, Widevine still owed.

## Full-window internal pages + page actions + context menus (2026-12-26)
Qasim: "Why do we have pop up page tools?" / "Everything inside this
big pop up sheet should go away" / Android parity (settings changes
open full Settings; Shield logo and green lock open small sheets) /
right-click menus everywhere.
- Big popup panel REMOVED. Settings/Shield/History/Bookmarks/
  Downloads/Identity/Burn/Passwords/Sync/Library/Tabs/Spaces/
  Extensions/Site controls/Split view open as a full-window page in
  a tab (oxide://settings etc. in URL bar, sidebar Oxide Shield top
  + Settings second, search only on main Settings, sidebar pin
  collapse-to-icons + hover expand, Back walks surfaces, existing
  Oxide tab reused, closing tab returns to browsing). Tab URI is
  about:blank?oxide=<surface>; privileged chrome renders the native
  page filling the tab content area while selected (content-process
  document cannot be mounted; branded fork registers real oxide:
  handler). No dimmed page, floating card, or popup pin/close.
- Page tools surface deleted. Screenshot = main-menu entry +
  Alt+Shift+P small dropdown; QR/copy link = URL-bar share icon
  (web pages only) small sheet QR fully visible; Translate =
  URL-bar icon only when detected page language differs (local
  lang detection), Google default ON normal-only, Bergamot option,
  16-language target; Print/Save as PDF = main menu (engine
  preview), viewer settings in Settings; Now Playing = toolbar
  media icon only when a tab is playing/muted. oxide://tools and
  tools.html routes open the matching small dropdown.
- Android parity: Shield icon -> small Shield sheet (master switch
  verified flipping off/on in harness, blocked count, Site
  controls/Boosts); Site Settings -> full-window Oxide Shield tab.
  Green lock -> small site sheet (cert/WHOIS/permissions);
  "Oxide Shield settings" -> full-window Shield tab.
- Context menus everywhere, obsidian/ember, Lucide icon per item,
  compact, submenu chevrons, honest disabled states: link, image
  (save PNG/JPG/WebP/original, wallpaper, no Lens), media
  (play/mute/PiP/fullscreen/loop/speed/save/copy/Now Playing),
  selected text (copy/DDG search/translate/read aloud), editable
  (undo/redo/cut/copy/paste/plain/select-all/spellcheck preserved/
  vault fill), blank page (back/forward/reload/bookmark/reading
  list/save/print/screenshot/translate/QR/source/Shield/site/
  inspect), Home blank (customize/add shortcut/wallpaper/new
  tab-Private-Tor/settings) vs shortcut tile (open/edit/remove/
  copy/QR), tab, bookmarks bar, toolbar, URL bar, history/
  bookmark/download rows. Private/Tor: no QR/share/translate/
  screenshot items. Web content uses engine XUL popup rebuilt with
  Oxide items (native cursor/flip/keyboard); chrome/internal/Home
  use HTML cursor menu clamped to window, Esc/arrows/Enter.
  Reading list stored locally, shown in Library.
- Tests: full-window 27/27, context-menus 24/24, batch-a 34/34,
  batch-b 53/53, batch-c 31/31, new-features 36/36,
  settings-active 35/35, engine-wiring 9/9; node --check OK;
  17 XPIs rebuilt unsigned.
- Screenshots (real ESR, local French seed page, inspected):
  your_files/oxide-fullwindow-context-2026-12-26/ (20): web URL-bar
  icons, Shield sheet on/off, site sheet, Settings/Shield/History
  full-window, Back to Shield, QR/translate/screenshot/media
  dropdowns, main menu, context link/image/blank/text/Home/tile/tab.
  Harness assertions: oxide://settings + oxide://history in URL
  bar, tab reuse (2 tabs), share+translate+media icons visible,
  lang detected fr, Shield toggle found/flipped, context item lists.
- Limits: internal page rendered by chrome layer over internal tab
  (real oxide: handler = branded fork); small Firefox identity
  icon chip remains in URL bar on internal pages in stock ESR;
  context-menu harness drives gContextMenu-shaped contexts through
  the real popup (no synthetic right-click in Xvfb); audible media
  proof needs real audio (muted-tab path proven); Tor open uses
  Tor container when present else Private & Tor page (fail-closed,
  no live Tor); image format conversion can fail on cross-origin
  taint (original save fallback); Inspect best-effort engine route.

## Flat menus + Settings drill-in + Chrome glow-up menu (2026-12-26)
- Root cause thick rows: userChrome.css painted every menupopup row
  with surface background + Firefox row margins/radius. Now one flat
  surface everywhere: context/tab/bookmarks/toolbar/downloads/
  extensions/profile/URL/app menus, permission/identity bubbles,
  find bar, URL suggestions, HTML context menu, QR/translate/media/
  screenshot dropdowns, Settings cards, Home tiles (frosted, lighter),
  onboarding card. Rows transparent, hover-only #2A2A2E, hairline
  separators, no black corners (native popup radius 0).
- Main menu rebuilt (stock rows removed, no duplicate Print/Translate,
  no Firefox/Mozilla items): 400px, top pills Tab/Window/Private/Tor/
  Space, Your Oxide container (Your Oxide Sync — Encrypted · Not
  paired first, History/Downloads/Bookmarks/Passwords/Extensions/
  Burn), Tools and actions container (Screenshot/Print/PDF/Translate/
  Share QR/Find + Zoom - % + reset row), bottom Quit·Settings·Shield.
- Shield/lock sheets 360px flat, no grab handle, light tiles,
  permissions compact rows (labels never truncated), lock sheet no
  "Tap", no WHOIS for IP/localhost/internal (registrableDomain guard).
- Empty bookmarks bar: stock placeholder + cyan Manage link hidden.
- Settings: category list (Appearance/Home & new tab/On startup/
  Performance/Accessibility/Translate & PDF/General) drill-in
  subpages + Back; search flat, clear returns to list. Shield:
  Tracking & cookies / Security level drill pages. Sidebar 260px,
  content 680px (Chrome/Firefox reference measurements).
- Logo: real Android two-arc SVG in sidebar + onboarding (was CSS
  circle); Home/tab favicon already exact file.
- Sync page: Android parity wording, what-syncs toggles, passwords
  separate, pairing honest state.
- Tests: batch-a 34, batch-b 53, batch-c 31, context-menus 24,
  flat-menus 13, full-window 27, new-features 36, settings-active 35,
  engine-wiring pass; node --check OK; 17 XPIs rebuilt unsigned.
- Screenshots inspected: your_files/oxide-flat-settings-2026-12-26/
  (bookmarks, Shield/lock sheets, main menu, context link/image/
  blank/Home, Settings main/drill/search, Shield main/drill, QR/
  translate/screenshot dropdowns, logo compare, sync page).
- Limits: stock ESR identity chip on internal pages, unsigned XPIs,
  AutoConfig delivery until branded fork, live Tor/DPAPI/Hello/
  two-device sync/Widevine unproven, Windows fxc route deferred.

## Polish batch 2 — 2026-12-26 (menus, lock sheet, three-dots, logo, Settings-inside)

Qasim feedback 15:18–15:25 Asia/Dubai, Chrome/Firefox/Brave reference
(`your_files/chrome-firefox-reference-2026-12-26/`, Brave checked: old menu,
no pills, Shields own category validates Oxide Shield top; Shield sheet NOT
redesigned like Brave; no Leo/Wallet/Rewards/VPN).

- Context menus Chrome shape: rounded 14px, 8px padding, 34px rows, inset
  hover/separators, hairline border, shadow. **No icons** (Chrome/Firefox
  model) — text + chevron/shortcut only, XUL + HTML menus. Main menu and
  Settings keep icons.
- Lock sheet = Google model (~340px): host + close, Connection is secure ›
  (drill-in swaps in place, Back, Certificate details), granted permissions
  only with toggle + Reset, Domain registration › only for real domains
  (never IP/localhost), Cookies and site data › drill-in, Site settings ↗,
  Oxide Shield settings ↗. No card stack, no Tap wording. Certificate modal
  real data or honest "Not available".
- Main menu: hamburger replaced with Chrome **three vertical dots** top-right;
  menu anchored tight under it, right edge aligned; top five pills taller,
  ember Lucide icons, labels New tab/Window/Private/Tor/Space; Your Oxide
  Sync row, sections, bottom Quit·Settings·Oxide Shield kept.
- URL bar: green lock + Oxide two-arc ember logo side by side, separate
  buttons; logo (tooltip Oxide Shield) opens existing Shield sheet anchored
  under it; lock opens site sheet; only one sheet at a time.
- Settings-inside audit: Shield controls + Sites list + per-site settings
  inside Oxide Shield (Back: site → Sites list → Oxide Shield); lock
  permissions/cert/WHOIS via Sites/site settings + lock drill-ins; QR/
  screenshot/media toggles in Settings → Translate & PDF and now actually
  gate the dropdowns/icons; Burn/Passwords/Sync/Extensions sidebar surfaces
  + Settings feature index so Search settings finds them. Small sheets are
  quick views with links into Settings.
- Empty bookmarks placeholder (`#personal-toolbar-empty`) hidden.
- Fixed XHTML innerHTML `<br>` → `<br/>` that broke lock drill-ins, and
  site-settings Back row wiped by innerHTML order.

Proof: real ESR Xvfb screenshots inspected one by one in
`your_files/oxide-polish2-2026-12-26/` (00 seed … 15 URL-bar lock+logo
close-up). Harness: lock rows exactly Connection/Location allowed+Reset/
Cookies/Site settings/Oxide Shield settings; connection+cookies drill-ins
open; shield sheet opens from logo, site sheet closed; Sites list shows
127.0.0.1; site settings inside Shield tab.
Tests: polish2 16, flat-menus 13, context-menus 24, full-window 27,
settings-active 35, batch-a 34, batch-b 53, batch-c 31, new-features 36 —
all pass; node --check OK; 17 unsigned XPIs rebuilt.

Honest limits: seed page shows stock cert-warning in harness (test CA not
trusted by ESR profile despite certutil import; chain verifies in openssl),
so certificate fields read "Not available" in this run — earlier run with
trusted local CA showed real issuer/validity/fingerprints. Context-menu
bottom corners still show black squares under Xvfb/no compositor (native
popup transparency needs real Windows compositor to prove). Shield toggle
flip not re-proven this run (allowlist no-op on warning page; flipped in
first run). No publish/push/sign/Windows compile/live Tor/VPS.

## Polish batch 3 + error pages + branding audit (2026-12-26)

- Main menu is now HTML `#oxide-main-menu` (stock `appMenu-popup`
  suppressed on click, command and popupshowing — command bypassed
  click preventDefault and opened stock panel over ours). Flush:
  top = nav-bar bottom + 4 (96 vs 92), right gap 8 (1392/1400),
  400px, radius 16, shadow. "Tabs" headline over five pills,
  pill icons 18px, pill height 56, focus preventScroll.
- Font: GoogleSansFlex @font-face in native AutoConfig UI,
  onboarding, userChrome.css; fonts bundled in
  `profile/chrome/fonts/` + `build/autoconfig/fonts/` (copy beside
  binary at packaging). Computed font-family = GoogleSansFlex-first
  for tab, URL bar, toolbar, menu row/pill, context menu, onboarding
  (real ESR harness). Extension form controls inherit; Reader sans
  switched to GoogleSansFlex; vault injected picker stack-only.
- Error pages: stock error documents are remote+privileged
  (contentDocument null; frame script and userContent.css do not
  reach them — proven). Oxide chrome overlay covers content area:
  logo, obsidian/ember, plain language, Go back / Try again /
  Advanced / Accept-the-risk-and-continue via cert-override service.
  Cert + connection-failure screenshots prove no fox/Firefox/
  Nightly/Mozilla visible; Advanced expansion proven (advShown).
  Brief stock flash possible before 700ms poll; full replacement
  needs branded fork.
- Branding audit: see
  `your_files/oxide-polish3-2026-12-26/BRANDING-AUDIT.md`.
  Fixed: sync wording, root policies (MoreFromMozilla/FirefoxLabs/
  WhatsNew off, Oxide Support), about:* frame branding + tab icon.
  Remaining: typed about:home Nightly wordmark, about:support
  Name/Version cells, Mozilla Save-to-PDF name, UA, binary icon/
  installer/About strings — branded recompile.
- Tests: polish3 14, polish2 16, flat-menus 13, context-menus 24,
  full-window 27, settings-active 35, batch-a 34, batch-b 53,
  batch-c 31, new-features 36, engine-wiring pass. 17 XPIs rebuilt.
- Screenshots: `your_files/oxide-polish3-2026-12-26/` (00 cert+
  Advanced, 01 main menu with three-dots, 02 context, 03 settings,
  05 home limit, 06 onboarding, 08 neterror, 10 about:support).
  Shield sheet stage did not open in this harness run (settings tab
  context); sheet unchanged from polish2 proof.

## Settings submenu icons (2026-12-26, Qasim)

- Drill-in category rows now carry a crisp 20px Lucide icon left of
  the title (neutral #C9C9D1, ember on hover, flat rows kept):
  Appearance palette, Home & new tab home, On startup power,
  Performance gauge, Accessibility accessibility, Translate & PDF
  languages, General settings gear; Shield drill-ins Tracking &
  cookies cookie, Security level lock, Sites globe. Section
  heading inside each drill-in carries the same icon (ember).
  General feature-index rows (Shield/Burn/Passwords/Sync/
  Extensions) and Default search engine row also iconed.
  New glyphs added to the native icon set: palette, home, power,
  gauge, accessibility.
- Proof: real ESR Xvfb screenshots inspected in
  `your_files/oxide-submenu-icons-2026-12-26/` (01 settings main,
  02 Appearance drill-in, 03 Shield main). Harness DOM check:
  drill heading icon present; all 7 Settings rows iconed.
- Tests: settings-active 37 (2 new icon checks), flat-menus 13,
  full-window 27, context-menus 24, polish2 16, polish3 14,
  batch-a 34, batch-b 53, batch-c 31, new-features 36,
  engine-wiring pass. node --check OK. 17 unsigned XPIs rebuilt.

## Toolbar icons (2026-12-26)
- Circled 3 icons were Identity Shield (fingerprint), Oxide
  Shield (shield), Burn (flame) extension toolbar buttons.
- Duplicate Shield toolbar icon hidden (CSS + tidyToolbarIcons);
  URL-bar Oxide logo already opens Shield sheet (harness proven).
- Identity tooltip "Identity Shield — fingerprint protection",
  click opens native full-window oxide://identity. Burn tooltip
  "Burn — clear browsing data", click opens native oxide://burn
  (range + per-category Burn buttons, nothing auto-deleted).
- Harness result: identity/burn display flex with tooltips,
  shield display none, logo click shieldSheetOpen true.
- Screenshots: your_files/oxide-toolbar-icons-2026-12-26/
  (00 close-up, 01 Identity, 02 Burn, 04 logo Shield sheet).
- Tests: toolbar-icons 6/6; all suites pass; 17 XPIs rebuilt.

## Floating sidebar (2026-12-26, Qasim)
- Side menu no longer connected to header: panel padding 14px +
  gap 14px; nav is a separate floating panel (border 1px #2C2C32,
  radius 18px all corners incl. right side, shadow
  0 12px 36px rgba(0,0,0,.45)), gap from toolbar/banner and from
  content card. Collapsed icon rail also inset 14px all sides,
  main margin clears rail + gap. Applies to all full-window pages
  (shared native shell: Settings/Shield/Identity/Burn/etc).
- Harness measured (real ESR): nav x14 y163 right274 bottom879,
  main x288 (14px gap), radius 18px, border/shadow as above;
  same geometry on Identity and Settings.
- Screenshots inspected: your_files/oxide-sidebar-floating-2026-12-26/
  (01 Identity, 02 Settings — gap + rounded right corners clear,
  no header join, no black corners).
- Tests: sidebar-floating 5/5 (new), batch-a 34, batch-b 53,
  batch-c 31, context-menus 24, flat-menus 13, full-window 27,
  new-features 36, polish2 16, polish3 14, settings-active 37,
  toolbar-icons 6, engine-wiring pass; node --check OK;
  17 XPIs rebuilt unsigned.

## Privacy Guide + Safety Check (2026-12-26, Qasim)

- Chrome pattern, Oxide rules: local only, no account, no AI, no
  server/telemetry. Entry: top card rows in Oxide Shield (compass /
  badge-check icons, above Tracking/Security/Sites drill list, no
  duplicate drill rows) + Settings search feature-index rows opening
  the same Shield drill-ins.
- Privacy Guide: 7 guided steps (Shield, Tracking & cookies,
  Fingerprint preset, Private & Tor, Search engine, WHOIS, Sync),
  plain explanation, current choice, real controls (engine prefs,
  identity preset, private window, search service with Brave/AI
  engines filtered, whois/sync prefs), progress bar, Back/Next,
  completion view.
- Safety Check: auto-runs on open + Run again; 9 local checks
  (engine/update honest local state, Shield, fingerprint preset,
  cookies, passwords weak/reused only when engine saving is on else
  honest vault-locked/Bitwarden/external, extensions + permission
  count via AddonManager, sensitive site permissions granted, Tor
  fail-closed honest, sync pairing), green/amber dots, Fix/Review
  buttons opening the right Settings/Shield/Identity/Vault/
  Extensions/Private/Sync/About page.
- Harness (real ESR Xvfb): guide advanced to Step 2 of 7, top card
  hides in drill-in; Safety Check 7 of 9 good, 2 amber (vault
  locked, Tor not running), 5 Fix/Review buttons.
- Screenshots inspected: `your_files/oxide-privacy-guide-safety-2026-12-26/`
  (01 shield entries, 02 guide step, 03 safety results).
- Tests: privacy-guide-safety 12/12 new; batch-a 34, batch-b 53,
  batch-c 31, context-menus 24, flat-menus 13, full-window 27,
  new-features 36, polish2 16, polish3 14, settings-active 37,
  sidebar-floating 5, toolbar-icons 6, engine-wiring pass.
  17 unsigned XPIs rebuilt. No publish/push/sign/compile/live Tor.

## Settings categories: Autofill / Languages / Search (2026-12-26)
- Three top-level drill-in categories added after Appearance
  (Chrome pattern, Qasim approved all missing categories):
  Autofill & passwords (key icon) — provider select Oxide vault /
  Bitwarden-Vaultwarden fetch-on-tap / External app
  (oxide.vault.provider), Open Passwords vault, offer-to-save +
  autofill logins engine prefs, addresses/cards engine autofill
  prefs off by default with honest wording (Oxide stores no cards,
  no address book, nothing synced); Languages (languages icon) —
  interface language moved out of Appearance, 16 languages,
  preferred website language (intl.accept_languages), RTL note;
  Search engine (search icon) — default engine moved out of
  General, DuckDuckGo default, Brave/AI engines filtered out,
  search + address-bar suggestions off by default.
- Appearance desc now "Accent colour"; General "Browsing basics".
  Search settings finds all rows (same .row mechanism).
- Screenshot inspected: your_files/oxide-settings-categories-
  2026-12-26/01-settings-list.png (real ESR Xvfb; three new rows
  with icons/descriptions/chevrons, floating sidebar).
- Tests: settings-active 42 (5 new), all suites pass (batch-a 34,
  b 53, c 31, context 24, downloads-system 20, flat 13,
  full-window 27, new-features 36, polish2 16, polish3 14,
  privacy-guide-safety 12, sidebar 5, toolbar 6, engine-wiring
  pass); node --check OK; 17 unsigned XPIs rebuilt.

## Settings categories: Downloads / System (2026-12-26)
- Downloads drill-in (download icon): real location from
  downloadsDir() with Change (nsIFilePicker folder ->
  browser.download.dir + folderList=2) and Reset (clear pref,
  folderList=1); Ask where to save each file moved from General
  (browser.download.useDownloadDir inverted, engine default true
  so toggle starts off); Show downloads when a download starts
  (browser.download.alwaysOpenPanel); Open PDFs in Oxide reuses
  pdfjs.disabled switch. Auto-open honest: Oxide never opens a
  downloaded file on its own, PDFs inside viewer only exception.
- System drill-in (monitor icon): Hardware acceleration
  (layers.acceleration.disabled inverted, restart honest); Proxy
  select No proxy/System/Manual/PAC (network.proxy.type) with
  manual host/port save (http+ssl+share settings), Tor fail-closed
  wording; Certificates row (green lock, engine checks) + Trust
  system root certificates (security.enterprise_roots.enabled) +
  Warn about insecure sites (dom.security.https_only_mode).
  Client-certificate import honest: not built in yet.
- Harness (real ESR Xvfb): Downloads/System drill rows clicked,
  visible rows verified, hardware-acceleration toggle flipped
  layers.acceleration.disabled, proxy type read 5 (system).
  Screenshots inspected:
  your_files/oxide-downloads-system-settings-2026-12-26/
  (01 list, 02 Downloads, 03 System — icons, flat rows, no cut).
- Tests: downloads-system-settings 20/20 new; all suites pass;
  node --check OK; 17 unsigned XPIs rebuilt.

## Vault master-password only (2026-12-26, Qasim)
- Desktop Vault unlock = master password only. "Unlock with
  Windows" button/row removed from vault.html/vault.js; background
  refuses vault:enableWindowsUnlock / vault:unlockWithWindows with
  a plain master-password-only error, never probes the DPAPI/Hello
  helper on status/unlock path (stub cannot block), and deletes any
  legacy Windows-wrapped key copy locally on status. keychain.js /
  core raw-key code remains dormant/unreachable.
- Verified: create (8+ chars, now typed twice with plain mismatch
  error), unlock, wrong password = "Wrong master password.",
  lock wipes raw key + items, auto-lock 15 min default
  (5/15/30/60/never, inactivity-based), change master password
  (typed twice; old stops working, items kept), no recovery —
  unlock card + native Passwords panel state plainly that a
  forgotten master password cannot be recovered/reset.
- Bug found+fixed by harness: vault page in a tab was refused as
  "a web page" (sender.tab set for extension pages); sender URL
  moz-extension:// now distinguishes content scripts.
- Screenshot inspected: your_files/oxide-vault-master-2026-12-26/
  01-vault-unlock-master-password.png (real ESR Xvfb; fresh profile
  shows create state — seeded storage.js record not read by ESR
  IDB storage backend, so locked-existing state not screenshot-
  proven; locked/unlock logic covered by tests).
- Tests: vault-master-password 8/8 new, vault-keychain 5/5,
  settings-active 42, all other suites pass (batch-a 34, b 53,
  c 31, context 24, default-reset-about 12, downloads-system 20,
  engine-wiring 9, flat 13, full-window 27, new-features 36,
  polish2 16, polish3 14, privacy-guide-safety 12, sidebar 5,
  toolbar 6); 17 unsigned XPIs rebuilt. No publish/push/sign/
  compile.

## Default browser / Reset settings / About Oxide (2026-12-26, Qasim)
- Settings drill categories added: Default browser (monitor icon;
  honest status via ShellService/nsIShellService isDefaultBrowser,
  unknown in stock build stated plainly, Make default via
  setDefaultBrowser with OS-confirm honesty, check-on-startup pref
  browser.shell.checkDefaultBrowser) and Reset settings (rotate
  icon; two-step confirm; clears user-set setting prefs only —
  oxide./startup/download/tracking/fingerprint/pdf/translate/
  language/sign-on prefs — bookmarks, history, passwords/vault,
  sync pairing, reading list and extensions kept; count reported).
- About Oxide: last sidebar entry, pinned to sidebar bottom
  (flex margin-top:auto + hairline; nav rows tightened so it is
  visible), also in Settings search/feature index. Version +
  Gecko ESR engine + updates, no Firefox branding, signature
  "🍍 Made in Love with Pineapple" above "© 2026 Orin Developers".
- Fixed en route: XHTML innerHTML with data-* status divs threw
  SyntaxError and broke the whole Settings surface; status nodes
  now built with el(). Surface error pref now includes stack.
- Harness (real ESR): drill rows include Default browser + Reset
  settings, Reset confirm shown, About pineapple/copyright true,
  Firefox text false, Version 0.1.0. Screenshots inspected:
  your_files/oxide-default-reset-about-2026-12-26/
  (01 Reset drill-in, 02 About with sidebar-bottom About active).
- Tests: default-reset-about 12/12 (new); all suites pass
  (batch-a 34, b 53, c 31, context 24, downloads-system 20,
  flat 13, full-window 27, new-features 36, polish2 16,
  polish3 14, privacy-guide-safety 12, settings-active 42,
  sidebar-floating 5, toolbar-icons 6, engine-wiring +
  vault-master-password pass). node --check OK.
  17 unsigned XPIs rebuilt.

## Sidebar/settings groups + Chrome order (2026-12-26, Qasim)
- Sidebar split into Chrome-style groups with hairline separators
  (NAV_GROUPS in oxide-native.js): Oxide Shield + Settings |
  History/Bookmarks/Downloads/Library | Identity/Burn/Passwords/
  Sync | Tabs/Spaces/Site controls/Split view | Extensions +
  About Oxide (last group pinned bottom, separator margin-top:
  auto). Oxide Shield stays top; floating rounded panel kept.
  Nav row padding tightened 8->6px so Extensions+About fit
  without scrolling (harness: aboutBottom 860 < navBottom 879).
- Settings category list reordered Chrome-logical, most-used
  first (drillify opts.order): Autofill & passwords, Performance,
  Appearance, Search engine, Default browser, Home & new tab,
  On startup, then group separator (Chrome split after On
  startup), Languages, Downloads, Accessibility, Translate &
  PDF, System, General, Reset settings last.
- Harness (real ESR Xvfb): nav children + drill rows measured in
  exact order with 4 nav separators and drill separator after
  On startup. Screenshot inspected:
  your_files/oxide-sidebar-groups-2026-12-26/
  01-settings-grouped-sidebar.png.
- Tests: sidebar-groups 6/6 (new); all suites pass (batch-a 34,
  b 53, c 31, context 24, default-reset-about 12, downloads-
  system 20, flat 13, full-window 27, native-vault 9, new-
  features 36, polish2 16, polish3 14, privacy-guide-safety 12,
  settings-active 42, sidebar-floating 5, toolbar 6, engine-
  wiring + vault-master-password pass). node --check OK.
  17 unsigned XPIs rebuilt. No publish/push/sign/compile.

## Every sidebar menu screenshots (2026-12-26, Qasim)
- 16 numbered real-ESR Xvfb screenshots in
  your_files/oxide-every-menu-2026-12-26/ (01 Shield, 02 Settings,
  03 History, 04 Bookmarks, 05 Downloads, 06 Library, 07 Identity,
  08 Burn, 09 Passwords, 10 Sync, 11 Tabs, 12 Spaces, 13 Site
  controls, 14 Split view, 15 Extensions, 16 About Oxide), each
  inspected: grouped floating sidebar, icons, no overlap/cut.
- Plain-language fixes: removed pref names/internal wording from
  History, Bookmarks, Downloads, Identity, Spaces, Extensions.
- Defects seen: Library duplicates Bookmarks content; Passwords
  vault bridge times out ("Vault did not answer") in this harness
  profile and URL reads oxide://vault not oxide://passwords;
  Sync "Pairing status" has a toggle; Settings list cut at
  Languages (scrolls). No publish/push/sign/compile.

## Every-menu audit fixes (2026-12-26)
- Vault bridge timeout fixed: detached <browser> never registered
  as an extension view (no `browser` API in bridge.html); frame
  scripts/actors/postMessage cannot reach extension pages in stock
  ESR. Bridge is an ECDH+AES-GCM encrypted storage.local channel to
  the vault background (passwords never plaintext in storage).
  Real ESR harness:
  Create vault -> Vault unlocked -> Lock -> Vault is locked, URL
  oxide://passwords throughout.
- URL oxide://passwords not oxide://vault: oxide.cfg poll mapped
  about:blank?oxide=vault to oxide://vault and overwrote native
  display; cfg now maps vault->passwords (page/hash/about/route).
- Library own summary: Bookmarks/History/Downloads/Reading list
  sections with counts, recent items, Open buttons; no longer
  duplicates Bookmarks surface.
- Sync Pairing status is a status row, toggle removed.
- History wording plain ("Pages you have visited on this device"),
  no Places wording.
- Screenshots inspected: your_files/oxide-every-menu-fixes-2026-12-26/
  (01 create, 02 unlocked, 03 locked, 04 library).
- Tests: every-menu-fixes 7/7 new; all suites pass. 17 unsigned
  XPIs rebuilt. No publish/push/sign/compile.

## Native Passwords surface (2026-12-26, Qasim: vault HTML page)
- Yes, the earlier vault screenshot was the extension HTML page
  (vault.html) with no sidebar/header. Passwords now opens the
  native full-window surface (floating sidebar, Oxide header,
  oxide://passwords display + typed route) with provider seg
  (Oxide vault / Bitwarden fetch-on-tap setup / External),
  master-password create (typed twice) / unlock / lock / change,
  auto-lock select, saved-logins search/list/copy/delete, add
  login, pending-save banner. vault.html is fallback only;
  navigation to it is intercepted to the native surface.
- Wiring: privileged chrome cannot message extension pages in
  stock ESR (frame scripts, JSWindowActors and postMessage were
  tried and do not reach them), so native <-> vault background
  exchange ECDH P-256 + AES-GCM encrypted request/response blobs
  via the vault extension's storage.local (ExtensionStorageIDB
  from chrome, notifyListeners + background poll fallback,
  request-id dedupe). Master/revealed passwords never plaintext
  in storage; only vault: messages accepted.
- Harness (real ESR Xvfb, fresh profile): create state -> create
  -> unlocked (auto-lock + change present) -> add GitHub login
  listed -> lock -> locked -> wrong password plain error ->
  re-unlock with login present. All stage checks true.
  Screenshots inspected: your_files/oxide-native-vault-2026-12-26/
  (01 create, 02 locked, 03 unlocked with saved login).
  Honest: URL bar in shots shows about:blank?oxide=vault because
  the harness leaves it focused; unfocused display is
  oxide://passwords (internalUrl, unit-tested).
- Tests: native-vault 9/9 new; all suites pass (batch-a 34,
  b 53, c 31, context 24, default-reset-about 12,
  downloads-system 20, every-menu 7, flat 13, full-window 27,
  nav-restructure 17, new-features 36, polish2 16, polish3 14,
  privacy-guide-safety 12, settings-active 42, sidebar-floating
  5, sidebar-groups 11, toolbar 6, engine-wiring +
  vault-master-password + vault-keychain pass); node --check OK;
  17 unsigned XPIs rebuilt. No publish/push/sign/compile.

## Navigation restructure (2026-12-26, Qasim)
- Sidebar: Oxide Shield top, NO "Settings" row — Settings
  categories are sidebar items directly (Autofill, Performance,
  Appearance, Search, Default, Home, On startup, separator,
  Languages, Downloads settings, Accessibility, Translate & PDF,
  System, General, Reset), then Burn/Passwords/Sync, single
  "Tabs & Spaces" entry (Tabs+Spaces+Split merge is a later task;
  Spaces/Split routes still work), Extensions + About Oxide pinned
  bottom. Selected category/surface highlighted; Settings content
  shows one category, Search settings searches all categories.
  Site controls removed from sidebar (under Oxide Shield Sites;
  All/customized-sites redesign is a later task). Identity not
  standalone: oxide://identity + identity slice/hash + toolbar
  fingerprint redirect to the Identity Shield section in Shield
  (preset shown; full controls move there in the next task).
- History/Bookmarks/Downloads/Library out of the sidebar, only in
  the three-dot menu (Library row added to both the HTML main menu
  and legacy app menu; Ctrl+H / Ctrl+Shift+Y kept, typed oxide://
  kept). Bookmarks/Downloads/Library are separate no-sidebar pages
  with own header + search. History has its OWN sidebar: Clear
  browsing history, Last 24 hours, Last 7 days, Last 21 days, All
  history (range filters the real Places query). Clear shows a
  warning (OK/Cancel); OK clears ALL history via Sanitizer,
  bookmarks/downloads/passwords kept; Cancel verified live.
- Bookmarks import: "Import from other browsers" + info (i) listing
  Edge/Chrome/Firefox/Brave/Opera/Vivaldi/Safari with honest
  per-device profile detection. Chromium profiles (Chrome/Edge/
  Brave/Opera/Vivaldi) import directly from their Bookmarks JSON;
  Firefox/Safari honestly directed to HTML export; HTML file import
  for every browser. Imported into an "Imported from …" folder,
  duplicates skipped, nothing uploaded. Live proof: seeded Chrome
  profile detected ("Google Chrome — profile found") and imported
  (Example Domain + DuckDuckGo rows appeared).
- Extensions keeps its sidebar/menu entry; separate-screen redesign
  is a later task. Passwords route untouched (vault popup later).
- Screenshots (real compiled ESR, Xvfb 1600x1000, run as nobody so
  sandbox on, inspected visually):
  your_files/oxide-nav-restructure-2026-12-26/01-settings-sidebar.png
  02-history-sidebar.png 03-history-clear-warning.png
  04-bookmarks-import.png 05-main-menu.png. Harness artefacts:
  "Not Secure" chip on oxide:// pages (known display-layer limit),
  seed tab, mouse cursor. Reproduce:
  .linux-test/capture-nav-restructure.sh (needs traverse permission
  on home/workspace for the nobody user during the run).
- Tests: sidebar-groups rewritten 11/11, nav-restructure new 17/17,
  all other suites pass; 17 unsigned XPIs rebuilt (dist/SHA256SUMS).
  No publish/push/sign/compile.

## Shield parity (2026-12-26, Android parity audit §1/§4)
- Identity Shield full controls inside Oxide Shield (no standalone
  page): preset Balanced/Maximum/Custom/Off, 9 surface toggles
  (canvas, WebGL, audio, fonts, screen, CPU/memory, timezone &
  language, battery/sensors/plugins, letterboxing), Private-window
  RFP toggle, custom values (PC profile, RAM, CPU, screen, pixel
  ratio, GPU, timezone, language, noise). Any switch/value change
  moves to Custom. Wiring is honest: Maximum = engine
  resist-fingerprinting (+letterboxing), Balanced/Custom = engine
  fingerprinting protection + identity content-script mocks synced
  into identity@oxide.orin storage.local via ExtensionStorageIDB
  (harness: oxide.identity.sync=ok, Maximum click set
  privacy.resistFingerprinting=true); WebGL/battery/sensors/CPU
  toggles also write their engine prefs. Copy states page-level
  mocks can be raced/CSP-blocked and IP/cookies/network/mouse are
  never mocked; old "being moved into this section" / "Balanced
  mocks…" claims removed. Privacy Guide fingerprint step uses the
  same applier.
- Tracking & cookies: cookie 3-way (Block third-party = engine 5
  partition, Block all = 2, Only cross-site trackers = 4; normal +
  private prefs), Strip tracking URL parameters
  (privacy.query_stripping.enabled[.pbmode], verified in ESR
  ContentBlockingPrefs), Block bounce tracking
  (privacy.bounceTrackingProtection.mode 1/0), WebRTC IP
  protection (Protected default-address-only+no-host / Proxy only /
  Off, media.peerconnection.*). Auto-shred (per-site, tab-close
  cookie clear) and site-broken fix already existed; both now also
  reachable from the named site's settings page.
- Filter lists section: live uBlock Origin status from
  AddonManager; dashboard button (optionsURL) only when installed
  and active. In this build uBlock is NOT bundled (no XPI in
  build/distribution/extensions/), so the UI honestly says
  EasyList-style lists are not active and engine tracking
  protection is the blocking layer (harness:
  oxide.shield.ublock=missing). Bundling the signed uBO XPI is
  still owed before any list claim can be made.
- Encrypted DNS section: on/off, Android's 12 providers + Custom
  (same URLs as Android settings_model.dart, Cloudflare default),
  custom URL validation (https, no password/fragment, Cloudflare
  until valid), Strict fail-closed (network.trr.mode 0/2/3 +
  network.trr.uri). Default now ON/Cloudflare like Android
  (branding default + policies DNSOverHTTPS enabled/unlocked);
  never for Tor tabs (stated; Tor still not live).
- Site settings under Shield: Customized sites on top (permission
  overrides + Shields-down + shred choices, one row per host with
  reasons; exact empty text "No website settings customized"),
  All sites below. Site-controls page names the actual host
  everywhere and binds every dropdown to that host's principal
  (createContentPrincipal), never the effective tab; no host =
  controls withheld with explanation. Harness proof: set Camera
  Block on the example.com page while the seed tab was 127.0.0.1;
  permissions.sqlite holds exactly https://example.com camera=2.
- Defaults moved from profile/user.js pins to branding-pref
  defaults for every Shield-exposed pref (tracking, cookies,
  Identity, DoH, WebRTC, query stripping, bounce, banners,
  battery/sensors) so Shield choices survive restart.
- Screenshots (real compiled ESR, Xvfb 1600x1000, run as nobody,
  sandbox on, inspected visually; seed tab + cursor are harness
  artefacts, "Not Secure" chip on oxide://site is the known
  display-layer limit): your_files/oxide-shield-parity-2026-12-26/
  01-shield.png 02-identity-shield.png
  03-site-settings-customized.png 04-site-named.png.
  Reproduce: .linux-test/capture-shield-parity.sh (needs traverse
  permission on home/workspace for the nobody user during the run).
- Tests: shield-parity 20/20 new; all suites pass (new-features
  and polish2 expectations updated for the intentional changes);
  node --check OK; 17 unsigned XPIs rebuilt (dist/SHA256SUMS).
  No publish/push/sign/compile/live Tor.
- Honest limits: uBlock not bundled (above); identity page mocks
  race/CSP limits as stated in UI; DoH/WebRTC/query-stripping
  pref writes verified, live network behaviour (real DoH answers,
  call IP candidates, stripped navigation) not exercised in the
  sandbox; customized list caps at 60 rows like All sites.

## Burn + Sync Android parity (2026-12-26, audit §2/§3)
- Burn: Android ranges 24h/7/14/21d/Everything (legacy hour/day/
  week migrate), range limits standard history + recently-closed
  only, cookies/cache/site-data/form/downloads always whole.
  Stored what-toggles (history, cookies, cache, site data, form
  data, downloads list, recently closed, close tabs in scope; all
  default ON = Android implicit wipe; confirm states kept items).
  Scoped: standard closes standard tabs in standard windows only
  (+ fresh new-tab), Private closes Private windows only and
  never runs the standard Sanitizer, Tor closes Tor/.onion tabs
  only with honest no-circuit copy (Tor not live). Burn Session
  on Exit toggle drives privacy.sanitize.sanitizeOnShutdown +
  clearOnShutdown.* from the what-toggles. Toolbar flame now
  opens a brief anchored confirm (scope + range, Android
  burnConfirmBody copy, Burn settings… / Cancel), burns per
  stored settings, and shows a result toast with tab count;
  failures toast the error tags. Burn page Burn-now is two-tap.
- Sync: native oxide://sync drives the real sync background over
  the generalized ECDH+AES-GCM storage bridge (oxideSyncBridge*,
  sync: only; vault bridge unchanged in behaviour): device name,
  start/join/answer pairing codes, 6-digit SAS match/stop, Sync
  now both ways, disconnect, synced devices + Forget, replace-
  pairing confirm, Leave sync (sync:leave wipes device list +
  session keys), manual encrypted sync code create/import.
  Android's 8 data types with Android defaults — History and
  Shield Exceptions OFF (was ON: fixed), rest ON; toggles write
  prefs + background settings. Passwords/extensions never sync,
  stated. Honest limits in UI: phone↔desktop cannot pair yet
  (Android 24-word BIP-39 chain + oxide-sync: QR vs desktop
  WebRTC pairing code — different schemes); desktop code too
  long for QR; Speed Dial/Reading List/Send to Device/Shield
  Exceptions stored but do not move yet; not-paired state real.
- Harness (real ESR Xvfb 1600x1000, nobody/sandbox on, inspected):
  your_files/oxide-burn-sync-parity-2026-12-26/ 01 Burn settings
  (Last 7 days active), 02 Burn Session on Exit, 03 flame confirm
  "Standard · Last 7 days … Older history stays", 04 result toast
  "Burned 2 tabs · history (last 7 days), cookies & cache
  cleared." (oxide.burn.last errors=[], 1 tab left), 05 Sync
  pairing (real 848-char OXIDE-SYNC-1. code, Waiting for answer,
  bridge ok, phone-incompatibility note), 06 What syncs (History
  + Shield Exceptions OFF, No synced devices yet). Artefacts:
  seed tab, cursor, "Not Secure" chip on oxide://sync (known
  display-layer limit), stock Nightly home behind toast (new-tab
  override not active in harness profile). Reproduce:
  .linux-test/capture-burn-sync.sh (traverse permission on
  home/workspace for nobody during the run).
- Tests: burn-sync-parity 22/22 new; batch-c, every-menu-fixes,
  native-vault, toolbar-icons, full-window expectations updated
  for the intentional changes; all suites pass; node --check OK;
  17 unsigned XPIs rebuilt (dist/SHA256SUMS).
  No publish/push/sign/compile/live Tor.
- Honest limits: two-real-device desktop pairing still unproven
  (WebRTC host candidates/firewall); Private/Tor scoped burn not
  exercised in harness (standard only); burn-on-exit pref writes
  verified by unit test, quit-time clear not exercised.

## Vault secure popup + Extensions screen + Tabs & Spaces merged (2026-12-26, Task 4)
- Vault: Passwords page now shows provider choice + state +
  **Open Vault** button only (no items on the page). The vault
  opens as a modal popup inside the page (never a tab/window):
  master-password-only create/unlock, items/search/add/edit
  (blank password on edit keeps current — vault-core fix),
  delete, pending-save, auto-lock select, change master
  password, all inside the popup. Protections: right-click,
  selection, copy/cut and drag disabled inside; Show reveals
  for 15s then hides; Copy clears the clipboard after 30s and
  only if it still holds that password; closing (X/Esc/
  backdrop), window blur, minimize, page hidden or switching
  tab blurs the popup and auto-locks the vault (refocus shows
  the locked form). Honest limit stated in the popup: this
  build cannot block screenshots/screen recording; Windows
  capture blocking (SetWindowDisplayAffinity/WDA) needs the
  branded Oxide build. Bridge timeout: the encrypted storage
  bridge has one request slot, so concurrent sends clobbered
  each other and timed out ("Vault did not answer") — sends
  are now serialized per extension.
- Extensions: separate Chrome-style screen. Your extensions
  are cards with their own icons (iconURL, puzzle fallback),
  version, on/off toggle and a **Manage** panel per extension
  (plain-language permissions incl. site access, Extension
  settings via optionsURL, Homepage, two-tap Remove).
  **Install extension…** installs an .xpi from file via
  AddonManager.getInstallForFile (unsigned may be refused,
  stated); **Get extensions** opens Firefox Add-ons with
  honest copy that Oxide has no store of its own yet.
  Oxide slices (@oxide.orin) are a clearly labelled
  "Built into Oxide" list with no toggles/remove; engine
  system add-ons (hidden/invisible/application+system scope)
  are hidden entirely, not mislabelled as Oxide built-ins.
- Tabs+Spaces+Split: ONE "Tabs & Spaces" menu page with Tabs,
  Spaces and Split view sections; oxide://spaces, oxide://split
  and profiles routes redirect there. Colour swatches fixed:
  Appearance .swatch CSS (72px column) was overriding the Tabs
  22px circles into giant semicircles — Tabs swatches are now
  namespaced .gswatch 22x22. Split candidates named properly
  ("Oxide Seed Site / 127.0.0.1:8899/page.html", "Tabs & Spaces
  — Oxide", "Home — Oxide"); raw about:blank?oxide=… and
  moz-extension UUIDs never shown; Oxide internal/blank tabs
  are not split candidates (stated in the empty text).
- Harness (real compiled ESR, Xvfb 1600x1000, nobody/sandbox
  on, inspected visually): your_files/
  oxide-vault-extensions-tabs-2026-12-26/ 01 vault popup
  create, 02 unlocked (revealed demo password, Add/Edit/
  security), 03 locked after close+reopen (auto-lock proof),
  04 Extensions Manage expanded (seeded, labelled harness
  test extension with own icon; Built into Oxide below),
  05 Tabs & Spaces merged (small round swatches), 06 Spaces +
  Split section with named candidate. Driver checks all true:
  openVaultBtn, itemsOnPage=false, popupOpen, noSelect,
  unlocked/listed/revealed, contextMenuBlocked, editFilled,
  pageLockedAfterClose, lockedAfterReopen, reunlocked,
  blurredOnFocusLoss, lockedOnFocusLoss, extUserCard/
  extBuiltin/extInstall/extManageBtn/extPermissions,
  builtinToggleCount=0, tabsMerged, swatchSize=[22,22],
  noRawInternal. Artefacts: seed tab, cursor, "Not Secure"
  chip on oxide://extensions|tabs (known display-layer
  limit). Reproduce: .linux-test/capture-task4.sh (needs
  traverse permission on home/workspace + repo dirs for the
  nobody user during the run).
- Tests: vault-popup-extensions-tabs 19/19 new, sidebar-groups
  expectation updated for the merge; all suites pass (batch-a
  34, b 53, c 31, burn-sync 22, context 24, default-reset 12,
  downloads-system 20, engine-wiring 9, every-menu 7, flat 13,
  full-window 27, native-vault 9, nav 17, new-features 36,
  polish2 16, polish3 14, privacy-guide 12, settings-active
  42, shield-parity 20, sidebar-floating 5, sidebar-groups
  11, toolbar 6, vault-master 8, vault-keychain 5);
  node --check OK; 17 unsigned XPIs rebuilt (dist/SHA256SUMS).
  No publish/push/sign/compile.
- Honest limits: clipboard auto-clear and reveal timing are
  unit/harness-verified for the decision logic and reveal,
  the 30s clipboard wipe itself was not waited out in the
  harness; install-from-file picker not exercised live (no
  file dialog in Xvfb run — code path is AddonManager's own);
  minimize uses sizemodechange/windowState + blur/visibility,
  proven via dispatched blur, not a real OS minimize;
  screenshot/WDA limit as stated above.

## Library encrypted-store wiring (2026-12-26)

Library slice only. `shared/oxide-encrypted-store.js` copied verbatim
into `library/` (build-xpis.py packages the whole slice dir, so no
packaging change was needed; manifest refs + html/css local refs
re-checked read-only, both clean, both new scripts in the packaged
file list — dist/ XPIs not rebuilt in this task). Manifest background
scripts and `library.html` load `oxide-encrypted-store.js` then the
new glue `library/oxide-library-store.js` before the existing code.

- `readingList`, `pageWatches`, `rssFeeds`, `bookmarkTags` and
  `lastWebTab` in `library/background.js` + `library/library.js` no
  longer touch `storage.local` directly (grep: zero direct get/set).
  They go through the glue: encrypt-on-write AES-256-GCM envelopes
  under `oxideEnc:<key>` in storage.local, same values/fallbacks as
  before; `storage.onChanged` now listens for the `oxideEnc:` keys
  and reloads through the store (decrypt), never renders ciphertext.
- Device key: 32 random bytes imported in memory as a
  non-extractable HKDF CryptoKey, bytes zeroed, only the CryptoKey
  object persisted in IndexedDB (`oxide-library-encrypted-store`);
  raw bytes never in storage.local/IndexedDB. First-writer-wins via
  IDB `add()` + Web Lock around key/meta/migration init where
  available, so background page and Library page (same extension
  origin) cannot race two keys/metas.
- Migration on first run (background startup + any first get/set):
  per key encrypt -> read back & verify -> delete plaintext
  (store module `migratePlaintext`). If an encrypted record already
  exists it is verified decryptable and the stale plaintext duplicate
  deleted; a failed key keeps its plaintext and reads fall back to
  it until the next successful set supersedes it.
- Fallback documented in the glue header + `library/README.md`:
  fail-closed. No IndexedDB / CryptoKey persistence refused = set()
  rejects, nothing written in the clear (no raw-byte fallback);
  reads still return unmigrated legacy plaintext. Losing the IDB key
  makes ciphertext unrecoverable by design — Burn/clear must clear
  IDB + storage.local together (not wired here; other slices/native
  `oxide.readingList` pref duplicate untouched, per scope).
- Tests: new `tests/library-encrypted-wiring.test.js` 5/5 (save
  leaves no plaintext URL/host/title anywhere in the storage.local
  backend, envelope-only under `oxideEnc:`, second context decrypts
  via persisted non-extractable HKDF CryptoKey; all-five-key
  migration encrypt-verify-delete; stale-plaintext deletion;
  fail-closed fallback; manifest/html/copy/no-direct-access wiring).
  Existing: encrypted-store 10/10, new-features 36/36,
  context-menus 24/24, burn-sync-parity 22/22,
  default-reset-about 12/12, engine-wiring pass; node --check OK on
  all touched JS. Not live-verified in ESR in this task (IndexedDB
  CryptoKey persistence + Web Locks in the extension origin are
  unit-tested with fakes only).

## Burn ranges + all mock settings (2026-12-26)
- Burn ranges verified selectable: Last 24 hours / 7 / 14 / 21 days /
  Everything in Burn settings AND now also as selectable chips in the
  toolbar-flame confirm (choosing there saves oxide.burn.range and
  updates the confirm text). Harness clicked Last 14 days, pref=14d.
- Oxide Shield Identity mock settings completed to Android list:
  canvas, WebGL, audio, fonts, screen, CPU/memory, timezone, language
  (split), device model/user-agent (+ UA style Firefox/Chrome),
  navigator details, camera/mic list, speech voices, hide extensions,
  mock location (place Zurich/London/New York/Dubai/Karachi + jitter
  0/1/2/5 km, opt-in), motion sensors, battery/sensors/plugins,
  letterboxing. Custom values: PC profile, RAM, CPU, screen, DPR, GPU,
  timezone, language, noise, UA style, mock place/jitter. Balanced
  keeps screen/timezone/language/location user's (Android Balanced);
  Maximum all on except location stays opt-in. Never IP/cookies/
  network/mouse. Content-script mocks added for the new surfaces in
  identity/content.js.
- Screenshots inspected: your_files/oxide-burn-mocks-2026-12-26/
  01-burn-ranges.png, 02-identity-mocks.png (real ESR Xvfb).
  Reproduce: .linux-test/capture-burn-mocks.sh.
- Tests: burn-ranges-mocks 6/6 new; all suites pass; node --check OK;
  17 unsigned XPIs rebuilt.

## Data & Transfer .oxide export/import (2026-12-26)
Native Settings gained a **Data & Transfer** category (sidebar,
between General and Reset). Existing sync-slice encrypted
export/import (`.oxide-sync.json`, no preview/snapshot) is now
backed by transfer handlers in `sync/background.js` +
`sync/sync-core.js` (same PBKDF2-SHA256 600k -> AES-256-GCM;
envelope gains `oxideTransfer:1`, file `oxide-transfer-<date>.oxide`;
old sync files still import, KDF iterations bounded 100k-2M):
- **Preview before export and before import**: counts, sample
  bookmark titles, duplicates already here (import), settings
  keys, vault included/not, never-included list. Download/Restore
  refuse until previewed; export passphrase entered twice.
- **History opt-in, default off** both ways; **vault opt-in,
  default off** — vault travels ONLY as its own encrypted record
  (strict allowlist validation in `cleanVaultRecord`; a record
  carrying plaintext items/extra fields is dropped whole), restore
  still needs that vault's master password. Tor bridges/settings,
  sync pairing keys and vault plaintext have no payload field —
  `sanitizePayload` allowlist strips them (unit-tested).
- **Snapshot/rollback**: before restore, an encrypted snapshot
  (import passphrase) is stored; after apply it records exactly
  the added bookmark/history URLs + previous settings (+ previous
  vault encrypted record if replacing). Roll back removes those,
  restores settings, clears snapshot; discard button too. Partial
  apply failure rolls back what landed. Vault rollback note is
  honest: previous record is in the snapshot, re-restore needs its
  master password (not auto-applied).
- **Import from other browsers, preview + merge**: detected
  Chromium (Chrome/Edge/Brave/Opera/Vivaldi) bookmarks, Firefox
  settings/history; history opt-in reads a COPY of Chromium
  `History`/Firefox `places.sqlite` (Sqlite.sys.mjs), merges
  deduped; settings preview homepage/bookmarks-bar/search-engine,
  applies homepage + bookmarks bar only (search engine preview
  only, never silently set). Firefox bookmarks still via HTML
  export (stated in preview). `.oxide` file can be chosen or
  dropped onto the section.
- Screenshots (real compiled ESR, Xvfb, seeded bookmarks, sync XPI
  rebuilt from source into test profile only; both inspected):
  `your_files/oxide-data-transfer-2026-12-26/01-export-preview.png`
  (2 bookmarks, history off, vault off, never-included line) and
  `02-import-preview.png` (dropped .oxide from "Qasim Phone",
  2 duplicates skipped, snapshot + browser-import sections).
  Driver: `.linux-test/data-transfer-driver.js`.
- Tests: `tests/data-transfer.test.js` 16/16 (core hygiene,
  envelope, mocked-background export/preview/import/snapshot/
  rollback, native wiring, browser parsers); sidebar-groups
  updated for the new category 11/11; nav-restructure 17/17,
  burn-sync-parity 22/22, sync-transport pass. Limits: browser
  history/settings import and vault restore not live-verified in
  ESR (unit + preview paths only); dist/ XPIs not rebuilt in this
  task (parallel agents), no publish/push/sign/compile.

## Encryption at rest + Data & Transfer (2026-12-26)
encrypted-store 10/10, library-encrypted-wiring 5/5, data-transfer 16/16. 17 unsigned XPIs rebuilt. Places/profile plaintext limit + branded design: docs/ENCRYPTION-AT-REST.md; audit: docs/ENCRYPTION-AUDIT-DRAFT.md.

## History clear popup: presets + calendar (2026-12-26)
- Clear browsing history now opens a popup asking how much to
  clear: presets Last hour / Last 24 hours (default) / Last
  7 days / Last 21 days / All time + Monday-start calendar
  (prev/next month, future days disabled). Click start day,
  then end day (highlighted range); one day = that day through
  now. Live summary line states the chosen range. Warning +
  OK/Cancel; OK clears ONLY the chosen range via Sanitizer
  history timespan (All time = ignoreTimespan); bookmarks,
  downloads, passwords kept.
- Core: HISTORY_CLEAR_PRESETS, historyClearRangeUs/Label,
  calendarMonth in oxide-native.js.
- Harness (real ESR Xvfb, inspected): your_files/
  oxide-history-clear-2026-12-26/ 01 popup calendar+presets,
  02 preset 7 days, 03 calendar range Dec 20–26 selected
  (selDays=2, inRange=5, hints verified). Reproduce:
  .linux-test/capture-history-clear.sh.
- Tests: history-clear-popup 10/10 new, nav-restructure
  expectation updated 17/17; ALL suites pass; node --check OK;
  17 unsigned XPIs rebuilt. No publish/push/sign/compile.

## Burn screenshot overlay fix (2026-12-26)
- 01-burn-ranges.png was broken: Firefox/Spaces sidebar_action
  panel covered the Burn internal page (blank). Fix in
  oxide-native.js: closeBrowserSidebar() on openPanel/
  mountOxidePage/sync visibility (SidebarController.hide +
  sidebar-box/splitter fallback), and positionOxideRoot now
  positions over #appcontent (tab content) not #browser
  (which includes the sidebar).
- Recaptured clean via .linux-test/capture-burn-mocks.sh,
  inspected: Burn page full, ranges 24h/7/14/21d/Everything,
  14d active, oxide://burn, no Spaces overlay.
- Tests: burn-ranges-mocks 7/7 (new overlay check),
  full-window 27/27, all suites pass, node --check OK.

## Vault TOTP (2026-12-26, Qasim)
Per-login TOTP: secret/otpauth:// paste in vault popup add/edit, sealed
AES-256-GCM with items immediately, shown once at paste then never —
public view carries hasTotp only, background returns code+countdown
only. Copy code (clipboard clear 30s), Remove TOTP. RFC 6238 vectors
SHA-1/256/512 pass (tests/vault-totp.test.js 15/15). Sync exception:
passwords never sync, TOTP syncs inside AES-256-GCM encrypted payload
only (sanitize allowlist, toggle default on). Screenshot inspected:
your_files/oxide-vault-totp-2026-12-26/01-vault-totp-code.png
(code + countdown, no secret visible). Android source mirror in
vault_store/vault_screen + lib/services/totp.dart, test/totp_test.dart
written (no Dart toolchain here, run owed, no APK).

## Internal-page tab favicon (2026-12-26, Qasim)
Burn/settings internal tabs showed a plain dashed-C lookalike.
Root cause: mountOxidePage setIcon used an inline dashed circle
instead of the real logo. Fix: OxideCore.OXIDE_LOGO_SVG (exact
two-arc paths/colours of home/oxide-logo.svg) +
oxideFaviconUri(); every gBrowser.setIcon call (internal pages +
branded error pages) uses it. tests/internal-favicon.test.js 6/6,
all suites pass. Real ESR Xvfb proof, driver read tab image attr
(twoArc true for Burn + Settings), screenshots inspected incl.
tabs zoom: your_files/oxide-internal-favicon-2026-12-26/

## Shield mock custom options (2026-12-26, Qasim: 150+ locations + custom everywhere)
235 top world cities searchable picker (name/country/timezone, coordinates,
"Match timezone & language to city" toggle default on, jitter to ±25 km);
all IANA timezones (419 via Intl) and 52 languages searchable pickers;
17 screen resolutions, 16 GPUs, 10 PC profiles, RAM 2–64 GB, CPU 2–32,
pixel ratio to 3×, noise off/low/medium/high, UA Firefox/Chrome/Edge/Safari
(platform-aware), 5 font sets, 4 camera/mic profiles, 5 speech-voice sets,
battery hidden/100/87/64/42/25%, touch points. All wired through
identityCustomValues -> identity storage -> identity/content.js mocks
(font/media/voice/battery/touch/UA actually consumed). Never IP/cookies/
network/mouse. Tests: new mock-custom-options 8/8, all suites pass,
17 unsigned XPIs rebuilt. Real ESR Xvfb harness: search "dub" ->
Dubai/Dublin/Abu Dhabi/Sharjah, picking Dubai set place/lat 25.2048/
tz Asia/Dubai/lang ar-AE. Screenshot inspected:
your_files/oxide-mock-custom-2026-12-26/01-location-picker.png

## TOTP website autofill + every-sidebar capture (2026-12-26)

- Desktop: `vault/otp-detect.js` detects one-time-code / otp / 2fa /
  verification-code fields and split-digit boxes; content script shows
  "Oxide 2FA code" pill only when a matching vault login has TOTP
  (or vault locked), Fill code tap -> background `content:totpFill`
  (unlock + origin + non-private gates) returns only code+countdown,
  secret never reaches page, never submits. `tests/totp-autofill.test.js`
  23/23; all suites pass; 17 XPIs rebuilt. Harness screenshot
  `your_files/oxide-totp-autofill-2026-12-26/01-totp-prompt.png`
  (real ESR, localhost verify page, pill visible; panel click not
  captured — closed shadow DOM).
- Android source (no APK): logins.js detector -> otpField event ->
  Dart offer sheet (unlock + tap, countdown toast) -> fillTotp
  origin-bound through background/Kotlin; secret never sent,
  code stripped page->app. `test/totp_autofill_test.dart` written,
  not run (no Dart toolchain in sandbox); Kotlin uncompiled.
- Every sidebar category captured in order (22) to
  `your_files/oxide-all-sidebar-2026-12-26/`; inspection found and
  fixed "Restore from a file"/"Import from other browsers" leaking
  into every Settings category (sub-headings now belong to the
  category above them).

## 2026-12-26 appearance/general/search/downloads/home/shield batch
- Sidebar order Appearance/Home/Search/Autofill/On startup/Performance; Languages+Default inside General (standalone rows removed); Appearance theme/accent/font/density/tab shape/sidebar/bookmarks/toolbar/corners/glass/animations/icons.
- Home: 9 exact Android wallpapers (Ember Hills default) picker + custom, shortcuts rows/size, greeting, clock format, dim/blur, layout, widgets.
- General redesigned (duplicate feature index removed), handlers PDF/mailto/tel/magnet.
- Extensions: no Built into Oxide section, Developer mode gates Install, per-extension Manage details page.
- Sync: Wi-Fi QR (chunked parts, scan image), NAS/self-hosted encrypted blob server (docs/SYNC-SERVER.md), manual code.
- System/Performance/Accessibility/Search/Downloads expanded (Android engine list, private/Tor engines, bangs, custom engine; Tor download fail-closed, segments, EXIF strip, optional VirusTotal key with warning).
- Shield filter lists: EasyList/EasyPrivacy/Brave first-party auto-update daily in shield engine (adblock-rust compatible; native adblock-rust in branded fork). Encrypted DNS: all 12 Android providers + custom (already present, verified).
- All unit suites pass; 17 unsigned XPIs rebuilt. Screenshots inspected: your_files/oxide-appearance-general-2026-12-26/

- 2026-12-26 Sync: "Sync with Oxide server" top option, disabled Coming soon (server not set up), above Wi-Fi/NAS/manual. tests/sync-oxide-server.test.js 3/3. Screenshot your_files/oxide-sync-server-2026-12-26/01-sync-oxide-server.png
- 2026-12-26 Extensions icon/Manage: exact Lucide puzzle path (sidebar, Get extensions, card/empty/details), .btn icon spacing; per-extension Manage details Chrome-style (back, icon/name/description/version/ID, Enabled, Site access, Private, file URLs, permissions, Extension options/Homepage/Remove extension); fixed duplicate list rendering (render-token guard). Sample extension ESR screenshots your_files/oxide-extensions-icon-2026-12-26/ inspected. tests/extensions-icon 7/7, vault-popup-extensions-tabs 19/19, 17 XPIs rebuilt.
- 2026-12-26 Focused URL bar: internal pages read oxide://<name> even while focused (Firefox raw about:blank?oxide=<name> focus-fill rewritten in oxide.cfg + oxide-native.js, re-selected; user-typed text never fought; display layer, real oxide: protocol in branded fork). tests/urlbar-focused-oxide.test.js 9/9, all suites pass. ESR harness focused proof value=oxide://sync sel 0-12 spec=about:blank?oxide=sync, screenshot your_files/oxide-urlbar-focused-2026-12-26/01-sync-urlbar-focused.png inspected.
- 2026-12-26 oxide:// all pages: every internal surface + every
  Settings category as oxide://settings/<category> verified
  focused+unfocused in real ESR harness, 27/27 (shield, history,
  bookmarks, downloads, library, burn, passwords, sync, tabs,
  extensions, about, site-controls, private, home + 13 settings
  categories appearance/home/search/autofill/startup/performance/
  downloads-settings/accessibility/translate/system/general/
  data-transfer/reset). Fixes: Settings categories previously all
  read plain oxide://settings (now path in both native + cfg
  display layers, typed oxide://settings/<cat> resolves,
  languages/default -> general); Site controls read oxide://site
  which typed Enter could not resolve (now oxide://site-controls);
  blank tab read oxide://blank (mapping removed). Contact sheet
  inspected: your_files/oxide-url-all-pages-2026-12-26/
  01-contact-sheet.png + RESULTS.md. tests/oxide-url-all-pages
  54/54, all suites pass, 17 unsigned XPIs rebuilt. Harness noise:
  "Not Secure" chip/sandbox banner; real oxide: protocol in
  branded fork (display layer).

## Light / Dark / Obsidian themes (2026-12-26)
- Appearance Theme: Light, Dark, Obsidian (pitch black #000 OLED), System (follows OS, live change listener).
- Light complete: toolbar/tabs/url/bookmarks, main+context+stock menus, urlbar suggestions, settings all components, Shield/site/menu/cert/toast/vault/warn popups, vertical tabs/split, Home frosted-white glass, error pages; accent text darkened for AA contrast; stock in-content dark-mode follows theme.
- Obsidian: true black backgrounds, #0A0A0B cards/menus, Home black glass.
- Tests: tests/light-mode.test.js 11/11; all suites pass; 17 unsigned XPIs rebuilt.
- Screenshots inspected (real ESR): ~/workspace/your_files/oxide-light-mode-2026-12-26/ (01 light settings, 02 light home+menu, 03 dark, 04 obsidian, 05 obsidian home+menu). Harness noise: sandbox banner, Not Secure chip.

## Native onboarding redesign — 8 steps (2026-12-26)
- `build/autoconfig/oxide-onboarding.js` expanded 4 -> 8 steps, still a
  chrome overlay (no tab/URL): 1 Welcome (logo, no account, no AI),
  2 Theme Light/Dark/Obsidian preview cards + System row (live:
  `oxide.appearance.theme` + overlay restyle + native chrome apply),
  3 Shield Standard/Safer/Safest (`oxide.security.level` + exact
  `OxideCore.securityLevelPrefs` map replicated, test-pinned identical,
  + Shield engine prefs), 4 Search Android list (DuckDuckGo default,
  Startpage, Qwant, Mojeek, Ecosia, Google, Kagi, SearXNG, Wikipedia;
  no Brave/AI; `oxide.search.engine` + `oxide.search.default` +
  search-service default when installed), 5 Import
  Chrome/Edge/Firefox/Brave/Opera/Vivaldi/Safari + HTML file + Skip
  (`oxide.onboarding.importChoice` only — nothing imported in setup;
  Finish opens Settings > Data & Transfer for the real import),
  6 Sync Same Wi-Fi / NAS-self-hosted / Manual code-file / Oxide server
  Coming soon (disabled) / Not now (`oxide.onboarding.syncChoice`),
  7 Default browser (ShellService `setDefaultBrowser`, honest status),
  8 Finish summary + pineapple signature, Get started -> Home.
- Left rail step list on wide windows (hidden <880px), progress bar +
  "Step N of 8" label, Back/Skip (per step) + Skip setup, Enter =
  Continue, Esc = skip step, arrows, focus-visible, flat rows,
  Lucide icons, GoogleSansFlex, ember.
- Found in harness: `Services.search` is undefined in AutoConfig scope
  on ESR 153; onboarding now imports
  `moz-src:///toolkit/components/search/SearchService.sys.mjs`
  (visible engines in harness: DuckDuckGo, Wikipedia (en); default set
  to DuckDuckGo for real). Note: oxide-native.js Settings search code
  still uses `Services.search` — same fix likely needed there.
- Tests: `tests/onboarding.test.js` 17/17; all 40 suites pass;
  `node --check` clean; 17 unsigned XPIs rebuilt.
- Screenshots (real ESR Xvfb, driver exercised live theme
  light/obsidian/dark, shield safer/standard, search qwant/duckduckgo,
  import chrome/skip, sync wifi/not-now, then Get started; final prefs
  done=true theme=dark level=standard engine=DuckDuckGo
  importChoice=skip syncChoice=not-now, overlay gone):
  `~/workspace/your_files/oxide-onboarding-2026-12-26/01-welcome.png`
  .. `08-finish.png`, all inspected (fixed heading focus outline,
  unequal Shield cards, Recommended chip overlap, signature below fold).
  Harness: `.linux-test/capture-onboarding.sh` +
  `.linux-test/onboarding-driver.js` (copies oxide-onboarding.js beside
  the binary, as oxide.cfg loads it from GreD).
- Honest limits: import/sync choices are stored only (real import in
  Data & Transfer, pairing in Settings > Sync); engines not installed
  in the browser keep the current address-bar default until added;
  Make-default not clicked in harness (would touch the host default);
  Safest disables JavaScript globally until switched back.

## Onboarding Oxide logo (2026-12-26, Qasim)
- Default-browser row, Oxide-server sync row and Finish default row now
  use the real two-arc Oxide logo (no compass/cloud Lucide icon, no tile);
  rail header already used it. tests/onboarding.test.js 18/18.
- Screenshots inspected (real ESR): your_files/oxide-onboarding-logo-2026-12-26/
  06-sync.png, 07-default-browser.png, 08-finish.png.

## Search-engine logos (2026-12-26, Qasim)
- Onboarding Search step + Settings Search (Android-list, Private,
  Tor pickers and Default-engine row) show each engine's logo:
  DuckDuckGo, Startpage, Qwant, Mojeek, Ecosia, Google, Kagi,
  SearXNG, Wikipedia; DDG Onion = DDG logo + purple onion badge.
  Bundled inline-SVG brand marks (OxideCore.ENGINE_LOGOS in
  oxide-native.js, exact replica in oxide-onboarding.js), no
  network fetch ever. Settings pickers are logo list buttons (a
  native <select> cannot show images).
- tests/search-engine-logos.test.js 7/7 (maps identical, no URLs);
  all suites pass. Real ESR harness: onboarding logos=9,
  settings pickerLogos=28. Screenshots inspected:
  your_files/oxide-engine-logos-2026-12-26/
  01-onboarding-search-logos.png, 02-settings-search-logos.png
  (harness .linux-test/capture-engine-logos.sh). Fixed missing
  svg xmlns (Settings XHTML dropped logos without it).

## Onboarding OS auto-theme + Light mode (2026-12-26)
- Qasim: onboarding in Light mode; Light/Dark/Obsidian automatically
  selected according to OS theming. Now: with no stored
  `oxide.appearance.theme`, onboarding preselects Light on a light OS
  / Dark on a dark OS (`prefers-color-scheme`, same signal as System;
  Obsidian manual-only, OS has no pitch-black signal), lead text says
  "Light/Dark is selected to match your computer", live OS changes
  update the preselection until the user taps a theme, and the auto
  choice is stored only on Finish/Skip-setup (interrupted setup
  re-detects). A stored theme is never overridden.
- Native: `storedTheme()` — no stored choice resolves like System in
  chrome/Home/Settings (was hard Dark default). Probe proved
  `ui.systemUsesDarkTheme` overrides matchMedia live, so it is now
  forced only for explicit Light/Dark/Obsidian and cleared for
  System/no-choice (previously the first resolved value froze the OS
  signal). Stock `browser.theme.content/toolbar-theme` follows the
  resolved theme (profile/user.js pin changed dark -> system).
- Light onboarding contrast: ember text/icons darkened
  (`--ember-text:#C2410C` on white), faint/muted darkened; Finish
  summary theme icon now matches the chosen theme.
- Harness (real ESR Xvfb, `.linux-test/capture-onboarding-light.sh`
  + `onboarding-light-driver.js`, display :197): light OS + no stored
  theme -> dataset/chrome light, Light card selected, all 8 steps,
  final prefs done=true theme=light stored on Finish; dark OS
  (GTK_THEME=Adwaita:dark) + no stored theme -> Dark selected;
  stored Obsidian -> Obsidian selected, non-auto lead. Screenshots
  inspected one by one (no overlap/crop/contrast issues):
  `your_files/oxide-onboarding-light-2026-12-26/` 01-08 *-light.png
  + 01/02 *-dark.png + 01/02 *-obsidian.png.
- Tests: onboarding 26/26, light-mode 11/11, all 41 suites pass,
  node --check clean. Honest limit: live OS flip mid-setup is
  listener code + probe-proven matchMedia change events; the harness
  cannot flip GTK theme mid-run, so that exact path is not
  screenshot-proven. Existing users with no stored theme now follow
  the OS instead of hard Dark.

## Search-engine original logos (2026-12-26, Qasim correction)
- Drawn SVG brand marks replaced with original official favicon/logo
  files downloaded from each engine's own site/CDN (DDG 256, Startpage
  192, Qwant 196, Ecosia 192, Google G 128, Kagi apple-touch 180,
  SearXNG official repo favicon 261, Wikipedia apple-touch 160;
  Mojeek.com returned empty replies to this host, so official Mojeek
  Limited publisher artwork 512 via App Store). Originals +
  SOURCES.md in build/autoconfig/engine-logos/; bundled as local
  data URIs (<=96px) in oxide-native.js + oxide-onboarding.js,
  no runtime fetch. DDG Onion badge kept.
- tests/search-engine-logos.test.js 8/8; all 41 suites pass;
  17 unsigned XPIs rebuilt. Real ESR: onboarding logos=9,
  settings pickerLogos=28. Screenshots inspected, all 9 crisp:
  your_files/oxide-engine-original-logos-2026-12-26/
  01-onboarding-search-logos.png, 02-settings-search-logos.png.

## Browser logos original official (2026-12-26, Qasim)
- Drawn inline-SVG browser marks replaced with original official icon
  files downloaded from each browser's own site/CDN: Chrome
  (google.com chrome-logo.svg), Edge (edgestatic.azureedge.net
  favicon.png 96px), Firefox (firefox.com favicon.ico 48px), Brave
  (brave.com brave-logo-sans-text.svg), Opera (operacdn.com
  android-chrome-256), Vivaldi (vivaldi.com favicon.ico 256px),
  Safari (apple.com privacy_icon_safari 74px). Originals + source
  table: build/autoconfig/browser-logos/ + SOURCES.md. Bundled
  locally as data URIs in oxide-native.js + oxide-onboarding.js
  (identical maps, PNGs resized <=96px only, artwork unaltered),
  no runtime network fetch. Used in onboarding Import + Bookmarks/
  Data & Transfer import rows.
- Browser-logo check in tests/onboarding.test.js passes,
  node --check clean. Real ESR
  harness (.linux-test/capture-browser-logos-official.sh) all 8
  steps, screenshot inspected: your_files/
  oxide-browser-logos-official-2026-12-26/01-import-official-logos.png
  (all 7 real logos clean, no overlap/crop).

## Plain-language Settings taglines (2026-12-26, Qasim)
- Audited every Settings/onboarding tagline, row description and note
  (3 parallel read-only audits) and removed technical/internal
  wording: Android references, engine/pref/stock/branded/fork build,
  Gecko ESR, adblock-rust/EasyList/uBlock, Bergamot, WebRTC, DNS-over-
  HTTPS, JIT/WebAssembly/WebGL, fail-closed, fetch-on-tap, encrypted
  blobs, telemetry, PBKDF2/AES in copy, snapshot/rollback/passphrase,
  profile/HTML import, NAS/Docker/docs path, WHOIS/DNSSEC, signed
  manifest, unsigned/.xpi, raw pref names in parentheses.
- Plain replacements throughout, e.g. "Changes apply right away",
  "Remove tracking codes from links", "Video-call address privacy",
  "Private site-address lookup", "Your own home server", "Where
  passwords come from", "Download in parts", "Update type", "Who owns
  this site", "No account, nothing sent home". Standard labels kept
  (Search engine, Developer mode, master password, cookies, Tor).
- New regression test tests/plain-language-settings.test.js (74/74)
  bans the technical phrases; all 43 suites pass at time of writing,
  node --check clean on oxide-native.js + oxide-onboarding.js.
- Screenshots inspected: your_files/oxide-plain-language-2026-12-26/
  01-onboarding-welcome.png, 02-onboarding-search.png (real ESR
  harness; Settings-category grabs were blocked by the onboarding
  overlay reappearing in the harness, so no Settings screenshot is
  claimed).

## Custom SearXNG only (2026-12-26)
- Onboarding Search + Settings > Search: "Your own SearXNG" https
  instance input (validated https, credentials/query rejected or
  stripped, path prefix kept); generic custom search engine removed,
  legacy custom prefs cleared. Instance installs via
  Services.search.addUserEngine({name,url,alias}) as
  "SearXNG (host)" and becomes the default engine; Remove in Settings.
- Real ESR harness: http rejected with plain message;
  https://search.example.com/searxng/ normalized, installed, and
  SearchService default = "SearXNG (search.example.com)"; Settings
  row shows the saved instance. Screenshots inspected:
  your_files/oxide-custom-searxng-2026-12-26/ (01 invalid,
  02 onboarding valid, 03 Settings).
- tests/custom-searxng.test.js 14/14; onboarding 29/29;
  search-engine-logos 8/8; node --check clean.

## Search engines technical wiring (2026-12-26, chunk2)
- All 9 engines (DuckDuckGo, Startpage, Qwant, Mojeek, Ecosia,
  Google, Kagi, SearXNG, Wikipedia) registered by policy
  `SearchEngines.Add` in both policies.json files with URL templates,
  aliases and suggestion endpoints (8/9; Mojeek offers no suggestion
  endpoint, none invented). `Default` + `DefaultPrivate` =
  DuckDuckGo (ESR supports separate private default); Google no
  longer in Remove; Bing/Amazon/eBay/Brave/AI removed, plus
  "Wikipedia (en)" so the policy Wikipedia is not duplicated.
  `SearchSuggestEnabled` lock removed: suggestions are the user's
  Settings toggle (off by default, sets browser.search.suggest.enabled
  + browser.urlbar.suggest.searches together).
- oxide-native.js: `searchService()` imports SearchService module
  (Services.search is undefined in AutoConfig scope — Settings/guide/
  custom-SearXNG paths were broken by that). `applySearchChoice`
  writes Oxide prefs + real setDefault/setDefaultPrivate;
  `ensureAllSearchEngines` registers any missing engine via
  addUserEngine fallback; startup reconciles address bar to the
  Oxide choice; `browser-search-engine-modified` observer syncs a
  stock-Settings default change back into Oxide prefs + Home.
  Settings top select, Normal/Private/Tor pickers and Privacy Guide
  all go through applySearchChoice and repaint each other.
- Onboarding pick installs the engine if missing (SEARCH_TEMPLATES)
  and setDefaults it; Home label/placeholder/search template follow
  the chosen engine (frame-script injection + home.js fallback);
  Paste-and-search / Search-selection labels and URLs use the
  window's chosen engine (normal/private/Tor), Tor routed via
  openInTor. Private/Tor page receives private+Tor choices by
  injection; Tor default template is the DuckDuckGo .onion, opened
  only inside a Tor tab and blocked when Tor is not connected
  (honest limit: no Tor binary/connection in this harness, so live
  Tor search itself is unproven; routing + fail-closed are wired).
- Harness (real ESR Xvfb, fresh profile,
  .linux-test/capture-search-engines.sh): visible engines exactly
  the 9; default+private DuckDuckGo, separatePrivate=true,
  suggestions off. Settings Normal picker -> Qwant: Services
  default Qwant, prefs qwant, Home "Search with Qwant" + label
  Qwant (screenshot inspected). Private picker -> Mojeek:
  defaultPrivate Mojeek, normal stays Qwant. Tor picker ->
  DuckDuckGo Onion, tor URL is the .onion template; context label
  "Search Qwant for selection". Suggestions toggle flips both prefs
  on/off. Stock-path setDefault(Google) syncs back: prefs google,
  Home label/placeholder Google, URL-bar placeholder "Search with
  Google". Screenshots: your_files/oxide-search-engines-2026-12-26/
  (01 Settings DDG, 02 Home Qwant, 03 Settings Qwant/Mojeek/Onion),
  all inspected.
- tests/search-engines.test.js 24/24; all 44 suites pass;
  node --check clean; 17 XPIs rebuilt. Concurrent browser-logo
  worker edits preserved (targeted replacements, logo blocks
  untouched; no git repo in oxide-firefox).

## Shield/Burn/Passwords/Autofill audit fixes (2026-12-26)

- One source of truth: native prefs own Shield engine state; shield
  slice no longer writes browser.privacy prefs on load (applyPrivacy
  removed). Native syncs adblock/GPC/HTTPS/cookie-strip/exceptions
  into slice storage (oxide.shield.sync=ok in harness). Native Ad
  blocking toggle + Filter lists card show real list counts/update
  date/Update now; uBlock Origin stated not included.
- Policy/user.js locks removed (HttpsOnly, password manager/offer,
  card autofill, signon/formautofill/geo/prediction/download/search
  pins); both policies.json identical; safe defaults via branding
  prefs. Passwords/Autofill expose real Oxide save mode
  Ask/Always/Never, never-saved sites, auto sign-in, generate;
  provider select sends vault:setUi and locks vault on switch.
- Burn: Private close-tabs off and Tor clear nothing and say so
  (Tor never falls through to standard wipe); Private closes all
  Private windows incl. current; summary from actual toggles;
  burn-on-exit discloses range ignored; range ids unified
  native/slice/subpanel (all); Clear data passwords relabelled
  built-in only, cookies item clears site data too.
- Identity: seed/Burn identity wired into canvas/audio noise; Off
  reverts WebGL/battery/sensors/cores/letterbox; Maximum->Custom
  warns; mock city auto-enables location; PC profiles map full
  values; reload-needed copy; per-site rules surfaced natively and
  never override global Off; sync failure warns, no protection claim.
- Site settings: shred clears cookies+site data on last tab only;
  Boosts + hide-element selectors stored per site and reapplied on
  navigation; shields-down scope labelled, private exception
  written, reloads; Location Allow turns geo on; site-settings page
  states normal-window scope (Private/Spaces separate); Cookies &
  site data clears both.
- Safety Check: passwords via vault bridge counts only (locked/no
  vault/other provider = honestly not checked), Tor row excluded
  until it ships, sync uses real pairing status, filter row real.
- Vault: fill/save/TOTP/generate exclude Tor-marked tabs; auto-lock
  tick read-only (lock(true) keeps pending save); export requires
  unlock; import requires replace confirmation; Bitwarden server
  validated/checked honestly; Bitwarden TOTP code returned, secret
  never leaves background; pending save extended on unlock.
- Tracking toggle sets pbmode too; cookie behavior 5 labelled
  "Block tracker cookies, keep others separate by site"; bool/int/
  string reads use real engine defaults, not optimistic fallbacks.
- Tests: new tests/shield-burn-passwords-audit.test.js 21/21; all
  46 suites pass; node --check clean on edited files; both
  policies.json parse + identical. Harness (stock ESR Xvfb, slices
  repacked into test profile only): Shield/Passwords/Burn render,
  oxide.shield.sync=ok, Safety Check honest (passwords not checked
  - no vault, starter list only, sync unpaired), password save
  controls render. Screenshots inspected:
  your_files/oxide-shield-audit-2026-12-26/ 01 Shield, 02 Passwords,
  03 Burn. Limits: Tor not live, uBO not bundled, site-settings
  named-host page is normal-window scope only.

## Appearance/Home/Search/Startup/Performance/Downloads/Accessibility audit fixes (2026-12-26)

Editor only: no publish, push, sign or compile. Slices repacked into
the harness test profile only; dist/ XPIs are stale until next build.
Policies still identical (cmp clean); previous Shield/Burn/Passwords/
Autofill batch untouched except shared row helpers.

- Appearance: toolbar icon size wired (ox-icon-small/medium/large
  chrome CSS); glass subtle/strong translucent + blur on Settings
  nav/cards, sheets, menus, address-bar view (light variants too);
  corners/density/tab-shape extended to buttons, selects, inputs,
  sheets, menus, vertical tabs; animations widened to sheets/menus/
  Home and no longer hijack the reduce-motion pref (Accessibility
  Less motion still wins). Language copy honest: Home text direction
  changes now, menus after restart if the language is installed,
  Oxide pages stay in English for now.
- Home: custom-wallpaper getter fixed (presets no longer read as
  "Custom colour"); choosing a custom image with none saved explains
  and snaps back; font size scales Home text (rem), shortcut rows
  cap real layout, shortcut size reflows tiles (no transform scale),
  clock format applies immediately, wallpaper blur has a consumer,
  Shield chip shows real on/off (harness shot 07: "Shield off"),
  Now Playing widget built (real playing/muted tab title+host,
  never Private/Tor/internal, display only), shortcuts single
  native source (oxide.home.shortcuts + Settings editor with
  up/down/remove/add/reset; slice storage ignored once native prefs
  arrive), Home search engine native-wins. Harness found native
  New Tab opened stock about:home (stock start page): new Home tabs
  now open the bundled Home page (oxideHomeUrl); injection also
  matches about:home/about:newtab with retries.
- Search: suggestions/open-in-new-tab pins verified absent;
  "Open searches in a new tab" writes browser.search.openintab;
  bangs implemented (!w !yt !gh !ddg !g !maps !so !mdn !npm !r) in
  address bar and Home, gated by the toggle; Tor-tab searches route
  to the Tor engine choice and, Tor not being connected, are
  blocked with a plain toast, never sent over the normal
  connection; private engine never falls through to the normal
  default; custom SearXNG re-points Private, removal re-applies
  DuckDuckGo to normal/Private and DuckDuckGo Onion to Tor, picker
  labels show the SearXNG host; duplicate pickers repaint together.
- Startup: turning Restore off returns to the previous blank/
  startup-pages choice; vertical tabs + bookmarks bar rows moved
  out of the Startup card (Appearance is canonical).
- Performance: preload/DNS/speculative toggles persist (pins gone),
  predictor toggle added; cache size divides by 1024 and Automatic
  clears the stored size; energy saver wired (animations still,
  inactive tabs sleep sooner, user choices not rewritten; battery
  mode reads charging state); sleep "Never" engine clock is huge,
  not 10 minutes; three sleep systems unified - native
  oxide.sleep wins and syncs tabs/spaces slices, spaces 30-minute
  default-on bug fixed to off, slice sleep controls disabled with
  a pointer to Settings > Performance.
- Downloads: ask-where/location unlocked and verified, ask-where
  syncs to the downloads slice; Tor downloads, download-in-parts,
  photo-location removal and VirusTotal are honest "Not available
  yet" rows (no toggles); the stored VirusTotal key pref and other
  fake prefs are cleared on render and no key is collected; slice
  ask-where/PDF/remember-position/ask-before-open pref-only
  toggles removed; duplicate PDF rows deduped (Downloads settings
  canonical). Honest limit: downloads from a Tor tab are not
  blocked yet - the row says so.
- Accessibility: document-fonts int pref; Reader text size
  dispatched to the reader slice; tab-through writes
  accessibility.tabfocus; captions enable site-provided caption/
  subtitle tracks and size them (::cue), nothing sent anywhere;
  minimum/default font write all script groups; high-contrast and
  warn-close labels honest; duplicate larger-text/underline/
  warn-close/find-as-you-type/graphics-chip/share/Now Playing rows
  deduped; selectRow/toggleRow re-read after set and locked prefs
  (prefIsLocked) disable with a plain explanation, so locked
  controls no longer show a fake choice.
- Legacy settings slice: shadow controls (startup, font size,
  wallpaper, clock, ask-where, shortcuts, language, accent, search
  engine) disabled/replaced with "Changed in Oxide Settings";
  groups panel hardcoded sleep/groups toggles removed; extensions
  list hides Oxide slices so they cannot be disabled there; tools
  pref-only PDF toggle removed and always-true toggle bugs fixed;
  sync "both ways" gated on SAS confirmation. Slice backgrounds
  keep only real consumers.
- Also fixed: broken comment in profile/user.js (a stray */ ended
  the comment early and broke pref parsing).

Tests: new tests/appearance-home-search-audit.test.js 44/44
(pure helpers + wiring + dedupe counts); four stale assertions
updated to the new honest behavior (batch-a, batch-c x2,
downloads-system-settings). All 47 suites pass. node --check clean
on every edited JS file including profile/user.js.

Harness: real ESR under Xvfb, screenshots inspected one by one in
your_files/oxide-appearance-audit-2026-12-26/ (01 Appearance,
02 Home settings, 03 Search, 04 Performance, 05 Downloads,
06 Accessibility, 07 Home with Shield off). No overlap/cropping
found; sandbox-disabled banner and stock defaults (search
suggestions on) are harness noise - branding defaults ship off.
Limits: Tor not live (searches blocked, downloads not blocked);
segments/EXIF/VirusTotal unavailable; captions only where the
site provides tracks; Now Playing display-only; language packs
need restart and Oxide pages stay English for now; energy-saver
battery state unknown until the battery reading resolves.

## Remaining audit batch — Translate&PDF/System/General/Data/Reset/About + Sync/Tabs&Spaces/Extensions (2026-12-26)

Editor only: no publish, push, sign or compile. dist/ XPIs are
stale until the next approved build; the harness repacks slices
into its test profile only. Both policies.json files verified
identical (cmp). Plain language in user-facing copy.

Translate & PDF:
- user.js pins removed (translate engine/Google/offline, PDF
  scripting, load-bookmarks-in-tabs, check-default-browser);
  defaults live in branding prefs, so Settings choices survive
  restart. Offline popup default + enterprise roots default on
  in branding.
- Translate-selection gated by Google toggle and Private/Tor;
  offline-off respected in the Bergamot path (never re-enabled
  behind the user's back); translate sheet note reflects the
  real toggle state.
- Always-translate reworked honestly as a source-language picker
  (offline) plus a "Translate into" target picker.
- PDF zoom values normalized to viewer-accepted values
  (auto/page-fit/page-width/page-actual/percent).
- Now Playing gated in PageActions + context menu (off hides it;
  Tor/.onion tabs excluded); Screenshot hidden from menus when
  screenshot tools are off; no Alt+Shift+P claim remains.

System:
- Proxy: Automatic mode has a PAC URL field (validated
  http/https); type 4 shown as auto-detect, distinct from system
  (5); manual fields contextual; pasted scheme/path/userinfo
  stripped from host; real SOCKS (v5, remote DNS) or HTTP/SSL;
  bypass list is free text, custom entries preserved exactly.
- HTTPS-only duplicate removed from System; Oxide Shield is the
  single canonical switch, with a pointer note.
- Updates: canonical oxide.update.channel / oxide.update.enabled
  (old oxide.updates.* migrated once and cleared); Beta channel
  may take prereleases, Stable never; drafts always skipped.
- Crash reports: local-only record (off by default), viewer with
  last entries + clear; nothing is ever sent. Background
  keep-running row visually disabled and honest ("Not available
  yet. Oxide closes fully when its last window closes").
- Graphics rows verified distinct prefs (pages vs video),
  relabelled; no duplicate same-pref row.

General:
- Preferred website language preserves the existing fallback
  list; spell-check dictionary picker when dictionaries exist,
  honest "nothing to pick" row when none are installed.
- Smooth scrolling vs reduce motion: single owner, repainted;
  reduce-motion on forces smooth off, off does not force it back.
- Keep-sidebar-open applies immediately to the live panel.
- Check-default-browser off by default, pin removed.
- Email/phone/torrent link handlers wired to real
  network.protocol-handler prefs (ask/system/ignore per scheme);
  ask-before-external-apps writes per-scheme warn prefs.

Data & Transfer:
- Tor tabs excluded from collect/export/sync by container store,
  private flag and .onion (sanitize also drops .onion).
- Caps and bookmark-folder flattening disclosed in plain
  language in previews (10,000 bookmarks / 5,000 history / 200
  tabs).
- Export downloads the exact previewed snapshot (10-minute
  in-memory cache; expired preview must be re-previewed).
- Rollback closes tabs the restore opened and can restore the
  previous vault record with its master password; otherwise it
  says exactly what remains.
- Browser import: 2,000-new-bookmark cap disclosed in note,
  preview and result counts; imported homepage also sets startup
  to show it; history keeps original visit dates (Places insert
  and sync visitTime).

Reset:
- Missing engine prefixes added (proxy, graphics, roots,
  HTTPS-only, accept-languages, spellcheck, warn-on-close,
  smooth/reduce-motion, bookmarks-in-tabs, protocol handlers,
  downloads/search/cookies/TRR/autoplay/WebRTC/fonts/reader/
  autofill/geo/cache/sessionstore and more). Settings re-renders
  after reset so controls show real values. Copy discloses kept
  data: bookmarks, history, passwords, synced devices,
  extensions and each feature's own saved data.

About / updates:
- No fake 0.1.0: About shows the baked Oxide version, or
  "engine <appinfo version> (no Oxide version set yet)".
- No update public key is available in this tree, so updates are
  honestly not connected: no network check runs, auto-check
  stays off and disabled in System and About, check button
  disabled with plain copy. apply-branding.sh bakes
  OXIDE_DESKTOP_VERSION (validated X.Y.Z) and optional
  OXIDE_UPDATE_PUBLIC_KEY at release-build time, failing loudly
  if the rewrite fails; unset means About shows the engine
  version and updates stay not connected.

Sync:
- Enabled gate in the sync background handle: off means pairing,
  manual code/file, NAS and incoming apply/collect are refused;
  transport collect/apply re-check at sync time. Native toggle
  mirrors into the background; Leave sync turns Sync off and
  clears the pairing label. Menu/Privacy Guide/Safety Check use
  the real pairing label cache, refreshed from sync status.
- Native manual sync-file export/import buttons added.
- QR copy contradiction fixed (chunked QR parts are real);
  camera scanning removed honestly — BarcodeDetector is absent
  in this ESR (harness-probed undefined), paste is the route.
- SAS/Sync-now disabled state survives button re-enable.
- "Open tabs received from other devices" choice passed to
  pair/manual/NAS/file imports.
- Settings sync collects real Shield/appearance/Home choices,
  Space names/colours, Home shortcuts, reading list, Shield
  exceptions and the Send-to-Device queue (context-menu "Send
  to device", delivered as background tabs at sync); all
  allowlisted and capped in sync-core, applied natively on
  claim. Send-to-device/shortcuts/reading/shield toggles are
  real now, not pref-only.
- TOTP sync: visible toggle, default off; secrets fetched from
  the unlocked vault only for that operation, held in memory
  only, claimed back into the vault on receipt; never in
  reports or storage. Passwords still never sync.
- NAS address persists on change; server password labelled
  not saved. Device name saves debounced on input.
- Legacy sync page and settings-subpanel Sync are retired
  pointers to native Sync; the background engine stays.
  Extensions shadow panel verified: Oxide slices filtered out,
  real management toggles only.

Tabs & Spaces:
- Vertical tabs: drag the right edge to resize (180–360px,
  persisted), arrow-key resize on the grip.
- Restore-previous verified already fixed (startupAfterRestoreOff
  + setRestore(false) return to the prior choice).
- Spaces native create/rename/recolour/delete via
  ContextualIdentityService (positional update signature
  harness-verified); Personal main space and Tor protected;
  delete warns and closes that Space's tabs; merged Personal
  count covers default + built-in container; row action labelled
  "New tab in <Space>".
- Grouped tabs can be ticked in the new-group picker and move
  (ungrouped from their old group first).
- Sleep unified verified: Settings > Performance is canonical;
  duplicate auto-sleep timer removed from the spaces slice.

Extensions:
- Fake site-access/private/file prefs removed. Private binds to
  a.privateBrowsingAllowed; optional permissions and optional
  site/file origins are real grant/revoke toggles via
  ExtensionPermissions (module harness-verified present);
  extensions with no optional permissions say so plainly.
- Enabled toggle awaits and repaints from the real state
  (toggleRow now awaits async setters everywhere).
- Install-from-file has a Cancel button + onInstallCancelled.
- "Developer mode" renamed "Install extension from file", with
  Reload on temporarily-installed extensions.
- No "Built into Oxide" section; dead builtin partition code and
  comments removed (Qasim's instruction). Get-extensions copy
  names Mozilla's Add-ons site honestly. No mayUninstall check
  anywhere.

Tests: new
tests/translate-system-general-data-sync-tabs-extensions-audit.test.js
33/33 (pure helpers + wiring + honesty counts). Stale assertions
updated to the new honest behavior in appearance-home-search-audit,
appearance-home-wallpapers, batch-b, batch-c, burn-sync-parity,
default-reset-about, downloads-system-settings,
plain-language-settings (copy fixed), privacy-guide-safety,
settings-active, vault-popup-extensions-tabs. All 49 suites pass
(48 in tests/ + sync transport). node --check clean on every
edited JS file; sh -n clean on apply-branding.sh; policies
identical.

Harness: real ESR under Xvfb, screenshots inspected one by one
in your_files/oxide-remaining-audit-2026-12-26/ (01 Translate &
PDF, 02 System with manual SOCKS proxy + custom bypass list,
03 General, 04 Data & Transfer, 06 About, 07 Sync,
08 Tabs & Spaces, 09 Extensions; Reset was inspected in the
first harness run and its file was overwritten by the timing
offset in later runs). No overlap, cropping, black
corners or cut-off items found; the "About Oxide" tooltip is the
harness mouse position, and the sandbox-disabled banner is
harness noise. Probes: proxy type/bypass and accept-languages
preserved exactly; About body reads "Version engine 153.9.0 (no
Oxide version set yet)"; ExtensionPermissions add/remove/get
present; BarcodeDetector undefined; CIS create/rename/recolour/remove all work (update signature
is positional id/name/icon/color, harness-proven).
Limits: no update key/version baked in the harness (honest
not-connected shown); no user extension installed in the harness
profile, so optional-permission toggles are module-verified, not
exercised on a live extension; Tor not live; PDF-forms toggle
shows stock-ESR default in the harness (branding default off
ships in branded builds); two-device sync, NAS server and TOTP
vault handoff are code- and unit-verified, not live-proven.


## Final verification after 3 Settings wiring fix batches (2026-12-26)

Packaging only: no publish, push, sign or compile. dist/ XPIs
rebuilt with build-xpis.py (this supersedes the "dist/ XPIs are
stale" note in the previous section).

- All test suites pass: 56/56. JS: 52/52 files run individually
  (48 in tests/ + sync/sync-transport.test.js 7/7 +
  vault/vault-keychain.test.js 5/5 +
  private-tor/tests/tor-core.test.js 8/8 +
  build/windows/split/tests/split-updater-core.test.js).
  Python: 4/4 files (build/windows/updater/tests 8 tests OK,
  build/windows/vault-keychain/test_host.py 7 OK,
  private-tor/tests host+bundle 23 OK).
- node --check clean on all 109 JS files outside dist/ and
  .linux-test/ (including build/autoconfig/oxide-native.js,
  oxide-onboarding.js, settings/, sync/, home/, vault/);
  build/autoconfig/oxide.cfg also parses as JS; sh -n clean on
  build/apply-branding.sh.
- policies.json identical: distribution/policies.json and
  build/distribution/policies.json cmp-clean, SHA-256
  642e417e9c6317a38a4ef449866afeb492cf6813d8a2420b670d56c475183fd8.
- Fake-control spot-check clean, no leftover found, nothing
  changed: oxide.downloads.segments/stripExif/virusTotal/vtKey
  appear only as clearPref() plus plain "Not available yet"
  rows (no switch, no key field); oxide.ext.siteAccess/private/
  fileUrls absent entirely (real privateBrowsingAllowed +
  ExtensionPermissions optional-permission/site/file toggles);
  oxide.updates.* only in the one-time migration to canonical
  oxide.update.* (then cleared). Real consumers verified:
  oxide.crash.localLog (recordCrash gate + installCrashLog
  hooked at startup), oxide.performance.energySaver
  (energySaverOn: ox-energy stills animations, sleep sooner),
  oxide.search.bangs (URL-bar bangSearch + Home bangs),
  oxide.appearance.iconSize (ox-icon-small/medium/large CSS),
  oxide.home.showNowPlaying (native Home payload gated,
  private/Tor excluded, home.js renders it),
  oxide.a11y.captions/captionSize (applyCaptionsToBrowser on
  page load + toggle, site tracks only), Tab-through-links is
  the real accessibility.tabfocus engine pref (no tabAll pref
  exists anywhere).
- XPIs: 17 rebuilt unsigned in dist/, SHA256SUMS verified with
  sha256sum -c (17/17 OK); a second rebuild produced identical
  hashes (deterministic).

| XPI | Bytes | SHA-256 |
|---|---:|---|
| burn@oxide.orin.xpi | 194,571 | 4c04d19714d42a2882450191d731c72a8c21da1fff488acfd59a379894e46f89 |
| downloads@oxide.orin.xpi | 194,145 | 9769fcecdbdf99e9691a14cba919622b10443adef583e548623ec0465d72a885 |
| home@oxide.orin.xpi | 1,780,662 | c870cb0277f62157944813408def4c5bb7c2b0e00006c4019c3c77333ccc5f47 |
| identity@oxide.orin.xpi | 204,127 | 00648e7ce51a39f76d26d3a408702c6203756ef095f1fc049982a1920001ed37 |
| library@oxide.orin.xpi | 217,976 | 6cd1d12d533c7c34546e03c045461ce42c596ab531eca893342a2cfc2633561e |
| onboarding@oxide.orin.xpi | 194,007 | 94f3836d3298c2ea185b9536c0856dd4bc4697c2ee85efce3131f335bdd2598f |
| private-tor@oxide.orin.xpi | 298,177 | d3e10a05d226a51a9d56e52e3904024b49edabfadc44482b0121d27c1c8b88ca |
| profiles@oxide.orin.xpi | 199,525 | cc88f50363dfcae4ae1a6bb595b1d44f155d9f675d26adfb7d77e3f2caa549fb |
| reader@oxide.orin.xpi | 200,258 | faee2ea271da2ae5f2383e46eadac7e7956f521c3b22a70f9c9574139281eba8 |
| settings@oxide.orin.xpi | 224,182 | 7e7a3741d6a2a78e4dac15f5d677036f8b253b606de39059e87809ca6f8c6991 |
| shield@oxide.orin.xpi | 294,839 | a2d1de6a2e7b72a9ec7864e92c149d6dee5ff9b4603bee1b4cad787c8f559e3c |
| site@oxide.orin.xpi | 206,391 | 051979ed34f29dc4b257eaacf156a6d5b2bad753d27be3247a3a02f1c9a4fbe2 |
| spaces@oxide.orin.xpi | 197,684 | 442c8da9ecc8ded1acee4dd73d65970439d34cffee87042862fc48fb1ad112a1 |
| sync@oxide.orin.xpi | 212,217 | 1de66690157967eaf39b873f0ba5788f38f46d4fad854c5fd4375e1c105ba92c |
| tabs@oxide.orin.xpi | 198,603 | 9e981d6f89efaa8a26e64210fcc73ea3cbe2ad90493618d91d0e57ec1ec8e3b0 |
| tools@oxide.orin.xpi | 210,181 | 2428b785ac89ae81d72cf6fec113e0abd7d963add502fa816361971a4085210c |
| vault@oxide.orin.xpi | 222,021 | d977ace3bd69d5aded880459d07ccb8ee15d755769fd2ee37dda6f31f9e7e633 |

Limits (unchanged, honest): XPIs unsigned (ESR/dev sideload
only, release Firefox refuses them); stock Firefox underneath
until the branded recompile; Tor not live (Tor searches
blocked, Tor downloads not blocked yet — said plainly in
Settings); download-in-parts / photo-location removal /
VirusTotal not available yet and shown as such; updates not
connected (no update key/version baked in this tree, check
disabled with plain copy); captions only where the site
provides tracks; Now Playing display-only; energy-saver
battery state unknown until the battery reading resolves;
optional-permission toggles module-verified, not exercised on
a live user extension; two-device sync, NAS server, TOTP
vault handoff, Windows DPAPI/Tor bundle and split are code-
and unit-verified, not live-proven on Windows; no Windows
compile, signing, publish or push in this pass.

## Home Android widgets (2026-12-26)

Missing Android Home widgets added to the desktop Home (extension
page + native feed in `oxide-native.js`), Android look/order, wide
680px column: Focus card (local timer, daily goal 1–5h, percent),
drag-rearrange sections (opt-in grips, persisted order, keyboard
arrows), Shield stats card, Jump back in (recent other open tabs),
Top Sites (browser top-sites, history-ranked fallback like Android),
opt-in Weather (typed city, Open-Meteo geocoding + forecast, hourly
chart, no location ever, fetched direct outside Tor only after
opt-in), Now Playing completed (artist, seek slider + times, media
queue, prev/next only when the engine MediaController reports
previoustrack/nexttrack, artwork tap opens the playing tab; real
tab media only, never Private/Tor — detection via soundplaying/
muted plus MediaController.isPlaying, metadata/position/duration
from a frame probe of the tab's own media session), greeting name
(Customize > Your name), shortcut paging with dots + right-click
menu (Open / new tab / Private / Tor / Edit / Remove; no Pin —
desktop shortcuts have no pin concept), and a local photo wallpaper
picker in Customize (downscaled to 1920px JPEG, stored on-device in
Home storage). Customize toggles added for Focus, Shield stats,
Jump back in, Top Sites and Drag to rearrange.

Honest data: Shield stats are the Shield slice's real cumulative
counts (requests blocked / HTTPS upgraded / tracker cookies
blocked, persisted in shield storage) — no ads-vs-trackers split,
desktop has no such source. Weather shows the compact "Weather is
off / Tap to add your city" row and `--°` pill until a city is
typed. Top Sites/Jump sections hide when there is no real data.

Proof: real ESR under Xvfb (`.linux-test/capture-home-widgets.sh`,
Marionette-driven real clicks/typing), screenshots inspected:
`your_files/oxide-home-widgets-2026-12-26/` 01 Home top (greeting
name, live Dubai weather 15° Clear evening with chart, Now Playing
with artist + seek, Focus running), 02/03 scrolled (Focus, Shield
stats with 2 real blocked tracker requests, Jump back in, Top
Sites), 04 Customize Home toggles. Toolbar/tabs visible in every
shot (striped URL bar is Marionette's remote-control indicator;
sandbox banner is the harness). Test-site tabs are local pages;
weather is live Open-Meteo (sandbox egress CA imported into the
test profile only). Top Sites shows one tile because all test pages
share one host; distinct real hosts fill up to 8.

Tests: all 50 suites pass, including new
`tests/home-widgets.test.js` (12/12). XPIs rebuilt: 17 unsigned,
home `21d49d3d…8042a`, shield `c2bd11a2…a4` (full sums in
`dist/SHA256SUMS`). Not published/pushed.

## Home clean default recapture (2026-12-26)

The home-widgets proof shots above were seeded (greeting name,
typed Dubai weather, local test tabs) to prove the widgets — not
the default. Clean default verified + recaptured with a fresh
profile and no seeding (`.linux-test/capture-home-clean.sh` +
`home-clean-driver.js`, Home tab only): greeting has no name
(`oxide.home.name` has no user value, default ""), weather off
(`--°` pill, "Weather is off / Tap to add your city"; real
Open-Meteo fetch only after the user types a city), Nothing
playing, Focus 0% / 0m, Shield stats 0/0/0, no Jump/Top Sites.
Screenshots inspected: `your_files/oxide-home-clean-2026-12-26/`
01 top, 02 scrolled. Regression: `tests/home-clean-default.test.js`
6/6, `tests/home-widgets.test.js` 12/12.

## Shield filter lists daily auto-update (2026-12-26)

Gap found: lists only checked at slice startup, so a browser left
open for days never updated; a partial download replaced the good
cached set and was stamped as updated; UI showed raw
"brave-firstparty" branding and date-only. Fixed: hourly
`oxide-filter-daily-check` alarm (alarms permission added) +
startup check, update when lists are 24h old, skipped while ad
blocking/master is off, catch-up when ad blocking is switched on;
30s fetch timeout, no-cache; partial/total failure keeps cached
lists + old Last updated stamp and records `failed`/`lastAttemptAt`
(first install may apply a partial set unstamped so it retries);
concurrent manual+alarm share one download. UI: "Last updated
<date, time> · Updates automatically every day", pretty list names
(EasyList/EasyPrivacy/First-party, no third-party branding, no AI),
did-not-finish note, Update now polls the slice result stamp (up
to 60s) and shows the real outcome. Native adblock-rust binary
still branded-fork only; stock ESR parses the same lists.
Tests: new `tests/shield-filter-autoupdate.test.js` 13/13
(mocked fetch/storage: stale/not-due/manual/25h/partial/offline/
concurrent + wiring/UI checks); all 52 suites pass; 17 unsigned
XPIs rebuilt. Not published/pushed.

## Tor Home (2026-12-26)
Tor entry now opens the purple Tor Home landing (Android parity:
segmented Private/Tor, Shield on, onion search, cards, footer
Private/Tor/Burn, pineapple above ©) instead of normal Home or a
"Tor is not available yet" stub: native no longer intercepts
private-tor.html, openInTor opens the landing in the Tor container
and tags the tab oxide-tor (nothing set it before), typed
oxide://tor opens Tor Home and the bar reads oxide://tor.
Fail-closed honest: no helper/container yet = "Tor is not
connected yet", Connect Tor, New identity disabled, web address
lands on blocked state and returns false — never direct, no live
Tor claimed or contacted. Footer Burn wired (Tor tabs+cookies /
private windows). Real ESR harness: openTorHome=true, tab
tor=true, urlbar oxide://tor, openTorWeb=false -> blocked landing.
Screenshots your_files/oxide-tor-home-2026-12-26/ (inspected;
sandbox banner is harness). Tests: new tests/tor-home.test.js
7/7, tor-core 8/8, all suites pass, 17 unsigned XPIs rebuilt.
Live Tor still unproven until bundled helper runs on Qasim's PC.

## Inspect / DevTools (2026-12-26)

Qasim asked for an Inspect screenshot on a website. Found Inspect
was broken: ESR 153 has no `win.gDevToolsBrowser` global and
`menu_inspect` has no command, so the menu item silently did
nothing (harness-proven). Fixed `oxide-native.js` Inspect to load
`devtools/client/framework/devtools-browser` through the DevTools
loader and `selectToolCommand(win, "inspector")`, the stock entry.
Theme: `devtools.theme` now synced from Oxide Light/Dark/Obsidian
in applyAppearance (was stock "auto"); ember/obsidian variables
injected into the about:devtools-toolbox document + panel frames
(userChrome.css does not reach it — stock blue/grey before), and
the stock "firefox.localhost Local Mode" banner hidden. Matching
vars also in profile userChrome.css for both themes.
Proof: real ESR Xvfb, local test website (live https hits the
sandbox CA warning), Inspector open with ember selection on
obsidian, banner gone: `your_files/oxide-inspect-2026-12-26/
01-inspect.png`, inspected. Harness
`.linux-test/capture-inspect.sh` + `inspect-driver.js` +
`inspect-site/`. Tests: new `tests/inspect-devtools.test.js` 5/5;
all 56 suites pass. Not published/pushed.

## Private Home (2026-12-26)

Private windows/new tabs no longer land on stock Firefox
`about:privatebrowsing` or normal Home. They route to a native
Oxide Private Home matching Android Private: flat pitch-black
matte, shield-lock emblem, "Private Browsing · Nothing saved",
session card with Active/Burn Private, History Not Saved /
Cookies Isolated / Trackers Blocked / Suggestions Off, isolated
storage note, live TRACKER BLOCK / HTTPS-ONLY / COOKIE SANDBOX
values, IP warning + Open Tor window, private speed dial
(DuckDuckGo/Startpage/Proton/Wikipedia/Mojeek/Qwant + Add,
stored separately in `oxide.private.shortcuts`, no favicon
fetch), Standard/Private/Tor mode chips with real counts, and
the private bottom search bar. Address bar stays empty with
"Search privately…" placeholder. No wallpaper, glass, Customize,
clock, weather, Now Playing, Jump back in, Top Sites, or history
UI. Downloads copy states saved downloads stay on the computer.

Privacy wiring: real Firefox private window (history/cookies/
session not persisted by the engine); Now Playing returns no
media for private windows at source; explicit-save context-menu
items (reading list, Home wallpaper, bookmark) hidden in
Private/Tor. Shield + Identity are the only slices granted
private access (`incognito: spanning` + ExtensionSettings
`private_browsing` in both policies.json copies, identical);
Shield per-tab counts still work in Private but cumulative
persisted totals never move for incognito tabs. Onboarding now
writes the real `privacy.trackingprotection.pbmode` pref.
HTTPS-only defaults on via the default pref branch (user choice
still wins), so the card reads Active on stock-ESR builds too.

Proof: real ESR under Xvfb
(`.linux-test/capture-private-home.sh` + `private-home-driver.js`):
first and second Private tabs both land on `private-home`, empty
URL bar, full Android-parity text, Shield on / HTTPS-only Active.
Screenshots inspected:
`your_files/oxide-private-home-2026-12-26/01-private-home.png`
and `02-private-home-scroll.png` (sandbox banner is harness).
Tests: `tests/private-home.test.js` 10/10,
`tests/tor-private-window.test.js` 16/16, all 56 suites pass;
17 unsigned XPIs rebuilt (shield `29ad857b…c5bf5c`, identity
`6f3092d5…4213`; full sums in `dist/SHA256SUMS`). Not
published/pushed.

Honest limits: history/cookie/session non-persistence is stock
Firefox private browsing, not Oxide code; Private does not hide
activity from sites/network/OS, downloads stay on disk, and
explicit saves outside the hidden menu items can still persist.
Live proof that the policy grant makes Shield block inside a
fresh Private profile (without totals persisting) is still owed;
current proof is routing/render + source/policy tests. Typed
`oxide://private` in a standard window still opens Settings
Private & Tor. Desktop has no biometric tab-lock row (no Hello
wiring yet) rather than a fake one.

## Tor + Private separate new windows (2026-12-26)

Qasim: Tor Home screenshot showed `oxide://tor`; Tor and
Private must be separate different native new windows, Android
screens exact, empty address/no internal URL. Reference
behaviour matched (Chrome Incognito / Firefox Private / Edge
InPrivate / Brave Tor, incl. Brave's "Open link in private
window with Tor" in
`your_files/chrome-firefox-reference-2026-12-26/ANALYSIS.md`):
separate window, distinct chrome/badge, empty address,
explanatory landing, closing discards.

Done: Tor entry (menu, Home footer, context menu, typed
`oxide://tor`, Private Home, Settings, slice) opens a
completely NEW Tor window (tagged `oxide-tor-window`, deep-
violet toolbox/tab chrome, tab in the Tor container, tagged
`oxide-tor`) with the Android Tor Home as a native surface
(`tor-home`: onion emblem, Oxide Tor, status capsule, Tor
Circuit card, Onion Protections 3 Hops/Hidden/Strict,
Security level Standard/Safer/Safest, New Identity gated,
4-tile speed dial, mode chips, bottom search bar;
TorHomePalette #0A0810/#13101B/#9B6DFF, no wallpaper).
Private opens a new real private window (Firefox Private
browsing badge) with the Android Private Home (pitch-black,
session card, private speed dial, mode chips, bottom bar).
Both landings: address bar EMPTY with placeholder
("Search DuckDuckGo Onion or enter address" / "Search
privately…") — never `oxide://tor`, `oxide://private`,
`about:blank?oxide=...` or `moz-extension://` (native +
`oxide.cfg` display layers agree; user typing never fought).
Mode chips/footer/card switching opens that mode's own new
window, never a toggle/tab in this one. Address-bar Enter,
landing search and speed dial inside the Tor window stay in
that window and are fail-closed: without a connected helper
the page/search is blocked on the landing with a plain
message, never the normal connection; new tabs in the Tor
window land on Tor Home; the slice blocked page converts to
the same native landing. Native Tor Home is wired to the
private-tor slice (status snapshot + command bridge:
Connect/Disconnect, manual Tor, New Identity). Closing the
last Tor tab/window clears Tor cookies; Private discards by
engine design. No live Tor claimed or contacted.

Proof: real ESR harness (`.linux-test/capture-tor-private-
window.sh`, fresh profile, no helper): windows 1→2 (Tor,
`isTorWindow=true`, urlbar `""`, placeholder as above) →
web address in Tor blocked on landing → 3 windows (Private,
`isPrivate=true`, urlbar `""`). Screenshots inspected:
`your_files/oxide-tor-private-window-2026-12-26/`
01 Tor window, 02 Tor blocked, 03 Private window (sandbox
banner is the harness). Tests: new
`tests/tor-private-window.test.js` 16/16, tor-home 7/7,
private-home 9/9, all 56 suites pass; 17 unsigned XPIs
rebuilt (private-tor `bbdd0026…e885`). Not published/pushed/
signed/compiled. Limits: Tor window is a new normal window
carrying the Tor container (a private window cannot carry a
container, and the container is what the fail-closed proxy
guard routes); live Tor still unproven until the bundled
helper runs on Qasim's PC; Bridges button says plainly it is
not available yet.

## No bottom menu / Android tab switching in Private+Tor (2026-12-26, Qasim)
Qasim: "We don't need bottom menu and as well tab switching
like android" (Tor window screenshot). Removed from BOTH
desktop windows: Standard/Private/Tor mode chips, bottom
search/action bar (paste/tab-count/Burn/menu), and the
private-tor slice fallback's segmented Private/Tor switcher +
footer Private/Tor/Burn buttons. Native: `modeChips`,
`modeBottomBar`, `modeTabCounts`, `openStandardWindow` and
their CSS deleted from `build/autoconfig/oxide-native.js`;
slice: segmented/footer markup, listeners and CSS deleted
(compare cards kept, still open the other mode's own new
window). Desktop chrome unchanged: tabs, toolbar, empty
address bar with the same placeholders ("Search DuckDuckGo
Onion or enter address" / "Search privately…") — search is
the address bar now. Android-exact landing content above the
old bottom area kept (Tor Circuit/Onion Protections/Security
level/New Identity/speed dial; Private session card/Burn
Private/Open Tor window/private speed dial); Private spacing
tightened slightly so the whole landing incl. Add tile fits
1600x1000 with no reserved bottom padding. Burn stays
reachable via desktop app menu (flame) and the Private card's
Burn Private button. Separate native windows + fail-closed
Tor unchanged; no live Tor claimed or contacted.
Tests updated: tor-private-window 22/22, private-home 10/10,
tor-home 7/7, all 56 suites pass, `node --check` clean;
17 unsigned XPIs rebuilt (private-tor `104b8bbb…bec2`).
Real ESR screenshots (Xvfb harness
`.linux-test/capture-tor-private-no-bottom.sh`, fresh profile,
no helper; windows 1→2 Tor `isTorWindow=true` urlbar `""` →
web address blocked on landing → 3 Private
`isPrivate=true` urlbar `""`), inspected visually — no
chips/bottom bar, no overlap/cropping/fake data, content
fits: `your_files/oxide-tor-private-no-bottom-2026-12-26/`
01-tor-window.png (1600x1000, SHA `7a1def6a…db40`),
02-private-window.png (1600x1000, SHA `60d6ee2c…3b80`).
Sandbox banner in shots is the test harness
(MOZ_DISABLE_CONTENT_SANDBOX), not the product. Not
published/pushed/signed/compiled.

## Mode badge right of tab bar, left of arrow + ember (2026-12-26)
Stock purple Private browsing indicator (class
`.private-browsing-indicator-with-label`) hidden; Oxide ember
badge (`#oxide-mode-badge`, mask/onion icon, accent pill) stays
on the RIGHT side of the tab bar, immediately left of the
down-arrow (list-all-tabs, `#alltabs-button`): "Private
browsing" in Private windows, "Tor Private Browsing" in Tor
windows (vertical-tabs: right end of nav bar).
`ensureModeBadge` in oxide-native.js, poll + markTorWindow.
Tests: tor-private-window 23/23, private-home 10/10, tor-home
7/7, node --check clean. Real ESR screenshots inspected:
`your_files/oxide-mode-badge-2026-12-26/` 01-tor-window.png,
02-private-window.png (harness
`.linux-test/capture-mode-badge.sh`; sandbox banner is harness
noise). Not published/pushed/signed/compiled.

## Private + Tor landing complete redesign + distinct wallpapers (2026-12-27)

Qasim: current landings crowded (cards/speed dial/compare);
completely different, best design, not crowded; different
wallpaper each, premium minimal. Done in native
(`build/autoconfig/oxide-native.js` tor-home/private-home) and
mirrored in the private-tor slice fallback (html/css/js):
one centred narrow column (620px), real Oxide logo emblem with
small mode badge (mask/onion), one headline ("Browse
privately" / "Browse with Tor"), two plain lines, one primary
(Private: search pill wired to the private engine + ember
arrow; Tor: violet Connect Tor pill, Disconnect when active,
thin progress only while connecting, honest status/note,
search-from-address-bar hint), 3 quiet facts in one row
(Private: History not saved / Cookies forgotten / live Shield
state; Tor: IP hidden once connected / .onion sites open here
/ Blocked until connected), small round speed-dial row
(4 + Add Private, 4 Tor, bundled logos, no heading), quiet
text controls (Private: Burn Private / Open Tor window; Tor:
Security Standard/Safer/Safest, New identity gated, Bridges,
"I already run Tor" checkbox), pineapple signature. Removed:
session/circuit/protections/security cards, metrics, facts
grid, compare cards, slice header/chips, SPEED DIAL headings.
No bottom menu/Android tab switching (unchanged); separate
native new windows, empty address bar + placeholders, ember
badge right of tab bar left of down-arrow (unchanged); Tor
fail-closed honest not-live, Private real private window.

Wallpapers: existing bundled Android assets, distinct mood --
Private = Desert Stars (`wallpaper_desert_stars.jpg`) dimmed
under an 84/66/90% black scrim (matte near-black), Tor =
Lavender Valley (`wallpaper_lavender_valley.jpg`) dimmed
under a violet-black scrim. Copies in
`build/autoconfig/wallpapers/{private-desert-stars,
tor-lavender-valley}.jpg` (loaded by `landingWallpaperCss()`
from `<install>/wallpapers` or `<profile>/chrome/wallpapers`,
same pattern as fonts; flat colour fallback, never fetched)
and `private-tor/wallpapers/` for the slice (old shared
`wallpaper.webp` removed). `build/README.md` packaging step
now includes `build/autoconfig/wallpapers/`.

Proof: real ESR Xvfb harness
`.linux-test/capture-private-tor-redesign.sh` (fresh profile,
1440x900, no helper): windows 1->2 Tor (`isTorWindow=true`,
urlbar `""`) -> web address blocked on landing -> 3 Private
(`isPrivate=true`, urlbar `""`). Screenshots inspected
personally (overlap/crop/icons/spacing/fake data; fixed
nested search-input box, Tor controls wrap + clipped
signature, XHTML `&copy;`/`<br>`/`<img>`/bare-`hidden`
surface-load failures): `your_files/oxide-private-tor-
redesign-2026-12-27/` 01-private.png (SHA `9dc7ffc4...a31ec0`),
02-tor.png (SHA `74856f2d...ef255`), both 1440x900, whole
landing fits one screen incl. signature even with the harness
sandbox banner (banner is harness noise, not product).
Tests: tor-private-window 24/24, private-home 11/11, tor-home
7/7, all 56 suites pass, tor-core pass, `node --check` clean
(native + slice js/background); 17 unsigned XPIs rebuilt
(private-tor `207d2a23...90549`). Not published/pushed/
signed/compiled. Limits: live Tor still unproven (no helper
in harness, Connect honest, nothing contacted); wallpaper
files must ship beside the binary / in profile template or
landings fall back to flat matte/violet-black; Windows/real-PC
verdict owed.

## Tor/Private toolbar icons (2026-12-27)
Qasim: Tor window had Burn flame + Bookmark/Library icons next
to the fingerprint. Cause: Tor is a normal window carrying the
Tor container, so every slice button showed; Private already hid
most. Fix (oxide-native.js CSS): `#burn_oxide_orin-browser-action`,
`#library_oxide_orin-browser-action` and the address-bar bookmark
star `#star-button-box` are `display:none` in
`html[oxide-tor-window="true"]` and
`html[privatebrowsingmode="temporary"]` windows only -- normal
windows keep Burn + Library. Fingerprint, Downloads, Extensions
and the three-dot menu stay in both modes. Real ESR screenshots
inspected: `your_files/oxide-tor-private-toolbar-2026-12-27/`
01-private.png, 02-tor.png (header right side = fingerprint,
downloads, extensions, menu; sandbox banner is harness noise).
Tests: toolbar-icons 20/20 (4 new), tor-private-window 24/24,
private-home 11/11, tor-home 7/7, node --check clean.

## Tor live attempt — sandbox egress blocks guard IPs (2026-12-27)
Official Tor Expert Bundle 16.0.4 (tor 0.4.9.18) downloaded from
dist.torproject.org to `~/workspace/tools/tor/` (not published, not
in repo; SHA-256 `a5ac5838…fc6c7` matches official
`sha256sums-signed-build.txt`; `current -> 16.0.4`). Helper wiring
fixed by the live attempt: (1) detection now finds
`~/workspace/tools/tor/current/tor/tor`; (2) spawn sets
`LD_LIBRARY_PATH` to the bundle dir (binary has no rpath to its
bundled libevent/OpenSSL); (3) torrc option is
`__OwningControllerProcess` (double underscore — plain name made
tor 0.4.9 exit code 1, would have broken Windows too) and obsolete
`WarnUnsafeSocks` removed; (4) `https_proxy`/`OXIDE_TOR_HTTPS_PROXY`
env is passed as `HTTPSProxy` (+authenticator, 0600 torrc only) —
Tor ignores proxy env itself; (5) profile
`network.dns.blockDotOnion=false` so .onion can load in the Tor
container (slice guard still redirects .onion outside Tor).
Live run via the real helper (`.linux-test/tor-live-check.py`, no
`OXIDE_TOR_BIN`, single Tor process): binary detected, SOCKS
127.0.0.1:9050 + control 9051 opened, bootstrap 0→3→4→10% then
stalled. Root cause is sandbox egress, not Oxide: only egress is
an HTTP CONNECT proxy that allows domain CONNECT (curl
check.torproject.org/api/ip direct = IsTor:false) but returns
407 for IP-literal CONNECT, and Tor guards are IPs — every guard
would need its own approval, so per instructions live attempts
stopped instead of flooding approval cards. meek_lite domain-front
also 407 via the proxy. **Bootstrap 100, exit-IP check and DDG
.onion load therefore remain unproven here; first live verdict is
still Qasim's PC / any unrestricted network** (checklist in
`build/patches/tor-live.md`). Fail-closed proven in real ESR
harness (`.linux-test/capture-tor-live.sh`, native host registered
in test HOME, Connect deliberately not clicked): Tor window opens
not-connected; check.torproject.org and the DuckDuckGo .onion both
stay on the blocked Tor landing with honest toast, nothing loads
direct. Screenshots inspected visually:
`your_files/oxide-tor-live-2026-12-27/{01-tor-window,02-tor-blocked-check,03-tor-blocked-onion}.png`
(sandbox-disabled banner is the root harness artifact).
Tests: `python3 -m unittest discover -s private-tor/tests` 26 OK;
`node --test private-tor/tests/tor-core.test.js` 8 pass.
Credential-bearing generated torrc/data dirs deleted after the run.

## Pre-compile freeze audit (2026-12-27)
Full suites: 56 test files, node --test exit 0 (84 runner tests,
961 PASS lines, 0 fail); private-tor python 26 OK + node 8/8;
node --check clean on 117 JS files + oxide.cfg. 17 XPIs rebuilt
twice via build-xpis.py: byte-identical both runs and unchanged
vs prior dist (deterministic). Stale top-level home@/shield@
XPIs synced to dist copies (freeze fix, packaging confusion).
Final real-ESR screenshots inspected personally (Home, Settings
Shield, onboarding, Private, Tor; harness
`.linux-test/capture-freeze.sh`, fresh profile):
`your_files/oxide-precompile-freeze-2026-12-27/`. First Private
shot was blank due to harness manually removing the onboarding
overlay; finishing via Skip setup gives correct Private landing
— harness artifact, not product. Remaining blockers: live Tor
bootstrap unproven (sandbox egress), Windows compile/signing/
real-PC verdict owed, unsigned XPIs ESR-only. Not published/
pushed/signed/compiled.

## Empty address bar except Settings (2026-12-27)
Qasim: "Home screen shouldn't have url. Except whole settings
nothing should have url." Both display layers now agree
(`OxideCore.internalUrl`/`urlBarShouldRewrite`/
`LANDING_PLACEHOLDERS` in oxide-native.js, `oxideNameFor`/
`EMPTY_NAME` in oxide.cfg): EMPTY bar + "Search or enter
address" placeholder for home (incl. about:home/newtab +
home.html slice), history, bookmarks, downloads (incl.
about:downloads), library + reading-list/rss, and the existing
private-home/tor-home landings (their own placeholders kept).
Settings window keeps oxide://: categories
oxide://settings/<category> and sidebar shield/burn/
passwords(vault)/sync/tabs/extensions/about/site-controls/
private. Typed oxide://home/history/bookmarks/downloads/
library/reading-list/rss still resolve (typing is not
display). Focused bar: Firefox's raw about:/moz-extension:
focus fill is cleared on empty surfaces without fighting
user-typed text (incl. a typed oxide:// route); normal
placeholder restored on leaving. Status-bar preview also
empty for those surfaces. Tests: oxide-url-all-pages 98/98
(empty vs settings regression, typed routes, focused
clearing, cfg agreement), urlbar-focused-oxide 10/10,
tor-private-window 24/24, tor-home 7/7, private-home 11/11,
full-window/nav-restructure/settings-active clean;
node --check clean on oxide-native.js + oxide.cfg (via .js
copy; node rejects the .cfg extension). Full suite 55/56
files pass; the one failure
(translate-...-extensions-audit, branding
`oxide.desktop.version` pref string) is pre-existing and
unrelated to this change. No screenshots (separate task),
nothing published/pushed/signed/compiled.

## Settings heading icons ember (2026-12-27)
Main heading icon now visible beside every Settings category
title (category's own icon, same as sidebar row) and every
sidebar surface (Shield/Burn/Passwords/Sync/Tabs/Extensions/
About), fixed Oxide brand ember #FF6B2B (Light #E04F16 for
contrast), not the user accent. Section-heading icons same
brand colour. Real ESR probe: Appearance/Search/Shield
iconColor rgb(255,107,43), General Light rgb(224,79,22),
display flex + svg present. Screenshots inspected:
your_files/oxide-heading-icons-2026-12-27/ (Appearance,
Search, Shield, General Light; sandbox banner harness only).
Tests: settings-heading-icons 6/6, nav-restructure 17/17,
node --check clean. Full run 53/57 files pass; 4 failures
(home-widgets jump-back, light-mode menus, polish2
menupopup, translate-...-audit branding) are in parallel
in-flight work, unrelated to heading icons.

## Home widget wiring audit + fixes (2026-12-27, Qasim: perfectly wired)
Traced every Home widget UI -> action/message -> native/slice handler
-> storage/pref -> re-render (home.js/html/background, native home
payload/actions/customize, shield totals). Bugs found + fixed:
shortcut Remove/Edit missed native tiles (home normalized URLs with
trailing slash, native matched exact strings; both sides fixed),
tile drag-reorder was missing (added, shortcut-order action),
removing the last shortcut was a silent no-op (explicit empty list),
add/edit past 16 or duplicate silently dropped (honest refusal),
Jump-back-in extension fallback could list Tor tabs + dead clicks
(removed; native-fed only, empty native list authoritative),
Now Playing probe froze at first reading (throttled re-probe, fresh
probe after controls, listener follows latest Home tab), paused
media vanished (MediaController.isActive kept), prev/next shared one
capability (split canPrev/canNext), media queue sent while widget
off (gated), home-action dedupe ate rapid np-toggle/prev repeats
(now dedupes by per-click id, globally across windows), weather
fetched while its Customize toggle was off + turn-off unavailable
after a failed fetch (both fixed), Top Sites read history while off
(gated, favicon used), Focus session died at midnight (keeps
running, counts from midnight), searchNewTab ignored on engine path
+ localhost/IP/port not treated as URLs (fixed), section drag could
not drop after the last section + grip listeners duplicated on
toggle (fixed), native sectionOrder [] overwrote Home's stored
order (null when unset), photo wallpaper flashed ember (none until
photo applies), legacy wallpaper ids obsidian/calm rendered ember
(real ids), home/background dropped searchTemplate + widget toggles
(whitelist completed), Shield totals load race could overwrite
cumulative counts + double load clobbered live counts + cookies
counted per response not per cookie + .onion pages moved totals
(all fixed; Private already excluded).
New tests/home-wiring.test.js (45/45): runs real home.js in a DOM
stub driving clicks/menu/drag/search/weather/focus/toggles and
asserting actions + persistence, shield + home background in vm
(totals race/cookies/onion/private, sender whitelists), and extracts
the home<->native action + payload-key contract. Home suites:
home-wiring 45/45, home-widgets 12/12, home-clean-default 6/6,
home-android-exact 15/15, appearance-home-wallpapers pass,
appearance-home-search-audit 44/44; node --check clean on changed
JS. Full suite 55/58 files pass; light-mode/polish2/translate-audit
failures are unrelated parallel in-flight CSS/branding strings.
Honest limits: Customize/Private/Tor/Burn/Now Playing/Jump need the
native AutoConfig layer (extension-only Home shows honest empty/
hidden, no fake data); Tor clearnet tabs are indistinguishable to
the Shield slice, so only .onion + Private are excluded from totals
there; prev/next only when the tab's MediaController offers them.
No publish/push/sign/compile, no screenshots (later task).

## Unified palette (2026-12-27)
One desktop obsidian palette across header, whole Settings, About, menus/sheets: base #121214 (header/page), surface #17171A (sidebar + every section/card + urlbar + selected tab), raised #1C1C1F (inputs), border #2C2C32; Light #F4F4F6/#FFFFFF/#F0F0F3 and Obsidian #000/#050505/#0A0A0B use same roles. Tor window header keeps its violet identity. userChrome aligned. Real ESR probe: header/nav/root rgb(18,18,20), sidebar/card rgba(23,23,26,.86) glass. Screenshots your_files/oxide-unified-palette-2026-12-27/. unified-palette 5/5; light-mode 10/11 (pre-existing menupopup-arrowscrollbox selector check).

## Empty-URL + Home screenshots (2026-12-27)
Real ESR Xvfb fresh profile, no seeding (harness
`.linux-test/capture-empty-url.sh` + `empty-url-driver.js`,
derived from capture-freeze): Home/History/Bookmarks/Downloads/
Library address bar EMPTY with "Search or enter address"
placeholder (driver-recorded urlbar="" unfocused at each step);
Settings Appearance keeps `oxide://settings/appearance`,
Oxide Shield keeps `oxide://shield`. Home clean default:
"Good evening" (no name), Weather is off / --°, Nothing
playing, default shortcuts, Shield on; History/Bookmarks/
Downloads/Library honest empty states (0 items). All 7
screenshots inspected personally (no overlap/fake data; Focus/
Reading-list/Tab-shape/Site-settings rows partially below the
fold are normal scroll, sandbox-disabled banner is harness
noise): `your_files/oxide-empty-url-home-2026-12-27/`
01-home, 02-history, 03-bookmarks, 04-downloads, 05-library,
06-settings-appearance, 07-oxide-shield. First capture run
had a harness timing drift (10s shot vs 9s driver interval)
that skipped Downloads and shifted filenames — fixed interval,
recaptured; no product display fix needed. Tests:
oxide-url-all-pages 98/98, home-wiring pass (node --test).
Nothing published/pushed/signed/compiled.

## Compact Settings sidebar (2026-12-27)
Sidebar 260px -> 212px, padding 16/12 -> 10/8, rows 14.5px/4.5px -> 13.5px/3px (23px row height), icons 19 -> 17px, gap 12 -> 9px, brand 32/19 -> 26/17px, separators 7 -> 5px, collapsed hover 212px. Real ESR probe: navWidth=212, rowHeight=23, fontSize=13.5px, iconWidth=17, 21 rows, no scroll at 1440x900 (Extensions/About now fully visible). Before/after screenshots inspected: your_files/oxide-sidebar-compact-2026-12-27/01-before.png, 02-after.png. Tests: sidebar-compact 7/7, settings-heading-icons 6/6, nav-restructure 17/17, node --check clean. Nothing published/pushed/signed/compiled.

## Sidebar merges + size restored (2026-12-27)
- Compact 212px sidebar reverted to original 260px (rows 14.5px, icons 19px, brand 32/19px, pin 32px); collapsed hover 260px.
- Merges only: On startup + Translate & PDF under General, Reset under System, Burn under Oxide Shield (drill section), Autofill + Passwords merged as "Autofill & Password" (vault/Open Vault inside, no Passwords sidebar row).
- Routes redirect: oxide://settings/startup|translate -> general, reset -> system, oxide://burn/clear-data -> Shield Burn section, oxide://passwords/vault -> settings/autofill.
- Real ESR probe: navWidth=260, labels have no On startup/Translate & PDF/Reset/Burn/Passwords rows; General heads [General, On startup, Translate & PDF], System heads [System, Developer tools, Reset settings], Shield rows include Burn.
- Screenshots: ~/workspace/your_files/oxide-sidebar-merges-2026-12-27/ (01-general, 02-system, 03-shield-burn, 04-autofill-password), inspected.
- Tests: sidebar-compact (restored) 7/7, oxide-url-all-pages 92/92, settings-active 42/42, native-vault 9/9, burn-sync-parity 22/22; sidebar-groups 10/11 (pre-existing floating-panel radius 18 vs 16 check).

## URL bar striped "loading" bar fixed (2026-12-27)
Root cause: not loading — stock ESR `:root[remotecontrol] .urlbar-background` paints red diagonal stripes when the browser is driven remotely (Marionette test harness, e.g. right-click capture). Normal Home had no stripes. Fix in oxide-native.js + profile userChrome.css: `.urlbar-background`/`#urlbar-background` background-image:none (class selector added, ESR 153), remote-control cue kept as robot icon + ember border/outline, no stripes. Real ESR under Marionette probe: remotecontrol=true, bgImage=none, bgColor=rgb(23,23,26), border rgba(255,107,43,.55), robot visible, urlbar empty. Screenshot inspected (clean, no stripes/overlap; sandbox banner harness noise): your_files/oxide-urlbar-stripes-2026-12-27/01-home-no-stripes.png via .linux-test/capture-urlbar-stripes.sh. Tests: urlbar-remote-stripes 5/5, unified-palette 5/5, node --check clean. Nothing published/pushed/signed/compiled.

## Burn popup redesign (2026-12-27)
Same 340px sheet (measured 340x312 in real ESR), premium hierarchy: flame medallion header, one-line range pills 24h/7d/14d/21d/All (full labels in tooltip/aria, subtitle updates on change), History/Cookies/Site data facts reflecting Burn settings toggles, solid ember Burn now, Burn settings + Cancel sharing one row. Light/Obsidian variants included. Screenshot: ~/workspace/your_files/oxide-burn-popup-2026-12-27/01-burn-popup.png (inspected; sandbox banner harness-only). Tests: burn-sync-parity 23/23, burn-ranges-mocks 7/7, node --check clean. Nothing burned during capture; not published/pushed/signed/compiled.

## Home + image right-click menu style + Chrome image options (2026-12-27)
- Home/Home-tile/image content menus now use the same rounded flat-obsidian HTML menu as the tab menu (318px, radius 14px, bg #17171A in capture), anchored at the real cursor point from gContextMenu.contentData.context; square XUL box suppressed for those kinds only (editable/spellcheck etc. keep XUL). Transparent backdrop dismisses on page click/right-click; Esc/arrows unchanged.
- Image menu expanded Chrome-style: Open in new tab/window/Private/Tor/container-Space, Save as (formats), Copy image/address, Bookmark image, Share/QR, Send to device (sync on only), Set as Home wallpaper, Inspect F12; image-in-link adds Open link tab/window/Private, Save link, Copy link address. No Lens/AI/reverse-image upload. Private/Tor: no bookmark/share/send/wallpaper/inspect.
- Bug fixed: engine image field is mediaURL/originalMediaURL (was reading undefined imageURL, Open image opened the page); linkTextStr/selectedText corrected too.
- Real ESR capture (.linux-test/capture-home-image-menu.sh, local image page; Google unreachable in harness): Home menu rect x240 y336, image x410 y521, XUL closed; clicking Open image in new tab opened image.png in a new tab. Screenshots inspected (rounded, no black corners/overlap/cut rows; sandbox banner harness noise): your_files/oxide-home-image-menu-2026-12-27/01-tab-right-click.png, 02-home-right-click.png, 03-local-image-right-click.png.
- Tests: context-menus 32/32, flat-menus 13/13, node --check clean. Nothing published/pushed/signed/compiled.

## Universal Settings search + sidebar order (2026-12-27)
- Sidebar order: Oxide Shield, Sync second, Settings categories, Tabs & Spaces, Extensions, About Oxide (native + fallback Settings window).
- ONE universal "Search settings" bar centred at the top of the main column (640px, centre offset 0 in ESR probe) on Shield/Settings/Sync/Tabs & Spaces/Extensions/About; heading and sections below it. Old in-body Settings search + sub line removed; body search bars = 0, universal bars = 1. History/Bookmarks/Downloads/Library keep their own page search; vault login filter and identity picker search remain functional list filters, not Settings search bars.
- Results dropdown (keyboard arrows/Enter/Escape, clear button): curated index of categories/sections across surfaces (incl. On startup/Translate & PDF under General, Reset under System, Burn/Identity under Shield) plus live rows on the current page. Choosing a result jumps to the exact category/section/setting and highlights it; pending reveal survives internal-page mount retries.
- Real ESR proof (.linux-test/capture-universal-search.sh): General centred bar; "bookmarks bar" -> Bookmarks bar row result -> Appearance with row highlighted; "burn" -> Burn result -> Oxide Shield Burn section highlighted. Screenshots inspected (sandbox banner harness noise): your_files/oxide-universal-search-2026-12-27/01-general.png, 02-search-row.png, 03-jumped-row.png, 04-jumped-burn.png.
- Tests: settings-universal-search 7/7, settings-active 42/42, sidebar-compact 7/7, nav-restructure 17/17, full-window 27/27, settings-heading-icons 6/6, node --check clean. Full suite 53/62 files pass; remaining failures are parallel/pre-existing (appearance wallpapers/audit, light-mode, plain-language "Where passwords come from", sidebar-floating/groups radius, translate audit branding). Nothing published/pushed/signed/compiled.

## Downloads popup max 5 + Show all (2026-12-27)
- Toolbar download icon now opens a small anchored Oxide Downloads popup (340px sheet, same premium style as Burn/Identity/Bookmarks), never straight to a full page or Oxide Shield. At most the 5 newest downloads (name, Done/Failed/Cancelled/% + size + date, progress bar while active, click opens finished file, folder button reveals); the 6th row is always "Show all downloads", opening the full Downloads page.
- Stock downloads panel suppressed (incl. download-start auto-open); when "Show downloads when a download starts" is on, Oxide's popup shows instead.
- Private/Tor windows use Downloads.PRIVATE, normal windows Downloads.PUBLIC (popup, full Downloads page and Library; was ALL) so private downloads never leak into normal lists or back.
- Real ESR proof (.linux-test/capture-downloads-popup.sh): empty popup rows=0; 7 real seeded downloads -> popup rows=5 (slides.pptx, budget.xlsx, report.pdf, song.mp3, photo.jpg) + Show all downloads; Show all opened Downloads page listing all 7, sheet closed. Screenshots inspected (clean, no overlap/crop; sandbox banner harness noise): your_files/oxide-downloads-popup-2026-12-27/01-downloads-empty.png, 02-downloads-seeded.png, 03-show-all-downloads.png.
- Tests: toolbar-icons 28/28, downloads-system-settings 20/20, node --check clean. Nothing published/pushed/signed/compiled.

## Extensions toolbar popup (2026-12-27)
Puzzle icon now opens an anchored Extensions popup (340px premium
sheet, like Burn/Downloads), not the full page or stock panel:
every user-installed extension in a list with its own proper icon
(icon64URL/iconURL, puzzle fallback), On/Off + version meta, gear
per row. Internal Oxide slices + engine system add-ons never
appear (partitionExtensions; stock panel CSS hide kept). Clicking
an extension opens its main settings: its options page when it has
one and is on, otherwise its Manage details page in the Extensions
screen (deep link via win.__oxideExtManageId + pref, delayed/retry
so a tab-open re-render cannot wipe it; Back/footer clear it).
Footer: Manage extensions (full screen) + Get extensions (store);
honest empty state. Real ESR capture with 3 seeded TEST extensions
(product default empty; sandbox banner harness-only), inspected:
your_files/oxide-extensions-popup-2026-12-27/ 01 popup list,
02 Reader Helper options page opened (+popup reopened),
03 Note Keeper (no options) Manage details. Tests:
extensions-popup 8/8 (new), toolbar-icons 28/28, extensions-icon
7/7, node --check clean. Flag: extension options tab address bar
shows oxide://options (display-layer mapping, pre-existing).
Nothing published/pushed/signed/compiled.

## URL bar icon left of lock removed (2026-12-27)
Qasim: small icon left of lock still showing. It was the stock
remote-control robot (#remote-control-box/-icon, Marionette harness;
kept deliberately in the stripes fix, now removed per Qasim) plus
stock identity/tracking glyphs. Hidden unconditionally in
oxide-native.js CSS + profile userChrome.css: URL bar left side is
Oxide logo + lock only (logo only on Home/Settings). Real ESR
Marionette capture (remotecontrol=true, robot/identity/tracking
display:none w=0, lock+logo shown web, logo-only Home/Settings),
inspected: your_files/oxide-urlbar-icon-2026-12-27/ 01 web,
02 home, 03 settings. Tests: urlbar-remote-stripes 6/6 (updated),
toolbar-icons 28/28, node --check clean. Sandbox banner harness-only.
Nothing published/pushed/signed/compiled.

## Toolbar Library/Shield/Extensions fix (2026-12-27)
Library toolbar click was dead: slice jumped to the removed
settings.html#tabs/library hash. Native layer now intercepts
Library/Downloads/Extensions toolbar clicks (click + command
swallowed, no stock panels), and the Library slice fallback
opens library.html itself. Stock unified-extensions panel hides
internal slices via [extension-id$="@oxide.orin"] CSS (toolbar
puzzle opens Oxide's Extensions sheet/page, user extensions
only). Shield blank/list landing: openShieldDrill keeps a
pending section re-applied after every mount-retry re-render
(applyShieldDrill), so Identity/Burn sections stay open instead
of resetting. Real ESR screenshots inspected (sandbox banner
harness-only): your_files/oxide-toolbar-fix-2026-12-27/
00 toolbar, 01 fingerprint Identity sheet, 02 Burn, 03 Library/
Bookmarks sheet, 04 Downloads, 05 Extensions (no internal
slices), 06 Oxide Shield full page (not blank). Tests:
toolbar-icons 28/28, shield-parity 20/20, nav-restructure
17/17, node --check clean, XPIs rebuilt. Not
published/pushed/signed/compiled.

## Settings label above lowered sidebar (2026-12-27)
Qasim: bring sidebar a little down under the search-bar height;
"Settings" written on top of the sidebar at the same position as
the search bar. Native Settings surfaces now show an ember gear +
"Settings" label above the sidebar, exactly aligned with the
centred universal search bar (probe: label top 178 = search top
178, both 46px tall, label/nav left 14); sidebar starts below
that row (nav top 238, search bottom 224, 14px gap), all rows
still fit. Collapsed rail also drops below the row (label
hidden); right-side sidebar mirrors the label. History/no-sidebar
pages unchanged. Real ESR screenshot inspected (sandbox banner
harness-only): your_files/oxide-settings-sidebar-top-2026-12-27/
01-settings-sidebar-top.png. Tests: settings-universal-search
8/8 (new alignment check), sidebar-compact 7/7, node --check
clean; sidebar-floating 4/5 (pre-existing 18px-radius check).
Nothing published/pushed/signed/compiled.

## Fingerprint Identity popup + Bookmark panel (2026-12-27)
Toolbar fingerprint now opens a small anchored Identity Shield
popup (Balanced/Maximum/Custom/Off preset switch wired to
applyIdentityPreset, mock screen/location/timezone-language facts,
All Identity settings door to Shield drill) instead of full
Settings. Bookmark icon (tooltip now "Bookmarks") opens an
anchored Bookmarks panel: real Places bookmarks, search, click
opens in the same tab, All bookmarks opens Bookmarks page in the
same tab (reuseCurrent). Identity/Burn toolbar commands swallowed
like Library/Downloads/Extensions so no slice action fires after.
Real ESR screenshots inspected:
your_files/oxide-identity-bookmarks-2026-12-27/
01-identity-popup.png, 02-bookmarks-panel.png (seeded test-profile
bookmarks; sandbox banner + Spaces sidebar are harness state).
Tests: toolbar-icons 29/29, node --check clean.
Nothing published/pushed/signed/compiled.

## Extensions popup Chrome-style redo (2026-12-27)
Qasim: medallion/gradient Extensions popup "looks so fake, check
how Google have". Redone like the Downloads Chrome redo: flat
360px panel (#17171A, radius 16, no gradient/medallion/subtitle/
pill buttons), plain "Extensions" header, compact rows with the
extension's real icon + name only (version/On clutter gone, "Off"
shown plainly when off), pin + more-actions (⋮) on the right like
Chrome, flat Manage extensions / Get extensions footer rows.
Pin is real CustomizableUI nav-bar placement (ember when pinned,
disabled honestly when an extension has no toolbar button);
more-actions: Extension settings / Manage extension / Turn off-on
/ Remove from Oxide (confirm). Row click still opens main
settings (options page, else Manage details); internal slices
never listed. Light/Obsidian variants included. Real ESR capture
(.linux-test/capture-extensions-popup.sh, 3 seeded TEST extensions
with browser_action; product default empty; sandbox banner
harness-only), inspected clean, probe sheet 360x265, 3 pins
enabled/unpinned, 3 more buttons, options + Manage clicks still
work: your_files/oxide-extensions-popup-chrome-2026-12-27/
01 popup, 02 options, 03 popup again, 04 manage details. Tests:
extensions-popup 10/10, toolbar-icons 29/29, extensions-icon 7/7,
node --check clean. Nothing published/pushed/signed/compiled.

## Settings heading only once, small (2026-12-27)
Qasim: "General is written twice... all settings have heading
only once" then "Keep small heading remove bigger." The bigger
main heading (.head h1) is hidden on Settings categories only
(root .ox-settings-surface, toggled in renderSurface); the small
section heading stays as the one heading (role=heading
aria-level=1, ember icon incl. Data & Transfer swap added).
Sub-sections stay (On startup/Translate & PDF under General,
Developer tools/Reset under System, import sections under Data
& Transfer). Other surfaces keep their main heading. Real ESR
probe of all 10 categories: bigHeadDisplay=none everywhere,
visible sectheads exactly primary (+ sub-sections). Screenshots
inspected: your_files/oxide-settings-heading-once-2026-12-27/
01 General, 02 Appearance, 03 System (sandbox banner harness
only). Tests: settings-heading-once 6/6, settings-heading-icons
6/6, settings-universal-search 8/8, nav-restructure 17/17,
node --check clean. Nothing published/pushed/signed/compiled.

## GitHub update detection connected (2026-12-27)
Qasim: "In About Oxide connect Check for updates with Github so
as soon as the new version is launched it should automatically
detects." Detection no longer gated on the (still unbaked) update
signing key: Updater.connected() always true, signedDownload()
gates only in-app installer download. Check = GitHub releases API
orindevs/Oxide-Private-Browser, desktop-vX.Y.Z tags, beta channel
(prereleases included) vs current 0.1.0; newer release records
oxide.update.available/notesUrl, About shows "Oxide X is ready on
GitHub" + Get update (opens the release page; signed-manifest
releases keep Download update + SHA-256 verify). Automatic checks
default ON (branding + profile prefs), on launch (15s) + hourly,
1h throttle, toast once per version, toggle in About + System.
Fixed currentVersion fallback (was literal pref name). Live API
check from sandbox: repo has no releases yet, so up-to-date is the
correct result; in-ESR fetch fails in sandbox (proxy-only egress)
and About honestly shows "Could not check for updates" — live
detection proof needs Qasim PC / first desktop-v release.
Screenshot inspected: your_files/oxide-github-updates-2026-12-27/
01-about-check-updates.png (toggle on, GitHub copy, status line;
sandbox banner harness only). Tests: github-updates 7/7,
default-reset-about 16/16, split-updater-core pass,
translate-system audit 33/33, node --check clean.
plain-language 73/74 (missing "Where passwords come from" —
parallel Autofill merge rename, unrelated). Release step for
Qasim: publish GitHub release tagged desktop-v0.1.0 (then
desktop-vX.Y.Z per version, prerelease ok on beta) with the
installer; add oxide-update.json + .sig once the key ceremony is
done to enable in-app download. Nothing published/pushed/signed/
compiled; Android unchanged (Play update check already there).

## Pinned extensions order (2026-12-27)
Pinned user extensions now insert between Downloads and the Extensions puzzle icon (pin click uses puzzle slot; `orderPinnedExtensions` normalizes older appended pins, slices untouched). Real ESR capture pinned Reader Helper + Tab Saver test extensions: nav-bar order downloads-button → reader → tab-saver → unified-extensions-button. Screenshots `~/workspace/your_files/oxide-pinned-extensions-2026-12-27/`. Tests extensions-popup 11/11, toolbar-icons 29/29.

## Sidebar Tabs & Spaces → Extensions adjacent (2026-12-27)
Qasim: sidebar should read Tabs & Spaces then Extensions. Extensions/About were pinned to the sidebar bottom (`.nav-sep.bottom{margin-top:auto}`), leaving a large gap under Tabs & Spaces on About. APP_SIDEBAR_GROUPS is now one group `["tabs","extensions","about"]`, separator before it is a plain hairline, bottom-pinning CSS removed — Tabs & Spaces, Extensions, About Oxide are adjacent rows. Real ESR About capture inspected: rows adjacent, no gap/overlap/crop; probe labels end …Data & Transfer, Tabs & Spaces, Extensions, About Oxide. Screenshot `~/workspace/your_files/oxide-sidebar-tabs-extensions-2026-12-27/01-about-sidebar.png`; harness `.linux-test/capture-sidebar-tabs-ext.sh`. Tests: settings-universal-search 8/8, sidebar-groups 10/11 (pre-existing floating-panel radius 18-vs-16 check, unrelated), node --check clean. Nothing published/pushed/signed/compiled.

## Downloads popup Chrome-style redo (2026-12-27)
Qasim rejected the medallion/gradient popup ("looks so fake — check how Chrome has the download popup"). Redone Chrome-style in `openDownloadsSheet` + downloads-sheet CSS only: flat 360px panel (#17171A, border #2C2C32, radius 16, soft shadow) anchored under the toolbar download icon, plain 14px "Downloads" header (no medallion/subtitle), rows with 32px file-type icon + filename (13px/500, truncated) + small grey status line ("2.3 MB · Done · Dec 26, 09:41 PM"; active "Downloading… 45% · 2.1 MB of 4.7 MB" + thin ember progress bar; Failed in red), folder + ⋮ actions only on hover/focus, ⋮ menu (Open / Show in folder / Copy download link / Remove from list; Cancel while active), flat footer row "Show all downloads ›" over a hairline divider (no gradient button). Light + Obsidian variants kept. Behaviour unchanged: max 5 + Show all 6th, click opens finished file, Private/Tor = Downloads.PRIVATE, normal = Downloads.PUBLIC, stock panel suppressed.
- File icons: OS icons via moz-icon do NOT render in this HTML sheet in ESR (probe: HTML img error, CSS background blank, NetUtil fetch NS_ERROR_CONTENT_BLOCKED, XUL image 0-size) — so bundled document icons coloured + labelled by type are primary (PPT orange, XLS green, PDF red, MP3 teal, JPG purple, DOC blue, archive amber, app slate, code, txt, generic).
- Real ESR proof (.linux-test/capture-downloads-popup-chrome.sh + downloads-popup-chrome-driver.js, fresh profile, 7 real seeded downloads with varied sizes — harness test data): empty rows=0 (360x172); seeded rows=5 (360x342, slides.pptx/budget.xlsx/report.pdf/song.mp3/photo.jpg, icons visibly differ by type); focus reveals folder+⋮; ⋮ menu opens inside the sheet; Show all opened the Downloads page listing all 7, sheet closed. Screenshots inspected (no overlap/crop/black corners, spacing even, sandbox banner harness noise): your_files/oxide-downloads-popup-chrome-2026-12-27/01-downloads-empty.png, 02-downloads-seeded.png, 03-downloads-actions.png, 04-downloads-row-menu.png, 05-show-all-downloads.png.
- Tests: toolbar-icons 29/29 (new Chrome-style check), downloads-system-settings 20/20, flat-menus 13/13, node --check clean. light-mode 10/11 (pre-existing menus check, unrelated). Nothing published/pushed/signed/compiled. Active-download progress row not screenshot-proven (seeded downloads finish instantly locally); code path unchanged in shape from before.

## Universal search headings + taglines (2026-12-27)
Qasim: universal Settings search must be able to search even the
heading and the tagline. `SETTINGS_SEARCH_HEADINGS` (94 entries)
indexes every heading + tagline on every Settings surface
(Shield incl. Burn sub-heads, Sync, all 10 Settings categories
incl. merged On startup/Translate & PDF/Reset/Data & Transfer
sub-heads, Tabs & Spaces, Extensions, About) so they are findable
from any other surface; the live page's headings/taglines
(.secthead/.subsect/.sub/.note/.about-tag/.about-group — Settings
body holds every category) are indexed from the DOM too.
Choosing a heading/tagline result jumps there and highlights that
exact heading/tagline (Shield drill group containing it opens).
Fallback settings page search now searches panel titles + card
heading/tagline text, not only data-search. Real ESR proof
(.linux-test/capture-universal-search-headings.sh): from General,
"right-to-left" (tagline-only words) finds the Arabic/Urdu tagline
and highlights it; "shields up everywhere" finds the Shield page
tagline cross-surface, jumps to Oxide Shield and highlights it.
Screenshots inspected (clean, no overlap/crop, sandbox banner
harness only): your_files/oxide-universal-search-headings-2026-12-27/
01-tagline-results.png, 02-tagline-jumped.png,
03-shield-tagline-results.png, 04-shield-tagline-jumped.png.
Tests: settings-universal-search 12/12 (4 new heading/tagline
checks), settings-heading-once 6/6, settings-heading-icons 6/6,
node --check clean. nav-restructure 14/17 — 3 failures are
parallel bookmark/history work, unrelated. Nothing
published/pushed/signed/compiled.

## Sidebar icons ember preview (2026-12-27)
Qasim asked to see all sidebar icons in orange. Applied for his
decision: every sidebar row icon (`#oxide-native-root .nav
button>svg`) is brand ember #FF6B2B (Light mode darker #E04F16);
labels keep normal/active colours. Real ESR proof
(.linux-test/capture-sidebar-icons-ember.sh): probe rows=16,
iconColors=[rgb(255,107,43)] only. Screenshot inspected (clean,
no overlap/crop, sandbox banner harness only):
your_files/oxide-sidebar-icons-ember-2026-12-27/
01-settings-sidebar-ember-icons.png. Tests:
sidebar-icons-ember 3/3, settings-heading-icons 6/6, node --check
clean. Kept applied pending Qasim's verdict — one CSS rule to
revert if he prefers the old grey icons. Nothing
published/pushed/signed/compiled.

## Spaces separate panel (2026-12-27)
- Sidebar/popup is now its own switcher part (`spaces/panel.html`):
  current-Space hero, premium Space cards (real colours/icons, tab +
  sleeping counts, Current badge, + new tab), inline New Space with
  colour swatches (no prompt), Manage Spaces footer, pineapple.
  No tab groups/open/sleeping sections in the narrow panel.
- Full Spaces page (`spaces.html`, options_ui in tab) stays separate:
  floating rail, unified palette (#121214/#17171A/#2C2C32/ember),
  ember section headings, real Banking/Shopping icons+colours.
- Stock sidebar header themed in userChrome.css.
- Proof: real ESR screenshots
  `~/workspace/your_files/oxide-spaces-panel-2026-12-27/`
  (01 panel 240px no clipping, 02 full page); tests
  `tests/spaces-panel.test.js` 14/14; 17 XPIs rebuilt.

## Sidebar icons grey restored (2026-12-27)
Qasim reverted the ember preview: sidebar row icons inherit the
grey row colour again (active row keeps accent highlight, Shield
row white/bold as before). Real ESR proof
(.linux-test/capture-sidebar-icons-grey.sh): rows=16, icon colours
grey rgb(201,201,209) for normal rows. Screenshot inspected:
your_files/oxide-sidebar-icons-grey-2026-12-27/
01-settings-sidebar-grey-icons.png. Tests:
sidebar-icons-ember 3/3 (now asserts grey/no ember rule),
node --check clean. Nothing published/pushed/signed/compiled.

## Bookmark icon adds current page + separate folders (2026-12-27)
Qasim: bookmark icon is to add the browsing website as bookmark,
not for checking bookmarks; bookmarks should have separate folders.
- Toolbar bookmark icon now opens "Bookmark this page" popup:
  name (prefilled), Folder dropdown with separate real Places
  folders (Bookmarks bar / Other bookmarks / Bookmarks menu /
  Mobile bookmarks / user folders with nested paths), + New folder,
  Save bookmark; already-bookmarked pages show Save changes +
  Remove; icon turns ember with "Bookmarked — click to edit"
  tooltip. Internal/Private/Tor pages honestly cannot bookmark.
  Checking bookmarks: "All bookmarks" footer + main menu.
- Bookmarks page: one separate section per folder (folder icon,
  path, count), empty folders shown, import/bar controls kept.
- Proof: real ESR (.linux-test/capture-bookmark-add.sh) seeded
  Work/Reading folders; probe folders list + folder heads
  [Bookmarks bar 1, Other bookmarks 1, Bookmarks menu 0,
  Other/Reading 1, Other/Work 2]; screenshots inspected
  your_files/oxide-bookmark-add-2026-12-27/
  01-bookmark-this-page.png, 02-bookmarks-folders.png
  (sandbox banner + Spaces panel in shot 1 are harness/parallel).
- Tests: toolbar-icons 29/29, nav-restructure 17/17,
  every-menu-fixes 7/7, node --check clean.
  Nothing published/pushed/signed/compiled.

## Tab groups (Chrome model) + Spaces demo (2026-12-27)
Chrome-style grouping applied in native layer + userChrome: tab
right-click "Add tab to group" submenu (New group + existing
groups with colour dots), unnamed group = dot chip, rounded pill
chip + group-colour underline, chip click collapse/expand, chip
right-click editor (name, colour row, new tab in group, move
group to new window, copy links, save & close, ungroup, delete)
Oxide-styled (flat surface, ember Done, round swatches); Remove
from group now removes only that tab; empty-group shell and
duplicate Personal in Move-to-Space menu fixed. Real ESR harness
(.linux-test/capture-groups-spaces-demo.sh, Marionette trusted
clicks, local labelled test pages): 14 screenshots in
your_files/oxide-tab-groups-spaces-demo-2026-12-27/ (00-13),
each visually inspected; state verified per step (Reading/blue
3 tabs, collapse hides tabs rectW=0, Work container uci=2, cookie
oxide-demo=personal visible in Personal, absent in Work).
Spaces panel was redesigned in parallel to window-per-Space:
switching to Personal opened its own window with only Personal
tabs, BUT the Reading group was lost in the cross-window tab
move and a stray about:blank?oxide=tabs tab appeared — open bug
for the Spaces window work, not hidden. Drag tabs in/out is
engine-native, not screenshot-proven. Tests: context-menus
32/32, spaces-panel 21/21, node --check native+panel OK;
batch-a 33/34 and sidebar-groups 10/11 have pre-existing
unrelated failures (Brave-string slice, nav CSS). Sandbox
banner in shots is harness noise. No Windows/Tor claim.

## Spaces right floating + Chrome-Profile model (2026-12-27)
Spaces moved to the RIGHT side (sidebar.position_start=false
default in branding prefs + native default branch; user choice
wins), floating rounded card like the Settings sidebar: 300px,
14px margins, 16px radius, border+shadow, stock header hidden
for Spaces, panel redesigned flat (no hero/gradient cards,
Settings-sidebar rows, own close button). Spaces work like
Chrome Profiles: separate data (container), separate window per
Space (panel click focuses/opens its window, ungrouped tabs move
in, grouped tabs stay to preserve groups), Space badge (colour
dot + name) in its window tab bar, Oxide Home landing, empty
address bar. Spaces page/panel show no URL (both display
layers). Desktop shortcut per Space (monitor button on the row):
native writes it with a generated Space icon (Oxide arcs +
colour badge/initial) -- Linux .desktop proven in harness
(~/Desktop/oxide-work.desktop, executable, icon PNG), Windows
.lnk via PowerShell + PNG-ICO and macOS .command written but
not proven on those OSes. Shortcut launches
about:blank?oxide-space=<name>, converted to the Space window,
no URL shown. Real ESR harness
(.linux-test/capture-spaces-right.sh): probe positionEnd=true
rect x=1286 w=300 right=1586 radius=16px margin=14px
headerDisplay=none urlbar=""; shortcut note + toast shown;
Work opened as 2nd window (ctx=2, badge "Work", Home, urlbar
""). Screenshots your_files/oxide-spaces-right-2026-12-27/
01-05, inspected. Tests: spaces-panel 21/21,
oxide-url-all-pages 93/93, tor-private-window 24/24,
node --check clean, 17 XPIs rebuilt. Sandbox banner is harness
noise. Nothing published/pushed/signed/compiled.

## Spaces floating popup, no grey behind (2026-12-27)
Qasim: grey space behind the Spaces card shouldn't be there, it is
a floating popup. Root cause: Spaces was a layout sidebar pushing
the page aside, so the sidebar container showed grey in the 14px
gap around the rounded card. Fix in oxide-native.js CSS +
profile userChrome.css: Spaces sidebar-box is now
position:absolute (top/bottom/right 14px, left 14px if user moved
it left), z-index 50, margin 0, #browser position:relative +
background transparent, splitter hidden while Spaces open. The
page now extends under the popup and shows through the gap.
Real ESR harness (.linux-test/capture-spaces-floating.sh) over a
vivid local test page: probe position=absolute zIndex=50
rect x=1286 y=160 w=300 h=826 right=1586 bottom=986 radius=16px
browserBg=rgba(0,0,0,0) splitterDisplay=none; screenshot
your_files/oxide-spaces-floating-2026-12-27/01-spaces-floating.png
inspected — page gradient visible on all sides of the card, no
grey column, no overlap/cropping (sandbox banner + local test
page are harness only). Tests: spaces-panel 22/22 (new floating
check), node --check clean. Nothing published/pushed/signed/
compiled.

## Universal media controls (2026-12-27)
Qasim: Chrome-style universal media control next to the three
dots for whatever tab is playing audio/video. The old Now
Playing button existed but only reacted to audible/muted tabs
and opened a crude row list. Now: music-note button immediately
left of the three-dot menu (inserted into the menu button's own
parent, #nav-bar-customization-target — inserting into #nav-bar
left it misplaced), shown only while a tab in the window has a
media session, ember while playing. Detection = audible/muted +
engine MediaController (playing/active/audible) + per-tab media
probe fallback (real media element playing, or paused mid-stream
/ with media-session metadata), because silent/muted video and
machines with no audio output never become "audible" (sandbox
cubeb sink error proved this). Never Private/Tor. Popup is the
flat 360px Chrome-style sheet (like Downloads/Extensions):
artwork (media-session artwork, else favicon, else music tile),
title/artist/album/site, seek bar with times (Live when no
duration), mute, previous/play-pause/next (prev/next only when
the site offers them via supportedKeys), picture-in-picture,
switch-to-tab, and an "Also playing" list for other sessions;
position/play state refresh live while open. Settings toggle
renamed "Media controls" (same oxide.media.nowplaying pref).
Real ESR harness (.linux-test/capture-media-controls.sh, two
local audio tabs with media-session metadata): probe
btnDisplay=inline-flex nextIsMenu=true btnRect x=1514 right=1550
menuX=1553, sheet 360x295 right=1550, buttons Mute/Previous/
Pause/Next/PiP/Switch + second session row; pause click ->
Play label, resume -> Pause. Screenshots
your_files/oxide-media-controls-2026-12-27/ inspected (popup,
paused, toolbar crop; sandbox banner + local test pages are
harness only). Honest limits: sandbox has no audio output, so
the engine session stayed inactive — metadata title/artist/
artwork and prev/next enablement are wired but only
favicon/tab-title fallback was screenshot-proven here; real-PC
proof owed. Tests: media-controls 18/18 (new), batch-b 53/53,
toolbar-icons 29/29, home-widgets 12/12, node --check clean.
appearance-home-search-audit 40/42 — 2 failures in parallel
Startup-card work, unrelated. Nothing published/pushed/signed/
compiled.

## Keyboard shortcuts audit (2026-12-27)
One registry (OxideCore.SHORTCUTS, 78 keys in 6 groups) drives
both the Settings list (Accessibility > Keyboard shortcuts, kbd
pills, universal-search indexed) and the Oxide-handled keys via
shortcutAction + runShortcutAction in the chrome key handler;
engine-standard Chrome/Firefox keys (Ctrl+T/W/Tab/F, F12, zoom,
find, editing...) pass through untouched, exact-modifier match.
Newly wired: Ctrl+Shift+N/P Private, Alt+Shift+N Tor, Ctrl+J +
Ctrl+Shift+Y Downloads sheet, Ctrl+H/Ctrl+Shift+H History,
Ctrl+B Bookmarks, Ctrl+D Oxide bookmark sheet, Ctrl+comma
Settings, Ctrl+Shift+A Extensions sheet, Ctrl+K/E address-bar
search, Ctrl+M mute tab, Ctrl+Shift+Delete Burn section,
Ctrl+Shift+Q quit, Alt+Shift+I Identity, Alt+Shift+B Burn,
Alt+Shift+V Autofill & Password, Alt+Shift+S Spaces,
Alt+Shift+M Media controls, Alt+Shift+Y Sync (existing
Ctrl+Shift+O Shield / Ctrl+Shift+S Shield sheet / Alt+Shift+P
Screenshot / Ctrl+Shift+\ split moved onto the registry).
Conflicts resolved Oxide-first: Ctrl+Shift+O Shield (not Chrome
bookmark manager), Ctrl+Shift+S Shield sheet (devtoolsShortcut
no longer claims it as debugger), Ctrl+Shift+P Private (Firefox;
print stays Ctrl+P). Tools palette command moved Alt+Shift+P ->
Alt+Shift+K (screenshot owns P). Private/Tor guards: history/
bookmarks/vault/sync/extensions/Spaces blocked with plain toast,
downloads sheet stays window-scoped. Repeat keydown ignored.
Real ESR harness (.linux-test/capture-keyboard-shortcuts.sh):
synthetic Ctrl+J opened Downloads sheet, Ctrl+comma opened
Settings, Accessibility list rendered 78 kbd rows,
Ctrl+Shift+H opened History (probe downloadsSheet/accessibilityRow/
shortcutsHeading true, kbdCount 78, finalTab History). Screenshots
your_files/oxide-keyboard-shortcuts-2026-12-27/ inspected.
Tests: keyboard-shortcuts 18/18 (new), batch-b 53/53,
inspect-devtools 25/25, settings-universal-search 12/12,
toolbar-icons 29/29, node --check clean, 17 XPIs rebuilt.
Full suite: 8 pre-existing failures (appearance audits, batch-a
Brave string, light-mode, plain-language, sidebar radius x2,
sync-oxide-server), unrelated. Honest limits: synthetic key
events in harness, not a physical keyboard; macOS Cmd mapping
unit-tested only; Spaces sidebar toggle fallback to Tabs &
Spaces page if SidebarController rejects the command id.
Nothing published/pushed/signed/compiled.

## Final freeze 0.1.0 Beta — full test run (2026-12-27)

Full suite run for the 0.1.0 Beta freeze (snapshot ~02:49 UTC;
`build/autoconfig/oxide-native.js` SHA-256 prefix `48a479bf8cf8fe05`).
No compile, publish, push or signing.

- **JavaScript suites: 74/74 files pass, 1,323 counted checks pass,
  0 fail** (every `*.test.js` outside `dist/` and `.linux-test/`,
  each run with `node <file>`; `split-updater-core` counts as one
  suite-level assertion file, so 1,323 is counted checks, not every
  individual assert). A new suite, `tests/space-group-migration.test.js`
  (6/6), landed from parallel work during the run and is included.
- **Python suites: 41/41 pass** — updater 8, vault-keychain host 7,
  Tor host 17, Tor Windows bundle 9.
- **`node --check`: 132/132 JS files clean** (all JS outside `dist/`
  and `.linux-test/`).

First pass was 65/73 suites (1,279 checks pass, 9 fail in 8 files).
All 9 were stale test expectations overtaken by approved 2026-12-27
changes, verified against the product code before fixing; only test
files were edited, no product behaviour changed:

- `appearance-home-search-audit` (44/44): On startup merged under
  General, so the Startup-card slice now ends at Translate & PDF
  (was Performance, which now precedes it); "Media controls" duplicate
  check now counts the one Settings toggle row (the label also appears
  in the media sheet, toolbar button and shortcut registry).
- `appearance-home-wallpapers` (30/30): category order no longer
  expects a standalone `startup` row (merged under General).
- `batch-a` (34/34): Brave/AI scan anchored to the Batch A section;
  the old end marker "Updater (notify-only" was renamed for GitHub
  update detection, and the universal-search index carries
  Brave-removal copy (no Brave engine is offered).
- `light-mode` (11/11): light menupopup selector is now
  `menupopup::part(arrowscrollbox)`, not the old class selector.
- `plain-language-settings` (74/74): "Where passwords come from"
  replaced by the merged Autofill & Password wording
  "Choose where passwords live".
- `sidebar-floating` (5/5) + `sidebar-groups` (11/11): floating
  sidebar radius is 16px (matching the Spaces card), not 18px.
- `sync-oxide-server` (3/3): order check anchored after the Oxide
  server row; the universal-search index mentions the Wi-Fi/NAS/manual
  labels earlier in the file. Product order is unchanged: Oxide
  server (disabled, Coming soon) above Wi-Fi, NAS, manual.

Honest limits unchanged: these are unit/static suites plus syntax
checks — no Windows compile, no live Tor, no signing, no real-PC
proof in this run. Parallel slices were still landing during the
freeze run (space-group-migration appeared mid-run), so re-run if
more code lands before compiling.

## Space group migration + group editor palette (2026-12-27)
Grouped tabs stranded on Space switch fixed both paths: Spaces panel
(spaces/panel.js migrateSpaceTabs: capture group title/colour/
collapsed, tabs.move, verify landed, tabs.group+tabGroups.update
re-create; runs every switch, pinned stay, failure = tabs open
ungrouped + panel note, never closed) and native
(oxide-native.js migrateSpaceTabs: adoptTab return value tracked —
old element is gone, first real run proved moved-but-ungrouped —
addTabGroup isUserTriggered:false so editor does not pop open;
container Spaces only, Personal not yanked between windows).
Group editor body grey fixed: paint #17171A on panel +
::part(content) + .panel-view-body/header (vars alone lost to theme
canvas), light #FFFFFF / obsidian #050505, native CSS + userChrome
mirror. Real ESR proof .linux-test/capture-space-group-fix.sh:
Work group Research/blue stranded in Personal window -> shortcut
launch switch -> Work window [Solo, Research A+B grouped blue],
Personal untouched, placeholder gone; editor computed
rgb(23,23,26) and screenshot pixels #17171A. Shots
your_files/oxide-desktop-space-group-fix-2026-12-27/01-03 inspected.
Tests: space-group-migration 6/6 (mock engine incl. move-refused /
regroup-fails no-loss), spaces-panel 22/22, unified-palette 5/5;
full suite 8 pre-existing failures unrelated. Nothing compiled/
published/pushed/signed.

## Stress test after freeze (2026-12-27)
Real ESR 153.9 harness (.linux-test/capture-stress.sh +
stress-marionette.py, fresh isolated profile, display :297, HTTP
8917, Marionette 2867, sandbox on as nobody; local pages only, no
Tor). 54 tabs (36 Personal incl. 3 media, 12 Work, 6 Shopping) in
16.7s; 5 groups (Alpha/Beta/Gamma 8 each, WorkGroup/ShopGroup 6)
collapse/expand x3 each all correct; 30 tab switches 2.57s;
settings universal search 20 queries, 5-82ms each (median 13ms),
no-match 0, Burn result click -> oxide://shield; 6 downloads all
landed exact sizes (500B-600KB); 3 media tabs, media button
playing; popups Burn/Downloads/Extensions/Identity/Bookmarks/
Media x3 each (18/18) opened correct sheet and closed on Escape.
Spaces switch Work->Shopping->Personal->Work->Personal: grouped
Work/Shopping tabs migrated into their windows, total stable
55 (54 + Shield tab), windows Personal 37 / Work 12 / Shopping 6.
Memory (RSS sum, shared pages double-counted): baseline 1 tab
1113MB/13 procs, 54 tabs 2472MB/24, peak 2804MB/26, after restore
2399MB/25; CPU 5s samples 22-39% of one core under load, 101%
during restore. kill -9 + relaunch: all 55 tabs, 3 windows, 5
groups (collapsed) and Work/Shopping badges restored (52 pending
restore-on-demand). Defect found+fixed: switching to Personal
opened a duplicate 1-tab window beside the real Personal window
(openSpaceWindow only matched dedicated windows for container
Spaces); now an unmarked all-Personal window is reused (largest
wins). Minor: Personal badge not shown after session restore
(Work/Shopping badges are). Screenshots
your_files/oxide-stress-2026-12-27/01-02 inspected (Shopping
window, ShopGroup collapsed chip, clean chrome). Tests:
spaces-panel 23/23 (new Personal-reuse check),
space-group-migration 6/6, settings-universal-search 12/12,
node --check clean. Nothing compiled/published/pushed/signed.

## Feature clicking reality — Area C (2026-12-27)
Real ESR 153.9 isolated profile (.linux-test/area-c-run, display :87,
Marionette real pointer/key clicks, local seed pages only, test
credentials only). Screenshots your_files/oxide-area-c-2026-12-27/
(01-23, inspected). PASS: Shield security levels Standard/Safer
(pref + active state), filter-lists status honest + Update now
Updating/disabled feedback (download itself fails in sandbox: no
proxy for nobody user — status text correct), Site settings list +
per-site detail, Identity presets apply, Burn ranges 24h/7d/14d/
21d/All copy + Cancel keeps tabs + Burn now 24h closes tabs,
toast, history cleared, vault create/lock/unlock/add login/TOTP
code+countdown (secret never reshown), Sync Oxide-server Coming
soon inert + manual encrypted sync code created, Extensions
developer-mode toggle reveals Install, file picker opens with
Extension-package filter, manage detail permissions + enable
toggle off/on, Reader open/exit (oxide://reader), Translate sheet
Google/Offline copy, PDF viewer + Save-as-PDF print preview,
Inspect via Developer-tools submenu opens DevTools, Data export
preview + save dialog (oxide-transfer-*.oxide), import preview
no-file error, Reset settings confirm + Cancel keeps prefs.
Harness limits (not product): XUL content context menu items build
(incl. Inspect) but popup closes instantly under Xvfb/no-WM (all
stock XUL popups do); GTK file dialogs unreachable by synthetic
input, so install-from-file completion + .oxide save/import file
choice unverified here — real-PC verdict owed.
Fixes (oxide-native.js, retested in ESR): Identity preset/toggle
rerender dumped user back on Shield list — now re-opens Identity
Shield drill with scroll preserved; vault popup z-index 40->55 so
Settings search bar (45) no longer covers vault title/close.
Tests: node --check clean; shield-parity 20, shield-filter 13,
vault-totp 15, native-vault 9, sync-oxide-server 3, data-transfer
16, default-reset 16, extensions-popup 11, inspect 25, burn 7,
mock-custom 8 — all pass. Nothing compiled/published/pushed/signed.

## Full rerun after stress/feature fixes (2026-12-27)
Snapshot ~03:40 UTC; `build/autoconfig/oxide-native.js` SHA-256
prefix `a6f46f23c8000f955f08`. JS suites: 74/74 files pass,
1,325 counted checks pass, 0 fail (every `*.test.js` outside
`dist/` and `.linux-test/`, each run with `node <file>`;
`split-updater-core` counts as one suite-level assertion file).
Python suites: 43/43 pass — updater 8, vault-keychain host 7,
Tor host 19, Tor Windows bundle 9. `node --check`: 132/132 JS
files clean (all JS outside `dist/` and `.linux-test/`). No
failures, no stale tests fixed, no product code changed.
Nothing compiled/published/pushed/signed.

## Desktop fixes batch (2026-12-27 afternoon)
Installer per-user/no-UAC/HKCU + SFX title/icon/version (patch-installer.py,
fixver.py), onboarding smaller/responsive/persistent-step/finish-to-Home,
blank-gradient fixes, Chrome polish (tab merge, no red outline, neutral
lock left, Shield right), Burn-to-Home, native goHome, import App Paths +
profile states, toolbar ember hover/open-clear, History sidebar spacing,
Vault HKCU host packaging + honest timeouts, screenshot actual-page/plain
title, print/Save-as-PDF one pipeline, suggestions domain-only/real
favicons/no Firefox Suggest, Identity UA modern (Balanced keeps real UA,
Chrome 143/Safari 26.2 mocks + aligned header), Translate in-page both
engines (no translate.goog, no blank panel), Find in page native findbar,
Zoom label live repaint, Privacy Guide step persistence.
Tests: new tests/desktop-fixes-2026-12-27.test.js 34 pass; full JS
72 suites (1 plain-language wording fix after first rerun, then pass);
Python 43 pass (updater 8, vault host 7, Tor 19+9). XPIs rebuilt: 17
unsigned. ESR harness screenshots in
~/workspace/your_files/oxide-desktop-fixes-2026-12-27/ (7 shots, looked
at: Home clock/top-sites/customize button, suggestions clean, print
preview + Save to PDF, onboarding resumed step 3, menu fits; Google did
not load in harness network so its tab showed the Oxide error page;
Home Customize panel could not be opened from harness driver).
No Windows rebuild, nothing published/pushed/signed. Windows/real-PC
proof still owed: installer SFX, Vault registry/host, import registry,
print/PDF/screenshot-copy, Google modern layout.
