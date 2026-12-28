# Oxide Tools (`tools@oxide.orin`)

One extension slice, six screens (left nav in `tools.html`, hash-routed):
Translate, Media, PDF, Extensions, Userscripts, Command palette
(+ page tools: find in page, zoom, print, screenshot, share/QR).
Toolbar button and `Alt+Shift+T` open Tools; `Alt+Shift+K` opens the palette (Alt+Shift+P is Screenshot).
Colors are the Android OLED tokens (`docs/COLORS.md`); font is the Android
GoogleSansFlex (bundled in `fonts/`, SIL OFL licence included) with
Noto Arabic/Devanagari/CJK/Urdu/Bengali system fallbacks, same as Android.
Lucide-style stroke SVG icons, no emoji UI, no fake data — every list is
real browser state or an honest empty state.

## What is really wired (WebExtension APIs)

- **Translate** — engine choice + Google switch + target language in
  `storage.local`. Google Translate is **on by default in normal
  windows** (Qasim 2026-12-26; stored choice wins); it is used only
  when the user taps Translate, and **never for a private (incognito)
  tab** — that path falls
  back to on-device with a notice. Tor windows are private windows in this
  fork, so they are covered by the same guard (the extension API cannot
  distinguish Tor from private; if the fork later exposes Tor tabs as
  non-incognito, this guard must be extended in chrome code).
  On-device = Firefox/Bergamot built-in translator (`about:translations`
  opened in a tab; selected/pasted text is copied to the clipboard for
  pasting there). Honest limit: **extensions cannot invoke Bergamot page
  translation directly** — whole-page offline translation still goes through
  the address-bar translate icon / built-in UI until the fork wires it in
  chrome code. Context menu: "Translate selection with Oxide".
- **Media** — `webRequest.onHeadersReceived` observes response headers only
  (never bodies/cookies) and records direct video/audio files
  (content-type or extension) in `storage.local`, capped at 50, deduped,
  with a toolbar badge count. **Private tabs are never recorded.**
  Download/queue use the real `downloads` API. Honest limits:
  **detection only** — HLS/DASH streams (`.m3u8`/`.mpd`) are labelled
  "Stream — not downloadable", and YouTube/googlevideo/Netflix/Disney+/
  Hulu/Prime Video/Spotify hosts are skipped entirely (no DRM or streaming
  extraction). No transcoding, no format conversion, no site-specific
  extractors (no yt-dlp equivalent). Queue downloads run sequentially via
  `downloads.download`; per-file progress lives in the Downloads slice.
- **PDF** — downloaded PDFs from real `downloads.search` history
  (open / show-in-folder via `downloads.open`/`show`), open a local file in
  the built-in PDF viewer (blob URL tab), and "Save current page as PDF"
  via `tabs.print()` (user picks Save to PDF). Honest limit: **no merge,
  split, annotate or edit** — that needs a bundled PDF library decision;
  the UI says so instead of showing dead buttons.
- **Extensions** — real `management.getAll()` list (extensions + themes,
  real icons/versions/ids), enable/disable via `management.setEnabled`,
  remove via `management.uninstall` after confirm. Self and
  `mayDisable=false` entries are locked. No install-from-web flow here.
- **Userscripts** — user scripts in `storage.local` (name, glob match
  pattern, code, on/off), syntax-checked on save, injected with
  `tabs.executeScript` at `document_idle` on matching http/https pages,
  plus "Run now" on the most recent web tab. **Never in private tabs.**
  Honest limits: simple engine — no GM_* APIs, no `@require`/resource
  downloads, no metadata-block parsing, no sandbox isolation (scripts run
  in the page context the API provides), match is a plain glob, not full
  match-pattern semantics.
- **Command palette + page tools** — real open-tab list (`tabs.query`,
  favicons, switch on click), command search, and for the most recent web
  tab: find in page (`find.find` + `highlightResults`, real match count),
  zoom (`tabs.getZoom`/`setZoom`), print (`tabs.print`), screenshot
  (`tabs.captureVisibleTab` → PNG in Downloads; switches to the tab,
  captures, switches back), copy link, Reader (`tabs.toggleReaderMode`),
  and **Share QR generated locally** by `qr.js` (byte mode, ECC M,
  versions 1–6; links over 106 bytes show an honest "too long" state
  instead of calling a QR service). QR encoder verified by an independent
  decode check (payload round-trip + Reed–Solomon syndromes).

## Permissions, and why

`tabs` (palette/target tab), `storage` (settings, media list, scripts),
`downloads` (media/PDF/screenshot), `management` (extensions screen),
`webRequest` + `<all_urls>` (media detection headers + userscript
injection on user-chosen sites), `contextMenus`, `find`, `clipboardWrite`.
Nothing is sent anywhere by this slice except the explicitly opted-in
Google Translate navigation and downloads the user starts. No AI, VPN,
crypto, ads, accounts or telemetry. DuckDuckGo remains the browser default
search (set by distribution policies, untouched here).

## Coordinator notes

- Not added to `build-xpis.py` SLICES or `dist/` (per task); add `"tools"`
  to SLICES to ship it. The XPI will be ~540 KB, mostly the four
  GoogleSansFlex TTFs (same as Android).
- Screenshots: `your_files/oxide-firefox-rest-2026-12-26/tools/`
  (translate/media/pdf/extensions/userscripts/palette), real full Firefox
  ESR window under Xvfb, same method as `TEST-REPORT.md`.
