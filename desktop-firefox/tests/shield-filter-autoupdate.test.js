"use strict";
/* Shield filter lists: daily background auto-update, manual update,
   last-updated stamp, partial-failure safety, no third-party
   branding/AI in the UI. Run: node tests/shield-filter-autoupdate.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };

/* Mock extension storage + fetch before loading the slice. The
   slice only auto-runs when browser.webRequest exists, so the mock
   deliberately omits it and the test drives updateFilterLists. */
const store = {};
global.browser = { storage: { local: {
  get: async (keys) => Object.fromEntries(
    keys.filter((k) => k in store).map((k) => [k, store[k]])),
  set: async (bag) => Object.assign(store, bag),
} } };
let fetchMode = "ok", fetchCalls = 0;
global.fetch = async (url) => {
  fetchCalls++;
  if (fetchMode === "fail-one" && url.includes("easyprivacy"))
    return { ok: false, status: 503, text: async () => "" };
  if (fetchMode === "fail-all") throw new Error("offline");
  const host = url.includes("easyprivacy") ? "tracker.example"
    : url.includes("firstparty") ? "first.example" : "ads.example";
  return { ok: true, status: 200,
    text: async () => "||" + host + "^\n@@||ok.example^\n" };
};
const shield = require(path.join(root, "shield/background.js"));

(async () => {
  check("daily interval is 24h, due-check hourly",
    shield.FILTER_UPDATE_MS === 24 * 60 * 60 * 1000 &&
    shield.FILTER_CHECK_MINUTES === 60);

  /* First install: stale (never updated) -> downloads, stamps. */
  let meta = await shield.updateFilterLists(false);
  check("stale lists auto-download and stamp Last updated",
    fetchCalls === 3 && meta.updatedAt > 0 && meta.failed.length === 0 &&
    shield._filterStateForTest().hosts === 3 &&
    store.oxideFilterMeta.updatedAt === meta.updatedAt);

  /* Within 24h: background check is a no-op (no network). */
  fetchCalls = 0;
  meta = await shield.updateFilterLists(false);
  check("not due yet: no download", fetchCalls === 0);

  /* Manual Update now forces even when not due. */
  meta = await shield.updateFilterLists(true);
  check("manual update forces download", fetchCalls === 3 &&
    meta.failed.length === 0);

  /* 25h old: due again on the background check. */
  shield._setFilterMetaForTest(
    { updatedAt: Date.now() - 25 * 60 * 60 * 1000 });
  fetchCalls = 0;
  meta = await shield.updateFilterLists(false);
  check("24h+ old: daily auto-update fires", fetchCalls === 3 &&
    Date.now() - meta.updatedAt < 60000);

  /* Partial failure keeps the good cached set and old stamp. */
  const goodStamp = meta.updatedAt;
  fetchMode = "fail-one";
  meta = await shield.updateFilterLists(true);
  check("partial failure keeps cached lists + old Last updated",
    meta.updatedAt === goodStamp && meta.failed.includes("easyprivacy") &&
    shield._filterStateForTest().hosts === 3 &&
    meta.lastAttemptAt >= goodStamp);

  /* Total failure: nothing lost, failure recorded for the UI. */
  fetchMode = "fail-all";
  meta = await shield.updateFilterLists(true);
  check("offline: lists kept, failure recorded",
    meta.updatedAt === goodStamp && meta.failed.length === 3 &&
    shield._filterStateForTest().hosts === 3);

  /* Concurrent manual + alarm share one download. */
  fetchMode = "ok"; fetchCalls = 0;
  await Promise.all([shield.updateFilterLists(true),
    shield.updateFilterLists(true), shield.updateFilterLists(false)]);
  check("concurrent updates download once", fetchCalls === 3);

  /* Wiring: alarm permission + hourly alarm + startup check +
     manual request key + adblock-on catch-up. */
  const bg = fs.readFileSync(path.join(root, "shield/background.js"), "utf8");
  const manifest = JSON.parse(fs.readFileSync(
    path.join(root, "shield/manifest.json"), "utf8"));
  check("alarms permission declared",
    manifest.permissions.includes("alarms"));
  check("background alarm + startup + manual wiring present",
    bg.includes('browser.alarms.create("oxide-filter-daily-check"') &&
    bg.includes("periodInMinutes: FILTER_CHECK_MINUTES") &&
    bg.includes("load().then(loadFilterCache)") &&
    bg.includes("oxideFilterUpdateRequest") &&
    bg.includes("oxide-filter-update"));

  /* UI: Last updated with time, daily wording, manual button polls
     the real result, no third-party branding or AI in copy. */
  const native = fs.readFileSync(
    path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
  const uiStart = native.indexOf('"secthead", "Filter lists"');
  const ui = native.slice(uiStart,
    native.indexOf('"secthead", "Private site-address lookup"', uiStart));
  check("UI shows Last updated date+time and daily auto wording",
    ui.includes("Last updated ") &&
    ui.includes("Updates automatically every day") &&
    ui.includes("update once a day") &&
    ui.includes("lastAttemptAt"));
  check("UI has no Brave branding / no AI search copy",
    !/Brave/.test(ui.replace('"brave-firstparty": "First-party"', "")) &&
    !/\bAI\b/.test(ui));
  check("list names presented as Oxide Shield lists only",
    shield.FILTER_LISTS.map(([n]) => n).join(",") ===
      "easylist,easyprivacy,firstparty");

  console.log("\nshield-filter-autoupdate: " + pass + " passed, " +
    fail + " failed");
  process.exit(fail ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
