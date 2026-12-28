"use strict";
/* Polish batch 2 (Qasim 2026-12-26 15:18): Chrome-quality rounded
   context menus, Google-model lock sheet, top-five pills anchored
   tight under the three-lines button. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const uc = read("profile/chrome/userChrome.css");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

check("native menupopup opaque Oxide surface, rounded, no black frame",
  has(native, "menupopup::part(arrowscrollbox){background:var(--menu-bg) !important;",
    ":root{--menu-bg:#1C1C1F}",
    "border-radius:var(--r-lg) !important;padding:var(--sp-1) !important;",
    "--r-lg:12px;") &&
  !native.includes("--panel-background:transparent") &&
  has(uc, "menupopup::part(arrowscrollbox){background:var(--menu-bg) !important;"));
check("no square radius-0 native menu surface left",
  !native.includes("border:1px solid #34343B !important;border-radius:0") &&
  !uc.includes("border-radius:0!important;padding:6px 0"));
check("context rows inset rounded hover, hairline inset separators",
  has(native, "border-radius:var(--r-md) !important;min-height:var(--sp-8) !important;",
    "#oxide-context-menu{position:fixed;z-index:2147483647;width:272px;",
    "#oxide-context-menu .csep{border-top:1px solid var(--border) !important;",
    "margin:var(--sp-1) var(--sp-2) !important}"));
check("app menu panel rounded, arrow hidden, transparent outer",
  has(native, "#appMenu-popup .panel-arrow{display:none !important}",
    "#appMenu-popup .panel-arrowcontent{background:var(--menu-bg) !important;",
    "border-radius:var(--r-lg) !important;box-shadow:var(--shadow-menu) !important}"));
check("top five better icons ember, New tab label",
  has(native, '"squarePlus", "New tab"', '"appWindow", "Window"',
    '"mask", "Private"', '"onion", "Tor"', '"layers", "Space"',
    'iconDataUri(ic, "#FF8A4D")', "min-height:56px"));
check("main menu anchored tight under three-dots button (polish3 HTML menu)",
  has(native, 'id = "oxide-main-menu"', "win.innerWidth - 8",
    "preventScroll: true"));
check("lock sheet Google model rows + drill-ins with Back",
  has(native, '"Connection is secure"', '"Cookies and site data"',
    '"Site settings"', '"Domain registration"',
    'openSiteSheet(win, "connection")', 'openSiteSheet(win, "cookies")',
    'openSiteSheet(win, "whois")', '"Certificate details"',
    "lockhead", "backhead", "lockrow"));
check("lock sheet no tall card stack / no Tap / WHOIS guard kept",
  !native.includes("PERMISSIONS FOR THIS SITE") &&
  !native.includes("Tap to look up") &&
  has(native, 'h === "localhost"', "if (domain)"));
check("granted permissions only, toggle + Reset",
  has(native, "grantedPerms", "permState(win, type) === 1)",
    "Allowed for this site", '"Reset"'));
check("cookies drill-in real count + clear",
  has(native, "getCookiesFromHost(host, {})",
    '"Clear cookies and site data"'));
check("Your Oxide Sync + sections + bottom row kept",
  has(native, "Your Oxide Sync", '"Your Oxide"', '"Tools and actions"',
    '"oxide-appmenu-quit"', '"oxide-appmenu-shield"'));
check("shield button right of URL bar opens Shield sheet anchored under it",
  has(native, 'shieldBtn.id = "oxide-shield-btn"', "page-action-buttons",
    '"shield button clicked"', "openShieldSheet(win);",
    'getElementById("oxide-shield-btn")',
    'getElementById("oxide-lock")'));
check("URL-bar button is Oxide logo, opens Shield sheet",
  has(native, 'viewBox="0 0 200 200" width="19"', "M33.2 88A60",
    'shieldBtn.title = "Oxide Shield"') &&
  !native.includes('shieldBtn.innerHTML = icon("shield"'));
check("site settings inside Oxide Shield, Back to sites list",
  has(native, '"Site settings"', "Oxide Shield · Site settings",
    'setStr("oxide.site.host", h)', "No website settings customized"));
check("search settings homes in sidebar/Shield",
  has(native, "Site settings", "\"Burn\"",
    "Share with QR code", "Screenshot tools", "Media controls"));
check("context menus no icons, text+chevron only",
  !native.includes('mi.setAttribute("image", iconDataUri(it.icon))') &&
  has(native, "#PanelUI-menu-button .toolbarbutton-icon", "circle cx='12' cy='5'"));
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
