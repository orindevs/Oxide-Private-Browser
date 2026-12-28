"use strict";
/* Batch A — Tab & window UX (Qasim 2026-12-26): vertical tabs,
   desktop tab groups, bookmarks bar, session restore / crash
   recovery / recently closed, Spaces Personal dedupe.
   Run: node tests/batch-a.test.js  (no network) */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (s, ...subs) => subs.every((x) => s.includes(x));

/* Pure core from the shipped native file (exports before Services). */
globalThis.Services = undefined;
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
check("native core exported", !!Core);

/* --- Tab groups: engine colour names, Oxide hex --- */
check("group colours are engine names with ember first",
  Core.groupColors[0][0] === "orange" && Core.groupColors[0][1] === "#FF6B2B" &&
  Core.groupColors.length === 9);
check("groupColorHex maps known, falls back to ember",
  Core.groupColorHex("blue") === "#5B9BD5" &&
  Core.groupColorHex("nope") === "#FF6B2B");
check("groupColorOk rejects unknown colours",
  Core.groupColorOk("purple") && !Core.groupColorOk("#FF6B2B") &&
  !Core.groupColorOk(""));
check("group name trimmed, capped, never empty",
  Core.normalizeGroupName("  Work stuff  ") === "Work stuff" &&
  Core.normalizeGroupName("") === "Group" &&
  Core.normalizeGroupName(null) === "Group" &&
  Core.normalizeGroupName("x".repeat(100)).length === 60);

/* --- Vertical tabs width clamp --- */
check("vertical width default 248", Core.verticalTabsWidth(0) === 248 &&
  Core.verticalTabsWidth("junk") === 248);
check("vertical width clamped 180..360",
  Core.verticalTabsWidth(100) === 180 && Core.verticalTabsWidth(999) === 360 &&
  Core.verticalTabsWidth(260) === 260);

/* --- Bookmarks bar visibility mapping --- */
check("bookmarks bar on=always off=never",
  Core.bookmarksBarVisibility(true) === "always" &&
  Core.bookmarksBarVisibility(false) === "never" &&
  Core.bookmarksBarOn("always") && !Core.bookmarksBarOn("never") &&
  !Core.bookmarksBarOn("newtab"));

/* --- Session restore prefs --- */
const on = Core.sessionRestorePrefs(true);
const off = Core.sessionRestorePrefs(false);
check("restore on: startup.page=3 + crash recovery",
  on["browser.startup.page"] === 3 &&
  on["browser.sessionstore.resume_from_crash"] === true);
check("restore off: back to Home, crash pref untouched",
  off["browser.startup.page"] === 1 &&
  !("browser.sessionstore.resume_from_crash" in off));

/* --- Spaces: Personal once, whole tab count --- */
const merged = Core.mergeSpaces(
  [{ name: "Personal", userContextId: 1 },
   { name: "Work", userContextId: 2 },
   { name: "Banking", userContextId: 3 },
   { name: "work", userContextId: 9 }],
  [0, 0, 1, 2, 2, 2, 9]);
check("Personal appears exactly once",
  merged.filter((s) => s.name.toLowerCase() === "personal").length === 1);
check("Personal count covers default + built-in container (2+1=3)",
  merged[0].name === "Personal" && merged[0].tabCount === 3 &&
  JSON.stringify(merged[0].ids) === "[0,1]");
check("same-named Work merged, count whole (3+1=4)",
  merged.filter((s) => s.name.toLowerCase() === "work").length === 1 &&
  merged.find((s) => s.name === "Work").tabCount === 4);
check("empty identities still yield Personal with default tabs",
  Core.mergeSpaces([], [0, 0])[0].tabCount === 2);
check("junk identities ignored",
  Core.mergeSpaces([{ name: "", userContextId: 5 }, null], []).length === 1);

/* --- Recently closed label --- */
check("closed tab label uses last entry",
  Core.closedTabLabel({ title: "Page A", state: { index: 2, entries: [
    { url: "http://127.0.0.1/a", title: "A" },
    { url: "http://127.0.0.1/b", title: "B" }] } }).url ===
    "http://127.0.0.1/b");
check("closed tab label survives empty state",
  Core.closedTabLabel({}).title === "Closed tab" &&
  Core.closedTabLabel(null).url === "");

/* --- Wiring audit: real APIs, no second store, no fakes --- */
const native = read("build/autoconfig/oxide-native.js");
check("vertical tabs: persisted pref + sidebar + hidden tab bar",
  has(native, "oxide.tabs.vertical", "oxide-vtabs",
    "html.oxide-vtabs-on #TabsToolbar{display:none",
    "TabUX.applyVertical(win)", "TabUX.install(win)"));
check("vertical tabs: click switch / close / new tab are real",
  has(native, "win.gBrowser.selectedTab = tab",
    "win.gBrowser.removeTab(tab)", 'addTrustedTab(oxideHomeUrl())'));
check("vertical tabs redraw on tab/group events",
  has(native, '"TabOpen"', '"TabClose"', '"TabSelect"',
    '"TabGroupCollapse"', '"TabGroupExpand"'));
check("groups use engine API (shared with tabs slice, no duplicate store)",
  has(native, "win.gBrowser.addTabGroup(usable",
    "win.gBrowser.ungroupTab(tab)", "group.collapsed",
    "group.label = OxideCore.normalizeGroupName",
    "group.color = cname"));
check("ungroup keeps tabs open (never removeTabGroup)",
  !native.includes("removeTabGroup("));
check("pinned tabs honestly excluded from grouping",
  has(native, "filter((t) => t && !t.pinned)",
    "Pinned tabs cannot be grouped"));
check("bookmarks bar: real pref + real PersonalToolbar",
  has(native, "browser.toolbars.bookmarks.visibility",
    'getElementById("PersonalToolbar")'));
check("add current page: Places toolbar folder insert + dedupe",
  has(native, "P.bookmarks.insert({",
    "parentGuid: P.bookmarks.toolbarGuid",
    "existing.parentGuid === P.bookmarks.toolbarGuid"));
check("session restore wired to real prefs in Settings + Tabs",
  has(native, "browser.sessionstore.resume_from_crash",
    "browser.sessionstore.restore_on_demand",
    "TabUX.setRestore(v)"));
check("recently closed: SessionStore data + real reopen",
  has(native, "getClosedTabDataForWindow(win)", "getClosedWindowData()",
    "SS.undoCloseTab(win, index || 0, win)", "undoCloseWindow(index || 0)"));
check("native Spaces merged + counted",
  has(native, "OxideCore.mergeSpaces(", "space.tabCount"));
check("no Brave Search/AI/VPN/crypto in Batch A code (Brave as bookmarks-import source is allowed)",
  !/brave search|perplexity|chatgpt/i.test(
    /* Anchored to the Batch A section itself; the updater heading was
       renamed for GitHub update detection (2026-12-27) and the search
       index above carries Brave-removal copy, not an offered engine. */
    native.slice(native.indexOf("// ---- Tab & window UX (Batch A) ----"),
      native.indexOf("Updater (GitHub detection"))));

/* --- Extension Spaces slice: same dedupe rule --- */
const spaces = read("spaces/spaces.js");
check("spaces slice merges Personal, maps tabs to merged space",
  has(spaces, "spaceOfStore", "Personal listed ONCE",
    "space: spaceOfStore[t.cookieStoreId]"));
check("spaces slice no longer blindly prepends + lists identities",
  !spaces.includes('...identities.map(i => ({ id: i.cookieStoreId'));

/* --- user.js must not undo the user's session choice --- */
const userJs = read("profile/user.js");
check("user.js does not pin browser.startup.page",
  !/user_pref\("browser\.startup\.page"/.test(userJs));
check("user.js does not pin bookmarks-bar visibility / vertical tabs",
  !/user_pref\("browser\.toolbars\.bookmarks\.visibility"/.test(userJs) &&
  !/user_pref\("oxide\.tabs\.vertical"/.test(userJs));
const branding = read("build/branding/oxide/pref/firefox-branding.js");
check("branding default startup = Home (overridable)",
  branding.includes('pref("browser.startup.page", 1)'));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
