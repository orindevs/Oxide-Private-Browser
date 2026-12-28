"use strict";
/* Space switch must not lose grouped tabs (2026-12-27): cross-window
   move drops the group, so panel captures metadata, moves, verifies,
   re-creates. Group editor body must be #17171A on every layer. */
const fs = require("fs"), path = require("path"), assert = require("assert");
const root = path.join(__dirname, "..");
const read = f => fs.readFileSync(path.join(root, f), "utf8");
let pass = 0;
const check = (name, fn) => Promise.resolve().then(fn)
  .then(() => { pass++; console.log("ok   " + name); });

const panel = read("spaces/panel.js");
const fnSrc = panel.slice(panel.indexOf("async function migrateSpaceTabs"),
  panel.indexOf("async function openSpaceWindow"));
assert(fnSrc.includes("tabs.group") && fnSrc.includes("createProperties"),
  "migrate function extracted");

function harness({ failMoveIds = [], failGroup = false } = {}) {
  const tabs = [
    { id: 1, windowId: 10, index: 0, groupId: 7, space: "work" },
    { id: 2, windowId: 10, index: 1, groupId: 7, space: "work" },
    { id: 3, windowId: 10, index: 2, groupId: -1, space: "work" },
    { id: 4, windowId: 10, index: 3, groupId: -1, space: "work", pinned: true },
    { id: 5, windowId: 20, index: 0, groupId: -1, space: "work" }, // placeholder
  ];
  const calls = { removed: [], grouped: null, updated: null };
  const api = {
    tabGroups: {
      query: async () => [{ id: 7, title: "Research", color: "blue", collapsed: true }],
      update: async (id, upd) => { calls.updated = { id, upd }; },
    },
    tabs: {
      move: async (ids) => {
        for (const id of [].concat(ids)) {
          if (failMoveIds.includes(id)) throw new Error("refused");
          const t = tabs.find(x => x.id === id);
          t.windowId = 20; t.groupId = -1; /* engine drops group */
        }
      },
      query: async ({ windowId }) => tabs.filter(t => t.windowId === windowId),
      group: async (opts) => {
        if (failGroup) throw new Error("no groups");
        calls.grouped = opts;
        opts.tabIds.forEach(id => { tabs.find(t => t.id === id).groupId = 99; });
        return 99;
      },
      remove: async (ids) => { calls.removed.push(...[].concat(ids)); },
    },
  };
  const tabsOf = id => tabs.filter(t => t.space === id);
  const migrate = new Function("api", "tabsOf",
    fnSrc + "; return migrateSpaceTabs;")(api, tabsOf);
  return { tabs, calls, migrate };
}

(async () => {
  await check("grouped+ungrouped move and group re-created with metadata", async () => {
    const h = harness();
    const res = await h.migrate("work", { id: 20 }, [5]);
    assert.deepStrictEqual(res, { moved: 3, regroupFailed: 0 });
    assert.deepStrictEqual(h.calls.grouped,
      { tabIds: [1, 2], createProperties: { windowId: 20 } });
    assert.deepStrictEqual(h.calls.updated,
      { id: 99, upd: { title: "Research", color: "blue", collapsed: true } });
    assert(h.tabs.filter(t => t.windowId === 20).length === 4);
    assert.deepStrictEqual(h.calls.removed, [5], "placeholder only");
    assert.strictEqual(h.tabs.find(t => t.id === 4).windowId, 10, "pinned stays");
  });
  await check("move refused for grouped tabs: they stay, group intact, none closed", async () => {
    const h = harness({ failMoveIds: [1, 2] });
    const res = await h.migrate("work", { id: 20 }, [5]);
    assert.strictEqual(res.moved, 1); /* ungrouped still gathered per-tab */
    for (const id of [1, 2]) {
      const t = h.tabs.find(x => x.id === id);
      assert(t.windowId === 10 && t.groupId === 7, "tab " + id + " untouched");
    }
    assert.strictEqual(h.calls.grouped, null);
    assert(!h.calls.removed.includes(1) && !h.calls.removed.includes(2));
  });
  await check("re-group fails: tabs landed open+ungrouped, failure reported", async () => {
    const h = harness({ failGroup: true });
    const res = await h.migrate("work", { id: 20 }, [5]);
    assert.deepStrictEqual(res, { moved: 3, regroupFailed: 1 });
    assert(h.tabs.slice(0, 3).every(t => t.windowId === 20));
  });
  await check("migration runs on every switch, not only window creation", () => {
    const open = panel.slice(panel.indexOf("async function openSpaceWindow"));
    assert(open.indexOf("migrateSpaceTabs(spaceId, win, initial)") >
      open.indexOf("if (!win)"), "outside the create-only branch");
    assert(!panel.includes("Grouped tabs stay put"), "old strand behaviour gone");
    assert(panel.includes("could not be \" +\n      \"restored") ||
      panel.includes("restored — the tabs are open"), "honest failure note");
  });
  await check("native: adopt + re-group, Personal not yanked, no-close fallback", () => {
    const n = read("build/autoconfig/oxide-native.js");
    assert(n.includes("function migrateSpaceTabs(target, userContextId)"));
    assert(n.includes("adoptTab") && n.includes("addTabGroup(tabs"));
    assert(n.includes("if (!target || !target.gBrowser || !userContextId)"));
    assert(n.includes("migrateSpaceTabs(w, userContextId)"));
    assert(!/migrateSpaceTabs[\s\S]{0,2000}removeTab/.test(
      n.slice(n.indexOf("function migrateSpaceTabs"),
        n.indexOf("function openSpaceWindow"))), "migration never closes tabs");
  });
  await check("group editor body #17171A on panel, part and body (both layers)", () => {
    for (const f of ["build/autoconfig/oxide-native.js",
                     "profile/chrome/userChrome.css"]) {
      const s = read(f);
      assert(/\.tab-group-editor-panel\{background:#17171A/.test(s), f + " panel");
      assert(s.includes(".tab-group-editor-panel .panel-view-body"), f + " body");
      assert(/panel-view-body[^{]*\{background:#17171A/.test(s), f + " body paint");
      assert(s.includes("--background-color-canvas:#17171A"), f + " canvas var");
      assert(/ox-light \.tab-group-editor-panel[^{]*\{background:#FFFFFF/.test(s), f + " light");
      assert(/ox-obsidian \.tab-group-editor-panel[^{]*\{background:#050505/.test(s), f + " obsidian");
    }
  });
  console.log(`\nspace-group-migration: ${pass}/6 pass`);
})().catch(e => { console.error("FAIL", e); process.exit(1); });
