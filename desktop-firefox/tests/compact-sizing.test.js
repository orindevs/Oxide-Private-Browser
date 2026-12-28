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

check("chrome type: tabs 12 token, urlbar 13 token, menus 13",
  has(native, ".tab-label{font-size:var(--text-sm) !important;",
    "#urlbar-input{font-size:var(--text) !important;",
    ".subviewbutton,menuitem,menu{font-size:13px !important}",
    "--text:13px;--text-sm:12px;--lh:18px;--lh-sm:16px;"));
check("toolbar buttons 32px hit target (sp-8 token)",
  has(native, "#nav-bar .toolbarbutton-1{color:var(--text-c) !important;",
    "min-width:var(--sp-8) !important", "--sp-8:32px;"));
check("settings title 22/28, row label 13/18, desc 12/16 tokens",
  has(native, ".panel.settings-search-top .head h1{",
    "font-size:22px !important;line-height:28px !important}",
    ".panel.settings-search-top .row .t{",
    "font-size:var(--text) !important;line-height:var(--lh) !important}",
    ".panel.settings-search-top .row .d{",
    "color:var(--muted) !important;font-size:var(--text-sm) !important;",
    "line-height:var(--lh-sm) !important;margin-top:0 !important}"));
check("settings row min 48px, content max 680px",
  has(native, "padding:var(--sp-2) var(--sp-4) !important;",
    "min-height:48px !important",
    ".panel.settings-search-top .body>*{",
    "width:100% !important;max-width:680px !important;"));
check("toggle 40x22, thumb left:3+translateX(18)=21 (not 52x30)",
  has(native, ".panel.settings-search-top .toggle{",
    "width:40px !important;height:22px !important;flex:0 0 40px !important;",
    ".panel.settings-search-top .toggle::after{",
    "top:3px !important;left:3px !important;width:16px !important;",
    ".panel.settings-search-top .toggle.on::after{",
    "transform:translateX(18px) !important}") &&
  !native.includes(".toggle{width:52px") &&
  !native.includes(".toggle.on::after{left:21px}"));
check("controls 32px (sp-8) / 13px token",
  has(native, ".panel.settings-search-top .btn{",
    "gap:var(--sp-2) !important;min-height:var(--sp-8) !important;",
    "padding:0 var(--sp-4) !important;",
    "font-size:var(--text) !important;line-height:var(--lh) !important;",
    "min-height:var(--sp-8) !important;height:var(--sp-8) !important;"));
check("settings search 36px, input 13px token",
  has(native, ".panel.settings-search-top .settings-search{",
    "height:36px !important;gap:var(--sp-3) !important;",
    "padding:0 var(--sp-1) 0 var(--sp-4) !important;",
    ".settings-search input[type=text]{font-size:var(--text) !important;"));
check("sidebar kept 260px (Qasim), rows 13px token",
  has(native, ".panel.settings-search-top .nav{",
    "margin-top:60px !important;max-height:calc(100% - 60px) !important;",
    "width:260px !important;flex:0 0 260px !important;",
    ".panel.settings-search-top .nav button{",
    "gap:var(--sp-3) !important;font-size:var(--text) !important;",
    "padding:var(--sp-2) var(--sp-3) !important;"));
check("main menu 340px, rows 32px (sp-8)/13px token",
  has(native, "#oxide-main-menu{box-sizing:border-box;position:fixed;" +
    "z-index:2147483647;width:340px;",
    "#oxide-main-menu .mm-row,#oxide-context-menu .citem,",
    "border-radius:var(--r-md) !important;min-height:var(--sp-8) !important;"));
check("context menu 272px, rows 32px (sp-8)/13px token",
  has(native, "#oxide-context-menu{position:fixed;z-index:2147483647;width:272px;",
    "padding:var(--sp-1) var(--sp-3) !important;",
    "font-size:var(--text) !important;line-height:var(--lh) !important;"));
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
check("native row card sp-1/0 radius r-lg, ext card compact",
  has(native, ".panel.settings-search-top .card{",
    "border:1px solid var(--border) !important;",
    "border-radius:var(--r-lg) !important;",
    "padding:var(--sp-1) 0 !important;margin:0 !important;",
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
