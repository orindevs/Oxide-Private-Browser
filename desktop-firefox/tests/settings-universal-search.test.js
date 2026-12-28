"use strict";
/* Universal Settings search + sidebar order (Qasim 2026-12-27):
   ONE search bar centred at the top of every sidebar Settings
   surface, heading/sections below, no other Settings search
   bar; results jump to categories/sections/settings.
   Sidebar: Oxide Shield, Sync, categories, Tabs & Spaces,
   Extensions, About. Run: node tests/settings-universal-search.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
const fallbackHtml = fs.readFileSync(
  path.join(root, "settings/settings.html"), "utf8");
const fallbackCss = fs.readFileSync(
  path.join(root, "settings/settings.css"), "utf8");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...x) => x.every((y) => native.includes(y));

check("sidebar order Shield, Sync, categories, Tabs, Extensions/About",
  native.indexOf('addBtn("Oxide Shield"') <
    native.indexOf('addBtn("Sync"') &&
  native.indexOf('addBtn("Sync"') <
    native.indexOf("OxideCore.SETTINGS_CATEGORIES.forEach") &&
  JSON.stringify(Core.APP_SIDEBAR_GROUPS) ===
    JSON.stringify([["tabs", "extensions", "about"]]) &&
  fallbackHtml.indexOf('data-nav="privacy"') <
    fallbackHtml.indexOf('data-nav="sync"') &&
  fallbackHtml.indexOf('data-nav="sync"') <
    fallbackHtml.indexOf('data-nav="general"'));

check("one universal bar, centred top, sections below",
  has(".settings-search-wrap{position:relative;z-index:45;",
    "width:min(640px,calc(100% - 48px));margin:12px auto 4px",
    "main.insertBefore(wrap, head)",
    "ensureSettingsSearch(win, root, surface)") &&
  (native.match(/input\.placeholder = "Search settings"/g) || [])
    .length === 1 &&
  !native.includes('search.placeholder = "Search settings"'));

check("bar on every sidebar Settings surface only",
  JSON.stringify(Core.SETTINGS_SEARCH_SURFACES) === JSON.stringify(
    ["shield", "settings", "sync", "tabs", "extensions", "about"]) &&
  has("wrap.hidden = !settingsSearchSurface(surface)"));

check("index covers categories, merged sections, Shield, Sync",
  ["Appearance", "Autofill & Password", "On startup",
   "Translate & PDF", "Reset settings", "Burn",
   "Identity Shield", "Sync", "Tabs & Spaces", "Extensions",
   "About Oxide"].every((t) =>
    Core.SETTINGS_SEARCH_INDEX.some((e) => e[0] === t)));

check("scoring: exact/starts/keywords, all tokens required",
  Core.settingsSearchScore("burn", "Burn", "Oxide Shield", "") >
    Core.settingsSearchScore("burn", "Burn on exit", "Oxide Shield", "") &&
  Core.settingsSearchScore("password vault", "Autofill & Password",
    "Settings", "password vault bitwarden") > 0 &&
  Core.settingsSearchScore("password banana", "Autofill & Password",
    "Settings", "password vault") === 0 &&
  Core.settingsSearchScore("", "Burn", "", "") === 0);

check("live rows + jump/highlight wiring",
  has("collectSettingsSearchResults(win, root, q)",
    "jumpSettingsSearchResult(win, r)",
    "revealSettingsTarget(win, pending)",
    "highlightSearchTarget(win, result.node)",
    "__oxideSettingsSearchPending",
    'ev.key === "ArrowDown"', 'ev.key === "Enter"',
    'ev.key === "Escape"'));

check("fallback shadow page retired to redirect stub (Verify2)",
  fallbackHtml.includes("redirect.js") &&
  !fallbackHtml.includes("settings-search") &&
  !fallbackHtml.includes("toggle-wrap"));

check("Settings label aligned with search, sidebar below it",
  has(".panel.settings-search-top .settings-top-label{",
    "left:14px;top:26px;width:260px;height:36px",
    ".panel.settings-search-top .nav{margin-top:62px}",
    'icon("settings", 22) + "<span>Settings</span>"',
    'panel.classList.toggle("settings-search-top", !wrap.hidden)'));

check("headings + taglines indexed for every surface",
  Core.SETTINGS_SEARCH_HEADINGS.length >= 90 &&
  ["Languages", "Browsing", "Text & reading", "Speed & resources",
   "History to burn", "What gets wiped", "Restore from a file",
   "Import from other browsers", "Pair on the same Wi-Fi",
   "Your own home server", "Updates", "Protection",
   "Your extensions"].every((t) =>
    Core.SETTINGS_SEARCH_HEADINGS.some((e) => e[0] === t)) &&
  // taglines (small grey copy under headings), not just names
  Core.SETTINGS_SEARCH_HEADINGS.some((e) =>
    e[0].includes("right-to-left") && e[3] === "general") &&
  Core.SETTINGS_SEARCH_HEADINGS.some((e) =>
    e[0].startsWith("Shields up, everywhere") &&
    e[3] === "shield") &&
  Core.SETTINGS_SEARCH_HEADINGS.some((e) =>
    e[0].includes("Private browsing, made simple") &&
    e[3] === "about") &&
  ["shield", "sync", "tabs", "extensions", "about"].every((t) =>
    Core.SETTINGS_SEARCH_HEADINGS.some((e) => e[3] === t)) &&
  ["appearance", "home", "search", "autofill", "performance",
   "downloads-settings", "accessibility", "system", "general",
   "data-transfer"].every((t) =>
    Core.SETTINGS_SEARCH_HEADINGS.some((e) => e[3] === t)));

check("tagline words score a hit on their heading entry",
  Core.settingsSearchScore("right-to-left",
    Core.SETTINGS_SEARCH_HEADINGS.find((e) =>
      e[0].includes("right-to-left"))[0], "General", "") > 0 &&
  Core.settingsSearchScore("shields up everywhere",
    Core.SETTINGS_SEARCH_HEADINGS[0][0], "Oxide Shield", "") > 0);

check("live headings/taglines + reveal by exact text",
  has("SETTINGS_SEARCH_HEADINGS.forEach",
    '".secthead,.subsect,.sub,.note,.about-tag,.about-group"',
    "title: result.title || \"\""));

check("fallback search includes headings/taglines",
  fs.readFileSync(path.join(root, "settings/settings.js"), "utf8")
    .includes('".row,.card,.panel-title"'));

check("results dropdown anchors to the wrap, never static",
  // Regression (wide verify 2026-12-27): the whole-page-scroll
  // rule grouped .settings-search-wrap into position:static
  // !important, so the absolute dropdown re-anchored to .main
  // and rendered a stage-height below the pill, off-screen.
  // The wrap must stay relative (its containing block) and no
  // later rule may make it static again.
  has(".settings-search-results{position:absolute;left:0;right:0;",
    "top:calc(100% + 8px)") &&
  !/\.settings-search-wrap\{[^}]*position:static/.test(native) &&
  !native.includes(".settings-search-wrap{position:static") &&
  has('win.document.addEventListener("mousedown"',
    'wrap.addEventListener("focusout"',
    'ev.key === "Enter" && !results.hidden'));

check("new Appearance rows indexed with exact row titles",
  ["Customize toolbar", "Show home button", "Home button opens",
   "Tab hover preview card", "Font size", "Page zoom",
   "Customize fonts"].every((t) => {
    const e = Core.SETTINGS_SEARCH_INDEX.find((x) => x[0] === t);
    return e && e[1] === "Appearance" && e[2] === "category" &&
      e[3] === "appearance" && e[4] === "Appearance" &&
      Core.settingsSearchScore(t.toLowerCase(), e[0], e[1], e[5]) > 100;
  }) &&
  // exact titles must exist as rows/notes for reveal to land on
  ["Customize toolbar", "Show home button", "Home button opens",
   "Tab hover preview card", "Font size", "Page zoom",
   "Customize fonts"].every((t) => native.includes('"' + t + '"')));

console.log(`\nsettings-universal-search: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
