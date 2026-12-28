"use strict";
/* Appearance/Home/Search/Startup/Performance/Downloads/
   Accessibility audit fixes (2026-12-26): every control wired or
   honestly removed. Run: node tests/appearance-home-search-audit.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (f) => fs.readFileSync(path.join(root, f), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const homeJs = read("home/home.js"), homeCss = read("home/home.css");
const homeHtml = read("home/home.html");
const settingsJs = read("settings/settings.js");
const subpanels = read("settings/subpanels.js");
const dlHtml = read("downloads/downloads.html");
const spacesBg = read("spaces/background.js");
const tabsBg = read("tabs/background.js");
const policies = read("distribution/policies.json");
const policies2 = read("build/distribution/policies.json");
const userJs = read("profile/user.js");
let pass = 0, fail = 0;
const check = (n, c) => { console.log((c ? "PASS " : "FAIL ") + n); c ? pass++ : fail++; };
const has = (s, ...x) => x.every((v) => s.includes(v));

// Pure helpers via OxideCore extraction (same pattern as other suites)
delete globalThis.Services;
require(path.join(root, "build/autoconfig/oxide-native.js"));
const OxideCore = globalThis.OxideCore;

check("bangs parse known, reject unknown/empty",
  OxideCore.bangSearch("!w cats").url.includes("wikipedia.org") &&
  OxideCore.bangSearch("!yt lofi").name === "YouTube" &&
  OxideCore.bangSearch("!gh oxide").url.includes("github.com") &&
  OxideCore.bangSearch("!nope x") === null &&
  OxideCore.bangSearch("!w") === null &&
  OxideCore.bangSearch("plain search") === null);
check("cache MB conversion + automatic clears",
  OxideCore.cacheChoiceMb(512 * 1024, false) === "512" &&
  OxideCore.cacheChoiceMb(512 * 1024, true) === "0" &&
  native.includes('clearPref("browser.cache.disk.capacity")'));
check("sleep Never engine clock huge",
  OxideCore.sleepEngineMs(0) === 2147483647 &&
  OxideCore.sleepEngineMs(30) === 1800000 &&
  !native.includes("mins ? mins * 60000 : 600000"));
check("energy saver modes",
  OxideCore.energySaverActive("always", false) &&
  OxideCore.energySaverActive("battery", true) &&
  !OxideCore.energySaverActive("battery", false) &&
  !OxideCore.energySaverActive("off", true));
check("wallpaper getter: preset is not custom",
  OxideCore.homeWallpaperChoice("ember") === "preset" &&
  OxideCore.homeWallpaperChoice("custom") === "custom" &&
  OxideCore.homeWallpaperChoice("image") === "image");
check("restore off preserves prior startup choice",
  OxideCore.startupAfterRestoreOff(0) === 0 &&
  OxideCore.startupAfterRestoreOff(1) === 1 &&
  OxideCore.startupAfterRestoreOff(3) === 1 &&
  has(native, "oxide.startup.pageBeforeRestore"));
check("font groups cover many scripts",
  OxideCore.FONT_GROUPS.length > 25 &&
  OxideCore.FONT_GROUPS.includes("ar") &&
  has(native, '"font.minimum-size." + g', '"font.default." + g'));

check("toolbar icon size wired to chrome CSS",
  has(native, "ox-icon-small", "ox-icon-large",
    "#nav-bar .toolbarbutton-icon", "oxide.appearance.iconSize"));
check("glass subtle translucent on sheets/menus/cards",
  has(native, "ox-glass-subtle #oxide-native-root .card",
    "ox-glass-subtle .ox-sheet", "backdrop-filter:blur(14px)"));
check("corners/density/tab-shape reach menus/sheets/vertical tabs",
  has(native, "ox-corners-square .ox-sheet",
    "ox-density-compact #oxide-vtabs .vt-row",
    "ox-tab-pill #oxide-vtabs .vt-row"));
check("animations widen to menus + Home, no reduce-motion hijack",
  has(native, "ox-anim-off", "ox-sheet-in", "dataset.animations") &&
  homeCss.includes("data-animations=off") &&
  !native.includes('setInt("ui.prefersReducedMotion", v ? 0 : 1); appearChanged'));
check("language copy honest",
  has(native, "Home text direction changes now",
    "Oxide pages stay in English for now") &&
  !native.includes("Oxide pages change now"));
check("custom image without image honest",
  has(native, "No custom image yet", "oxide.home.wallpaperImage"));
check("Home font rem scale, rows cap, size reflow, blur consumer",
  homeCss.includes("#clock{font-size:3.5rem") &&
  homeJs.includes("tileRows) * tileCols()") && homeCss.includes("--tile-h") &&
  homeCss.includes("backdrop-filter:blur(var(--wp-blur") &&
  !homeCss.includes("transform:scale(.85)"));
check("clock format immediate tick",
  homeJs.includes("rootEl.dataset.clockFormat") && homeJs.includes("tick(); // format"));
check("Shield chip real state injected",
  has(native, "shieldOn: getBool(\"oxide.shield.adblock\"",
    "Shield off") && homeJs.includes("shield-chip"));
check("Now Playing Home widget real data, never private/Tor",
  homeHtml.includes('id="now-playing"') &&
  has(native, "p.nowPlaying", "soundplaying", "oxide-tor") &&
  homeJs.includes("playing.title"));
check("shortcuts single native source",
  has(native, "oxide.home.shortcuts", "homeShortcuts()",
    "Home shortcuts") && !homeJs.includes("oxide-shortcuts") &&
  !native.includes("oxide-shortcuts"));
check("Home prefs native-synced via storage, actions polled",
  homeJs.includes("oxide-home-prefs") &&
  native.includes("oxideHomeAction") && homeJs.includes("oxideHomeAction"));
check("new Home tabs open Oxide Home, not stock about:home",
  has(native, "function oxideHomeUrl()", "addTrustedTab(oxideHomeUrl())"));
check("about:home injection matching + retries",
  has(native, "about:(home|newtab)", "[0, 300, 900, 2000]"));

check("search suggestions/openintab not pinned",
  !/user_pref\("browser\.search\.(suggest|openintab)"/.test(userJs) &&
  !policies.includes("SearchSuggestEnabled") &&
  has(native, 'setBool("browser.search.openintab", v)'));
check("bangs gated pref, urlbar + Home",
  has(native, "OxideCore.bangSearch(typed)", "oxide.search.bangs") &&
  homeJs.includes("BANGS[bang[1].toLowerCase()]"));
check("Tor search blocked honest, never normal fallback",
  has(native, "Tor is not connected yet, so this was blocked",
    'landingTargetUrl(win, "tor", typed)',
    "navigateTorTab(win, url);"));
check("private engine never falls through to normal default",
  has(native, "Never fall through to the normal default"));
check("SearXNG private re-point + removal re-apply + host label",
  has(native, "wasPrivate", "wasTor", "labelFor") &&
  native.includes('applySearchChoice(win, "private", "duckduckgo")'));
check("duplicate picker repaint",
  has(native, "repaintPickers", "__oxideRepaint"));

check("vertical/bookmarks out of Startup card", (() => {
  const a = native.indexOf('head("On startup")');
  /* On startup merged under General (2026-12-27), before Translate & PDF. */
  const b = native.indexOf('head("Translate & PDF")', a);
  const startup = native.slice(a, b);
  return native.includes("Vertical tabs and the bookmarks bar ") &&
    !startup.includes('toggleRow(win, "Vertical tabs"') &&
    !startup.includes('toggleRow(win, "Bookmarks bar"');
})());
check("performance toggles persist, predictor included",
  has(native, "network.prefetch-next", "network.dns.disablePrefetch",
    "network.http.speculative-parallel-limit",
    "network.predictor.enabled") &&
  !/user_pref\("network\.(prefetch-next|predictor)/.test(userJs));
check("energy saver wired (animations + sooner sleep)",
  has(native, "energySaverOn(win)", "ox-energy",
    "minutes = minutes ? Math.min(minutes, 15) : 30"));
check("sleep unified: native syncs slices, spaces default off",
  has(native, "syncSleepSlices", "spaces@oxide.orin") &&
  spacesBg.includes("prefs.sleepAfter ?? 0") &&
  !tabsBg.includes("afterMinutes: v.sleeping"));
check("downloads ask-where/location unlocked + synced",
  has(native, "browser.download.dir", "syncDownloadsSlice") &&
  !policies.includes("PromptForDownloadLocation") &&
  !policies.includes("DownloadDirectory"));
check("Tor/segments/EXIF/VirusTotal honestly not available, key cleared",
  has(native, "Tor downloads", "Not available yet",
    'clearPref("oxide.downloads.vtKey")') &&
  !native.includes("oxide.downloads.vtKey\", inp") &&
  !native.includes('"Download in parts",\n          "Split'));
check("slice downloads pref-only toggles removed, PDF deduped",
  !dlHtml.includes("data-pref=") &&
  (native.match(/pdfjs\.disabled/g) || []).length === 1);
check("document fonts int pref",
  has(native, 'setInt("browser.display.use_document_fonts", v ? 1 : 0)'));
check("reader size dispatched to reader slice",
  has(native, 'extStorageSet("reader@oxide.orin"',
    "oxideReader-font-size"));
check("tab-through real pref",
  has(native, "accessibility.tabfocus"));
check("captions track enabling + size",
  has(native, "applyCaptionsToBrowser", "textTracks", "::cue"));
check("high contrast + warn-close labels honest",
  has(native, "Always high contrast",
    "Warn before closing a window with several tabs") &&
  !native.includes("Warn before closing with keyboard shortcut"));
check("duplicate rows deduped",
  (native.match(/"Find as you type"/g) || []).length === 1 &&
  (native.match(/"Use graphics chip for pages"/g) || []).length === 1 &&
  (native.match(/"Use graphics chip for video"/g) || []).length === 1 &&
  (native.match(/"Share with QR code"/g) || []).length === 1 &&
  /* One Settings toggle row; the label also appears in the 2026-12-27
     media sheet, toolbar button and shortcut registry. */
  (native.match(/toggleRow\(win, "Media controls"/g) || []).length === 1 &&
  !native.includes("Larger text (default zoom)"));
check("selectRow re-reads + locked explained",
  has(native, "prefIsLocked", "LOCKED_NOTE", "s.value = get()"));
check("legacy slice shadow controls disabled",
  settingsJs.includes("nativeOwned") &&
  settingsJs.includes("Changed in Oxide Settings"));
check("subpanels: groups toggles out, extensions filter, SAS gate",
  !subpanels.includes('toggleRow("sleeping"') &&
  subpanels.includes("@oxide\\.orin") &&
  subpanels.includes("Sync lives in Oxide itself") &&
  !subpanels.includes('toggleRow("pdf"'));
check("policies identical", policies === policies2);

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
