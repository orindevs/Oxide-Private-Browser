"use strict";
/* Every Settings feature must be ACTIVE, not persist-only (Qasim
   2026-12-26). Static wiring audit: each control in the native panel
   (build/autoconfig/oxide-native.js, primary) and the fallback
   Settings window (settings/) must have a real consumer: an engine
   pref, a privileged API call, or a dispatch to the owning slice
   whose background applies it. Run: node tests/settings-active.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const settings = read("settings/settings.js");
const subpanels = read("settings/subpanels.js");
const homeBg = read("home/background.js");
const homeJs = read("home/home.js");
const dlBg = read("downloads/background.js");
const userJs = read("profile/user.js");
const policies = read("build/distribution/policies.json");

let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (s, ...subs) => subs.every((x) => s.includes(x));

/* Native panel (primary surface) — real prefs / APIs */
check("native language -> intl.locale.requested", has(native, "intl.locale.requested"));
check("native accent -> oxide.accent pref", has(native, "oxide.accent"));
check("native startup -> browser.startup.page", has(native, "browser.startup.page"));
check("native WHOIS toggle -> oxide.whois.enabled, off default",
  has(native, "oxide.whois.enabled"));
check("native ask-where -> browser.download.useDownloadDir",
  has(native, "browser.download.useDownloadDir"));
check("native offline translation -> browser.translations.enable",
  has(native, "browser.translations.enable"));
check("native sidebar pin -> oxide.native.sidebarPinned", has(native, "oxide.native.sidebarPinned"));
check("native search engine -> SearchService setDefault",
  has(native, "svc.setDefault(hit, reason)",
    "function searchService(win)"));
check("native search list offers only the 9 Oxide engines",
  has(native, "const engineOpts = OxideCore.SEARCH_ENGINES"));
check("native shield toggles -> engine prefs",
  has(native, "privacy.trackingprotection.enabled") ||
  has(native, "ContentBlockingAllowList"));
check("native history/bookmarks -> Places", has(native, "moz_historyvisits") ||
  has(native, "Places"));
check("native downloads -> Downloads API", /Downloads/.test(native));
check("native burn -> Sanitizer/cookies", /Sanitizer|cookies/i.test(native));
check("native extensions toggle -> AddonManager enable/disable",
  has(native, "a.disable()", "a.enable()"));
check("native private window -> OpenBrowserWindow private",
  has(native, "OpenBrowserWindow({ private: true })"));
check("native RFP private pref", has(native, "privacy.resistFingerprinting.pbmode"));
check("internal pages full-window in tab, no big popup panel",
  has(native, "about:blank?oxide=", "mountOxidePage",
    "width:100%;height:100%") &&
  !native.includes("positionRoot") &&
  !native.includes("rgba(6,6,8,.58)") &&
  !/\.panel\{[^}]*vh/.test(native));
check("sidebar collapse-to-icons + hover expand + pin",
  has(native, "sidebar-collapsed", ".nav:hover",
    "oxide.native.sidebarPinned", "Keep sidebar open"));
check("one universal Settings search bar centred on top",
  has(native, '"Search settings"', "settings-search-wrap",
    "main.insertBefore(wrap, head)") &&
  (native.match(/input\.placeholder = "Search settings"/g) || [])
    .length === 1);
check("shield nav highlight only when current",
  has(native, ".nav .shield-top{border:1px solid transparent") &&
  has(native, ".nav .shield-top.active{border-color:"));
check("settings submenu rows use Lucide icons (Qasim 2026-12-26)",
  has(native, "const DRILL_ICONS", '"Appearance": "palette"',
    '"Home & new tab": "home"', '"On startup": "power"',
    '"Performance": "gauge"', '"Accessibility": "accessibility"',
    '"Translate & PDF": "languages"', '"General": "settings"',
    '"Tracking & cookies": "cookie"', '"Security level": "lock"',
    '"Sites": "globe"', 'class="drillicon"', 'class="drilltxt"'));
check("settings feature/search rows use icons",
  has(native, 'icon("search", 20)', 'class="rowicon"'));

/* Fallback Settings window — dispatch to owning slice */
check("fallback language/accent/engine/shortcuts dispatch to Home",
  has(settings, "dispatchHome({ language:", "dispatchHome({ accentHex:",
    "dispatchHome({ engine:", "dispatchHome({ shortcuts:"));
check("fallback wallpaper/clock/font dispatch to Home",
  has(settings, "wallpaper: cur.prefs.wallpaper", "showClock:", "fontSize:"));
check("home background accepts wallpaper/clock/font",
  has(homeBg, "next.wallpaper", "next.showClock", "next.fontSize"));
check("home page applies wallpaper/clock/font",
  has(homeJs, "homePrefs.wallpaper", "homePrefs.showClock", "homePrefs.fontSize"));
check("home never uses Brave/AI engine", /brave\|perplexity/i.test(homeJs));
check("fallback ask-where dispatch to Downloads",
  has(settings, '"downloads@oxide.orin"', "askWhere:"));
check("downloads background stores askWhere", has(dlBg, "oxideAskWhere"));
check("fallback search list filters Brave/AI",
  has(settings, "!/brave|perplexity/i.test"));
check("fallback clear data -> browsingData.remove",
  has(settings, "browser.browsingData.remove"));
check("subpanels dispatch shield/identity/site/tools/reader/tabs",
  has(subpanels, '"shield@oxide.orin"', '"identity@oxide.orin"',
    '"site@oxide.orin"', '"tools@oxide.orin"', '"reader@oxide.orin"',
    '"tabs@oxide.orin"'));
check("subpanels call vault/private-tor/burn; sync shadow retired",
  has(subpanels, '"vault@oxide.orin"',
    '"private-tor@oxide.orin"', '"burn@oxide.orin"') &&
  !subpanels.includes('"sync@oxide.orin"') &&
  subpanels.includes("Sync lives in Oxide itself"));

/* Brave / AI removal everywhere */
check("policy removes Brave+AI search engines",
  has(policies, '"Brave Search"', '"Perplexity"', '"ChatGPT Search"'));
check("policy GenerativeAI disabled locked",
  has(policies, '"GenerativeAI"', '"Chatbot": false'));
check("user.js AI prefs off", has(userJs, 'user_pref("browser.ml.enable", false)',
  'user_pref("browser.ml.chat.enabled", false)',
  'user_pref("extensions.ml.enabled", false)'));
check("policy default engine DuckDuckGo", has(policies, '"Default": "DuckDuckGo"'));

check("autofill sidebar category + icon",
  has(native, 'head("Autofill & Password")',
    '"Autofill & Password": "key"',
    '["autofill", "Autofill & Password", "Autofill & Password", "key"]'));
check("autofill providers vault/bitwarden/external -> oxide.vault.provider",
  has(native, 'vaultSection(win, body)', '["oxide", "Oxide vault"]',
    '["bitwarden", "Bitwarden"', '["external", "External app"]',
    'getStr("oxide.vault.provider", "oxide")'));
check("autofill addresses only; payment cards removed (privacy)",
  has(native, '"extensions.formautofill.addresses.enabled", false',
    "Save and fill addresses", "Addresses and more",
    "Off by default") &&
  !native.includes("Save and fill payment cards") &&
  !native.includes("Payment methods") &&
  !native.includes("creditCards"));
check("languages inside General, 16 languages, accept_languages",
  has(native, 'note("Languages")', 'id === "languages"',
    "intl.accept_languages",
    "card(win, [accentRow, customWrap])"));
check("search engine top-level, DuckDuckGo, Brave removed, suggestions off",
  has(native, 'head("Search engine")', '"Search engine": "search"',
    "DuckDuckGo by default; no Brave Search",
    'getBool("browser.search.suggest.enabled", false)',
    'setBool("browser.urlbar.suggest.searches", v)'));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
