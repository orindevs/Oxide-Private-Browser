"use strict";
/* New-tab flash (Qasim PC 2026-12-27): Chrome/Brave/Firefox/Edge
   first frame is theme-coloured, tab width ~100-125ms ease-out,
   no content/background fade. Firefox bug 1859350: async theme
   application paints light first — Oxide colours are synchronous. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const homeHtml = read("home/home.html");
const homeCss = read("home/home.css");
const native = read("build/autoconfig/oxide-native.js");
const uc = read("profile/chrome/userChrome.css");
const ucontent = read("profile/chrome/userContent.css");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

check("Home first frame synchronous warm-dark, before stylesheet",
  homeHtml.indexOf('style="background:#1A100D;color-scheme:dark"') > -1 &&
  homeHtml.indexOf("background:#1A100D") <
    homeHtml.indexOf('rel="stylesheet"') &&
  has(homeHtml, 'name="color-scheme" content="dark"',
    "html,body{background:#1A100D"));
check("Home wallpaper + font preloaded, no font swap flash",
  has(homeHtml, 'rel="preload" as="image"',
    "wallpapers/ember_wallpaper.jpg",
    'rel="preload" as="font"') &&
  homeCss.includes("font-display:optional") &&
  !homeCss.includes("font-display:swap"));
check("Home html itself dark (not only body)",
  has(homeCss, "html{background:#1A100D;color-scheme:dark}"));
check("native tabpanels theme bg all themes (existing profiles)",
  has(native, "tabpanels,.browserStack",
    "background:#121214!important",
    ":root.ox-light tabpanels",
    ":root.ox-obsidian tabpanels"));
check("userChrome mirror tabpanels + 100ms tab + reduced motion",
  has(uc, "tabpanels", "background:var(--oxide-bg)!important",
    "transition:min-width 100ms ease-out,max-width 100ms ease-out",
    "prefers-reduced-motion:reduce"));
check("stock about:newtab/home html+body coloured, not body only",
  has(ucontent, "html,body{background:#121214!important",
    "html,body{background:#F4F4F6!important"));
check("no Home background fade-in animation",
  !/body\{[^}]*animation/.test(homeCss) &&
  !homeCss.includes("@keyframes home-in"));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
