"use strict";
/* Home default must be clean: no seeded name, weather, media or
   test tabs. Weather only after the user types a city (real fetch);
   greeting name only from Customize. The clean capture harness
   must not seed anything either.
   Run: node tests/home-clean-default.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (f) => fs.readFileSync(path.join(root, f), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const homeJs = read("home/home.js"), homeHtml = read("home/home.html");
const profile = read("profile/user.js");
const driver = read(".linux-test/home-clean-driver.js");
const capture = read(".linux-test/capture-home-clean.sh");
let pass = 0, fail = 0;
const check = (n, c) => { console.log((c ? "PASS " : "FAIL ") + n); c ? pass++ : fail++; };
const has = (s, ...x) => x.every((v) => s.includes(v));

check("greeting name defaults empty, only from Customize",
  has(native, 'name: getStr("oxide.home.name", "")',
    'inp.value = getStr("oxide.home.name", "")') &&
  has(homeJs, 'const name = (homePrefs.name || "").trim()',
    'name ? g + ", " + name : g') &&
  !profile.includes("oxide.home.name"));
check("weather off by default: no city, --°, honest off card",
  has(homeHtml, "Weather is off", "Tap to add your city", "--&deg;") &&
  has(homeJs, "if (!r.oxideWeatherCity) { weather = null;",
    'on ? Math.round(weather.tempC) + "°" : "--°"') &&
  !profile.includes("oxideWeather"));
check("weather only after typed city, real Open-Meteo fetch",
  has(homeJs, "geocoding-api.open-meteo.com", "api.open-meteo.com",
    "Type a city name first.", "saveCity",
    "nothing is sent until you search") &&
  !homeJs.includes("geolocation"));
check("no fake media/focus/shield defaults",
  has(homeHtml, "Nothing playing", "Start a focus session",
    'id="shield-blocked">0<') &&
  has(homeJs, "renderNowPlaying(null, [])"));
check("no seeded test data in product Home/profile",
  !/Dubai|Evening Focus|Tracker Test|Project Notes|127\.0\.0\.1/
    .test(homeJs + homeHtml) &&
  !profile.split("\n").some((l) => l.startsWith("user_pref") &&
    /home\.name|Weather|Dubai/.test(l)));
check("clean capture harness seeds nothing, one Home tab only",
  !/setStringPref\("oxide\.home\.name"|Dubai|media\.html|trackers\.html|reading\.html|notes\.html|8765/
    .test(driver + capture) &&
  has(driver, "removeTab", "Weather is off", "Nothing playing",
    'prefHasUserValue("oxide.home.name")'));
console.log(`\nhome-clean-default: ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
