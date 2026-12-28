"use strict";
/* Default browser + Reset settings + About Oxide categories
   (Qasim 2026-12-26, Chrome settings gaps). Run:
   node tests/default-reset-about.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (...subs) => subs.every((x) => native.includes(x));

check("drill icons Default/Reset",
  has('"Default browser": "monitor"', '"Reset settings": "rotate"'));
check("Default inside General, Reset under System (no standalone row)",
  has('note("Default browser and link types")', 'handlerRow("Email links"',
      'head("Reset settings")') &&
  !native.includes('["reset", "Reset"') &&
  !native.includes('["default", "Default"'));
check("default status via shell service, honest unknown",
  has("ShellService.sys.mjs", "nsIShellService", "isDefaultBrowser",
      "Oxide cannot check this here"));
check("make default action + OS confirm honesty",
  has("setDefaultBrowser(true, false)", "Make default",
      "default browser settings"));
check("check-on-startup pref",
  has('"browser.shell.checkDefaultBrowser"'));
check("reset confirm two-step",
  has("Reset all settings?", "Yes, reset", "Cancel"));
check("reset prefs only, keeps data",
  has("resetSettingsPrefs", "prefHasUserValue", "clearUserPref",
      "Bookmarks, history and passwords were kept",
      "oxide.readingList", "oxide.sync.", "oxide.vault."));
check("reset never touches places/logins APIs",
  !/resetSettingsPrefs[\s\S]{0,900}(Places|logins|Sanitizer)/.test(native));
check("about sidebar bottom (last NAV entry)",
  /\["extensions", "Extensions", "puzzle"\],\s*\["about", "About Oxide", "info"\],\s*\];/.test(native));
check("about in sidebar, no duplicate General feature index",
  has('"About Oxide"') && !native.includes("featRow("));
const aboutBlock = native.slice(native.indexOf("    about(win, body) {"),
  native.indexOf("    async library(win, body) {"));
check("about PC-wide: identity panel left, card grid right",
  has("about-pc", "about-identity", "about-grid", "about-wide",
      "grid-template-columns:300px minmax(0,1fr)",
      ".body>.about-pc{max-width:1180px}") &&
  aboutBlock.indexOf("about-identity") <
    aboutBlock.indexOf("about-grid"));
check("about same features: hero, badge, default button",
  has("about-hero", "OXIDE_LOGO_SVG", "Oxide Browser",
      "v0.1.0", "Beta", "Set as Default Browser",
      "makeDefaultBrowser()") &&
  aboutBlock.indexOf("about-hero") <
    aboutBlock.indexOf("Set as Default Browser"));
check("about same features: Updates + Protection + actions",
  has('groupLabel("Updates")',
      '"Automatic update notifications"', '"Check for updates"',
      'groupLabel("Protection")', '"Ad & Tracker Shield"',
      '"Tor"', '"App License"', '"MITNC-1.0"',
      '"Check for filter updates"', '"Privacy Policy"',
      '"Licenses"') &&
  aboutBlock.indexOf('groupLabel("Updates")') <
    aboutBlock.indexOf('groupLabel("Protection")'));
check("about sections match desktop sidebar palette, not Android warm",
  has(".about-pc .card{background:#17171A;",
      "border-color:#2C2C32}",
      ":root.ox-light #oxide-native-root .about-pc .card{background:#FFFFFF;",
      ":root.ox-obsidian #oxide-native-root .about-pc .card{background:#050505;"));
// Attribution names (Mozilla/Gecko/Firefox/Bergamot/Lucide) are required
// in the Licenses box only; the rest of About stays plain-words.
const aboutNoLicenses = aboutBlock.replace(
  /const licenseBox = expand\(licenseRow, \[[\s\S]*?\]\);/, "");
check("about plain words, no technical/engine names",
  !/Firefox|Gecko|uBlock|Mozilla|\bESR\b|telemetry|\binstaller\b/i
    .test(aboutNoLicenses) &&
  /Mozilla Gecko and Firefox engine/.test(aboutBlock) &&
  /Bergamot translation/.test(aboutBlock) &&
  /adblock-rust/.test(aboutBlock) &&
  /Lucide icons/.test(aboutBlock) &&
  /MIT No /.test(aboutBlock) && /Commercial use is allowed/.test(aboutBlock) &&
  /Claude AI use, training, and derivatives/.test(aboutBlock));
check("pineapple signature above copyright",
  aboutBlock.includes("Made in Love with Pineapple") &&
  aboutBlock.includes("2026 Orin Developers") &&
  aboutBlock.indexOf("Made in Love with Pineapple") <
    aboutBlock.indexOf("2026 Orin Developers"));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
