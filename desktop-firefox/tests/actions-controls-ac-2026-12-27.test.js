"use strict";
/* File-2 slices A-C fixes: onboarding/Home, Settings Shield-Autofill,
   Settings Performance-About. Static wiring pins; fresh-profile ESR
   click proof is reported separately (ready-for-verify, not ticked). */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const onb = read("build/autoconfig/oxide-onboarding.js");
const home = read("home/home.js");
const homeHtml = read("home/home.html");
let pass = 0, fail = 0;
const check = (name, ok) => {
  console.log((ok ? "PASS " : "FAIL ") + name);
  ok ? pass++ : fail++;
};
const has = (s, ...parts) => parts.every((p) => s.includes(p));

// A: onboarding compact + animation + double-finish guard
check("onboarding compact card + rail",
  has(onb, "width:min(720px,94vw);height:min(520px,100%)",
    ".rail{width:168px", "height:min(520px,100%)"));
check("onboarding fade under reduced motion, pref off kills",
  has(onb, "oxide-ob-fade", 'data-animations="off"',
    'getBool("oxide.appearance.animations", true)'));
check("onboarding double-finish guard",
  has(onb, "let finishing = false", "if (finishing) return;"));

// A: Home shield chip, photo, top sites, grips, customize
check("home shield chip is a button opening Shield",
  homeHtml.includes('<button type="button" class="chip" id="shield-chip"') &&
  home.includes('$("shield-chip").addEventListener("click"') &&
  home.includes('homeAction("open-shield")'));
check("home photo wallpaper re-applied on unchanged prefs",
  has(home, 'if (homePrefs.wallpaper === "photo") applyWallpaperPhoto();'));
check("home top sites always re-fetched, stale merge dropped",
  has(home, "Always re-fetch", "delete homePrefs.topSites",
    "lastTopSitesAt"));
check("home weather/focus reload on re-enable",
  has(home, "prevShowWeather === false", "prevShowFocus === false"));
check("home grips survive customize panel changes",
  has(home, "!customizePanel.hidden"));
check("home customize photo downscale + error + name field",
  has(home, "1920 / Math.max(img.width, img.height)",
    "Could not save that photo", "cp-name-input",
    'saveHomePrefsChange({ name: nameInput.value.trim() })'));
check("native home-prefs accepts name, customize opens Home category",
  has(native, 'setStr("oxide.home.name", bag.name.trim().slice(0, 40))',
    'case "customize-home":\n        openSettingsCategory(win, "home")'));
check("home wallpaper preset remembered",
  has(native, "oxide.home.wallpaperPreset"));

// B: sync enable paths
check("sync choice row + guide enable the slice, not just pref",
  (native.match(/sync:setEnabled/g) || []).length >= 5 &&
  has(native, "choice-row bug", "Pref on but slice off"));
check("sync needEnabled re-enables slice, Next QR feedback",
  has(native, "const needEnabled = async",
    "No QR code yet — start pairing"));
check("sync device name persisted + initial read",
  has(native, 'getStr("oxide.sync.deviceName"',
    'setStr("oxide.sync.deviceName"'));
// B: shadow retirement routing
check("shadow settings hash lands on its native category",
  has(native, "SETTINGS_HASH_CATEGORY", "settingsCategoryForSpec",
    '"onboarding.html": "welcome"'));
// B: vault stale controls + never-save message
check("vault save controls redraw on provider switch",
  has(native, "oxide-vault-save-controls", "saveHost._redraw()",
    "Enter a site like example.com."));
check("glass + Tor copy honest/current",
  has(native, "Popups stay solid",
    "Tor searches go ") &&
  !native.includes("Tor is not connected yet: a search typed"));
check("DoH/security rerender preserves scroll",
  has(native, '{ preserveScroll: true }'));

// C: downloads, shortcuts, certs, computer, protection, filter
check("tor download guard is source-aware",
  has(native, "torHostMatch", ".onion"));
check("VT key never reshown, segments pref gone",
  has(native, "Key saved — type to replace it",
    'clearPref("oxide.downloads.segments")') &&
  !native.includes('inp.value = getStr("oxide.downloads.vtKey"'));
check("shortcuts searchable + click copies",
  has(native, "Search shortcuts", "Copied: "));
check("certificates + this computer have actions",
  has(native, '"Site settings"', "Computer details refreshed."));
check("about protection rows clickable, filter update real",
  has(native, "protShield", "protTor", "protLic",
    "Checking for filter updates"));
check("translate engine/toggles cannot strand no translator",
  has(native, "Turning it off switches Translation above to Offline",
    "Turning this off switches Translation above to Google"));
check("import preview includes profile-found browsers",
  has(native, "c.found || c.profileFound", "br.bookmarks && cand.found"));
check("extension reload gated by developer mode",
  has(native, 'a.temporarilyInstalled &&\n                getBool("oxide.extensions.developerMode", false)'));

console.log("\nactions-controls-ac: " + pass + " passed, " + fail + " failed");
process.exit(fail ? 1 : 0);
