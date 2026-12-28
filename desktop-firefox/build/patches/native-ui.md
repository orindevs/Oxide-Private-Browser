# Native chrome UI — no cheap HTML anywhere

Qasim, 2026-12-26: *"No cheap HTML anywhere native"*, *"URL shield sheet
Android screenshot match"*, *"Green lock Android site sheet WHOIS cert."*

## What ships now (stock-ESR build): `build/autoconfig/oxide-native.js`

Privileged AutoConfig chrome code, loaded by `oxide.cfg` (last, failure
never breaks startup) from beside the binary. Everything is injected
into the browser window's own chrome DOM (`browser.xhtml`) — no tab,
no navigation, no URL change, no `moz-extension://` page opened by any
user-facing entry point handled here.

- **Full-window internal pages in a tab** (2026-12-26, Qasim: big
  popup sheet removed; Android colours `#121214/#1C1C1F/#FF6B2B`,
  Lucide inline SVG, sidebar nav **Oxide Shield top**, Settings
  second, pin = collapse sidebar to icons/hover expand, Back walks
  surfaces, oxide://<name> in URL bar; tab URI
  about:blank?oxide=<surface>, chrome renders filling tab content
  area until branded fork registers oxide: handler):
  Shield (real tracking-protection/HTTPS-only/cookie/GPC/FPP prefs),
  Identity (Balanced/Maximum/Custom preset prefs; Maximum flips engine
  `privacy.resistFingerprinting`), History (Places query, search,
  delete, click opens same tab), Bookmarks (Places, open/delete),
  Downloads (Downloads API, open file / show in folder), Burn
  (Sanitizer + cookies/cache), Passwords (provider pref), Sync
  (honest not-paired status), Library, Tabs, Spaces (containers),
  Extensions (AddonManager enable/disable), Site controls, Settings
  General (language/accent/startup/WHOIS switch/search engine via the
  real search service), Private & Tor (honest), About (engine version,
  pineapple signature).
- **Shield sheet** anchored under the URL bar, Android match: ember
  glass, host + "Shields up · Full protection", ember Shields toggle
  (real `ContentBlockingAllowList` per-site exception + reload),
  Blocked count + Recently blocked hosts (real
  `getContentBlockingLog()`), Secure/Encrypted, Direct/Proxy route,
  segmented **Site controls | Boosts**, 8 tiles each — JavaScript /
  Cookies clear-now / Location / Autoplay / Pop-ups (permission
  manager per host), Desktop site (per-host UA override pref), Shred
  on close (pref + tab-close cookie shred), Text zoom (`fullZoom`);
  Darken / Widen / Sticky bars (privileged frame-script CSS), Images
  (image permission), Font size (`textZoom`), Hide element
  (click-to-hide picker, real count pref), Hidden elements, Cookie
  banners (engine auto-reject pref). Green = blocked/protective,
  amber = allowed, ember = action/active, grey = off. Site Settings
  button opens the native panel. Esc/outside click closes.
- **Green lock + site sheet**: https = green lock in the URL bar
  (insecure = amber open lock; internal pages keep the Oxide chip).
  Click opens the Android-matching site sheet: lock tile, host,
  Secure connection, Certificate card (real `nsITransportSecurityInfo`
  server cert), **Certificate details** compact popup (issued
  to/organisation, issued by/issuer organisation, valid from/until,
  serial, version, signature algorithm, public key, SHA-256/SHA-1
  fingerprints, covers — missing fields say "Not available"),
  **Domain registration (WHOIS)**: Settings switch
  `oxide.whois.enabled` OFF by default (off = tap-to-consent per
  lookup; on = auto), only the registrable domain sent to RDAP,
  7-day cache pref, **never in Private/Tor** (explained, no button),
  result registrar/registered/expires/updated/status/nameservers/
  DNSSEC; Permissions (Camera/Microphone/Location/Notifications
  selects writing real per-site permissions). No duplicate Shields
  toggle — that lives in the Shield sheet.

## Entry points (all native, none open extension HTML)

- Typed `oxide://settings|shield|identity|history|bookmarks|downloads|
  burn|sync|vault|library|tabs|spaces|extensions|site-controls|about|…`
  + Enter: intercepted at window-capture phase before the address bar
  can navigate; panel opens over the current page, address bar keeps
  showing the web page. (`oxide://home` and `oxide://welcome` keep
  their existing routes — Home new-tab and native onboarding.)
- Toolbar/slice navigation: if a toolbar button or slice link
  navigates the tab to an Oxide extension page (or
  `about:preferences/addons/downloads/logins/protections`), the
  navigation is caught, the page underneath is restored, and the
  native surface opens instead. Kill switch: `oxide.native.intercept`.
- URL-bar shield / toolbar shield button → Shield sheet; green lock /
  identity box → site sheet. Keyboard: **Ctrl+Shift+O** panel,
  **Ctrl+Shift+S** Shield sheet, **Esc** closes.
- `OxideNative.open/shield/site/cert(win)` for other chrome code.

The extension HTML slices remain in the tree as internal fallback
only. Home (new-tab page), Reader (article view) and onboarding are
separate surfaces not opened from here.

## Honest limits

- AutoConfig ships in the install dir in this build; in the branded
  fork this same code must ship built into the chrome package
  (`chrome://oxide/content/…`) — AutoConfig is the delivery vehicle,
  not the final home. Some deep surfaces (Tor engine, sync transport,
  vault unlock, Reader) are still extension/full-build wiring; the
  panel says so instead of faking them.
- XHTML chrome `innerHTML` is XML: `<br>`, bare attributes and
  `<button>` elements silently break it — buttons are built via DOM.
  Places DB wrapper rejects literal `LIKE` clauses.
- Per-site JavaScript uses the `javascript` permission; cookie-banner
  auto-reject is an engine-global pref, not per-site. Darken/Widen/
  Sticky/Hide-element are frame-script CSS (real, but page-level).
- Certificate version/signature-algorithm/public-key are not exposed
  by `nsIX509Cert` in stock ESR and show "Not available" until the
  fork exposes them.

## Proof

Real window, compiled ESR, Xvfb, typed `oxide://shield` over
https://example.com (address bar still `example.com`), History with
real Places entries, Shield sheet both tabs, green lock + site sheet
+ certificate popup + WHOIS consent state:
`your_files/oxide-native-ui-2026-12-26/` via
`.linux-test/capture-native-ui.sh`. Sandbox note: egress proxy MITMs
TLS, so the certificate shown is the sandbox CA's real cert for
example.com (imported into the test profile only); on a user machine
the site's real CA cert shows. RDAP lookup was attempted from the
sheet but the sandbox network did not return it within the timeout.
