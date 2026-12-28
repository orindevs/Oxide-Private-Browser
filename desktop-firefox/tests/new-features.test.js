"use strict";
/* Letterboxing, security levels, site-broken fix, page watch,
   bookmark tags (Qasim 2026-12-26). Run: node tests/new-features.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}

/* Pure core from the shipped native file (exports before Services). */
globalThis.Services = undefined;
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
check("native core exported", !!Core);
const std = Core.securityLevelPrefs("standard");
const safer = Core.securityLevelPrefs("safer");
const safest = Core.securityLevelPrefs("safest");
check("standard: JS/JIT/Wasm/WebGL/fonts on",
  std["javascript.enabled"] && std["javascript.options.jit"] &&
  std["javascript.options.wasm"] && !std["webgl.disabled"] &&
  std["gfx.downloadable_fonts.enabled"]);
check("safer: JS on, JIT/Wasm/fonts off",
  safer["javascript.enabled"] && !safer["javascript.options.jit"] &&
  !safer["javascript.options.wasm"] && !safer["gfx.downloadable_fonts.enabled"]);
check("safest: JS/JIT/Wasm/WebGL/fonts off",
  !safest["javascript.enabled"] && !safest["javascript.options.jit"] &&
  !safest["javascript.options.wasm"] && safest["webgl.disabled"] &&
  !safest["gfx.downloadable_fonts.enabled"]);
check("unknown level falls back to standard",
  Core.securityLevelPrefs("nope")["javascript.enabled"] === true);
check("letterbox bucket 1600x900 -> 1600x900 (already common)",
  JSON.stringify(Core.letterboxBucket(1600, 900)) === "[1600,900]");
check("letterbox bucket 1512x982 -> 1400x900",
  JSON.stringify(Core.letterboxBucket(1512, 982)) === "[1400,900]");
check("letterbox bucket minimum 200x100",
  JSON.stringify(Core.letterboxBucket(50, 50)) === "[200,100]");
check("letterbox dimensions include common buckets",
  Core.letterboxDimensions().includes("1400x900") &&
  Core.letterboxDimensions().includes("1000x600"));

const native = read("build/autoconfig/oxide-native.js");
check("native security seg applies prefs",
  native.includes("applySecurityLevel") && native.includes("oxide.security.level"));
check("native letterboxing toggle + engine pref",
  native.includes("oxide.letterboxing") &&
  native.includes("privacy.resistFingerprinting.letterboxing"));
check("native Maximum applies letterboxing",
  /p === "maximum"[\s\S]{0,600}applyLetterboxing/.test(native));
check("shield sheet site-broken fix button",
  native.includes("Site not working? Fix it") &&
  native.includes("site-broken fix"));
check("site-broken clears cookies + JS block + reloads",
  native.includes('setPerm(win, "javascript", 0)') &&
  native.includes("getCookiesFromHost") && native.includes("browser.reload()"));

const userJs = read("profile/user.js");
check("letterboxing default on (branding default, not user.js pin)",
  read("build/branding/oxide/pref/firefox-branding.js")
    .includes('pref("privacy.resistFingerprinting.letterboxing", true)') &&
  !userJs.includes('user_pref("privacy.resistFingerprinting.letterboxing"'));
check("user.js does NOT pin javascript.enabled (would undo Safest)",
  !userJs.includes('user_pref("javascript.enabled"'));

const shieldBg = read("shield/background.js");
check("shield slice does not write JS/engine prefs (native owns)",
  shieldBg.includes("securityLevel") &&
  !shieldBg.includes("javascriptEnabled"));
check("shield background fix-site exception + reload",
  shieldBg.includes("oxide-shield-fix-site") && shieldBg.includes("tabs.reload"));
check("shield popup fix-it button",
  read("shield/shield.html").includes("fixSiteBtn") &&
  read("shield/shield.js").includes("oxide-shield-fix-site"));

const identity = read("identity/identity.js") + read("identity/content.js") +
  read("identity/background.js");
check("identity letterbox protection row + bucket mock",
  identity.includes("Letterboxing") && identity.includes("letterbox"));
const subpanels = read("settings/subpanels.js");
check("fallback settings letterbox + security seg dispatch",
  subpanels.includes("letterbox") && subpanels.includes("data-security"));

/* Library core: tags + page watch */
const Lib = require(path.join(root, "library/library-core.js"));
check("parseTags normalises + dedupes",
  JSON.stringify(Lib.parseTags("Work, Travel, work,,reading list")) ===
  JSON.stringify(["work", "travel", "reading-list"]));
check("parseTags caps at 12", Lib.parseTags(
  Array.from({ length: 20 }, (_, i) => "t" + i).join(",")).length === 12);
check("allTags counts + sorts",
  JSON.stringify(Lib.allTags({ a: ["work", "travel"], b: ["work"] })) ===
  JSON.stringify([{ tag: "work", count: 2 }, { tag: "travel", count: 1 }]));
check("tag filter match",
  Lib.bookmarkMatchesTags(["work"], "work", "") &&
  !Lib.bookmarkMatchesTags(["work"], "travel", "") &&
  Lib.bookmarkMatchesTags(["work"], null, "wor"));
check("stripHtml removes script/style/tags",
  Lib.stripHtml("<p>Hello <b>world</b></p><script>evil()</script>") === "Hello world");
check("hash stable + changes with text",
  Lib.hashText("hello") === Lib.hashText("hello") &&
  Lib.hashText("hello") !== Lib.hashText("hello!"));
const w0 = Lib.normalizeWatch({ url: "https://example.com/a", intervalMin: 999 });
check("normalizeWatch defaults interval to 60", w0.intervalMin === 60);
check("normalizeWatch rejects non-http", Lib.normalizeWatch({ url: "file:///x" }) === null);
check("watchDue first check + interval",
  Lib.watchDue(w0, Date.now()) &&
  !Lib.watchDue({ ...w0, lastChecked: 1000 }, 1000 + 30 * 60000) &&
  Lib.watchDue({ ...w0, lastChecked: 1000 }, 1000 + 61 * 60000));
const r1 = Lib.applyWatchResult(w0, "<p>Price 10</p>", 1000);
check("first watch check = baseline, no notify", !r1.notify && !!r1.watch.lastHash);
const r2 = Lib.applyWatchResult(r1.watch, "<p>Price 10</p>", 2000);
check("unchanged page does not notify", !r2.notify && !r2.watch.changed);
const r3 = Lib.applyWatchResult(r2.watch, "<p>Price 12</p>", 3000);
check("changed page notifies + flags", r3.notify && r3.watch.changed &&
  r3.watch.lastChanged === 3000);

const libHtml = read("library/library.html");
const libJs = read("library/library.js");
const libBg = read("library/background.js");
const libManifest = JSON.parse(read("library/manifest.json"));
check("library tags UI (form field, tagbar, edit)",
  libHtml.includes("bm-tags") && libHtml.includes("bm-tagbar") &&
  libJs.includes("data-bm-tags") && libJs.includes("bookmarkTags"));
check("library page-watch UI + background alarm + notification",
  libHtml.includes("panel-watch") && libJs.includes("pageWatches") &&
  libBg.includes("oxide-page-watch") && libBg.includes("notifications.create"));
check("library manifest notifications + core script",
  libManifest.permissions.includes("notifications") &&
  libManifest.background.scripts.includes("library-core.js"));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
