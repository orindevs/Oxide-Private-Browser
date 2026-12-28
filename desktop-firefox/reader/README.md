# Oxide Reader + Translate — slice 8

UI slice for PLAN.md feature 8: **Reader, Translate (Bergamot offline +
Google default-on in normal windows, never private/Tor)**. Ember-glass chrome/panel over a solid
article column, matching slice 1 (`home/`) colours: `#121216` bg,
`#1c1b19` surface, `#f5a524` ember, `#f5f1ea` text. Lucide-style stroke
icons, no emoji (pineapple signature excepted).

## Files
- `reader.html` / `reader.css` / `reader.js` — standalone review page:
  address-bar Reader + Translate buttons, article, translate panel,
  appearance panel, Listen card.
- `prefs.js` — profile prefs to merge into `profile/user.js` at
  integration (kept separate while slices land in parallel).

## What works in this slice (open `reader.html`)
- **Appearance**: Light / Sepia / Dark / Black themes, text size stepper,
  Serif/Sans, column width and line-spacing sliders — persisted
  (localStorage here; `reader.*` prefs in the build).
- **Translate**: From/To pickers, engine choice — **Google Translate**
  (default in normal windows, "Online" badge, copy says page text is
  sent when you tap Translate) vs **Offline · Bergamot** ("On-device"
  badge, pack status). Stored choice wins.
  Guard note: never in Private or Tor tabs. "Always translate" checkbox.
  Demo translation is a hand-written EN→UR sample (full RTL flip +
  Show original); other target languages honestly say a pack download is
  needed first.
- **Listen**: on-device `speechSynthesis`, speed picker, stops on leave.
- **Honest gated note**: sign-in-wall banner — Reader shows only what
  loaded (same rule as Oxide Android 1.2.6 Reader fix), dismissible.
- Reading-progress bar, panel toggles from the address bar, responsive
  stacking under 980px.

## Integration (not in this slice)
- Firefox already ships Reader View (Readability, `about:reader`) and
  offline Translations (Bergamot). The build skins those surfaces with
  this UI and sets `prefs.js` defaults — no reimplementation.
- Google engine + Private/Tor guard are chrome-level code: Google on
  by default in normal windows, only on explicit Translate tap (stored
  choice wins, per Qasim 2026-12-26), translation fully off in
  Private/Tor regardless.
- Verify `reader.*` / `browser.translations.*` pref names against
  ESR 153 `about:config` before shipping.
- Sample article removed 2026-12-26: toolbar click extracts the real
  article from the active tab (own scorer, loaded content only, held in
  background memory, never disk); no article = honest empty state with
  Read-current-page. Translate uses built-in Bergamot surface or default-on
  Google (normal windows), never for Private source articles.
