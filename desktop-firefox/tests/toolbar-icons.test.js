"use strict";
/* Toolbar icons (Qasim 2026-12-26): fingerprint=Identity,
   shield=duplicate of URL-bar logo (hidden), flame=Burn.
   Plain tooltips, native full-window click destinations. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };

check("duplicate shield toolbar icon hidden in CSS",
  native.includes("#shield_oxide_orin-browser-action{display:none"));
check("plain tooltips identity + burn",
  native.includes("Identity Shield — fingerprint protection") &&
  native.includes("Burn — wipe browsing data (asks first)"));
check("fingerprint click opens Identity popup, not Settings",
  /identity_oxide_orin-browser-action"\)\) \{[^}]*openIdentitySheet\(win,/s.test(native) &&
  native.includes('sheet.classList.add("identity-sheet")') &&
  native.includes("All Identity settings"));
check("burn flame opens confirm (Android), not the page",
  /burn_oxide_orin-browser-action"\)\) \{[^}]*openBurnConfirm\(win,/s.test(native));
check("shield click still opens shield sheet (logo path)",
  native.includes("openShieldSheet(win)"));
check("manifest titles plain",
  JSON.parse(read("identity/manifest.json")).browser_action.default_title
    .includes("fingerprint") &&
  JSON.parse(read("burn/manifest.json")).browser_action.default_title
    .includes("clear browsing data"));

// Header layout seed (Qasim 2026-12-26): designed icons restored,
// no duplicates, seeded once so user customization wins after.
const layout = native.match(/const TOOLBAR_LAYOUT = \[([\s\S]*?)\];/);
const ids = layout ? [...layout[1].matchAll(/"([^"]+)"/g)].map((m) => m[1]) : [];
check("header layout order back..extensions",
  JSON.stringify(ids) === JSON.stringify([
    "back-button", "forward-button", "stop-reload-button",
    "home_oxide_orin-browser-action", "urlbar-container",
    "identity_oxide_orin-browser-action",
    "burn_oxide_orin-browser-action", "downloads-button",
    "unified-extensions-button"]));
check("no duplicate home/shield in layout",
  !ids.includes("home-button") &&
  !ids.includes("shield_oxide_orin-browser-action") &&
  new Set(ids).size === ids.length);
check("layout seeded once, user choice respected after",
  native.includes('getBool("oxide.toolbar.layout.v1", false)') &&
  native.includes('setBool("oxide.toolbar.layout.v1", true)'));
check("no bookmark icon in toolbar (Qasim 2026-12-28)",
  !ids.includes("library_oxide_orin-browser-action") &&
  native.includes("#library_oxide_orin-browser-action{display:none") &&
  native.includes('getBool("oxide.toolbar.layout.v2", false)') &&
  !native.includes('"Bookmark button"'));
check("Bookmarks in three-dot menu directly under History",
  /"history", "History", "Ctrl\+H"[^\]]*\],\s*\["bookmark", "Bookmarks"/.test(native) &&
  /"oxide-appmenu-history"[\s\S]*?"oxide-appmenu-bookmarks"[\s\S]*?"oxide-appmenu-downloads"/.test(native));
check("springs + stock duplicates removed on seed",
  native.includes('"customizableui-special-spring1"') &&
  native.includes('"fxa-toolbar-menu-button"') &&
  native.includes("CUI.removeWidgetFromArea(id)"));
check("downloads icon not autohidden",
  native.includes('setBool("browser.download.autohideButton", false)') &&
  read("build/branding/oxide/pref/firefox-branding.js")
    .includes('pref("browser.download.autohideButton", false)'));
check("logo Shield visible on internal/Home, lock web-only",
  !native.includes('#urlbar[oxide-internal="true"] #oxide-shield-btn') &&
  native.includes('#urlbar[oxide-internal="true"] #oxide-lock{display:none'));
check("header icon colour text-c token dark + light, mirrored",
  native.includes("#nav-bar .toolbarbutton-1{color:var(--text-c) !important;") &&
  native.includes("--toolbarbutton-icon-fill:var(--text-c) !important;") &&
  native.includes("--text-c:#F4F4F6;") &&
  native.includes(":root.ox-light{--bg:#F4F4F6;") &&
  native.includes("--text-c:#17171A;") &&
  read("profile/chrome/userChrome.css")
    .includes("#nav-bar .toolbarbutton-1{color:var(--text-c)!important;"));
check("stock icon fill var explicit + ESR CUI module path",
  native.includes("--toolbarbutton-icon-fill:var(--text-c) !important;") &&
  native.includes("moz-src:///browser/components/customizableui/CustomizableUI.sys.mjs") &&
  !native.includes("resource:///modules/CustomizableUI.sys.mjs"));
check("stock glyph not crushed by icon padding (content-box)",
  native.includes("#nav-bar .toolbarbutton-1>.toolbarbutton-icon{box-sizing:content-box") &&
  native.includes("-moz-context-properties:fill"));
check("plain tooltips home/bookmarks/downloads/extensions",
  native.includes('["library_oxide_orin-browser-action", "Bookmark this page"]') &&
  native.includes('["downloads-button", "Downloads"]') &&
  native.includes('["unified-extensions-button", "Extensions"]'));

// Tor/Private windows (Qasim 2026-12-27): no Burn flame, no
// Bookmark/Library icon (Tor showed both beside the fingerprint
// because it is a normal window carrying the Tor container).
// Fingerprint/Downloads/Extensions/menu stay in both modes.
check("burn+library hidden in Tor window",
  native.includes('html[oxide-tor-window="true"] #burn_oxide_orin-browser-action') &&
  native.includes('html[oxide-tor-window="true"] #library_oxide_orin-browser-action'));
check("burn+library hidden in Private window",
  native.includes('html[privatebrowsingmode="temporary"] #burn_oxide_orin-browser-action') &&
  native.includes('html[privatebrowsingmode="temporary"] #library_oxide_orin-browser-action'));
check("bookmark star hidden in Tor+Private (no leaked bookmark)",
  native.includes('html[oxide-tor-window="true"] #star-button-box') &&
  native.includes('html[privatebrowsingmode="temporary"] #star-button-box'));
check("fingerprint/downloads/extensions not hidden in Tor/Private",
  !/oxide-tor-window[^}]*#identity_oxide_orin-browser-action[^}]*display:none/.test(native) &&
  !/oxide-tor-window[^}]*#downloads-button[^}]*display:none/.test(native) &&
  !/oxide-tor-window[^}]*#unified-extensions-button[^}]*display:none/.test(native) &&
  !/privatebrowsingmode[^}]*#identity_oxide_orin-browser-action[^}]*display:none/.test(native));

// Toolbar destinations (Qasim 2026-12-27): Library/Downloads/
// Extensions open Oxide's own pages, never stale hashes or the
// stock panels; internal slices hidden in the stock panel;
// fingerprint lands on the Identity Shield section reliably.
check("bookmark icon adds current page, folders separate",
  /library_oxide_orin-browser-action"\)\) \{[^}]*openAddBookmarkSheet\(win,/s.test(native) &&
  !native.includes("openBookmarksSheet") &&
  native.includes('menuHead(win, sheet, "Bookmark this page"') &&
  native.includes("bookmarkFolders()") &&
  native.includes('"+ New folder"') &&
  native.includes("P.bookmarks.insert({ parentGuid, title, url })") &&
  native.includes("P.bookmarks.update(") &&
  native.includes('openPanel(win, "bookmarks", { reuseCurrent: true })') &&
  native.includes('"bm-folder-head"') &&
  native.includes("Bookmarked — click to edit"));
check("downloads click opens max-5 popup, 6th row Show all",
  /closest\("#downloads-button"\)\) \{[^}]*openDownloadsSheet\(win,/s.test(native) &&
  native.includes('sheet.classList.add("downloads-sheet")') &&
  native.includes(".slice(0, 5)") &&
  native.includes("Show all downloads") &&
  native.includes('openPanel(win, "downloads")'));
check("downloads popup private/public lists never mix",
  native.includes("Downloads.PRIVATE : Downloads.PUBLIC") &&
  !native.includes("Downloads.getList(Downloads.ALL)"));
check("downloads popup Chrome-style flat, real file icons, hover actions",
  native.includes("#oxide-menu-sheet.downloads-sheet{width:360px") &&
  native.includes("background:#17171A;border-color:#2C2C32") &&
  native.includes('menuHead(win, sheet, "Downloads", "")') &&
  native.includes('[/^pdf$/, "#E5484D", "PDF"]') &&
  native.includes('[/^(ppt|pptx|odp)$/, "#E8710A", "PPT"]') &&
  native.includes('icon("moreVert", 17)') &&
  native.includes(".dl-item:hover .dl-actions") &&
  native.includes('"Remove from list"') &&
  !/downloads-sheet[^}]*linear-gradient/.test(native));
check("extensions click opens installed-list popup, not page/stock",
  /closest\("#unified-extensions-button"\)\) \{[^}]*openExtensionsSheet\(win,/s.test(native) &&
  native.includes('sheet.classList.add("extensions-sheet")') &&
  native.includes("Manage extensions"));
check("stock command swallowed for library/downloads/extensions",
  native.includes('t.closest("#unified-extensions-button"))) {'));
check("internal slices hidden in stock extensions panel",
  native.includes('#unified-extensions-panel [extension-id$="@oxide.orin"]') &&
  native.includes('#unified-extensions-panel [data-extensionid$="@oxide.orin"]'));
check("library slice no stale settings hash",
  !read("library/background.js").includes('"tabs/library"') &&
  read("library/background.js").includes('getURL("library.html")'));
check("shield drill pending across re-renders",
  native.includes("__oxideShieldDrill") &&
  native.includes("applyShieldDrill(win, body)") &&
  native.includes('if (surface === "shield")'));

console.log(`\ntoolbar-icons: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
