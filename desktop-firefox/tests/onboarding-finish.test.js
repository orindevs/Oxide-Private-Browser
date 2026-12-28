"use strict";
/* Chunk3 pure model: onboarding Finish import/sync targets,
   Chromium profile probing, browser-import defaults.
   Run: node tests/onboarding-finish.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };

check("import choice -> browser name",
  Core.importChoiceBrowser("chrome") === "Google Chrome" &&
  Core.importChoiceBrowser("edge") === "Microsoft Edge" &&
  Core.importChoiceBrowser("safari") === "Safari" &&
  Core.importChoiceBrowser("html") === null &&
  Core.importChoiceBrowser("skip") === null);
const cands = [
  { id: "chrome", name: "Google Chrome", profile: "Default" },
  { id: "chrome", name: "Google Chrome", profile: "Profile 1" },
  { id: "brave", name: "Brave", profile: "Default" },
  { name: "Firefox" },
];
check("filter keeps chosen browser only, all its profiles",
  cands.filter((c) => Core.importCandidateMatches("chrome", c))
    .length === 2 &&
  cands.filter((c) => Core.importCandidateMatches("brave", c))
    .length === 1 &&
  cands.filter((c) => Core.importCandidateMatches("firefox", c))
    .length === 1 &&
  cands.filter((c) => Core.importCandidateMatches("html", c))
    .length === 0);
check("chromium profile dirs: Default, Profile N sorted, junk out",
  JSON.stringify(Core.chromiumProfileDirs(
    ["Profile 10", "Guest Profile", "Default", "Profile 2",
     "System Profile", "Crashpad", "Profile 1", "Profile 2"])) ===
  JSON.stringify(["Default", "Profile 1", "Profile 2", "Profile 10"]));
check("defaults: bookmarks on, history/settings off",
  JSON.stringify(Core.browserImportDefaults("chrome")) ===
    JSON.stringify({ bookmarks: true, history: false, settings: false }) &&
  JSON.stringify(Core.browserImportDefaults("html")) ===
    JSON.stringify({ bookmarks: true, history: false, settings: false }));
check("defaults: Firefox/Safari bookmarks not direct",
  Core.browserImportDefaults("firefox").bookmarks === false &&
  Core.browserImportDefaults("safari").bookmarks === false &&
  Core.browserImportDefaults("firefox").history === false);
check("sync targets: wifi enables, nas/manual focus only",
  Core.syncChoiceTarget("wifi").enable === true &&
  Core.syncChoiceTarget("wifi").focusId === "oxide-sync-start" &&
  Core.syncChoiceTarget("nas").enable === false &&
  Core.syncChoiceTarget("nas").focusId === "oxide-sync-nas-url" &&
  Core.syncChoiceTarget("manual").enable === false &&
  Core.syncChoiceTarget("manual").focusId ===
    "oxide-sync-manual-pass");
check("sync targets: Oxide server / not-now never open or enable",
  Core.syncChoiceTarget("oxide-server") === null &&
  Core.syncChoiceTarget("not-now") === null &&
  Core.syncChoiceTarget("") === null);
check("HTML bookmarks parse (file importer)",
  Core.parseBookmarksHtml(
    '<a href="https://example.com/">Example</a>' +
    '<a href="javascript:alert(1)">bad</a>').length === 1);

console.log(`\nonboarding-finish: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
