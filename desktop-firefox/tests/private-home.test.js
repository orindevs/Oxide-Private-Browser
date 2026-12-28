"use strict";
/* Private landing (Qasim 2026-12-27 redesign): premium minimal
   uncrowded centred column over the Desert Stars wallpaper
   dimmed to matte near-black; search pill, 3 quiet facts,
   small dial, Burn/Open Tor text buttons. No cards/compare/
   customize/clock/weather/Now Playing/history. Shield runs in
   Private without persisting private-derived totals.
   Run: node tests/private-home.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (f) => fs.readFileSync(path.join(root, f), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const shieldBg = read("shield/background.js");
const shieldMan = JSON.parse(read("shield/manifest.json"));
const idMan = JSON.parse(read("identity/manifest.json"));
const pol = JSON.parse(read("distribution/policies.json"));
const pol2 = JSON.parse(read("build/distribution/policies.json"));
const onboarding = read("build/autoconfig/oxide-onboarding.js");
let pass = 0, fail = 0;
const check = (n, c) => { console.log((c ? "PASS " : "FAIL ") + n); c ? pass++ : fail++; };
const has = (s, ...x) => x.every((v) => s.includes(v));

check("private new tabs route to native Private Home, not stock/Home",
  has(native, "function maybePrivateHome",
    'loadOxideSurface(win, tab, "private-home")',
    "about:(privatebrowsing|home|newtab)",
    '"private-home"]') &&
  has(native, '"private-home", "tor-home"]', "EMPTY_URL_SURFACES.includes(surface)",
    "function openPrivateWindow(win, url)"));
check("minimal design: matte wallpaper, headline, facts, dial, text controls",
  has(native, "#oxide-native-root.ox-private-home{background:#000}",
    "Browse privately",
    "History, cookies and", "forgotten when you",
    "Sites can still see your IP address.",
    "History not saved", "Cookies forgotten",
    "Burn Private", "Open Tor window",
    "private-desert-stars.jpg", "landingWallpaperCss",
    "OxideCore.oxideFaviconUri()") &&
  !/ox-priv-card|SPEED DIAL|COOKIE SANDBOX|TRACKER BLOCK/
    .test(native));
check("landing wallpaper assets bundled (both modes, distinct)",
  fs.existsSync(path.join(root,
    "build/autoconfig/wallpapers/private-desert-stars.jpg")) &&
  fs.existsSync(path.join(root,
    "build/autoconfig/wallpapers/tor-lavender-valley.jpg")) &&
  fs.existsSync(path.join(root,
    "private-tor/wallpapers/private-desert-stars.jpg")) &&
  fs.existsSync(path.join(root,
    "private-tor/wallpapers/tor-lavender-valley.jpg")));
check("no glass/customize/Now Playing/history on Private landing",
  (() => {
    const i = native.indexOf('"private-home"(win, body)');
    const seg = native.slice(i, native.indexOf("private(win, body)", i))
      .split("\n").filter((l) => !l.trim().startsWith("//")).join("\n");
    return i > 0 && !/>Customize<|Now Playing|Jump back|Weather is|Good (morning|afternoon|evening)/i.test(seg);
  })());
check("live Shield values + private search engine + Burn/Tor wired, no bottom menu",
  has(native, 'getBool("privacy.trackingprotection.pbmode", true)',
    'getBool("oxide.shield.adblock", true)',
    'chosenSearchEngine(win, "private")',
    "openBurnConfirm(win, e.currentTarget)",
    "openTorWindow(win)", '"oxide-appmenu-burn"',
    '"oxide.private.shortcuts"') &&
  !/modeChips|modeBottomBar|ox-modechips|ox-bottombar/.test(native));
check("Now Playing/history excluded from Private at source",
  has(native, "if (!win || isPrivate(win)) return []"));
check("Shield + Identity allowed in Private, others not granted",
  shieldMan.incognito === "spanning" && idMan.incognito === "spanning" &&
  pol.policies.ExtensionSettings["shield@oxide.orin"].private_browsing === true &&
  pol.policies.ExtensionSettings["identity@oxide.orin"].private_browsing === true &&
  Object.keys(pol.policies.ExtensionSettings).length === 2 &&
  JSON.stringify(pol) === JSON.stringify(pol2));
check("Shield totals never persist Private-derived counts",
  has(shieldBg, "incognitoTabs", "trackIncognito",
    "!incognitoTabs.has(tabId)"));
check("explicit saves hidden in Private/Tor menus",
  has(native,
    '...(priv ? [] : [item("reading-list", "Add to reading list", "bookmark")])',
    '...(priv ? [] : [item("image-wallpaper"'));
check("HTTPS-only defaults on, user choice still wins",
  native.includes('defBranch.setBoolPref(\n    "dom.security.https_only_mode", true)'));
check("onboarding writes real pbmode pref",
  onboarding.includes('extraBool("privacy.trackingprotection.pbmode")') &&
  !onboarding.includes("pbmode.enabled"));
console.log(`\nprivate-home: ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
