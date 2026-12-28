# oxide:// scheme — display layer now, real protocol in the fork

Qasim, 2026-12-26: *"It shouldn't be moz it should be Oxide"* /
*"Everywhere moz firefox oxide."* (Bookmarks screenshot showed
`moz-extension://be99a0c4-…/library.html#bookmarks` in the address bar.)

## Why it said moz-extension

The Oxide slices are WebExtensions in the stock-ESR build, and Gecko
addresses every extension page as `moz-extension://<per-install-uuid>/…`.
That scheme string is hard-coded in the engine
(`netwerk/protocol/res/ExtensionProtocolHandler.cpp`:
`#define EXTENSION_SCHEME "moz-extension"`, registered in
`netwerk/base/nsNetUtil.cpp`). No extension API, pref, enterprise policy
or `userChrome.css` can rename it — anyone claiming a settings toggle
does this is faking it.

## What ships now (stock-ESR build): `build/autoconfig/`

`oxide.cfg` (AutoConfig, loaded via `defaults/pref/autoconfig.js`) is
privileged chrome code shipped in the install dir. It:

- shows every Oxide internal page as `oxide://<name>` in the address
  bar (`oxide://bookmarks`, `oxide://history`, `oxide://shield`,
  `oxide://settings`, `oxide://identity`, …), the status-bar link
  preview, and labels the identity chip **Oxide**;
- maps the built-in pages Oxide routes to the same way
  (`about:preferences` → `oxide://settings`, `about:addons` →
  `oxide://extensions`, `about:config` → `oxide://config`,
  `about:translations` → `oxide://translate`, …);
- resolves a typed/pasted `oxide://<name>` + Enter to the real page,
  so the address users see is the address that works;
- never touches normal web addresses, and never rewrites the field
  while the user is editing a different address.

Honest limit: underneath, the URI is still `moz-extension://…` (copying
a link from inside a page, devtools, and `browser.tabs` API results can
still reveal it). The display layer is real chrome behaviour, not an
edited screenshot, but it is not yet a real protocol.

## Fork patch (branded recompile): register a real `oxide:` handler

Do **not** rename `EXTENSION_SCHEME` — that breaks every third-party
extension, AMO signing assumptions, and WebExtension compat checks that
match on `moz-extension:`. Instead, in the ESR tree:

1. Add `netwerk/protocol/res/OxideProtocolHandler.{h,cpp}` modelled on
   `ExtensionProtocolHandler`/`MozSrcProtocolHandler`: a substituting
   handler for scheme `oxide` that resolves `oxide://<name>` through the
   same route table as `oxide.cfg` to the bundled slice's
   `moz-extension://<uuid>/<page>` (or, once slices are built-in chrome
   pages, to `chrome://oxide/content/<page>`), and register it in
   `netwerk/build/nsNetModule.cpp` + `nsNetUtil.cpp` scheme dispatch.
2. Point the slices' own navigation (toolbar buttons, `tabs.create`,
   new-tab override) at `oxide://…` so the internal URI never surfaces.
3. Keep `oxide.cfg`'s mapping for `about:` pages until those are
   rebranded in source (About/preferences/addons strings are part of the
   branding checklist in `build/README.md`).
4. Verify: fresh profile, every toolbar button and Settings route shows
   `oxide://…`; typing each `oxide://<name>` works; a third-party
   extension page still shows its own `moz-extension://` (correct —
   that is not Oxide); grep `omni.ja` for user-visible
   Firefox/Mozilla/moz- strings per the branding checklist.

## Everywhere-else audit (2026-12-26)

User-visible Firefox/Mozilla/moz- in the slices themselves: **none** in
HTML/JS UI text (grep clean; internal code checks for `moz-extension:`
only to label tabs "Oxide page"). Remaining visible sources were all
stock-engine chrome: the address bar (fixed above), the default
"Mozilla Firefox" bookmarks folder (now suppressed with the
`NoDefaultBookmarks` policy in both `policies.json` files), the
identity-chip label (now "Oxide"), and deeper About/menu strings that
only the branded recompile removes (checklist in `build/README.md`).
Legal/compat survivors that must stay: MPL/trademark disclaimer in
`brand.*`, `browser_specific_settings.gecko` manifest keys, policy/pref
names (`DisableFirefoxAccounts`, `browser.tabs.firefox-view`, …), and
engine file names in the branding overlay (`firefox.ico`,
`firefox-branding.js`) that upstream build files reference by name.
