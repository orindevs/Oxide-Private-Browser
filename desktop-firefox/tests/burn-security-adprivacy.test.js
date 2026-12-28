"use strict";
/* Chrome Settings slice D (2026-12-28): Burn Last hour + Last
   4 weeks fully wired, Basic/Advanced grouping, Safe Browsing
   control on real engine prefs, honest Ad privacy page.
   Run: node tests/burn-security-adprivacy.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(path.join(root,
  "build/autoconfig/oxide-native.js"), "utf8");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...x) => x.every((y) => native.includes(y));

const now = 1700000000000;
check("1h/4w ranges, labels, legacy hour migrates to 1h",
  Core.burnRangeId("1h") === "1h" && Core.burnRangeId("4w") === "4w" &&
  Core.burnRangeId("hour") === "1h" &&
  Core.burnRangeLabel("1h") === "Last hour" &&
  Core.burnRangeLabel("4w") === "Last 4 weeks" &&
  Core.CLEAR_RANGES.map(([v]) => v).join() ===
    "1h,24h,7d,14d,21d,4w,all");
check("cutoffs: 1h = 1 hour, 4w = 28 days, in microseconds",
  Core.clearRangeUs("1h", now)[0] === now * 1000 - 3600e6 &&
  Core.clearRangeUs("4w", now)[0] === now * 1000 - 28 * 86400e6 &&
  Core.clearRangeUs("all", now) === null);
check("confirm/summary copy uses new labels",
  Core.burnConfirmBody("standard", "1h", {})
    .includes("wipes history from last hour") &&
  Core.burnSummary("standard", 2, "4w", {})
    .includes("history (last 4 weeks)"));
check("quantified count uses the same cutoff (not a days map)",
  has("const rangeUs = OxideCore.clearRangeUs(range, Date.now());",
      "{ cutoff: rangeUs[0] }") &&
  !native.includes('"21d": 21 }['));
check("flame confirm short labels for 1h/4w",
  has('"1h": "1h"', '"4w": "4w"'));
check("Basic/Advanced grouping, view-only, choices still apply",
  has('data-burn-mode', '"oxide.burn.view"',
      "Advanced choices still apply",
      "burnWhatRows.slice(0, 3)", "Android Burn keeps one list"));
check("Safe Browsing wired to real engine prefs",
  has('"browser.safebrowsing.malware.enabled"',
      '"browser.safebrowsing.phishing.enabled"',
      '"browser.safebrowsing.downloads.enabled"',
      '"browser.safebrowsing.downloads.remote.enabled"',
      "Protection from dangerous sites",
      "Ask Google about unknown downloads"));
check("Safe Browsing privacy note: local lists, fingerprint only",
  has("downloaded to this computer and pages are checked here",
      "never the", "full address and never your history",
      "Sharing extra"));
check("Ad privacy honest: no topics, Shield blocks, link out",
  has("Oxide does not build an ad profile",
      "there are no ad topics, no site-suggested ads",
      'openShieldDrill(win, "Tracking & cookies")',
      "oxide-ad-privacy-tracking"));
check("new sections in drill list + settings search",
  has('"Safe Browsing": "Protection from dangerous sites"',
      '"Ad privacy": "No ad topics',
      '["Safe Browsing", "Oxide Shield"',
      '["Ad privacy", "Oxide Shield"'));

console.log(`\nburn-security-adprivacy: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
