"use strict";
/* Full-window internal pages, no big popup (Qasim 2026-12-26:
   "Everything inside this big pop up sheet should go away").
   Settings/Shield/History/... open as a full-window page in a tab
   (oxide://<name> in the address bar, sidebar shell, Back works);
   Shield icon + green lock keep their small anchored Android
   sheets; deeper changes go to the full Settings tab.
   Run: node tests/full-window.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;

let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (s, ...subs) => subs.every((x) => s.includes(x));

/* No big popup anywhere */
check("no dimmed overlay backdrop", !native.includes("rgba(6,6,8,.58)"));
check("no floating panel card sizing",
  !native.includes("width:min(1040px") && !native.includes("height:min(780px"));
check("no popup pin/close buttons",
  !native.includes("Pin panel open (docked drawer)") &&
  !native.includes('close.title = "Close (Esc)"'));
check("closePanel is a no-op (tab UI)",
  has(native, "full-window tab UI: nothing to dismiss"));
check("root fills content area below toolbar",
  has(native, "#oxide-native-root{position:fixed;left:0;right:0;bottom:0",
    ".panel{position:relative;width:100%;height:100%",
    "positionOxideRoot"));

/* Full-window internal tab model */
check("internal tab loads about:blank?oxide=<surface>",
  has(native, '"about:blank?oxide=" + surface', "isOxideInternalSpec",
    "oxideSurfaceOfSpec"));
check("address bar shows oxide://<surface>",
  has(native, "updateOxideUrlDisplay", "OxideCore.internalUrl(surface,") &&
  Core.internalUrl("settings", "general") === "oxide://settings/general" &&
  Core.internalUrl("shield") === "oxide://shield");
check("existing Oxide tab reused, no duplicates",
  has(native, "const existing = oxideTab(win)",
    "win.gBrowser.selectedTab = existing"));
check("surface switches navigate same tab (Back walks surfaces)",
  has(native, "loadOxideSurface(win, existing, surface)",
    "mountOxidePage(win, tab, internalSurface)"));
check("native page fills internal tab content area, hides on web tab",
  has(native, "syncOxideRootVisibility", 'root.style.display = "none"',
    'root.style.display = "flex"', "oxideInternalSpec(surface)"));
check("typed oxide:// navigates this tab; actions dropdown",
  has(native, "reuseCurrent: true", "PageActions.run(win, action)"));
check("toolbar/slice intercept restores page, opens tab/dropdown",
  has(native, "restore page", "if (action) PageActions.run(win, action)",
    "else openPanel(win, surface)"));
check("every NAV surface is a full-window surface",
  ["shield", "history", "bookmarks", "downloads", "burn",
   "vault", "sync", "library", "tabs", "spaces", "extensions", "site",
   "split", "settings", "about"]
    .every((id) => native.includes('["' + id + '",')) &&
  !native.includes('["tools",'));
check("Oxide Shield at top of sidebar",
  native.indexOf('["shield", "Oxide Shield"',
    native.indexOf("const NAV =")) <
  native.indexOf('["history", "History"',
    native.indexOf("const NAV =")));
check("sidebar collapse icons + hover + pin keep-open",
  has(native, "sidebar-collapsed", ".nav:hover{width:260px",
    "oxide.native.sidebarPinned"));
check("one universal Settings search centred on top",
  has(native, 'input.placeholder = "Search settings"',
    "settings-search-wrap", "main.insertBefore(wrap, head)"));
check("active highlight follows current surface/category only",
  has(native, "surface === \"settings\" && id === currentCat",
    "surface === \"shield\"",
    ".nav .shield-top{border:1px solid transparent"));

/* Android-parity small sheets */
check("shield icon opens small Shield sheet with master switch",
  has(native, "openShieldSheet", "bigtoggle", "Shields up",
    "tracking-protection-icon-container",
    "shield_oxide_orin-browser-action"));
check("shield sheet blocked count + Site controls/Boosts",
  has(native, "Blocked", "Site controls", "Boosts"));
check("shield sheet deeper -> full Oxide Shield tab",
  has(native, "Deeper changes open the full-window Settings tab",
    'siteBtn.addEventListener("click",\n        () => openPanel(win, "shield"))'));
check("green lock opens small site sheet cert/WHOIS/permissions",
  has(native, "openSiteSheet", "Certificate details",
    "Domain registration", "Allowed for this site", "oxide-lock"));
check("site sheet deeper -> full Oxide Shield tab",
  has(native, "Oxide Shield settings", "openPanel(win, \"shield\")"));
check("small sheets anchored, not full panel",
  has(native, "#oxide-shield-sheet,#oxide-site-sheet{position:fixed",
    "width:360px", "anchorSheet(win, sheet,"));
check("onboarding overlay untouched (separate file)",
  fs.existsSync(path.join(root, "build/autoconfig/oxide-onboarding.js")));

/* Page actions dropdowns */
check("menu sheet small anchored",
  has(native, "#oxide-menu-sheet{position:fixed", "width:340px",
    "anchorMenu(win, sheet, anchorEl)"));
check("qr fully visible size in sheet",
  has(native, "#oxide-menu-sheet .ox-qr{width:216px;height:216px"));
check("no Brave/AI added",
  !/brave search|chatgpt|perplexity|copilot|gemini/i.test(
    native.slice(native.indexOf("Page actions (Qasim"),
      native.indexOf("const SURFACES"))));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
