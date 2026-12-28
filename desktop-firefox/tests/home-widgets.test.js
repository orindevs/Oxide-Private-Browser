"use strict";
/* Oxide Desktop Home widgets = Android parity (2026-12-26):
   Focus, drag-rearrange, Shield stats (real counts, no split),
   Jump back in, Top Sites, opt-in weather, full Now Playing,
   greeting name, shortcut paging/menu, photo wallpaper.
   Run: node tests/home-widgets.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (f) => fs.readFileSync(path.join(root, f), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const homeJs = read("home/home.js"), homeCss = read("home/home.css");
const homeHtml = read("home/home.html");
const shieldBg = read("shield/background.js");
const manifest = JSON.parse(read("home/manifest.json"));
let pass = 0, fail = 0;
const check = (n, c) => { console.log((c ? "PASS " : "FAIL ") + n); c ? pass++ : fail++; };
const has = (s, ...x) => x.every((v) => s.includes(v));

check("sections in Android order shortcuts weather NP focus shield jump top",
  ["shortcuts", "weather", "nowPlaying", "focus", "shield", "jump", "topSites"]
    .every((v, i, a) => i === 0 ||
      homeHtml.indexOf('data-section="' + a[i - 1] + '"') <
      homeHtml.indexOf('data-section="' + v + '"')) &&
  has(homeJs, 'SECTION_DEFAULTS = ["shortcuts", "weather", "nowPlaying", "focus"'));
check("focus card: local timer, goal, percent, Android labels",
  has(homeHtml, 'id="focus-card"', "Start a focus session") &&
  has(homeJs, "oxideFocusRunningSince", "oxideFocusGoal", "Deep work session",
    "Focus session paused", "[60, 120, 180, 240, 300]",
    "Daily focus goal") &&
  has(homeCss, ".focus-ring{width:34px;height:34px", ".focus-percent"));
check("drag rearrange: grips, order persisted, keyboard, opt-in default off",
  has(homeJs, "renderGrips", "oxideHomeSectionOrder", "section-order:",
    "ArrowUp", "dragstart", "healOrder") &&
  has(native, 'getBool("oxide.home.dragRearrange", false)',
    '"Drag to rearrange"', "oxide.home.sectionOrder") &&
  has(homeCss, ".grip{position:absolute;top:-9px"));
check("shield stats: real cumulative counts, no ads/trackers split",
  has(shieldBg, "oxideShieldTotals", "oxide-shield-totals", "totals[key] += inc") &&
  has(homeHtml, "Requests blocked", "HTTPS upgraded",
    "Tracker cookies blocked", "Privacy Shield",
    "Real counts from this device") &&
  !homeHtml.includes("Trackers blocked") &&
  !homeHtml.includes("Ads blocked") &&
  has(homeJs, "oxide-shield-totals",
    "Counted on this device since Shield counting started") &&
  has(native, '"open-shield"', "oxide.home.showShieldStats"));
check("jump back in: other open tabs, recent first, never private/Tor",
  has(homeHtml, "JUMP BACK IN", 'id="jump-list"') &&
  has(native, "p.jumpTabs", "lastAccessed", '"jump-tab:"',
    'getAttribute("oxide-tor") !== "true"') &&
  has(homeJs, "loadJump", "Array.isArray(homePrefs.jumpTabs)") &&
  !/browser\.tabs\??\.query\(/.test(homeJs)); // tabs.query cannot spot Tor tabs
check("top sites: browser topSites, shortcut hosts excluded, max 8",
  has(homeHtml, "TOP SITES", 'id="top-tiles"') &&
  has(homeJs, "browser.topSites.get", "dialHosts", "sites.length >= 8") &&
  manifest.permissions.includes("topSites"));
check("weather opt-in typed city Open-Meteo, chart, off state honest",
  has(homeJs, "geocoding-api.open-meteo.com", "api.open-meteo.com",
    "No location is read", "outside Tor", "parseForecast",
    "weather-chart", "Turn off weather", "Could not find") &&
  has(homeHtml, "Weather is off", "Tap to add your city") &&
  manifest.permissions.includes("https://api.open-meteo.com/*") &&
  !homeJs.includes("geolocation"));
check("now playing: artist, seek, queue, prev/next, open tab, real only",
  has(homeJs, "playing.artist", "np-seek:", "MEDIA QUEUE", "canPrevNext",
    "media-tab:") &&
  has(native, "homeMediaTabs", "mediaController", "prevTrack", "nextTrack",
    "Oxide:MediaState", "navigator.mediaSession", "p.mediaQueue",
    "isPrivate(win)) return []") &&
  has(homeHtml, 'id="np-seek"', 'id="np-queue-btn"', 'id="np-prev"',
    'id="np-next"'));
check("greeting name from Customize, stored on device",
  has(homeJs, 'g + ", " + name') &&
  has(native, "oxide.home.name", ">Your name</div>",
    "Stored only on this device"));
check("shortcuts paging dots + context menu (private/Tor/edit/remove)",
  has(homeJs, "tile-dots", "perPage", "contextmenu", "showTileMenu",
    "Open in Private Tab", "Open in Tor Tab", "shortcut-edit:",
    "shortcut-remove:") &&
  has(native, "shortcut-private:", "shortcut-tor:", "shortcutForm"));
check("wallpaper local photo picker, downscaled, device-only",
  has(native, "Your own photo wallpaper</div>", 'file.accept = "image/*"',
    "oxideWallpaperPhoto", "1920", '"photo"') &&
  has(homeJs, "applyWallpaperPhoto", "oxideWallpaperPhoto"));
check("customize toggles for every new widget",
  has(native, '"Focus widget"', '"Shield stats"', '"Jump back in"',
    '"Top Sites"', "oxide.home.showFocus", "oxide.home.showJumpBackIn",
    "oxide.home.showTopSites") &&
  has(homeJs, "showFocus", "showShieldStats", "showJumpBackIn",
    "showTopSites", "dragRearrange"));
check("customize panel in-page: toggles, drag rows, wallpaper, native sync",
  has(homeJs, "toggleCustomizePanel", "CUSTOMIZE_WIDGETS",
    "CUSTOMIZE_WALLPAPERS", '"home-prefs:"', "saveHomePrefsChange") &&
  has(native, 'action.startsWith("home-prefs:")',
    '"oxide.home.showTopSites"', '"oxide.home.wallpaper"') &&
  has(homeCss, ".customize-panel{position:fixed", ".cp-switch:checked"));
check("top sites/jump honest empty, sections visible by default",
  has(homeJs, "No top sites yet", "No other tabs yet", "home-empty") &&
  !homeHtml.includes('data-section="topSites" aria-label="Top Sites" hidden') &&
  !homeHtml.includes('data-section="jump" aria-label="Jump back in" hidden'));
check("PC layout two-column grid, 8 tiles, clamped clock",
  has(homeCss, "@media (min-width:900px)",
    "grid-template-columns:1fr 1fr", "repeat(9,1fr)",
    "#clock{font-size:clamp(42px,11vw,67px)}") &&
  has(homeJs, "tileCols", "bootStep(tick)"));
console.log(`\nhome-widgets: ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
