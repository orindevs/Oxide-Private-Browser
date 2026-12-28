"use strict";
/* Shield mock custom options (Qasim 2026-12-26): 150+ cities
   searchable, all timezones, languages, GPU/screen/profile/font/
   media/voice/battery/noise catalogs wired to content mocks.
   Run: node tests/mock-custom-options.test.js */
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
check("150+ mock cities, unique ids, valid coords/tz/lang",
  Core.MOCK_CITIES.length >= 150 &&
  new Set(Core.MOCK_CITIES.map((c) => c[0])).size ===
    Core.MOCK_CITIES.length &&
  Core.MOCK_CITIES.every((c) => c.length === 7 &&
    Math.abs(c[3]) <= 90 && Math.abs(c[4]) <= 180 &&
    c[5].includes("/") && /^[a-z]{2}/.test(c[6])));
check("city search by name/country/timezone",
  Core.searchMockCities("dubai").some((c) => c[0] === "dubai") &&
  Core.searchMockCities("pakistan").length >= 4 &&
  Core.searchMockCities("Asia/Tokyo").some((c) => c[0] === "tokyo") &&
  Core.mockCity("karachi")[5] === "Asia/Karachi");
check("searchable pickers for location/timezone/language in UI",
  native.includes('data-mock-search') &&
  native.includes('"location")') && native.includes('"timezone")') &&
  native.includes('"language")') &&
  native.includes("Match timezone & language to city") &&
  native.includes("top world cities"));
check("all timezones + 50 languages",
  Core.mockTimezones().length >= 100 &&
  Core.mockTimezones().includes("Asia/Dubai") &&
  Core.MOCK_LANGUAGES.length >= 50);
check("catalogs: screens/GPUs/profiles/fonts/media/voices/battery/noise",
  Core.MOCK_SCREENS.length >= 15 && Core.MOCK_GPUS.length >= 15 &&
  Core.MOCK_PROFILES.length >= 10 && Core.MOCK_FONT_SETS.length >= 5 &&
  Core.MOCK_MEDIA_PROFILES.length >= 4 &&
  Core.MOCK_VOICE_SETS.length >= 5 && Core.MOCK_BATTERY.length >= 6 &&
  Core.MOCK_NOISE.length === 4);
check("custom values synced to identity storage",
  ["fontSet", "mediaProfile", "voiceSet", "batteryLevel",
   "touchPoints", "matchCity"].every((k) =>
    native.includes('g("' + k + '"') || native.includes(k)));
check("content mocks consume new options",
  ["c.fontSet", "c.mediaProfile", "c.voiceSet", "c.batteryLevel",
   "c.touchPoints", '"edge"', '"safari"', "medium"]
    .every((k) => content.includes(k)));
check("never IP/cookies/network/mouse mocked",
  !/active\.(ip|cookies|network|mouse)/.test(content));
console.log(pass + "/" + (pass + fail));
process.exit(fail ? 1 : 0);
