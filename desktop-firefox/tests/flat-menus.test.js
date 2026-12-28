"use strict";
/* Flat menus/sheets (Qasim 2026-12-26 "thick background and weird",
   "same others also"): one surface, transparent rows, no duplicates. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const uc = read("profile/chrome/userChrome.css");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

check("XUL menu rows transparent, no pill bg/border/margin",
  has(native, "menupopup menuitem,menupopup menu{",
    "background:transparent !important;border:0 !important;",
    "margin:0 !important;box-shadow:none !important;"));
check("hover row only subtle highlight",
  has(native, "menupopup menuitem:hover", "background:#2A2A2E !important"));
check("userChrome no thick menuitem background",
  !uc.includes("menupopup,menuitem,menu{background") &&
  has(uc, "menupopup menuitem,menupopup menu{background:transparent!important"));
check("HTML context + dropdown rows flat full-width, brand hover",
  has(native, "#oxide-context-menu .citem:hover",
    "padding:var(--sp-1) var(--sp-3) !important;",
    "border-radius:var(--r-md) !important;min-height:var(--sp-8) !important;",
    "#oxide-menu-sheet .mitem:hover,#oxide-menu-sheet .mitem:focus{",
    "background:var(--brand-hover) !important;color:var(--text-c) !important;"));
check("app menu rebuilt single Oxide menu, stock duplicates gone",
  has(native, "oxide-appmenu-root", "while (body.firstChild) body.firstChild.remove()",
    '"oxide-appmenu-print"', '"oxide-appmenu-translate"') &&
  (native.match(/oxide-appmenu-print/g) || []).length === 1 &&
  (native.match(/oxide-appmenu-translate/g) || []).length === 1);
check("app menu icon every row + Oxide entries",
  has(native, 'b.setAttribute("image", iconDataUri(ic))',
    '"Your Oxide"', '"Tools and actions"', '"Quit"'));
check("sheets compact flat, no grab handle, light tiles",
  has(native, "width:360px", ".ox-sheet .grab{display:none}",
    "background:rgba(255,255,255,.03)") &&
  !native.includes(".ox-sheet{background:rgba(0,0,0,.42)"));
check("lock sheet Click not Tap, no WHOIS for IP/local",
  native.includes("Click to look up who registered") &&
  !native.includes("Tap to look up") &&
  has(native, 'h === "localhost"', "/^\\d{1,3}"));
check("empty bookmarks placeholder hidden",
  has(native, "#PlacesToolbarEmpty", "display:none !important") &&
  uc.includes("#PlacesToolbarEmpty"));
check("permission/find/suggestions flat surfaces",
  has(native, "#notification-popup", "findbar{", ".urlbarView-row{"));
check("settings categories in sidebar + shield drill-in, not one long scroll",
  has(native, "function drillify", "setupSettingsCategories(win, body)",
    'drillify(win, body, "Oxide Shield"', "drillrow", "backrow"));
check("main menu Chrome top icon row + zoom row + Burn",
  has(native, "oxide-appmenu-toprow", "oxide-menu-topbtn",
    "oxide-appmenu-zoomrow", '"oxide-appmenu-burn"'));
check("real logo SVG arcs, no CSS circle mark",
  has(native, 'viewBox="0 0 200 200"', "M33.2 88A60") &&
  !native.includes("border-top-color:transparent;transform:rotate(40deg)"));
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
