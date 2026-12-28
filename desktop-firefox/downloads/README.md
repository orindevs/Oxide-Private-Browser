# Oxide Firefox — slice 9: Downloads / PDF / extensions

`downloads.html` + `downloads.css` + `downloads.js` — ember-glass internal
page matching slice 1 Home (`#121216` / `#1c1b19` / `#f5a524` / `#f5f1ea`).

Sections (left nav): Downloads, PDF viewer, Extensions, Userscripts,
Media sniffing. Main Downloads view also carries PDF + Extensions cards.

## Honest data
- No sample downloads/extensions are invented. In a plain preview the
  empty states show. As an extension page it lists real downloads via
  `browser.downloads` (pause/resume/open/show-in-folder, search filter,
  clear completed) and real extensions via `browser.management.getAll()`.
- Toggles persist locally (`localStorage` in preview; move to
  `browser.storage.local` + prefs when wired into the build).
- Private/Tor: downloads never listed, userscripts and media sniffing
  locked off — shown as disabled-on toggles, not user options.

## Wiring still owed (not done in this slice)
- Register as internal/extension page in the ESR build with
  `downloads` + `management` permissions; point toolbar/menu Downloads
  and `about:downloads`/`about:addons` routes at it (or restyle native).
- PDF toggles -> `pdfjs.disabled` / viewer prefs; ask-where -> 
  `browser.download.useDownloadDir`; media sniffing + userscript engine
  themselves are separate work — this slice is their UI only.
- "Browse add-ons" currently links addons.mozilla.org; rebrand/route
  once Oxide add-ons policy is decided. No extension is claimed bundled.
