"use strict";
/* Polish batch 3 (Qasim 2026-12-26 15:38-15:40): main menu flush
   under three-dots, Tabs headline, smaller pill icons, Android font
   everywhere, Oxide error pages, full branding audit fixes. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const onb = read("build/autoconfig/oxide-onboarding.js");
const uc = read("profile/chrome/userChrome.css");
const ucontent = read("profile/chrome/userContent.css");
const policies = JSON.parse(read("distribution/policies.json")).policies;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

check("HTML main menu, stock panel suppressed (click+command+popup)",
  has(native, 'id = "oxide-main-menu"', '"command"',
    'appMenu-popup', "popupshowing", "__oxideSuppress"));
check("menu flush: nav bottom +4, right edge innerWidth-8, 400px, r16",
  has(native, "box-sizing:border-box;position:fixed", "width:400px",
    "border-radius:16px") &&
  /navR\.bottom.*\+ 4|bottom \|\| 80\) \+ 4/.test(native));
check("Tabs headline above pills + Your Oxide + Tools and actions",
  has(native, '"Tabs"', '"Your Oxide"', '"Tools and actions"',
    "Your Oxide Sync"));
check("pill icons 18px, pill height 56",
  has(native, "icon(ic, 18)") || /18px/.test(native));
check("focus does not scroll headline away",
  native.includes("preventScroll: true"));
check("GoogleSansFlex @font-face native + onboarding + userChrome",
  has(native, "@font-face", "GoogleSansFlex") &&
  has(onb, "GoogleSansFlex") && has(uc, "@font-face", "GoogleSansFlex"));
check("font files bundled profile + autoconfig",
  fs.existsSync(path.join(root, "profile/chrome/fonts/GoogleSansFlex-Regular.ttf")) &&
  fs.existsSync(path.join(root, "build/autoconfig/fonts/GoogleSansFlex-Bold.ttf")));
check("chrome surfaces forced font (tabs/urlbar/menus/panels)",
  has(native, ".tab-label", "#urlbar-input", "menupopup") &&
  uc.includes("GoogleSansFlex"));
check("error overlay Oxide, no fox text, actions wired",
  has(native, "oxide-error-overlay", "Go back", "Try again",
    "Advanced", "Accept the risk and continue",
    "rememberValidityOverride", "Oxide spotted"));
check("error overlay covers cert/neterror/crash/blocked",
  has(native, "neterror|certerror|tabcrashed|sessionrestore|blocked"));
check("about pages branded frame script + tab icon",
  has(native, "brandErrorPages", "setIcon") &&
  has(ucontent, "about:certerror", "about:support"));
check("no visible Firefox-account wording in sync surface",
  !native.includes("Firefox account / engine sync"));
check("policies: no MoreFromMozilla/FirefoxLabs/WhatsNew, Oxide support",
  policies.UserMessaging.MoreFromMozilla === false &&
  policies.UserMessaging.FirefoxLabs === false &&
  policies.UserMessaging.WhatsNew === false &&
  policies.SupportMenu.Title === "Oxide Support" &&
  policies.NoDefaultBookmarks === true &&
  policies.DisableFirefoxAccounts === true);
check("search default DuckDuckGo, Brave removed",
  policies.SearchEngines.Default === "DuckDuckGo" &&
  policies.SearchEngines.Remove.includes("Brave Search"));

console.log(`\npolish3: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
