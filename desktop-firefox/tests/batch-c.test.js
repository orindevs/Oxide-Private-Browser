"use strict";
/* Batch C — Settings & customization depth.
   Pure-core unit tests load the exact shipped oxide-native.js (it
   exports OxideCore before the Services check), plus static wiring
   audits proving every new control has a real consumer.
   Run: node tests/batch-c.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const homeJs = read("home/home.js");
const homeBg = read("home/background.js");
const userJs = read("profile/user.js");

let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (s, ...subs) => subs.every((x) => s.includes(x));

delete globalThis.Services;
require(path.join(root, "build/autoconfig/oxide-native.js"));
const C = globalThis.OxideCore;
check("OxideCore exported without Services", !!C);

/* (1) Accent picker */
check("6 accents, ember default first",
  C.ACCENTS.length === 6 && C.ACCENTS[0][0] === "#FF6B2B");
check("accentVars ember lightens + dark foreground",
  C.accentVars("#FF6B2B").accent === "#FF6B2B" &&
  C.accentVars("#FF6B2B").accentText !== "#FF6B2B" &&
  C.accentVars("#FF6B2B").onAccent === "#1C1C1F");
check("accentVars white gets dark foreground, violet light",
  C.accentVars("#FFFFFF").onAccent === "#1C1C1F" &&
  C.accentVars("#7E22CE").onAccent === "#FFFFFF");
check("normalizeHex validates",
  C.normalizeHex("ff6b2b") === "#FF6B2B" &&
  C.normalizeHex("#fff") === null && C.normalizeHex("red;evil") === null &&
  C.normalizeHex("") === null);
check("accent applies live via CSS vars on chrome document",
  has(native, 'setProperty("--ox-accent"', "applyAppearance(win)",
    "var(--ox-accent,#FF6B2B)"));
check("accent picker persists + custom colour input",
  has(native, 'setStr("oxide.accent", clean)', 'colorInput.type = "color"',
    "OxideCore.ACCENTS.forEach"));
check("accent reaches Home (frame script + storage consumer)",
  has(native, "applyHomeToBrowser", "setProperty('--accent'") &&
  has(homeJs, "homePrefs.accentHex"));

/* Language picker: full 16 */
check("16 languages with ar/ur RTL",
  C.LANGUAGES.length === 16 &&
  C.LANGUAGES.filter(([, , rtl]) => rtl).map(([c]) => c).join() === "ar,ur");
check("language writes intl.locale.requested + oxide.language",
  has(native, 'setStr("intl.locale.requested", v)',
    'setStr("oxide.language", v)', "OxideCore.LANGUAGES.map"));
check("language honest note (pack after restart)",
  has(native, "menus change after you restart, if that language is installed",
    "Oxide pages stay in English for now", "Home text direction changes now"));

/* (2) Home / new-tab customization */
check("wallpaper choices incl custom colour + none",
  has(native, '"oxide.home.wallpaper"', '"Custom colour"',
    '"oxide.home.customColor"') &&
  C.wallpaperCss("custom", "#112233").color === "#112233" &&
  C.wallpaperCss("custom", "evil").color === "#1C1C1F" &&
  C.wallpaperCss("none").image === "none" &&
  C.wallpaperCss("ember").image.includes("wallpapers/ember_wallpaper.jpg"));
check("show/hide clock, shortcuts, search + font size prefs",
  has(native, "oxide.home.showClock", "oxide.home.showShortcuts",
    "oxide.home.showSearch", "oxide.home.fontSize"));
check("home frame script hides real Home elements only",
  has(native, "hide('clock'", "hide('tiles'", "hide('search'",
    "/home\\.html([?#]|$)/i"));
check("home.js storage consumer applies new fields",
  has(homeJs, "homePrefs.showShortcuts", "homePrefs.showSearch",
    "homePrefs.customColor"));
check("home background accepts + validates new fields",
  has(homeBg, "next.showShortcuts", "next.showSearch", "next.customColor"));

/* (3) Startup pages manager */
check("startup url normalization",
  C.normalizeStartupUrl("example.com") === "https://example.com/" &&
  C.normalizeStartupUrl("https://example.com/a") === "https://example.com/a" &&
  C.normalizeStartupUrl("about:home") === "about:home" &&
  C.normalizeStartupUrl("javascript:alert(1)") === null &&
  C.normalizeStartupUrl("oxide://settings") === null &&
  C.normalizeStartupUrl("not a url") === null &&
  C.normalizeStartupUrl("") === null);
check("startup list parse/serialize round-trip, dedupe, cap",
  C.serializeStartupPages(["example.com", "https://example.com/",
    "about:home", "javascript:x"]) === "https://example.com/|about:home" &&
  C.parseStartupPages("about:home|https://example.com/").length === 2 &&
  C.serializeStartupPages(Array(20).fill("example.com")).split("|").length === 1);
check("startup manager writes real prefs + add/remove/current",
  has(native, 'setStr("browser.startup.homepage"',
    'setInt("browser.startup.page", 1)', '"Add page"',
    '"Use current page"', "Remove startup page"));
check("user.js does not pin startup page/homepage (would undo manager)",
  !userJs.includes('user_pref("browser.startup.homepage"') &&
  !userJs.includes('user_pref("browser.startup.page"'));

/* (4) Burn ranges = Android (24h/7/14/21d/Everything) */
check("clear ranges are Android burn ranges",
  C.CLEAR_RANGES.map(([v]) => v).join() === "24h,7d,14d,21d,all");
const now = 1700000000000;
check("clearRangeUs is microseconds [from,to], all=null",
  JSON.stringify(C.clearRangeUs("24h", now)) ===
    JSON.stringify([now * 1000 - 86400e6, now * 1000]) &&
  C.clearRangeUs("7d", now)[1] - C.clearRangeUs("7d", now)[0] === 7 * 86400e6 &&
  C.clearRangeUs("all", now) === null && C.clearRangeUs("bogus", now) === null);
check("burn: history ranged, cookies/cache always whole (Android)",
  has(native, "{ ignoreTimespan: false, range: rangeUs }",
    "Sanitizer.sanitize(whole, { ignoreTimespan: true })",
    "Services.cookies.removeAll()",
    'getStr("oxide.burn.range", "all")'));

/* (5) Performance / memory saver */
check("sleepDue decision matrix",
  C.sleepDue({ lastAccessed: 0 }, 3600000, 30, {}) === true &&
  C.sleepDue({ lastAccessed: 3500000 }, 3600000, 30, {}) === false &&
  C.sleepDue({ lastAccessed: 0, active: true }, 3600000, 30, {}) === false &&
  C.sleepDue({ lastAccessed: 0, discarded: true }, 3600000, 30, {}) === false &&
  C.sleepDue({ lastAccessed: 0, pinned: true }, 3600000, 30, { pinned: true }) === false &&
  C.sleepDue({ lastAccessed: 0, audible: true }, 3600000, 30, { audible: true }) === false &&
  C.sleepDue({ lastAccessed: 0 }, 3600000, 0, {}) === false);
check("memory saver -> engine unloadOnLowMemory + inactive duration",
  has(native, '"browser.tabs.unloadOnLowMemory"',
    '"browser.tabs.min_inactive_duration_before_unload"',
    '"oxide.sleep.minutes"'));
check("sleeping uses engine discardBrowser + minute timer + sleep now",
  has(native, "win.gBrowser.discardBrowser(tab)",
    "setInterval(() => sleepInactiveTabs(win, false), 60000)",
    "Sleep inactive tabs now", "tab.lastAccessed"));

/* (6) Accessibility */
check("reduce motion -> ui.prefersReducedMotion + smoothScroll + CSS class",
  has(native, 'setInt("ui.prefersReducedMotion", v ? 1 : 0)',
    'if (v) setBool("general.smoothScroll", false)', "ox-reduce-motion"));
check("larger text -> default zoom content-pref + panel scale",
  has(native, '"browser.content.full-zoom"', "setDefaultZoom(win, parseInt(v, 10) / 100)",
    '"oxide.a11y.textScale"', "--ox-text-zoom"));
check("strong focus -> panel outline class + underline links pref",
  has(native, '"oxide.a11y.focusStrong"',
    'setBool("layout.css.always_underline_links", v)', "ox-focus-strong"));

/* Guardrails */
check("Brave/AI engines never offered in Settings (only the 9)",
  has(native, "const engineOpts = OxideCore.SEARCH_ENGINES",
    'filter(([id]) => id !== "ddgOnion")',
    "applySearchChoice(win, \"normal\", sel.value)"));
check("DuckDuckGo still the stated default",
  has(native, "DuckDuckGo by default"));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
