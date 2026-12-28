# Native onboarding (no HTML page, no URL)

Qasim, 2026-12-26: "Real native onboarding no HTML."

## Audit: before

| Aspect | Before (extension slice) | Native target |
|---|---|---|
| Surface | `onboarding.html` in a tab (extension HTML page) | Chrome UI in the browser window |
| Address bar | `moz-extension://<uuid>/onboarding.html` underneath, `oxide://welcome` display via AutoConfig | No onboarding URL at all; bar shows Home underneath |
| Trigger | `runtime.onInstalled` in the extension, storage flag | First run only, pref `oxide.onboarding.done` |
| Choices | Persisted in extension storage; Shield/Home via external messages (wired 2026-12-26), search engine could not be set by an extension | Real engine prefs + `Services.search` default engine |
| Finish | Navigated the tab to `about:newtab` | Overlay closes, Home already underneath, same window |
| Re-run | Toolbar button reopened the HTML page | `oxide://welcome` + Enter, or Settings > About > Run setup again (pref reset) |

## Now (stock ESR, shipped in this tree)

`build/autoconfig/oxide-onboarding.js`, loaded by a minimal hook at the
end of `oxide.cfg` (`Services.scriptloader.loadSubScript` from beside
the binary, next to `oxide.cfg`). Privileged chrome code injects an
overlay directly into the browser window DOM (`browser.xhtml`), below
the tab/address bar. No navigation, no tab, no URL, no
`moz-extension://`, no HTML page. Steps: Welcome / Shield / Search
engine / Finish, Android colours (`#121214`/`#1C1C1F`/`#FF6B2B`),
Lucide-style inline SVG icons, system font stack (GoogleSansFlex is
bundled per-slice, not in chrome; fork can register it chrome-wide).

Choices write real prefs: `privacy.trackingprotection.enabled` (+pbmode),
`privacy.fingerprintingProtection` +
`privacy.trackingprotection.fingerprinting.enabled` (the pair moves
together, like Settings), `privacy.globalprivacycontrol.enabled`,
`network.cookie.cookieBehavior` + `.pbmode` (5 total cookie
protection), homepage/new-tab prefs, and the default search
engine through `Services.search` (only installed engines are listed).
Skip = defaults (Shield on, DuckDuckGo). Finish/skip sets
`oxide.onboarding.done=true`; it never shows again unless re-run.
Never in Private/Tor windows.

The onboarding extension slice is out of the first-run path: background
opens nothing, toolbar button removed, page kept only as a dev fallback
so old links do not break. It can be dropped from `build-xpis.py`
SLICES once the coordinator confirms nothing references it (Settings
nav is another agent's surface).

Honest limits in stock ESR:
- AutoConfig is the delivery vehicle: `oxide.cfg` +
  `oxide-onboarding.js` must ship beside the binary (packaging step,
  same as the oxide:// layer). If the file is missing, the browser
  still starts; onboarding simply does not appear.
- Shield on/off here writes engine prefs; the Shield extension's own
  toggle state is separate storage a chrome overlay cannot write
  cleanly. Defaults agree (on). Single source of truth is
  `privacy.trackingprotection.enabled` — no separate shield-enabled
  pref is written (nothing read one; removed 2026-12-26). Picking a
  level turns Shield extras on; a re-run finish without picking
  never forces extras/homepage/search the user set in Settings.
  Unpicked theme finishes as System, never frozen Light/Dark.
- Search engine list = engines installed in the build; adding
  Mojeek/Startpage/etc. is a distribution/policy decision.

## Fork (branded recompile)

1. Ship `oxide-onboarding.js` in the chrome package
   (`browser/base/content/oxide-onboarding.js`, loaded from
   `browser.xhtml`/`browser.js` init) instead of AutoConfig; delete
   the loader hook from `oxide.cfg`. Same overlay code, built-in.
2. Register GoogleSansFlex chrome-wide so onboarding (and all native
   surfaces) use the Android font.
3. Optionally register `about:oxide-welcome` as a privileged about
   page that opens the same overlay (never a web/extension page), for
   Settings > About > Run setup again and support links. Address bar
   entry, if any, is the browser's own `about:` name like
   `about:welcome` — still no HTML website, no extension UUID.
4. Wire Shield/Home/Identity to read the onboarding prefs
   (`privacy.trackingprotection.enabled`, `oxide.search.engine`)
   through the chrome bridge so there is one source of truth.
5. Suppress Firefox's own first-run surfaces in branding prefs
   (`browser.aboutwelcome.enabled=false` already in `profile/user.js`,
   `OverrideFirstRunPage`/`OverridePostUpdatePage` empty in policies).
