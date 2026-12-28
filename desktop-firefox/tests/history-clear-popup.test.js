"use strict";
/* History clear popup (Qasim 2026-12-26): presets Last hour /
   24 hours / 7 days / 21 days / All time + calendar custom
   range, warning OK/Cancel, clears chosen range only.
   Run: node tests/history-clear-popup.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...x) => x.every((y) => native.includes(y));
const NOW = new Date(2026, 11, 26, 18, 0, 0).getTime();

check("presets hour/day/week/21d/all",
  JSON.stringify(Core.HISTORY_CLEAR_PRESETS.map((r) => r[1])) ===
    JSON.stringify(["Last hour", "Last 24 hours", "Last 7 days",
      "Last 21 days", "All time"]) &&
  Core.historyClearPreset("bogus") === "day");
check("preset range us hour",
  JSON.stringify(Core.historyClearRangeUs({ preset: "hour" }, NOW)) ===
    JSON.stringify([(NOW - 3600e3) * 1000, NOW * 1000]));
check("preset range us 21d",
  Core.historyClearRangeUs({ preset: "21d" }, NOW)[0] ===
    (NOW - 21 * 86400e3) * 1000);
check("all time = null (ignoreTimespan)",
  Core.historyClearRangeUs({ preset: "all" }, NOW) === null);
check("custom single day = that day through now",
  JSON.stringify(Core.historyClearRangeUs(
    { fromMs: new Date(2026, 11, 20).getTime() }, NOW)) ===
    JSON.stringify([new Date(2026, 11, 20).getTime() * 1000,
      NOW * 1000]));
check("custom range swapped + clamped to now",
  JSON.stringify(Core.historyClearRangeUs(
    { fromMs: NOW + 86400e3, toMs: NOW - 86400e3 }, NOW)) ===
    JSON.stringify([(NOW - 86400e3) * 1000, NOW * 1000]));
check("labels",
  Core.historyClearLabel({ preset: "week" }, NOW) === "last 7 days" &&
  /Dec 20, 2026|20 Dec 2026/.test(Core.historyClearLabel(
    { fromMs: new Date(2026, 11, 20).getTime() }, NOW)));
check("calendar Dec 2026 Monday-start grid",
  (() => { const w = Core.calendarMonth(2026, 11);
    return w.length >= 5 && w.every((x) => x.length === 7) &&
      w.flat().some((c) => c.inMonth && c.day === 26) &&
      new Date(w[0][0].ms).getDay() === 1; })());
check("popup UI presets+calendar+warning OK/Cancel",
  has("How much history do you want to clear?",
    "ox-clearpresets", "ox-cal", "calendarMonth(calYear, calMonth)",
    '"Cancel"', '"OK"', "This cannot be ",
    "historyClearRangeUs(sel, Date.now())",
    '{ ignoreTimespan: false, range: rangeUs }'));
check("future days disabled, range highlight",
  has('b.classList.add("future")', 'b.classList.add("inrange")',
    'b.classList.add("sel")'));
console.log(pass + "/" + (pass + fail));
process.exit(fail ? 1 : 0);
