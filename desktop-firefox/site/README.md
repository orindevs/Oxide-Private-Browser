# Oxide Firefox — Site (Group C)

`site.html` (hash routes `#controls` `#boosts` `#permissions` `#certificate`)
+ `site.css` + `site.js` + `background.js`. Android OLED palette
(`docs/COLORS.md`), GoogleSansFlex bundled in `fonts/` (SIL OFL, same files
as Android `assets/fonts/`) with the Android Arabic/Devanagari/CJK system
fallback stack. Lucide-style SVG icons, no emoji UI, no fake data: the site
shown is a real open tab, counts/lists come from storage/APIs or show an
honest empty state.

## Real wiring
- Site picker: real open http(s) tabs (`browser.tabs`); reload/mute/pin/zoom
  act on the real tab (`tabs.reload/update/setZoom`).
- What loads: per-origin rules in `storage.local`, enforced synchronously in
  `background.js` via `webRequest.onBeforeRequest` blocking — block scripts /
  images / media / third-party requests, HTTPS upgrade redirect.
- Site data: real cookie count (`cookies.getAll`), clear removes cookies +
  `browsingData.remove` for that origin only.
- Boosts: Darken / Larger text / Comfortable width / Reduce motion / High
  contrast / custom CSS / zapped-element selectors injected with
  `tabs.insertCSS` on load and on toggle; Hide sticky bars via
  `tabs.executeScript`. Element picker injects a hover/click picker that
  reports the selector back over `runtime` messaging and persists it.
- Permissions: Ask/Block/Allow defaults + per-site exceptions in storage.
  Block for location/camera/microphone/notifications is enforced page-level
  (injected refusal of `geolocation`, `getUserMedia`,
  `Notification.requestPermission`).
- Certificate: captured from the live TLS connection in
  `webRequest.onHeadersReceived` via `webRequest.getSecurityInfo`
  (subject, issuer, validity, SANs, SHA-256 fingerprint, protocol, cipher),
  cached per host in storage. No HTTPS visit yet = honest empty state.
- Domain/WHOIS: host/domain/scheme/port parsed locally. RDAP lookup
  (`https://rdap.org/domain/<domain>`) is **opt-in, off by default**, only on
  button press, never automatic, and refused for Private (incognito) tabs
  and `.onion` hosts. Result is displayed, not stored.

## Honest limits
- Firefox WebExtensions have no `contentSettings` API: permission Allow/Ask
  cannot grant or pre-answer the browser's own prompt, and page-level Block
  injection can be refused by a strict site CSP. The browser prompt remains
  the backstop; the UI says so. True per-site permission control needs fork
  chrome code.
- Blocking rules apply from the next load of the site; already-loaded
  scripts/media are not retroactively removed.
- Darken is a filter inversion (images re-inverted), not a site theme;
  some sites will look off. Hide-sticky runs once at load; late-injected
  bars survive until reload.
- Certificate cache is per host from the last main-frame load this profile
  saw; it is labelled as such and never fabricated.
- `<all_urls>` + `webRequestBlocking` are required for the blocking/boost
  features. In the bundled fork this is first-party code; as a store
  extension it would need that justification.
- Tor tabs: this slice cannot see the private-tor slice's state; WHOIS is
  refused for incognito/`.onion`, but the fork must also hard-block it in
  Tor contexts at chrome level.
