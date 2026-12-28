"use strict";
/* Tor landing (Qasim 2026-12-26 windows; 2026-12-27 minimal
   redesign): Tor entry opens a NEW Tor window with the native
   landing (Lavender Valley wallpaper dimmed violet-black),
   empty address bar, fail-closed, honest not-connected. The
   slice landing remains the blocked/fallback page, mirrored
   minimal with the same wallpapers.
   No live Tor is claimed or contacted by these checks.
   Run: node tests/tor-home.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (f) => fs.readFileSync(path.join(root, f), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const cfg = read("build/autoconfig/oxide.cfg");
const html = read("private-tor/private-tor.html");
const js = read("private-tor/private-tor.js");
const css = read("private-tor/private-tor.css");
const bg = read("private-tor/background.js");
let pass = 0, fail = 0;
const check = (n, c) => { console.log((c ? "PASS " : "FAIL ") + n); c ? pass++ : fail++; };
const has = (s, ...x) => x.every((v) => s.includes(v));

check("Tor Home landing is not intercepted to a stub surface",
  !native.includes('"private-tor.html": "private"') &&
  has(native, "private-tor.html is NOT intercepted"));
check("Tor entry opens new window, Tor Home in container, tagged",
  has(native, "function openTorWindow(win, url)",
    "markTorWindow(w)", 'loadTorHome(w, tab, false)',
    'tab.setAttribute("oxide-tor", "true")',
    '"tor-home"(win, body)') &&
  !native.includes('openUrl(win, url || "about:home", "tab"'));
check("web address without Tor ready: blocked landing, never direct",
  has(native, "torNavigationDecision", "loadTorHome(w, tab, true)") &&
  has(bg, "Connect Tor first", "blocked-page",
    "private-tor.html?mode=tor&blocked=1"));
check("typed oxide://tor opens new Tor window; bar stays empty",
  has(native, 'else if (m[1] === "tor") openTorWindow(win);',
    '"private-home", "tor-home"]', "EMPTY_URL_SURFACES.includes(surface)") &&
  has(cfg, '"private-home", "tor-home"])', "EMPTY_NAME.has(name)", 
    'if (page === "private-tor.html") return "";'));
check("landing honest: not connected, connect, new identity gated",
  has(html, "Tor is not connected yet", "Connect Tor", "New identity",
    'id="secondary" disabled') &&
  has(js, "stay blocked", "never load over your normal connection",
    "Connect Tor first"));
// Qasim 2026-12-26: no Android tab switching/bottom menu on
// desktop; compare cards + desktop chrome switch modes, Burn
// stays in the desktop menu / Private secondary button.
check("landing: minimal, no cards/compare/bottom menu, signature",
  has(html, "Browse with Tor", "DuckDuckGo Onion",
    'id="switch-mode"', 'id="facts"',
    "Made in Love with Pineapple",
    "&copy; 2026 Orin Developers") &&
  has(css, "wallpapers/tor-lavender-valley.jpg",
    "wallpapers/private-desert-stars.jpg") &&
  !/segmented|foot-private|foot-tor|foot-burn|tab-private|tab-tor|card-private|card-tor|class="cards"|class="compare"/
    .test(html + js + css) &&
  has(js, '"tor:burnPrivate"', "async function switchMode(next)"));
check("no live-Tor claim in landing copy",
  !/Tor connected|circuit ready/.test(html) &&
  has(js, 'torStatus.torVerified', "not checked by Oxide"));
console.log(`\ntor-home: ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
