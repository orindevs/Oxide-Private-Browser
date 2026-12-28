# Oxide Onboarding — FALLBACK ONLY (native chrome onboarding shipped)

Qasim 2026-12-26: "Real native onboarding no HTML." First-run onboarding
is now a native chrome overlay injected by
`build/autoconfig/oxide-onboarding.js` (loaded from `oxide.cfg`):
no tab, no URL, no HTML page, pref `oxide.onboarding.done`, real
engine prefs + default search engine. See
`build/patches/native-onboarding.md` for the audit table and fork plan.
This extension slice opens nothing on install/startup and has no
toolbar button; the page below is kept only as a dev fallback.

---
# Oxide Onboarding (Group D)

First-run screen: **"Your browser, your rules"** — search engine
(DuckDuckGo default, no Brave offered), Shield toggle (on), language
(16, incl. Arabic/Urdu RTL), accent colour. `background.js` opens it once
on `runtime.onInstalled` (reason `install`) until completed/skipped;
toolbar button reopens it. "Get started"/"Skip" mark completion and open a
new tab (Oxide Home via the home slice's new-tab override).

## Wiring / honesty
- Choices persist in `browser.storage.local` as `oxideOnboarding`
  `{completed, engine, shield, language, accent}`, plus the shared
  `oxideSettings` / `oxideSearch` shapes other slices use.
- **Cross-extension wiring (2026-12-26):** `storage.local` is private to
  `onboarding@oxide.orin`, so choices are pushed by external message:
  Shield master switch to `shield@oxide.orin`, engine/accent/language/
  Shield chip to `home@oxide.orin` (both whitelist this sender id).
  Home search uses the chosen engine via `browser.search.search`.
- DuckDuckGo being the actual browser default comes from
  `distribution/policies.json`, not from this page; picking another engine
  here only records the preference (WebExtensions cannot set the default
  search engine).
- No account/AI/VPN/crypto/ads/telemetry. Pineapple signature on screen.

## Files
`manifest.json` (MV2, id `onboarding@oxide.orin`, perms storage+tabs),
`background.js`, `onboarding.html/.css/.js`, `icon.svg`,
`toolbar-onboarding.svg`, `oxide-logo.svg`.

Font: GoogleSansFlex (same as Android, `fonts/` + OFL licence), system fallbacks for Arabic/Urdu/Devanagari/Bengali/CJK.
