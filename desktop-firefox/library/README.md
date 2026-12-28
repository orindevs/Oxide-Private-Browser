# Oxide Library (extension slice)

Bookmarks, History, Reading List and RSS Feeds in one page
(`library.html#bookmarks|#history|#reading|#rss`), toolbar button
`toolbar-library.svg`, id `library@oxide.orin`.

## Wiring (real, not mocked)

- **Bookmarks** — `browser.bookmarks.getTree/search` data: real folders
  (Toolbar/Menu/Other + user folders, nested), add (`bookmarks.create`),
  rename (`bookmarks.update`), delete (`bookmarks.remove`), JSON export
  of the real bookmark list. Live-updates on `bookmarks.onCreated/Removed`.
- **History** — `browser.history.search` (up to 1000 entries, http/https
  only), grouped Today/Yesterday/by date, real visit counts and times,
  per-item delete (`history.deleteUrl`), clear by range
  (`history.deleteRange`, confirmed). Private/Tor tabs never enter
  history in the engine, so they never appear here.
- **Reading List** — encrypt-on-write in `storage.local` (`oxideEnc:readingList` envelope; see below). Add via
  "Add current page" (background tracks the last non-private web tab in
  `lastWebTab`, since the Library tab itself is active when clicked) or
  the right-click "Save to Reading List" context menu (page + link).
  Mark read/unread, remove, All/Unread/Read filter.
- **RSS Feeds** — subscriptions + cached posts encrypt-on-write in
  `storage.local` (`oxideEnc:rssFeeds`). Subscribe/refresh fetches the feed URL directly
  (`fetch`, `credentials:"omit"`) after the user grants the optional
  per-origin host permission (`optional_permissions: <all_urls>`,
  requested per feed origin only). RSS 2.0 and Atom parsed with
  `DOMParser`; errors are shown on the feed card, never hidden.
- **Favicons** — real `tab.favIconUrl` from open tabs, matched by
  origin. Sites with no open tab get a letter tile derived from the
  real hostname. No favicon is fetched from a third-party service
  (that would leak browsing history) and none is guessed.

- **Encrypted storage** — `readingList`, `pageWatches`, `rssFeeds`,
  `bookmarkTags` and `lastWebTab` go through `oxide-library-store.js`
  + `oxide-encrypted-store.js` (copied verbatim from `../shared/`):
  AES-256-GCM envelopes under `oxideEnc:` in `storage.local`, HKDF
  device key as a non-extractable CryptoKey in IndexedDB (raw bytes
  never stored). Legacy plaintext migrates on first run
  (encrypt-verify-delete). No IndexedDB = writes fail closed, never
  plaintext; losing the IndexedDB key makes ciphertext unrecoverable,
  so clear/Burn must clear both stores together. Bookmarks/history
  themselves remain in the engine's Places store (not this slice).

## Honest limits

- History is capped at the 1000 most recent entries in this page
  (engine keeps more; search filters the loaded set).
- RSS: no unread tracking yet. Feeds behind login/cookies will fail,
  by design (`credentials:"omit"`).
- Reading List stores title/URL only — no offline article copy yet
  (that belongs with the Reader slice).
- Bookmark import: Import button parses Netscape HTML (Firefox/Chrome/
  Safari export, folders preserved) and JSON (Oxide export + Chrome tree)
  via `import-parse.js` (node-tested), dedupes by URL, lands under Other
  Bookmarks. RSS discovery: "Find feeds on current site" fetches the last
  web tab and lists its advertised RSS/Atom links; background alarm
  auto-refreshes subscribed feeds every 6h where permission was granted.
- "Add current page" uses the last web tab the background saw; if none
  was seen this session it says so instead of saving the Library page.
- Unsigned XPI like the other slices: ESR + sideload only until AMO
  signing / bundled distribution (see `../TEST-REPORT.md`).
- Fresh stock-ESR profiles ship a default "Mozilla Firefox" bookmarks
  folder (Get Help / Customize Firefox / …). The Library shows real
  bookmarks, so it shows those too — the fork/profile layer must stop
  creating them (branding defaults), the slice does not hide user data.
  In the 2026-12-26 capture profile that folder was deleted through the
  bookmarks API, as a user would, before adding one DuckDuckGo bookmark
  through the Add bookmark form.
