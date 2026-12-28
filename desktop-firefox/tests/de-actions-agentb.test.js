"use strict";
/* Slice D/E agent B fixes 2026-12-27: main-menu recursion, find
   tab arg, media probe escapes, reader door, Tor bridges,
   downloads page actions, installer host macros, Firefox import,
   suggest locks, zoom live label, split-view key. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
let pass = 0, fail = 0;
const check = (n, ok) => {
  let good = false;
  try { good = typeof ok === "function" ? !!ok() : !!ok; } catch (e) {}
  console.log(good ? "PASS" : "FAIL", n);
  good ? pass++ : fail++;
};
const has = (s, ...x) => x.every((y) => s.includes(y));

check("clearStuckToolbarOpen does not recurse into itself", () => {
  const i = native.indexOf("function clearStuckToolbarOpen(win)");
  const body = native.slice(i, native.indexOf("function closeSheets", i));
  return !body.includes("clearStuckToolbarOpen(win);");
});
check("find passes tab to getFindBar (ESR signature)",
  has(native, "getFindBar(\n        findTab || win.gBrowser.selectedTab)"));
check("media probe frame script is valid JS", () => {
  const i = native.indexOf(
    'frameScriptFor(tab.linkedBrowser,\n      "(function(){try{var d=content.document');
  const seg = native.slice(i, native.indexOf("return url;", i));
  const expr = seg.slice(seg.indexOf('"')).replace(/\);\s*$/, "");
  const code = eval(expr); // string concatenation only
  new Function(code);
  return code.includes("youtube") && code.includes("\\d+");
});
check("reader view menu door + slice command listener",
  has(native, '"Reader view"', "openReaderView(win)",
    "oxideReaderCommand") &&
  has(read("reader/background.js"), "oxideReaderCommand",
    "extractFromTab(target)"));
check("tor bridges sheet saves to slice storage",
  has(native, "openTorBridges", "oxideTorBridges",
    "Save bridges", "bridges.torproject.org") &&
  !native.includes("Bridges are not available in this"));
check("downloads page cancel/remove/copy/clear-all",
  has(native, "Clear all from list", "Cancel download",
    "Remove from list", "Copy download link", "removeFinished"));
check("zoom label live while menu open",
  has(native, "zoomTick", "pct.isConnected"));
check("ctrl+shift+backslash key '|' mapped",
  has(native, 'if (key === "|")'));
check("firefox direct bookmarks import",
  has(native, "readFirefoxBookmarks", "moz_bookmarks b",
    "places.sqlite"));
check("installer wires tor+vault host macros",
  has(read("build/patch-installer.py"), "OxideTorInstall",
    "OxideVaultInstall", "OxideTorUninstall",
    "patch_host_macros") &&
  has(read("build/apply-branding.sh"), "oxide-tor",
    "Fetch-TorExpertBundle"));
check("suggest prefs locked in policy", () => {
  const d = JSON.parse(read("distribution/policies.json"));
  const p = d.policies.Preferences;
  return ["browser.urlbar.quicksuggest.enabled",
    "browser.urlbar.suggest.quicksuggest.all",
    "browser.urlbar.suggest.amp"].every((k) =>
    p[k] && p[k].Status === "locked" && p[k].Value === false);
});
check("media sheet redraws when artwork arrives",
  has(native, "refs.art", "probe.artwork || \"\") !== refs.art"));

console.log(`\nde-actions-agentb: ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
