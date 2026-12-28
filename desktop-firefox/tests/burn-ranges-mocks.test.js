"use strict";
/* Burn ranges + all Android mock settings in Shield (Qasim
   2026-12-26): 24h/7/14/21d/Everything selectable in Burn page
   AND flame confirm; Identity mock surfaces full list.
   Run: node tests/burn-ranges-mocks.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(path.join(root,
  "build/autoconfig/oxide-native.js"), "utf8");
const content = fs.readFileSync(path.join(root,
  "identity/content.js"), "utf8");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
check("burn ranges 1h/24h/7/14/21d/4w/Everything labels",
  Core.BURN_RANGES.map(([v, l]) => v + ":" + l).join("|") ===
  "1h:Last hour|24h:Last 24 hours|7d:Last 7 days|" +
  "14d:Last 14 days|21d:Last 21 days|4w:Last 4 weeks|" +
  "all:Everything");
check("ranges selectable in Burn page and flame confirm",
  (native.match(/data-burn-range/g) || []).length >= 2 &&
  native.includes("setBurnRange(v)") &&
  native.includes("syncBurnSlice"));
const surfaces = ["canvas","webgl","audio","fonts","screen","hardware",
  "timezone","language","device","navigator","mediaDevices",
  "speechVoices","hideExtensions","location","motionSensors",
  "battery","letterbox"];
check("all mock surfaces in core + content script",
  JSON.stringify(Core.IDENTITY_SURFACES) === JSON.stringify(surfaces) &&
  surfaces.every((k) => content.includes('"' + k + '"') ||
    content.includes("active." + k)));
check("mock rows + custom values in Shield UI",
  ["Canvas noise","WebGL vendor / renderer","Audio noise","Font list",
   "Screen size","CPU / memory","Timezone","Language",
   "Device model / user agent","Browser details (navigator)",
   "Camera / microphone list","Speech voices","Hide extensions",
   "Mock location","Motion sensors","Battery, sensors & plugins",
   "Letterboxing","User-agent style","Mock location place",
   "Mock location jitter","PC profile","Graphics (WebGL renderer)"]
    .every((t) => native.includes(t)));
check("balanced keeps language/timezone/location; location opt-in",
  !Core.identitySurfaceOn("balanced", "language", true) &&
  !Core.identitySurfaceOn("balanced", "timezone", true) &&
  !Core.identitySurfaceOn("balanced", "location", true) &&
  Core.identitySurfaceOn("balanced", "canvas", true) &&
  !Core.identitySurfaceOn("maximum", "location", false) &&
  Core.identitySurfaceOn("maximum", "location", true) &&
  Core.identitySurfaceOn("custom", "speechVoices", true) &&
  !Core.identitySurfaceOn("off", "canvas", true));
check("never IP/cookies/network/mouse mocked",
  native.includes("never mocked") &&
  !/active\.(ip|cookies|network|mouse)/.test(content));
check("Spaces/Firefox sidebar closed on internal pages, root over content only",
  native.includes("function closeBrowserSidebar(win)") &&
  (native.match(/closeBrowserSidebar\(win\)/g) || []).length >= 3 &&
  native.includes('getElementById("appcontent")'));
check("fallback burn slice + subpanel match native ranges (1h/4w)",
  (() => {
    const burnJs = fs.readFileSync(path.join(root, "burn/burn.js"), "utf8");
    const burnBg = fs.readFileSync(
      path.join(root, "burn/background.js"), "utf8");
    const sub = fs.readFileSync(
      path.join(root, "settings/subpanels.js"), "utf8");
    return Core.BURN_RANGES.every(([v, l]) =>
      burnJs.includes('id: "' + v + '", label: "' + l + '"') &&
      sub.includes('["' + v + '", "' + l + '"]') &&
      burnBg.includes('"' + v + '": "' + v + '"')) &&
      burnJs.includes("days: 1 / 24") &&
      burnJs.includes("days: 28") &&
      sub.includes('"1h": 3600e3') &&
      sub.includes('"4w": 28 * 86400e3');
  })());
console.log(pass + "/" + (pass + fail));
process.exit(fail ? 1 : 0);
