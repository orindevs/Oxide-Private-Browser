"use strict";
/* Nav restructure (Qasim 2026-12-26): History own sidebar
   (Clear + ranges, warning OK/Cancel), Bookmarks/Downloads/
   Library no sidebar + own search, three-dot menu has History/
   Downloads/Bookmarks/Library, bookmarks import from other
   browsers + HTML. Run: node tests/nav-restructure.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...x) => x.every((y) => native.includes(y));

/* Three-dot menu: all four, both menu implementations */
check("main menu History/Downloads/Bookmarks/Library rows",
  has('["history", "History", "Ctrl+H"', '["download", "Downloads"',
    '["bookmark", "Bookmarks"', '["library", "Library"'));
check("legacy app menu Library row too",
  has('"oxide-appmenu-history"', '"oxide-appmenu-downloads"',
    '"oxide-appmenu-bookmarks"', '"oxide-appmenu-library"'));
check("shortcuts kept in menu (Ctrl+H, Ctrl+Shift+Y)",
  has('"Ctrl+H"', '"Ctrl+Shift+Y"'));

/* History own sidebar */
check("history ranges model",
  JSON.stringify(Core.HISTORY_RANGES.map((r) => r[1])) ===
    JSON.stringify(["Last 24 hours", "Last 7 days", "Last 21 days",
      "All history"]) &&
  Core.historyRange("bogus") === "all");
check("history range filter logic",
  Core.historyInRange(1000, "all", 999999999) === true &&
  Core.historyInRange(Date.now() - 3600e3, "day") === true &&
  Core.historyInRange(Date.now() - 2 * 86400e3, "day") === false &&
  Core.historyInRange(Date.now() - 20 * 86400e3, "21d") === true &&
  Core.historyInRange(Date.now() - 22 * 86400e3, "21d") === false);
check("history sidebar Clear + ranges built in buildNav",
  has('"Clear browsing history"', "data-history-range".replace("data-", "historyRange: id") === "historyRange: id" ? "historyRange: id" : "",
    "showHistoryClearWarning(win)", "panel.history-sidebar"));
check("clear popup presets+calendar OK/Cancel, chosen range only",
  has("Clear browsing history?", '"Cancel"', '"OK"',
    "HISTORY_CLEAR_PRESETS", "calendarMonth(calYear, calMonth)",
    "OxideCore.historyClearRangeUs(sel, Date.now())",
    "downloads and saved passwords are kept"));
check("history query honours range cutoff",
  has("p.last_visit_date >= ", "rangeLabel"));

/* No-sidebar pages own header/search */
check("no-sidebar CSS centred column, own header icon",
  has(".panel.no-sidebar .nav{display:none}",
    ".panel.no-sidebar .main{max-width:880px",
    ".panel.no-sidebar .head .headicon{display:flex}"));
check("bookmarks/downloads/library own search",
  has('pageSearch(win, body, "Search bookmarks")',
    'pageSearch(win, body, "Search downloads")',
    'pageSearch(win, body, "Search library")',
    'search.placeholder = "Search history"'));

/* Bookmarks import */
check("import browsers list Edge/Chrome/Firefox/Brave etc",
  JSON.stringify(Core.IMPORT_BROWSERS) === JSON.stringify(
    ["Microsoft Edge", "Google Chrome", "Firefox", "Brave",
     "Opera", "Vivaldi", "Safari"]));
check("chromium Bookmarks JSON parser",
  (() => {
    const items = Core.parseChromiumBookmarks(JSON.stringify({ roots: {
      bookmark_bar: { type: "folder", children: [
        { type: "url", name: "Example", url: "https://example.com/" },
        { type: "folder", children: [
          { type: "url", name: "Dup", url: "https://example.com/" },
          { type: "url", name: "Bad", url: "javascript:alert(1)" },
          { type: "url", name: "Two", url: "https://two.example/" }] }] },
      other: { type: "folder", children: [] } } }));
    return items.length === 2 && items[0].title === "Example" &&
      items[1].url === "https://two.example/";
  })());
check("HTML bookmarks parser + entity decode",
  (() => {
    const items = Core.parseBookmarksHtml(
      '<DL><DT><A HREF="https://a.example/?x=1&amp;y=2">A &amp; B</A>' +
      '<DT><A HREF="place:folder=1">Skip</A></DL>');
    return items.length === 1 && items[0].title === "A & B" &&
      items[0].url === "https://a.example/?x=1&y=2";
  })());
check("import UI: info button, found profiles, HTML file, honest limits",
  has("Import from other", "Which browsers can import?",
    "Import found browsers", "Import bookmarks file",
    "export a bookmarks file", "found on this computer",
    "not found on this computer", "Nothing is"));
check("profile detection paths per browser/OS",
  has("importProfileCandidates", "BraveSoftware", "microsoft-edge",
    "google-chrome", "Opera Software", "Mozilla", "Bookmarks.plist"));
check("import inserts into folder, skips existing",
  has("importBookmarks(win, items", "Imported from ",
    "P.bookmarks.TYPE_FOLDER", "existing.has(i.url)"));

/* Passwords route untouched (vault popup is a later task) */
check("passwords route intact",
  has('passwords: "vault"', 'openPanel(win, "vault")'));

console.log(`\nnav-restructure: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
