"use strict";
/* Reality Verify2 defects (2026-12-27): Home chip, shadow duplicate
   Downloads, Settings landing, about:newtab leak, Tor washed/Bridges,
   Reader no-op, star sheet, Shield sheet clip, motion 0s. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const cfg = read("build/autoconfig/oxide.cfg");
const home = read("home/home.js");
const reader = read("reader/background.js");
const stub = read("settings/settings.html");
const redirect = read("settings/redirect.js");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

check("home chip opens shield with slice fallback",
  has(home, "openShieldFromHome", 'homeAction("open-shield")',
    '"oxide-open"', "document.hidden"));
check("shadow settings page is a toggle-free redirect stub",
  !/ask-where|dl-strip-exif|toggle-wrap/.test(stub) &&
  has(stub, "redirect.js") &&
  has(redirect, "oxideSettingsRedirect", "hashchange"));
check("native converts stub tab, downloads hash to native category",
  has(native, "pollSettingsRedirect", 'downloads: "downloads-settings"',
    "loadOxideSurface(win, stub"));
check("settings landing is Shield everywhere generic",
  has(native, '"about:preferences": "shield"',
    '["settings", "Settings", () => openPanel(win, "shield")]') &&
  has(cfg, 'settings.html#privacy/shield', '"oxide://shield"'));
check("about home/newtab redirected + swept to Oxide Home",
  has(native, "maybeNormalHome", "home redirect",
    "/^about:(home|newtab)([?#]|$)/i"));
check("tor/private landing dark in light theme, wallpaper outranks",
  has(native, ":root.ox-light #oxide-native-root.ox-tor-home",
    "background:transparent;color:#F4F4F6"));
check("bottom anchors flip sheet above (Bridges clickable)",
  has(native, "Bottom anchors (Tor Bridges row)",
    "r.top - Math.min(h, win.innerHeight - 16) - 8"));
check("reader failure reported, native falls back/toasts",
  has(reader, "oxideReaderResult", "ok: false") &&
  has(native, "pollReaderResult",
    "Reader view could not open on this page"));
check("star shown on web, click opens bookmark sheet",
  !native.includes("#star-button-box,#reader-mode-button") &&
  has(native, 'closest("#star-button-box")', "openAddBookmarkSheet"));
check("shield sheet compact padding/tiles/sitebtn",
  has(native, "#oxide-shield-sheet{padding:13px 14px !important}",
    "#oxide-shield-sheet .tile{padding:6px 9px !important}"));
check("menu rows hover 100ms token, panel arrival instant (batch2)",
  has(native, "#oxide-main-menu .mm-row,#oxide-context-menu .citem,",
    "--ox-motion-hover:100ms",
    "transition:background-color var(--dur-state) var(--ease),",
    ":root.ox-anim-on .ox-sheet,:root.ox-anim-on #oxide-main-menu{animation:none}") &&
  !native.includes("--ox-motion-hover:110ms") &&
  !native.includes("ox-sheet-in .16s"));
console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
