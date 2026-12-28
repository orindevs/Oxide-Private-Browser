"use strict";
/* Sidebar restructure (Qasim 2026-12-26): Oxide Shield top, NO
   "Settings" row — Settings categories are sidebar items directly
   (separator after Performance; On startup/Translate & PDF under General, Reset under System), other surfaces
   grouped below, Tabs & Spaces then Extensions then About adjacent. History has
   its own sidebar; Bookmarks/Downloads/Library have none and are
   three-dot-menu only. Run: node tests/sidebar-groups.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };

const cats = Core.SETTINGS_CATEGORIES;
check("settings categories, separator after Performance; On startup + Translate & PDF merged into General, Reset into System (no standalone rows)",
  JSON.stringify(cats.map((c) => c && c[1])) === JSON.stringify(
    ["Appearance", "Home", "Search", "Autofill & Password",
     "Performance", null, "Downloads settings",
     "Accessibility", "System", "General",
     "Data & Transfer"]) &&
  Core.settingsCategory("startup") === "general" &&
  Core.settingsCategory("translate") === "general" &&
  Core.settingsCategory("reset") === "system" &&
  Core.parseOxideRoute("oxide://settings/startup").category === "general" &&
  Core.parseOxideRoute("oxide://settings/translate").category === "general" &&
  Core.parseOxideRoute("oxide://settings/reset").category === "system" &&
  native.indexOf('head("System")') < native.indexOf('head("Reset settings")') &&
  native.indexOf('head("Reset settings")') < native.indexOf('head("General")') &&
  native.indexOf('head("General")') < native.indexOf('head("On startup")') &&
  native.indexOf('head("On startup")') < native.indexOf('head("Translate & PDF")'));
check("no Settings category/row in sidebar model",
  !cats.some((c) => c && (c[0] === "settings" || c[1] === "Settings")) &&
  !Core.APP_SIDEBAR_GROUPS.flat().includes("settings"));
check("Sync second after Shield; Tabs then Extensions/About last; Burn under Shield",
  !Core.APP_SIDEBAR_GROUPS.flat().includes("burn") &&
  !Core.APP_SIDEBAR_GROUPS.flat().includes("sync") &&
  Core.resolveSurface("burn") === "shield" &&
  JSON.stringify(Core.APP_SIDEBAR_GROUPS) === JSON.stringify(
    [["tabs", "extensions", "about"]]) &&
  native.indexOf('addBtn("Oxide Shield"') <
    native.indexOf('addBtn("Sync"') &&
  native.indexOf('addBtn("Sync"') <
    native.indexOf("OxideCore.SETTINGS_CATEGORIES.forEach"));
check("history/bookmarks/downloads/library/identity/site out of sidebar",
  ["history", "bookmarks", "downloads", "library", "identity", "site",
   "spaces", "split"].every((id) =>
    !Core.APP_SIDEBAR_GROUPS.flat().includes(id) &&
    !cats.some((c) => c && c[0] === id)));
check("single Tabs & Spaces entry (Tabs+Spaces+Split merged)",
  native.includes('"Tabs & Spaces"') &&
  Core.resolveSurface("spaces") === "tabs" &&
  Core.resolveSurface("split") === "tabs");
check("sidebar modes: main / history own / none",
  Core.sidebarMode("settings") === "main" &&
  Core.sidebarMode("shield") === "main" &&
  Core.sidebarMode("extensions") === "main" &&
  Core.sidebarMode("about") === "main" &&
  Core.sidebarMode("history") === "history" &&
  ["bookmarks", "downloads", "library"].every((s) =>
    Core.sidebarMode(s) === "none"));
check("Shield top; Tabs/Extensions/About adjacent, no bottom pin",
  native.indexOf('addBtn("Oxide Shield"') <
    native.indexOf("OxideCore.SETTINGS_CATEGORIES.forEach") &&
  native.includes("addSep(false, group[0]);") &&
  !native.includes("nav-sep.bottom"));
check("separator hairline CSS, no bottom pinning",
  /\.nav \.nav-sep\{height:1px;background:#2C2C32/.test(native) &&
  !/\.nav \.nav-sep\.bottom/.test(native));
check("floating panel kept (rounded 16, border, shadow)",
  /\.nav\{[^}]*border-radius:16px/.test(native) &&
  /\.nav\{[^}]*box-shadow:0 12px 36px/.test(native));
check("selected category highlighted, content one category",
  native.includes('surface === "settings" && id === currentCat') &&
  native.includes("setupSettingsCategories(win, body)") &&
  native.includes("body.__oxideSettings = { show, showAll"));
check("identity route redirects to Shield identity section",
  Core.resolveSurface("identity") === "shield" &&
  native.includes('openShieldDrill(win, "Identity Shield")') &&
  native.includes('"Identity Shield": "How sites see your browser"'));

console.log(`\nsidebar-groups: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
