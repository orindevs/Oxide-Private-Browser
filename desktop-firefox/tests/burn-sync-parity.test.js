"use strict";
/* Burn + Sync Android parity (2026-12-26, audit §2/§3): Android
   ranges/what/scope/flame-confirm-toast/burn-on-exit; Sync pairing
   flow in native UI, Android types+defaults (history OFF),
   passwords separate, phone/desktop scheme incompatibility stated.
   Run: node tests/burn-sync-parity.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
const syncBg = fs.readFileSync(
  path.join(root, "sync/background.js"), "utf8");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...x) => x.every((y) => native.includes(y));

/* Burn ranges = Android BurnRange, legacy migrates */
check("burn ranges 1h/24h/7/14/21d/4w/Everything",
  JSON.stringify(Core.BURN_RANGES.map(([v]) => v)) ===
    '["1h","24h","7d","14d","21d","4w","all"]' &&
  Core.burnRangeLabel("14d") === "Last 14 days" &&
  Core.burnRangeLabel("1h") === "Last hour" &&
  Core.burnRangeLabel("4w") === "Last 4 weeks" &&
  Core.burnRangeId("hour") === "1h" &&
  Core.burnRangeId("week") === "7d" &&
  Core.burnRangeId("bogus") === "all");
const now = 1700000000000;
check("range is microseconds, Everything=null",
  Core.clearRangeUs("24h", now)[1] -
    Core.clearRangeUs("24h", now)[0] === 86400e6 &&
  Core.clearRangeUs("21d", now)[1] -
    Core.clearRangeUs("21d", now)[0] === 21 * 86400e6 &&
  Core.clearRangeUs("1h", now)[1] -
    Core.clearRangeUs("1h", now)[0] === 3600e6 &&
  Core.clearRangeUs("4w", now)[1] -
    Core.clearRangeUs("4w", now)[0] === 28 * 86400e6 &&
  Core.clearRangeUs("all", now) === null);

/* What toggles default all-on (Android implicit whole wipe) */
check("burn what toggles, all default on",
  Core.BURN_WHAT.map(([k]) => k).join() ===
    "history,cookies,cache,siteData,formData,downloads," +
    "recentlyClosed,closeTabs" &&
  Object.values(Core.burnWhatDefaults()).every(Boolean) &&
  has('"oxide.burn.what." + k', '"What gets wiped"'));

/* Confirm copy = Android burnConfirmBody semantics */
check("confirm: standard range keeps older history, whole cookies",
  Core.burnConfirmBody("standard", "7d", {}).includes(
    "wipes history from last 7 days, plus all cookies " +
    "and site data. Older history stays."));
check("confirm: standard Everything + private + tor honest",
  Core.burnConfirmBody("standard", "all", {}).includes(
    "closes all standard tabs and wipes all history") &&
  Core.burnConfirmBody("private", "7d", {}).includes(
    "closes all Private windows") &&
  Core.burnConfirmBody("tor", "all", {}).includes(
    "Tor is not available yet"));
check("confirm states turned-off toggles are kept",
  Core.burnConfirmBody("standard", "all", { cookies: false })
    .includes("Kept (turned off in Burn settings): cookies."));
check("summary toast counts tabs + range",
  Core.burnSummary("standard", 3, "24h",
    { history: true, cookies: true, cache: true, siteData: false,
      formData: false, downloads: false, recentlyClosed: false }) ===
    "Burned 3 tabs \u00b7 history (last 24 hours), cookies, cache cleared." &&
  Core.burnSummary("private", 1, "all", { closeTabs: true }) ===
    "Burned 1 tab \u00b7 Private windows closed, private data wiped." &&
  Core.burnSummary("private", 0, "all", { closeTabs: false })
    .startsWith("Nothing burned") &&
  Core.burnSummary("tor", 0, "all", {}).startsWith("Nothing burned"));

/* Scoped engine: history range-only, rest whole, private isolated */
check("burn engine: history ranged, cookies/cache whole",
  has('Sanitizer.sanitize(["history"]',
      "{ ignoreTimespan: false, range: rangeUs }",
      "Sanitizer.sanitize(whole, { ignoreTimespan: true })",
      "Services.cookies.removeAll()", "Services.cache2.clear()",
      "forgetRecentlyClosed(win,"));
check("burn scope from window, private never standard-sanitizes",
  has("function burnScope(win)", '"oxide.tor.active"',
      "isPrivate(win) ? \"private\" : \"standard\"",
      "Never run the standard Sanitizer here"));
check("burn closes only scope tabs, fresh tab survives",
  has('scope === "private" && !priv', "scope !== \"private\" && priv",
      '__oxideBurnFresh', "removeTab(t); tabsClosed++"));

/* Flame = confirm -> burn -> toast, settings link inside */
check("flame opens confirm, not the Burn page",
  has('openBurnConfirm(win,', '"oxide-burn-now"', "Burn now",
      "Burn settings", "oxideToast(win,") &&
  !native.includes('closest("#burn_oxide_orin-browser-action")) {\n' +
    '            event.preventDefault(); event.stopPropagation();\n' +
    '            openPanel(win, "burn")'));
check("burn popup premium redesign, same 340px sheet",
  has('sheet.classList.add("burn-sheet")', "burn-medal", "burn-facts",
      "burn-row", "#oxide-menu-sheet.burn-sheet{padding:14px 16px 16px",
      '"24h": "24h"', '"all": "All"') &&
  native.includes("#oxide-menu-sheet{position:fixed;z-index:2147483647;width:340px"));
check("burn-on-exit toggle drives clear-on-shutdown prefs",
  has('"Burn on exit"', '"oxide.burn.onExit"',
      '"privacy.sanitize.sanitizeOnShutdown"',
      '"privacy.clearOnShutdown.history"', "applyBurnOnExit();"));

/* Sync types = Android, history + shield exceptions OFF */
check("sync types + Android defaults",
  JSON.stringify(Core.SYNC_TYPES.map(([k, , , d]) => [k, d])) ===
    JSON.stringify([["bookmarks", true], ["openTabs", true],
      ["settings", true], ["shortcuts", true],
      ["readingList", true], ["sendToDevice", true],
      ["shieldExceptions", false], ["history", false],
      ["totp", false]]) &&
  Core.syncTypeDefault("history") === false);
check("native sync no longer defaults history ON",
  !native.includes('"oxide.sync.history", true') &&
  has("OxideCore.SYNC_TYPES.map("));
check("passwords/extensions never sync, stated",
  has("Passwords and extensions never sync",
      "separate from sync. "));
check("phone/desktop scheme incompatibility stated honestly",
  has("Phone and computer cannot pair yet",
      "Computer-to-computer pairing on "));
check("native pairing flow: start/join/answer/SAS/sync/disconnect",
  has('"sync:pairCreate"', '"sync:pairJoin"',
      '"sync:pairAcceptAnswer"', '"sync:pairConfirmSas"',
      '"sync:pairSync"', '"sync:pairClose"',
      "6-digit code", "Doesn't match",
      "QR parts below"));
check("replace-pairing confirm + leave wipes keys/devices",
  has("Pairing again replaces that pairing",
      '"Leave sync"', '"sync:leave"') &&
  syncBg.includes('case "sync:leave"') &&
  syncBg.includes("oxideSyncPeers: []"));
check("manual encrypted code create/import in native",
  has('"sync:manualExport"', '"sync:manualImport"',
      "Sync code you move yourself"));
check("sync bridge encrypted, sync:-only, shared with vault route",
  has('"sync@oxide.orin", "oxideSyncBridge", "Sync"',
      "extBridgeSend(win,") &&
  syncBg.includes("oxideSyncBridgePub") &&
  syncBg.includes('startsWith("sync:")') &&
  syncBg.includes("AES-GCM"));
check("sync types collect real native data",
  has("syncNativeData", "applyPendingSyncNative",
      "Shield, appearance and Home choices"));
check("not-paired state honest in menu + page",
  has('"Not paired"', "No synced devices yet"));

console.log(`\nburn-sync-parity: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
