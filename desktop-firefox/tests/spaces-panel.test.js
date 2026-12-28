"use strict";
/* Spaces separate part (Qasim 2026-12-27): sidebar/popup is its own
   switcher panel; tab groups/sleeping stay on the full page. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = f => fs.readFileSync(path.join(root, f), "utf8");
let pass = 0, fail = 0;
const check = (name, ok) => { ok ? pass++ : fail++;
  console.log((ok ? "ok   " : "FAIL ") + name); };

const manifest = JSON.parse(read("spaces/manifest.json"));
check("sidebar uses separate panel.html",
  manifest.sidebar_action.default_panel === "panel.html");
check("popup uses separate panel.html",
  manifest.browser_action.default_popup === "panel.html");
check("full page is options_ui in tab",
  manifest.options_ui.page === "spaces.html" &&
  manifest.options_ui.open_in_tab === true);

const panel = read("spaces/panel.html");
check("panel has list, new tab, new space, manage, close; no hero",
  ["spaceList", "newTabCurrent", "newSpaceBtn", "createForm", "manage",
   "closePanel"].every(id => panel.includes(`id="${id}"`)) &&
  !panel.includes('id="hero"'));
check("panel has no tab groups / sleeping sections",
  !/Tab groups|Sleeping|Auto-sleep|Find a tab/.test(
    panel.replace(/<!--[\s\S]*?-->/g, "")));
check("panel pineapple signature", panel.includes("Made in Love with Pineapple"));

const js = read("spaces/panel.js");
check("panel merges Personal once, skips Tor",
  js.includes("Personal listed ONCE") && js.includes('key === "tor"'));
check("each Space is a separate window (Chrome Profile model)",
  js.includes("openSpaceWindow") && js.includes("windows.create") &&
  js.includes("cookieStoreId") && js.includes("tabs.move") &&
  js.includes("spaceWindows") && js.includes("data-newtab"));
check("desktop shortcut button asks native, result shown",
  js.includes("data-shortcut") && js.includes("desktop-shortcut") &&
  js.includes("oxideSpacesAction") &&
  js.includes("oxideSpacesShortcutResult"));
check("panel create uses contextualIdentities, no prompt()",
  js.includes("contextualIdentities.create") && !js.includes("prompt("));
check("manage opens full spaces.html page",
  js.includes('runtime.getURL("spaces.html")'));
check("honest preview state, no fake spaces",
  js.includes("previewChip") && !/Banking|Shopping/.test(
    js.split("NAME_STYLE")[0]));

const css = read("spaces/panel.css");
check("panel unified palette (Settings sidebar surface)",
  css.includes("--bg:#17171A") && css.includes("#1C1C1F") &&
  css.includes("#2C2C32") && css.includes("#FF6B2B"));
const full = read("spaces/spaces.css");
check("full page unified palette + floating rail",
  full.includes("--surface:#17171A") && full.includes("border-radius:20px") &&
  full.includes("position:sticky"));
const chrome = read("profile/chrome/userChrome.css");
check("sidebar floating rounded card, stock Spaces header hidden",
  chrome.includes("#sidebar-box{width:300px") &&
  chrome.includes("margin:14px!important") &&
  chrome.includes("border-radius:16px!important") &&
  chrome.includes(
    '#sidebar-box[sidebarcommand="spaces_oxide_orin-sidebar-action"]>#sidebar-header{display:none!important}'));
check("panel flat rows, no hero/gradient cards",
  !css.includes(".hero") && !css.includes("linear-gradient") &&
  css.includes(".space.active{background:rgba(255,107,43,.16)"));
const native = read("build/autoconfig/oxide-native.js");
check("native: sidebar right by default + floating rounded",
  native.includes('"sidebar.position_start", false') &&
  native.includes("#sidebar-box{width:300px"));
check("branding: sidebar right by default",
  read("build/branding/oxide/pref/firefox-branding.js")
    .includes('pref("sidebar.position_start", false)'));
check("Spaces floats over page, transparent gap, no grey column",
  native.includes('#sidebar-box[sidebarcommand="spaces_oxide_orin-sidebar-action"]{\n    position:absolute!important') &&
  chrome.includes("position:absolute!important;top:14px!important;bottom:14px!important") &&
  native.includes("#browser{position:relative!important;background:transparent!important}"));
check("panel close button closes sidebar/popup",
  js.includes("closePanel") && js.includes("sidebarAction.close"));
check("native: Space window badge + shortcut writer + launch",
  native.includes("ensureSpaceBadge") &&
  native.includes("createSpaceDesktopShortcut") &&
  native.includes("oxide-space=") &&
  native.includes("spaceIconPng") &&
  native.includes("pollSpacesAction"));
check("native: Personal switch reuses unmarked all-Personal window",
  native.includes("dedicatedWin") &&
  native.includes("switching to Personal opened a duplicate"));
check("Spaces page shows no URL (both display layers)",
  native.includes('"downloads", "library", "reading-list", "rss", "spaces"') &&
  read("build/autoconfig/oxide.cfg").includes(
    '"downloads", "library", "reading-list", "rss", "spaces"'));

console.log(`\nspaces-panel: ${pass}/${pass + fail} pass`);
process.exit(fail ? 1 : 0);
