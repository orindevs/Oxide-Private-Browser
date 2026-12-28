"use strict";
/* Compact sizing (Qasim 2026-12-27: match Brave size/style).
   Research: docs/COMPACT-SIZING-RESEARCH-2026-12-27.md
   Run: node tests/compact-sizing.test.js */
const fs = require("fs"), path = require("path");
const read = (f) => fs.readFileSync(path.join(__dirname, "..", f), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const onboard = read("build/autoconfig/oxide-onboarding.js");
const settings = read("settings/settings.css");
const home = read("home/home.css");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (src, ...x) => x.every((y) => src.includes(y));

check("chrome type: tabs 12 token, urlbar 14, menus 13",
  has(native, ".tab-label{font-size:var(--text-sm) !important;",
    "#urlbar-input{font-size:14px !important}",
    ".subviewbutton,menuitem,menu{font-size:13px !important}"));
check("toolbar buttons 32px hit target",
  has(native, "#nav-bar .toolbarbutton-1{min-width:32px"));
check("settings title 22/28, row label 13/18, desc 12/17",
  has(native, ".head h1{font-size:22px;line-height:28px;",
    ".row .t{font-size:13px;line-height:18px;",
    ".row .d{color:#9E9EA8;font-size:12px;line-height:17px;"));
check("settings row min 48px, content max 680px",
  has(native, "padding:10px 0;min-height:48px;",
    "#oxide-native-root .body>*{max-width:680px}"));
check("toggle 40x22 (not mobile 52x30)",
  has(native, ".toggle{width:40px;height:22px;",
    ".toggle.on::after{left:21px}") &&
  !native.includes(".toggle{width:52px"));
check("controls 32px / 13px",
  has(native, "min-height:32px;box-sizing:border-box;max-width:280px}",
    "font-size:13px;line-height:18px;font-weight:600;padding:7px 14px"));
check("settings search 36px, input 13px",
  has(native, "height:36px;padding:0 6px 0 14px;",
    "font:inherit;font-size:13px;"));
check("sidebar kept 260px (Qasim), rows 13px",
  has(native, ".nav{width:260px;flex:0 0 260px;",
    ".nav button{padding:7px 10px;font-size:13px}"));
check("main menu 340px, rows 32px/13px",
  has(native, "#oxide-main-menu{box-sizing:border-box;position:fixed;" +
    "z-index:2147483647;width:340px;", "min-height:32px}"));
check("context menu 272px, rows 30px/13px",
  has(native, "width:272px;", "cursor:pointer;min-height:30px}"));
check("sheet big toggle 44x26, host 15px",
  has(native, ".bigtoggle{width:44px;height:26px;",
    ".ox-sheet .host{font-size:15px;"));
check("density variants relative to compact baseline",
  has(native, "ox-density-compact #oxide-native-root .row" +
    "{padding:6px 0;min-height:40px}",
    "ox-density-spacious #oxide-native-root .row" +
    "{padding:16px 0;min-height:60px}"));
check("onboarding h1 20/24, lead 12.5/18 (compact card)",
  has(onboard, "#oxide-onboarding h1{font-size:20px;line-height:24px;",
    "#oxide-onboarding p.lead{color:var(--muted);font-size:12.5px;line-height:18px;",
    "#oxide-onboarding h1{font-size:18px;line-height:22px}"));
check("extension settings: h1 22, nav 13, toggle 40x22",
  has(settings, "h1{font-size:22px;line-height:28px;",
    "font-weight:500;font-size:13px;line-height:18px;",
    ".toggle-wrap i{width:40px;height:22px;"));
check("home: clock 3.5rem, search 44px, tiles 60px",
  has(home, "#clock{font-size:3.5rem;", "height:44px;margin-top:16px;",
    "--tile-h:60px;"));

/* Card scale (Qasim follow-up): standard card radius 12,
   padding 14/16, gap 12; no mobile 18-22px card radius. */
const slices = ["sync/sync.css","tools/tools.css","site/site.css",
  "profiles/profiles.css","identity/identity.css","vault/vault.css",
  "downloads/downloads.css","spaces/spaces.css","library/library.css",
  "tabs/tabs.css","burn/burn.css","shield/shield.css","reader/reader.css"]
  .map(read).join("\n");
check("standard card: radius 12, padding 14/16, gap 12",
  has(slices, "border-radius:12px;padding:14px 16px") &&
  !/\.card\{[^}]*border-radius:(18|20|22)px/.test(slices));
check("native row card 2/16 radius 12, ext card compact",
  has(native, "#oxide-native-root .card{padding:2px 16px;",
    ".ext-card{border:1px solid #2C2C32;border-radius:12px;",
    "minmax(320px,1fr));gap:12px}"));
check("about cards compact: gap 12, logo 80, name 24",
  has(native, "grid-template-columns:300px minmax(0,1fr);gap:12px",
    ".about-logo{display:block;width:80px;height:80px}",
    "font-size:24px;font-weight:700;"));
check("home widget card radius 14, tile radius 12 desktop",
  has(home, ".card{padding:11px 14px;border-radius:14px;gap:10px}",
    ".tile{border-radius:12px;gap:4px}"));
check("sheet inner card radius 10 padding 10/12",
  has(native, ".ox-sheet .card{background:rgba(255,255,255,.03);" +
    "border:1px solid #2C2C32;border-radius:10px;padding:10px 12px}"));

console.log(pass + "/" + (pass + fail) + " pass");
process.exit(fail ? 1 : 0);
