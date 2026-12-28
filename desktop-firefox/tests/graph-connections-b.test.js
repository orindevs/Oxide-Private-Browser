"use strict";
/* Graph-connections B (2026-12-27): orphaned/misrouted surfaces.
   Main-menu act() recursion, Tools palette, Reader door, Library
   RSS/Page-Watch doors, split-view key. Run:
   node tests/graph-connections-b.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const toolsBg = read("tools/background.js");
const libBg = read("library/background.js");
const readerBg = read("reader/background.js");
const Core = (require(path.join(root,
  "build/autoconfig/oxide-native.js")), globalThis.OxideCore);
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };

/* CRIT-06: clearStuckToolbarOpen must not call itself. */
const clearBody = native.slice(
  native.indexOf("function clearStuckToolbarOpen"),
  native.indexOf("function closeSheets"));
check("clearStuckToolbarOpen has no self-recursion",
  (clearBody.match(/clearStuckToolbarOpen\(/g) || []).length === 1);
check("closeMainMenu still clears stuck toolbar state",
  native.includes("function closeMainMenu") &&
  native.includes("clearStuckToolbarOpen(win);"));

/* Split view: Shift+\ reports "|" on US layouts. */
check("Ctrl+Shift+| (shifted backslash) fires split",
  Core.shortcutAction({ key: "|", ctrlKey: true, shiftKey: true,
    altKey: false, metaKey: false }) === "split");

/* Tools palette is a page view, never the screenshot dropdown. */
check("routeAction: tools/palette/userscripts are not actions",
  Core.routeAction("tools") === null &&
  Core.routeAction("palette") === null &&
  Core.routeAction("userscripts") === null &&
  Core.routeAction("screenshot") === "screenshot");
check("actionForSpec: palette hash shows Tools page (null)",
  native.includes('if (/pdf|print/.test(hash)) return "print";') &&
  !native.includes('return "screenshot";\n  }\n  function surfaceForSpec'));
check("tools slice opens own page preserving view hash",
  toolsBg.includes('"tools.html" + (hash ? "#" + hash : "")') &&
  !toolsBg.includes("settings.html#extensions/tools\"") &&
  toolsBg.includes('openTools("palette")'));
check("native Tools door + main-menu row + typed routes",
  native.includes("function openToolsPage") &&
  native.includes('openToolsPage(win, "palette")') &&
  native.includes('m[1] === "userscripts"'));

/* Reader door: main menu + context menu + typed route + bridge. */
check("Reader reachable: menu, context, oxide://reader",
  native.includes('"Reader view", "F9"') &&
  native.includes('item("reader-view", "Reader view"') &&
  native.includes('case "reader-view": return openReaderView(win);') &&
  native.includes('m[1] === "reader") openReaderView(win)'));
check("reader slice answers native storage command",
  readerBg.includes("oxideReaderCommand") &&
  readerBg.includes("extractFromTab(target)"));

/* Library RSS/Page Watch reachable from native Library. */
check("native Library links RSS + Page Watch sub-pages",
  native.includes('["RSS feeds", "rss", "rss"') &&
  native.includes('["Page Watch", "eye", "watch"') &&
  native.includes("function openLibraryPage"));
check("library.html#rss|watch|reading not collapsed to summary",
  native.includes('["rss", "watch", "reading", "reading-list"]'));
check("typed oxide://rss / page-watch / reading-list route",
  native.includes('m[1] === "rss") openLibraryPage(win, "rss")') &&
  native.includes('openLibraryPage(win, "watch")') &&
  native.includes('openLibraryPage(win, "reading")'));
check("context Watch-this-page -> encrypted store via command",
  native.includes('item("page-watch", "Watch this page for changes"') &&
  native.includes('case "page-watch":') &&
  libBg.includes("oxideLibraryCommand") &&
  libBg.includes('libStore.set("pageWatches", pageWatches)'));

/* 17 extension slices inventory (F-121). */
const slices = fs.readdirSync(root).filter((d) =>
  fs.existsSync(path.join(root, d, "manifest.json")));
check("17 extension slices with manifests", slices.length === 17);
check("every slice manifest has gecko id + background or page",
  slices.every((d) => {
    const m = JSON.parse(read(d + "/manifest.json"));
    return m.browser_specific_settings &&
      m.browser_specific_settings.gecko.id &&
      (m.background || m.options_ui || m.browser_action ||
       m.sidebar_action || m.chrome_url_overrides);
  }));

console.log(`\ngraph-connections-b: ${pass}/${pass + fail} pass`);
process.exit(fail ? 1 : 0);
