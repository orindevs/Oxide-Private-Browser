"use strict";
/* Oxide Desktop Home = Android Home exact (2026-12-26): order,
   sizes, warm glass in all themes, honest cards, real footer
   actions. Run: node tests/home-android-exact.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (f) => fs.readFileSync(path.join(root, f), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const homeJs = read("home/home.js"), homeCss = read("home/home.css");
const homeHtml = read("home/home.html");
let pass = 0, fail = 0;
const check = (n, c) => { console.log((c ? "PASS " : "FAIL ") + n); c ? pass++ : fail++; };
const has = (s, ...x) => x.every((v) => s.includes(v));
delete globalThis.Services;
require(path.join(root, "build/autoconfig/oxide-native.js"));
const OxideCore = globalThis.OxideCore;

check("default shortcuts Android order 4x2",
  OxideCore.DEFAULT_SHORTCUTS.map((s) => s[0]).join(",") ===
    "YouTube,GitHub,X,Figma,Reddit,Twitch,Notion,Linear" &&
  homeJs.indexOf('"X", "https://x.com"') <
    homeJs.indexOf('"Reddit", "https://www.reddit.com"'));
check("column top-anchored max 640, side pad 24 (compact desktop)",
  has(homeCss, "width:min(640px,100%)", "padding:16px 24px 14px",
    "margin:18px auto 0"));
check("order header clock greeting date search tiles cards footer",
  ["<header>", 'id="clock"', 'id="greeting"', 'id="date"',
   'id="search"', 'id="tiles"', 'id="weather-card"',
   'id="now-playing"', "<footer>"].every((v, i, a) =>
    i === 0 || homeHtml.indexOf(a[i - 1]) < homeHtml.indexOf(v)));
check("header logo 24, Oxide 17/600, shield chip + customize 32",
  has(homeCss, ".brand img{width:24px;height:24px}",
    "font-size:17px;font-weight:600",
    ".customize{width:32px;height:32px") &&
  has(homeHtml, 'id="shield-chip"', 'id="customize"'));
check("clock 56 w300 tabular, greeting 16/500, date 14 muted",
  has(homeCss, "#clock{font-size:3.5rem;font-weight:300",
    "font-variant-numeric:tabular-nums",
    "#greeting{font-size:1rem;font-weight:500",
    "#date{font-size:.875rem;color:var(--muted)"));
check("24h default, short date, engine placeholder, no engine line",
  has(native, 'getStr("oxide.home.clockFormat", "24")') &&
  has(homeJs, 'dataset.clockFormat !== "12"',
    'weekday: "short", day: "numeric", month: "short"',
    '$("q").placeholder = "Search " + name + " or enter address"') &&
  homeHtml.includes('placeholder="Search or enter address"') &&
  homeHtml.includes('id="engine-btn"') &&
  homeHtml.includes('id="engine-icon"') &&
  !homeHtml.includes("engine-name") &&
  homeCss.includes(".engine-row img{width:18px"));
check("search pill 44, dark frosted, 32 ember arrow",
  has(homeCss, "height:44px", "background:rgba(26,16,13,.58)",
    "backdrop-filter:blur(18px)",
    "#search button{width:32px;height:32px"));
check("tiles 4 cols, 60 high, gap 8, radius 16, icon 26, label 11.5/500",
  has(homeCss, "grid-template-columns:repeat(4,1fr);gap:8px",
    "--tile-h:60px", "--tile-icon:26px", "border-radius:16px",
    "font-size:.71875rem;font-weight:500"));
check("warm glass/border/cream/muted/ember tokens",
  has(homeCss, "rgba(44,31,25,.72)", "rgba(19,14,12,.72)",
    "--warm-border:rgba(255,190,145,.32)", "--cream:#F7EFE6",
    "--muted:#CDBBA8", "--accent:#FF6B2B"));
check("wallpaper vignette per theme, no double dim (batch3)",
  has(homeCss, "rgba(0,0,0,.34),rgba(0,0,0,0) 42%,rgba(0,0,0,.42)",
    "max(0,var(--wp-dim,.35) - .35)") &&
  has(homeJs, 'homePrefs.theme === "light"',
    '"linear-gradient(to bottom, rgba(244,244,246,.68), "',
    'homePrefs.theme === "obsidian"',
    '"linear-gradient(to bottom, rgba(0,0,0,.55), "',
    '"linear-gradient(to bottom, rgba(0,0,0,.34), "') &&
  homeCss.includes("html[data-theme=obsidian]"));
check("cards radius 20 warm glass .52; weather honest off",
  has(homeCss, "border-radius:20px", "rgba(44,31,25,.52)") &&
  has(homeHtml, 'id="weather-card"', "Weather is off",
    "Tap to add your city") &&
  has(homeJs, "No location is read") &&
  has(native, "oxide.home.showWeather", "Show weather on Home"));
check("now playing always present when enabled, honest empty, controls",
  homeHtml.includes('id="np-title">Nothing playing') &&
  has(homeJs, '"Nothing playing"', "np-toggle") &&
  has(native, "p.nowPlaying", "oxide-tor", "artwork:") &&
  homeHtml.includes('id="np-prev"') && homeHtml.includes("disabled"));
check("no Private/Tor/Burn footer (toolbar/menu) + pineapple sig",
  !homeHtml.includes("data-home-action") &&
  has(homeHtml, "Made in Love with Pineapple",
    "&copy; 2026 Orin Developers") &&
  has(native, "Oxide:HomeAction", "openBurnConfirm(win, null)",
    "openTorWindow(win)",
    "openPrivateWindow(win)",
    'openSettingsCategory(win, "home")',
    'shortcutForm(win, null, "add", null)'));
check("add tile after last, favicon/initial for user shortcuts",
  has(homeJs, '"Add shortcut"', "/favicon.ico", 'chip.className = "initial"',
    "tileRows) * tileCols()"));
check("customization prefs still wired",
  has(native, "oxide.home.showClock", "oxide.home.showShortcuts",
    "oxide.home.showSearch", "oxide.home.shortcutRows",
    "oxide.home.shortcutSize", "oxide.home.wallpaperDim",
    "oxide.home.wallpaperBlur", "oxide.home.layout",
    "oxide.home.showShield", "oxide.home.showGreeting",
    "oxide.home.fontSize", "oxide.home.wallpaper"));
console.log(`\nhome-android-exact: ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
