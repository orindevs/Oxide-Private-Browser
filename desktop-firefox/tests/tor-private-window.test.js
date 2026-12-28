"use strict";
/* Tor + Private = separate native NEW windows, empty address
   bar (Qasim 2026-12-26); landings redesigned premium minimal
   uncrowded with distinct wallpapers (2026-12-27). Tor must never
   show oxide://tor, Private never oxide://private; switching
   mode opens that mode's own window; Tor navigation without a
   connected helper is fail-closed. No live Tor is claimed or
   contacted by these checks.
   Run: node tests/tor-private-window.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (f) => fs.readFileSync(path.join(root, f), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const cfg = read("build/autoconfig/oxide.cfg");
const bg = read("private-tor/background.js");
const landing = read("private-tor/private-tor.js");
const landingHtml = read("private-tor/private-tor.html");
const landingCss = read("private-tor/private-tor.css");
const sub = read("settings/subpanels.js");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, c) => { console.log((c ? "PASS " : "FAIL ") + n); c ? pass++ : fail++; };
const has = (s, ...x) => x.every((v) => s.includes(v));

// Empty address bar on both landings, placeholders per mode.
check("landing internalUrl is empty, placeholders set",
  Core.internalUrl("tor-home") === "" &&
  Core.internalUrl("private-home") === "" &&
  Core.landingPlaceholder("tor-home") ===
    "Search DuckDuckGo Onion or enter address" &&
  /Search privately/.test(Core.landingPlaceholder("private-home")));
check("urlbar rewrite clears internal fills, keeps user typing",
  Core.urlBarShouldRewrite("about:blank?oxide=tor-home", "", null,
    true, "about:blank?oxide=tor-home") === true &&
  Core.urlBarShouldRewrite("oxide://tor", "", null, false,
    "about:blank?oxide=tor-home") === true &&
  Core.urlBarShouldRewrite("example.com", "", null, true,
    "about:blank?oxide=tor-home") === false &&
  Core.urlBarShouldRewrite("my search", "", null, false,
    "about:blank?oxide=private-home") === false);
check("cfg display layer also empties Private/Tor bars",
  has(cfg, '"private-home", "tor-home"])', "EMPTY_NAME.has(name)", 
    'if (page === "private-tor.html") return "";',
    'about === "about:privatebrowsing") return ""',
    "Search DuckDuckGo Onion or enter address") &&
  !cfg.includes('? "oxide://tor" : "oxide://private"') &&
  !cfg.includes('return "oxide://private";'));

// Separate new windows from every entry point.
check("Tor entry opens a completely new window, tagged",
  has(native, "function openTorWindow(win, url)",
    "const w = win.OpenBrowserWindow({});",
    "markTorWindow(w)", '"oxide-tor-window"',
    'loadTorHome(w, tab, false)') &&
  !native.includes("openTorTab(win, landing"));
check("Private entry opens a new private window",
  has(native, "function openPrivateWindow(win, url)",
    "win.OpenBrowserWindow({ private: true })") &&
  (native.match(/OpenBrowserWindow\(\{ private: true \}\)/g) || [])
    .length === 1);
check("menu/Home/context/typed routes use the window helpers",
  has(native, 'item("new-tor", "New Tor window", "onion")',
    'else if (m[1] === "tor") openTorWindow(win);',
    'else if (m[1] === "private") openPrivateWindow(win);',
    'case "new-tor": return openTorWindow(win);') &&
  has(sub, '"tor:openTorWindow"', "Open Tor window"));
// Qasim 2026-12-26: no bottom menu / Android tab switching /
// mode chips / bottom search bar in desktop Private/Tor windows.
check("no bottom menu/mode chips/bottom search (native+slice)",
  !/modeChips|modeBottomBar|ox-modechips|ox-bottombar|bbtn-/.test(native) &&
  !/segmented|foot-private|foot-tor|foot-burn|tab-private|tab-tor/
    .test(landingHtml + landing + landingCss) &&
  !native.includes("Search privately or enter .onion"));
check("switching via menu/cards opens the other window",
  has(native, 'item("new-private", "New Private window", "eyeOff")',
    'item("new-tor", "New Tor window", "onion")',
    '"Open Tor window"', "openTorWindow(win)") &&
  has(landing, "async function switchMode(next)",
    '"tor:openPrivate" : "tor:openTorWindow"',
    '$("switch-mode")') &&
  !landing.includes("setMode("));
check("slice Tor open creates a new window in the container",
  has(bg, "async function openTorWindow(msg, sender)",
    "browser.windows.create(",
    "{ url: landing, cookieStoreId: tor.cookieStoreId }",
    'case "tor:openTorWindow": return openTorWindow(msg, sender);'));

// Minimal landings (2026-12-27): one centred column each,
// distinct wallpaper, no cards/compare/circuit/metrics clutter.
check("Tor landing = minimal column, violet wallpaper, quiet controls",
  has(native, '"tor-home"(win, body)', "<h1>Browse with Tor</h1>",
    "Tor is not connected yet", "Connect Tor",
    "Security", "Standard", "Safer", "Safest",
    "New identity", "Bridges", "I already run Tor",
    "IP hidden once connected", ".onion sites open here",
    "DuckDuckGo", "Tor Project", "Proton", "Wikipedia",
    "tor-lavender-valley.jpg",
    "Search DuckDuckGo Onion or enter address") &&
  !/Tor Circuit|Onion Protections|SPEED DIAL|ox-tor-card|Browse through Tor/
    .test(native) &&
  // XHTML innerHTML: no bare boolean attrs / named entities /
  // unclosed img+br in the landings (surface fails to load).
  !native.includes("'hidden>") && !native.includes("&copy;") &&
  !native.includes('alt="">'));
check("Private landing = minimal column, matte wallpaper, search+facts",
  has(native, '"private-home"(win, body)',
    "<h1>Browse privately</h1>",
    "History not saved", "Cookies forgotten",
    "Burn Private", "Open Tor window",
    "#oxide-native-root.ox-private-home{background:#000}",
    "private-desert-stars.jpg") &&
  !/ox-priv-card|SPEED DIAL|Open Tor tab/.test(native));
check("wallpapers: bundled assets, local dirs only, never fetched",
  has(native, "function landingWallpaperCss()",
    '"wallpapers"', "private-desert-stars.jpg",
    "tor-lavender-valley.jpg") &&
  fs.existsSync(path.join(root,
    "build/autoconfig/wallpapers/private-desert-stars.jpg")) &&
  fs.existsSync(path.join(root,
    "build/autoconfig/wallpapers/tor-lavender-valley.jpg")) &&
  has(landingCss, "wallpapers/private-desert-stars.jpg",
    "wallpapers/tor-lavender-valley.jpg") &&
  !/https?:\/\//.test(landingCss));
check("Burn still reachable: desktop menu + Private text button",
  has(native, '"oxide-appmenu-burn"', "openBurnConfirm(win",
    'icon("flame", 15) + "Burn Private"'));

// Fail-closed Tor navigation.
check("torNavigationDecision: blocked unless ready+container",
  Core.torNavigationDecision({ torReady: false,
    inTorContainer: true }).action === "blocked" &&
  Core.torNavigationDecision({ torReady: true,
    inTorContainer: false }).action === "container-tab" &&
  Core.torNavigationDecision({ torReady: true,
    inTorContainer: true }).action === "load" &&
  /normal connection/.test(Core.torNavigationDecision({})
    .why));
check("address-bar Enter in Tor window never navigates direct",
  has(native, "const torTyped = inTor && typed &&",
    "navigateTorTab(win, url);",
    "function navigateTorTab(win, url)",
    "loadTorHome(win, tab, true)"));
check("new tabs in Tor window land on Tor Home; blocked converts",
  has(native, "function maybeTorHome(win)",
    "maybeTorHome(win);",
    '/[?&]blocked=1/.test(spec)'));
check("native Tor Home wired to slice status/commands",
  has(native, '"oxideTorStatus"', "oxideTorCommand",
    'torCommand(win, "connect")') &&
  has(bg, "oxideTorStatus: snap", "changes.oxideTorCommand",
    'cmd === "manualOn"'));
check("no live-Tor claim on the native Tor Home",
  has(native, "Tor is not connected yet",
    "never load over your normal connection") &&
  !/circuit ready/.test(native.slice(
    native.indexOf('"tor-home"(win, body)'),
    native.indexOf('"private-home"(win, body)'))));
// Minimal landings fit one screen: centred column, small dial.
check("landings fit: centred column + small dial tiles",
  has(native, ".ox-land{width:min(620px,100%)",
    "align-items:center;justify-content:center",
    ".ox-land-tile .tile{width:48px;height:48px",
    ".ox-land-emblem{width:68px;height:68px"));
check("no technical Tor address in user-facing copy",
  !native.includes("(127.0.0.1:9050)") &&
  !native.includes("route via your Tor on 127") &&
  !landing.includes("127.0.0.1") &&
  !sub.includes("127.0.0.1") &&
  has(native, 'title="Route this ',
    "window through the Tor you already run on this ",
    "This window uses the Tor you already run"));
check("Private says Tor window, not Tor tab",
  has(native, '"Open Tor window"') &&
  !native.includes("Use a Tor tab"));
check("address bar placeholder clears the Oxide logo",
  has(native, "#urlbar-input{padding-inline-start:8px !important}"));
check("speed dials use bundled original logos, never fetched",
  has(native, '"D", "duckduckgo"', '"W", "wikipedia"',
    'OxideCore.engineLogo(logo, 26)',
    '"https://www.startpage.com/"',
    "OxideCore.ENGINE_LOGOS[d[2]]"));
// Qasim 2026-12-26: Private browsing badge stays on the RIGHT
// side, immediately left of the down-arrow (list-all-tabs)
// button, in Oxide ember, not stock purple; Tor gets the same
// badge reading "Tor Private Browsing".
check("mode badge: right of tab bar left of arrow, ember, Tor label, stock hidden",
  has(native, "function ensureModeBadge(win)",
    '"Tor Private Browsing"', '"Private browsing"',
    ".private-browsing-indicator-with-label{display:none !important}",
    "#oxide-mode-badge svg{color:var(--ox-accent,#FF6B2B)",
    'doc.getElementById("alltabs-button")',
    "arrow.parentNode.insertBefore(badge, arrow)",
    "ensureModeBadge(win);") &&
  !native.includes("#9400ff") &&
  !/oxide-mode-badge[^}]*purple/i.test(native));
console.log(`\ntor-private-window: ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
