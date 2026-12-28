"use strict";
/* Audit batch 4 slice A: native mirrors the resolved theme into
   slice storage ({oxideTheme}); applying it as html[data-theme]
   lets Obsidian pitch black differ from Dark (CSS mirror at the
   end of the stylesheet). Live via storage.onChanged. */
(function () {
  const apply = (t) => {
    if (t === "light" || t === "dark" || t === "obsidian")
      document.documentElement.dataset.theme = t;
  };
  try {
    const s = (typeof browser !== "undefined" && browser.storage)
      ? browser.storage : null;
    if (!s) return;
    s.local.get("oxideTheme").then((r) => apply(r && r.oxideTheme))
      .catch(() => {});
    s.onChanged.addListener((c) => {
      if (c.oxideTheme) apply(c.oxideTheme.newValue);
    });
  } catch (e) {}
})();

/* Oxide Spaces panel — the separate Space switcher part
   (Qasim 2026-12-27). Floating rounded panel on the right side,
   flat Settings-sidebar rows. Spaces work like Chrome Profiles:
   separate data (container), a separate WINDOW per Space, and
   its own icon -- including a desktop shortcut per Space. Tab groups / open / sleeping tabs and
   auto-sleep stay on the full Spaces page (spaces.html), opened
   via Manage Spaces. Each Space is a container
   (contextualIdentities): own tabs, own cookies, own logins.
   Outside Oxide there are no extension APIs, so an honest empty
   state is shown — no invented Spaces. */

const ICONS = {
  home: '<path d="m3 10 9-7 9 7v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z"/><path d="M9 22v-8h6v8"/>',
  briefcase: '<rect x="2" y="7" width="20" height="14" rx="2"/><path d="M16 7V5a2 2 0 0 0-2-2h-4a2 2 0 0 0-2 2v2"/>',
  book: '<path d="M4 19.5A2.5 2.5 0 0 1 6.5 17H20V2H6.5A2.5 2.5 0 0 0 4 4.5Z"/><path d="M4 19.5A2.5 2.5 0 0 0 6.5 22H20v-5"/>',
  lock: '<rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>',
  cart: '<circle cx="9" cy="21" r="1"/><circle cx="20" cy="21" r="1"/><path d="M1 1h4l2.7 13.4a2 2 0 0 0 2 1.6h9.7a2 2 0 0 0 2-1.6L23 6H6"/>',
  dollar: '<line x1="12" y1="2" x2="12" y2="22"/><path d="M17 5H9.5a3.5 3.5 0 0 0 0 7h5a3.5 3.5 0 0 1 0 7H6"/>',
  fingerprint: '<path d="M12 10a2 2 0 0 0-2 2c0 1.02-.1 2.51-.26 4"/><path d="M14 13.12c0 2.38 0 6.38-1 8.88"/><path d="M17.29 21.02c.12-.6.43-2.3.5-3.02"/><path d="M2 12a10 10 0 0 1 18-6"/><path d="M2 16h.01"/><path d="M21.8 16c.2-2 .131-5.354 0-6"/><path d="M5 19.5C5.5 18 6 15 6 12a6 6 0 0 1 .34-2"/><path d="M8.65 22c.21-.66.45-1.32.57-2"/><path d="M9 6.8a6 6 0 0 1 9 5.2v2"/>',
  gift: '<rect x="3" y="8" width="18" height="4"/><path d="M12 8v13"/><path d="M19 12v7a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2v-7"/><path d="M7.5 8a2.5 2.5 0 0 1 0-5C11 3 12 8 12 8s1-5 4.5-5a2.5 2.5 0 0 1 0 5"/>',
  vacation: '<path d="M17.8 19.2 16 11l3.5-3.5C21 6 21.5 4 21 3c-1-.5-3 0-4.5 1.5L13 8 4.8 6.2c-.5-.1-.9.1-1.1.5l-.3.5c-.2.5-.1 1 .3 1.3L9 12l-2 3H4l-1 1 3 2 2 3 1-1v-3l3-2 3.5 5.3c.3.4.8.5 1.3.3l.5-.2c.4-.3.6-.7.5-1.2Z"/>',
  food: '<path d="M3 2v7c0 1.1.9 2 2 2h4a2 2 0 0 0 2-2V2"/><path d="M7 2v20"/><path d="M21 15V2a5 5 0 0 0-5 5v6c0 1.1.9 2 2 2h3Zm0 0v7"/>',
  pet: '<circle cx="11" cy="4" r="2"/><circle cx="18" cy="8" r="2"/><circle cx="20" cy="16" r="2"/><path d="M9 10a5 5 0 0 1 5 5v3.5a3.5 3.5 0 0 1-6.84 1.045Q6.52 17.48 4.46 16.84A3.5 3.5 0 0 1 5.5 10Z"/>',
  tree: '<path d="m17 14 3 3.3a1 1 0 0 1-.7 1.7H4.7a1 1 0 0 1-.7-1.7L7 14h-.3a1 1 0 0 1-.7-1.7L9 9h-.2A1 1 0 0 1 8 7.3L12 3l4 4.3a1 1 0 0 1-.2 1.7H15l3 3.3a1 1 0 0 1-.7 1.7H17Z"/><path d="M12 22v-3"/>',
  chill: '<path d="M17 18a5 5 0 0 0-10 0"/><line x1="12" y1="9" x2="12" y2="2"/><line x1="4.2" y1="10.2" x2="5.6" y2="11.6"/><line x1="1" y1="18" x2="3" y2="18"/><line x1="21" y1="18" x2="23" y2="18"/><line x1="18.4" y1="11.6" x2="19.8" y2="10.2"/><line x1="23" y1="22" x2="1" y2="22"/>',
  circle: '<circle cx="12" cy="12" r="9"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  check: '<path d="M20 6 9 17l-5-5"/>',
  monitor: '<rect x="2" y="3" width="20" height="14" rx="2"/><path d="M8 21h8M12 17v4"/>'
};
const svg = n => `<svg viewBox="0 0 24 24" aria-hidden="true">${ICONS[n] || ICONS.circle}</svg>`;

/* Engine container colours -> hex; Personal stays Oxide ember. */
const COLOR_HEX = { blue: "#37ADFF", turquoise: "#00C79A", green: "#51CD00",
  yellow: "#FFCB00", orange: "#FF9F00", red: "#FF613D", pink: "#FF4BDA",
  purple: "#AF51F5" };
const CREATE_COLORS = ["orange", "blue", "turquoise", "green", "pink", "purple", "red", "yellow"];
/* Chrome customize-profile grammar (finding 18): split two-tone
   circles (tint / saturated), proper colour names for the hover
   tooltip. Base hex stays the engine container colour. */
const COLOR_TINT = { orange: "#FFC59E", blue: "#BFE6FF", turquoise: "#A7EBD9",
  green: "#CDEFA8", pink: "#FFC4F2", purple: "#E3C6FC", red: "#FFC9B8",
  yellow: "#FFECA8" };
const COLOR_NAME = { orange: "Ember", blue: "Blue", turquoise: "Turquoise",
  green: "Green", pink: "Pink", purple: "Purple", red: "Red", yellow: "Yellow" };
const NAME_STYLE = {
  personal: { color: "#FF6B2B", icon: "home" },
  work: { color: "#37ADFF", icon: "briefcase" },
  banking: { color: "#51CD00", icon: "lock" },
  shopping: { color: "#FF4BDA", icon: "cart" },
  study: { color: "#7BC47F", icon: "book" }
};

const api = (typeof browser !== "undefined" && browser.tabs) ? browser : null;
let state = { spaces: [], activeSpace: null, tabs: [], preview: !api };
let createColor = "orange";
const $ = id => document.getElementById(id);
const esc = s => String(s ?? "").replace(/[&<>"']/g,
  c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

/* Plain note + optional Retry button. State is only changed after
   the browser confirms success (or after a live reload), so a
   failure never leaves the panel claiming a switch happened. */
function showNote(msg, retry) {
  const note = $("shortcutNote");
  if (!note) return;
  note.textContent = msg;
  if (retry) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.textContent = "Retry";
    btn.style.color = "var(--ember)";
    btn.style.fontWeight = "650";
    btn.style.textDecoration = "underline";
    btn.addEventListener("click", () => {
      Promise.resolve().then(retry).catch(() =>
        showNote("That still did not work. Please try again.", retry));
    });
    note.append(" ", btn);
  }
}
function clearNote() { const n = $("shortcutNote"); if (n) n.textContent = ""; }
const run = (fn, msg, retry) => Promise.resolve().then(fn)
  .catch(() => showNote(msg, retry));

function styleOf(space) {
  const named = NAME_STYLE[String(space.name || "").trim().toLowerCase()];
  return {
    color: space.id === "firefox-default" ? "#FF6B2B"
      : ((named && named.color) || COLOR_HEX[space.color] || "#FF6B2B"),
    icon: (named && named.icon) || space.icon || "circle"
  };
}
const tabsOf = id => state.tabs.filter(t => t.space === id);
const countText = id => {
  const tabs = tabsOf(id), z = tabs.filter(t => t.discarded).length;
  return `${tabs.length} tab${tabs.length === 1 ? "" : "s"}` +
    (z ? ` · ${z} sleeping` : "");
};

async function loadLive() {
  if (!api || !api.contextualIdentities) throw new Error("unavailable");
  const [identities, tabs] = await Promise.all([
    api.contextualIdentities.query({}),
    api.tabs.query({})
  ]);
  /* Personal listed ONCE: default profile IS Personal; merge the
     built-in "Personal" container into it (same rule as spaces.js
     and OxideCore.mergeSpaces in the native panel). Built locally
     first: state changes only once the live reads succeed. */
  const spaces = [{ id: "firefox-default", name: "Personal" }];
  const spaceOfStore = { "firefox-default": "firefox-default" };
  const byName = new Map([["personal", spaces[0]]]);
  for (const i of identities) {
    const key = String(i.name || "").trim().toLowerCase();
    if (!key || key === "tor") continue;
    if (byName.has(key)) { spaceOfStore[i.cookieStoreId] = byName.get(key).id; continue; }
    const space = { id: i.cookieStoreId, name: i.name, color: i.color, icon: i.icon };
    byName.set(key, space);
    spaceOfStore[i.cookieStoreId] = space.id;
    spaces.push(space);
  }
  const current = tabs.find(t => t.active);
  state.spaces = spaces;
  state.activeSpace = current
    ? (spaceOfStore[current.cookieStoreId] || "firefox-default")
    : "firefox-default";
  state.tabs = tabs.map(t => ({ ...t, space: spaceOfStore[t.cookieStoreId] || t.cookieStoreId }));
  state.preview = false;
}

function render() {
  const active = state.spaces.find(s => s.id === state.activeSpace) || state.spaces[0];
  $("previewChip").hidden = !state.preview;
  const nt = $("newTabCurrent");
  if (active) {
    nt.hidden = false;
    nt.dataset.newtab = active.id;
    nt.title = "New tab in " + active.name;
    nt.innerHTML = svg("plus") + "New tab in " + esc(active.name);
  } else {
    nt.hidden = true;
    nt.removeAttribute("data-newtab");
  }
  $("spaceList").innerHTML = state.spaces.length ? state.spaces.map(s => {
    const st = styleOf(s), isActive = s.id === state.activeSpace;
    return `<div class="space${isActive ? " active" : ""}" role="button" tabindex="0"
        data-space="${esc(s.id)}" aria-label="Switch to ${esc(s.name)}"
        ${isActive ? 'aria-current="true"' : ""}>
      <span class="sicon" style="background:${st.color}22;color:${st.color}">${svg(st.icon)}</span>
      <span class="stext"><span class="sname">${esc(s.name)}</span>
      <span class="scount">${esc(countText(s.id))}</span></span>
      ${isActive ? `<span class="check" title="Current Space">${svg("check")}</span>` : ""}
      <button class="desk" data-shortcut="${esc(s.id)}"
        title="Add desktop shortcut for ${esc(s.name)}"
        aria-label="Add desktop shortcut for ${esc(s.name)}">${svg("monitor")}</button>
      <button class="plus" data-newtab="${esc(s.id)}"
        title="New tab in ${esc(s.name)}" aria-label="New tab in ${esc(s.name)}">${svg("plus")}</button>
    </div>`;
  }).join("") : '<p class="empty">Open this panel in Oxide to see your Spaces.</p>';
}

/* Each Space is a separate window (Chrome Profile model): its
   own window, its own tabs, its own logins/cookies. Clicking a
   Space focuses that Space's window; if none exists yet, one is
   opened and the Space's tabs move into it. */
async function spaceWindow(spaceId) {
  if (!api.windows) return null;
  /* No silent fallbacks here: guessing from a failed read could
     open a second window for a Space that already has one. The
     caller shows a plain note with Retry instead. */
  const wins = await api.windows.getAll({ populate: true });
  const store = api.storage && api.storage.local
    ? await api.storage.local.get("spaceWindows") : {};
  const mapped = store.spaceWindows && store.spaceWindows[spaceId];
  const byId = id => wins.find(w => w.id === id && w.type === "normal" &&
    !w.incognito);
  /* A window whose tabs are all in this Space is its window. */
  const spaceOfTab = t => {
    const known = state.tabs.find(x => x.id === t.id);
    return known ? known.space : t.cookieStoreId;
  };
  // Window IDs are session-scoped: a stale mapping after restart
  // must not adopt an unrelated (or Private/Tor) window. Only
  // trust the mapped window when its tabs belong to this Space
  // (or it is empty).
  if (mapped && byId(mapped)) {
    const w = byId(mapped);
    if (!w.tabs || !w.tabs.length ||
        w.tabs.every(t => spaceOfTab(t) === spaceId)) return w;
  }
  return wins.find(w => w.type === "normal" && w.tabs && w.tabs.length &&
    w.tabs.every(t => spaceOfTab(t) === spaceId)) || null;
}
async function rememberSpaceWindow(spaceId, windowId) {
  if (!api.storage || !api.storage.local) return false;
  try {
    const store = await api.storage.local.get("spaceWindows");
    const map = store.spaceWindows &&
      typeof store.spaceWindows === "object"
      ? store.spaceWindows : {};
    for (const k of Object.keys(map))
      if (typeof map[k] !== "number") delete map[k];
    map[spaceId] = windowId;
    const keys = Object.keys(map);
    if (keys.length > 64)
      for (const k of keys.slice(0, keys.length - 64)) delete map[k];
    await api.storage.local.set({ spaceWindows: map });
    return true;
  } catch { return false; }
}
/* Move this Space's tabs (grouped included) into its window.
   A cross-window tabs.move drops group membership (engine limit,
   proven in the groups demo), so capture each group's title /
   colour / collapsed state first, move, verify which tabs really
   landed, then re-create the group in the target window. Nothing
   is ever closed here: if the move or the re-group fails, the tab
   stays open where it is (or ungrouped in the target) and the
   panel says so — a tab/group is never silently lost. Pinned tabs
   stay put (the engine cannot group them and a move would unpin).
   Runs on every switch, not only when the window is first opened,
   so grouped tabs stranded by older builds are gathered too. */
async function migrateSpaceTabs(spaceId, win, initialIds) {
  const mine = tabsOf(spaceId)
    .filter(t => t.windowId !== win.id && !t.pinned)
    .sort((a, b) => (a.windowId - b.windowId) || (a.index - b.index));
  if (!mine.length) return { moved: 0, regroupFailed: 0, moveFailed: 0 };
  if (!api.tabs.move)
    return { moved: 0, regroupFailed: 0, moveFailed: mine.length };
  const byGroup = new Map();
  for (const t of mine) {
    if (t.groupId == null || t.groupId === -1) continue;
    if (!byGroup.has(t.groupId)) byGroup.set(t.groupId, []);
    byGroup.get(t.groupId).push(t.id);
  }
  const groupMeta = new Map();
  if (byGroup.size && api.tabGroups && api.tabGroups.query) {
    let groups;
    try {
      groups = await api.tabGroups.query({});
    } catch {
      /* Without group names/colours a move would strip them.
         Leave every tab where it is and let the caller offer Retry. */
      return { moved: 0, regroupFailed: 0, moveFailed: mine.length };
    }
    for (const g of groups)
      groupMeta.set(g.id, { title: g.title || "", color: g.color,
        collapsed: !!g.collapsed });
  }
  await api.tabs.move(mine.map(t => t.id),
    { windowId: win.id, index: -1 }).catch(async () => {
      /* Whole-batch move refused: fall back per tab so one bad tab
         cannot strand the rest. */
      for (const t of mine)
        await api.tabs.move(t.id, { windowId: win.id, index: -1 })
          .catch(() => {});
    });
  /* Verify from the engine, not from hope. If that check itself
     fails, claim nothing: no regroup, no placeholder removal. */
  let now;
  try {
    now = await api.tabs.query({ windowId: win.id });
  } catch {
    return { moved: 0, regroupFailed: 0, moveFailed: mine.length };
  }
  const landed = new Set(now.map(t => t.id));
  const moved = mine.filter(t => landed.has(t.id));
  let regroupFailed = 0;
  for (const [gid, ids] of byGroup) {
    const here = ids.filter(id => landed.has(id));
    if (!here.length) continue; /* still in the old window, group intact */
    const meta = groupMeta.get(gid) || {};
    let newGid = null;
    if (api.tabs.group) {
      newGid = await api.tabs.group({ tabIds: here,
        createProperties: { windowId: win.id } }).catch(() => null);
      if (newGid == null) /* older engine: group in current window */
        newGid = await api.tabs.group({ tabIds: here }).catch(() => null);
    }
    if (newGid == null) { regroupFailed++; continue; }
    if (api.tabGroups && api.tabGroups.update) {
      const upd = {};
      if (meta.title) upd.title = meta.title;
      if (meta.color) upd.color = meta.color;
      if (meta.collapsed) upd.collapsed = true;
      if (Object.keys(upd).length) {
        try { await api.tabGroups.update(newGid, upd); }
        catch { regroupFailed++; }
      }
    }
  }
  /* Drop the placeholder tab windows.create opened, but only once
     real tabs have landed — never leave an empty window behind a
     failed move. */
  if (moved.length && initialIds && initialIds.length) {
    try { await api.tabs.remove(initialIds); }
    catch { regroupFailed++; }
  }
  return { moved: moved.length, regroupFailed,
    moveFailed: mine.length - moved.length };
}
async function openSpaceWindow(spaceId, opts) {
  const wantNewTab = !!(opts && opts.newTab);
  const retry = () => openSpaceWindow(spaceId, opts);
  const space = state.spaces.find(s => s.id === spaceId);
  const name = space ? space.name : "that Space";
  if (!api || !api.windows) {
    showNote("Preview — open in Oxide to switch Spaces.");
    return false;
  }
  /* Refresh first; acting on a stale list could move wrong tabs.
     On failure keep the old state exactly as it was. */
  try {
    await loadLive();
  } catch {
    showNote("Could not switch to " + name + ". Nothing changed.", retry);
    return false;
  }
  let win;
  try {
    win = await spaceWindow(spaceId);
  } catch {
    showNote("Could not switch to " + name + ". Nothing changed.", retry);
    return false;
  }
  let initial = [];
  if (!win) {
    const create = { focused: true };
    if (spaceId && spaceId !== "firefox-default")
      create.cookieStoreId = spaceId;
    try {
      win = await api.windows.create(create);
    } catch { win = null; }
    if (!win) {
      await loadLive().then(render).catch(() => {});
      showNote("Could not open " + name + ". Nothing changed.", retry);
      return false;
    }
    initial = (win.tabs || []).map(t => t.id);
  }
  let res;
  try {
    res = await migrateSpaceTabs(spaceId, win, initial);
  } catch {
    res = { moved: 0, regroupFailed: 0, moveFailed: 1 };
  }
  const remembered = await rememberSpaceWindow(spaceId, win.id);
  try {
    await api.windows.update(win.id, { focused: true });
    if (wantNewTab) {
      const tabOpts = { windowId: win.id, active: true };
      if (spaceId && spaceId !== "firefox-default")
        tabOpts.cookieStoreId = spaceId;
      await api.tabs.create(tabOpts);
    } else {
      /* Re-read tabs: migration may have moved them. */
      await loadLive();
      const mine = tabsOf(spaceId).filter(t => !t.discarded &&
        t.windowId === win.id);
      if (mine.length) {
        const target = mine.slice().sort((a, b) =>
          (b.lastAccessed || 0) - (a.lastAccessed || 0))[0];
        await api.tabs.update(target.id, { active: true });
      }
    }
  } catch {
    await loadLive().then(render).catch(() => {});
    showNote(wantNewTab
      ? "Could not open a new tab in " + name + "."
      : "Could not switch to " + name + ".", retry);
    return false;
  }
  /* Success: active Space comes from the live reload, never set
     by hand, so the panel cannot claim a switch that did not land. */
  try {
    await loadLive(); render();
  } catch {
    showNote("Switched to " + name +
      ", but this list could not refresh.",
      async () => { await loadLive(); render(); clearNote(); });
    return true;
  }
  /* Warnings after a successful switch retry the switch only —
     never the new tab, which already opened. */
  const retrySwitch = () => openSpaceWindow(spaceId, {});
  if (res.moveFailed) {
    showNote("Switched to " + name + ", but some of its tabs could " +
      "not move here. They are still open where they were.", retrySwitch);
  } else if (res.regroupFailed) {
    showNote("Tabs moved to this Space, but a tab group could not be " +
      "restored — the tabs are open and ungrouped, nothing was closed.",
      retrySwitch);
  } else if (!remembered && api.storage && api.storage.local) {
    showNote("Switched to " + name +
      ", but Oxide could not remember this window for next time.",
      retrySwitch);
  } else {
    clearNote();
  }
  return true;
}
async function newTabIn(spaceId) { await openSpaceWindow(spaceId, { newTab: true }); }
async function switchTo(spaceId) { await openSpaceWindow(spaceId, {}); }

/* Desktop shortcut: the panel cannot write files, so it asks the
   native layer (storage poll, same channel as Home actions) to
   create the shortcut with this Space's own icon. The result
   comes back through storage and is shown under the list. */
let shortcutSeq = 0;
async function addDesktopShortcut(spaceId) {
  const space = state.spaces.find(s => s.id === spaceId);
  if (!space) return;
  if (!api || !api.storage || !api.storage.local) {
    showNote("Preview — open in Oxide to add the shortcut.");
    return;
  }
  const st = styleOf(space);
  showNote("Adding the " + space.name + " shortcut to your desktop…");
  try {
    await api.storage.local.set({ oxideSpacesAction: {
      action: "desktop-shortcut", name: space.name, color: st.color,
      icon: st.icon, ts: Date.now(), id: Date.now() + "-" + (++shortcutSeq)
    } });
  } catch {
    showNote("Could not add the desktop shortcut.",
      () => addDesktopShortcut(spaceId));
  }
}
if (api && api.storage && api.storage.onChanged) {
  api.storage.onChanged.addListener(changes => {
    const r = changes.oxideSpacesShortcutResult &&
      changes.oxideSpacesShortcutResult.newValue;
    if (!r) return;
    if (r.ok) {
      showNote("Desktop shortcut added: Oxide — " + r.name +
        ". It opens this Space in its own window.");
    } else {
      /* Plain words only: never show the native layer's raw reason. */
      const space = state.spaces.find(s => s.name === r.name);
      showNote("Could not add the desktop shortcut.",
        space ? () => addDesktopShortcut(space.id) : null);
    }
  });
}

async function openManage() {
  if (!api) { $("previewChip").hidden = false; return; }
  try {
    await api.tabs.create({ url: api.runtime.getURL("spaces.html") });
    clearNote();
  } catch {
    showNote("Could not open Manage Spaces.", openManage);
  }
}

document.addEventListener("click", e => {
  const desk = e.target.closest("[data-shortcut]");
  if (desk) {
    e.stopPropagation();
    run(() => addDesktopShortcut(desk.dataset.shortcut),
      "Could not add the desktop shortcut.",
      () => addDesktopShortcut(desk.dataset.shortcut));
    return;
  }
  const plus = e.target.closest("[data-newtab]");
  if (plus) {
    e.stopPropagation();
    run(() => newTabIn(plus.dataset.newtab),
      "Could not open a new tab in that Space.",
      () => newTabIn(plus.dataset.newtab));
    return;
  }
  const card = e.target.closest("[data-space]");
  if (card) run(() => switchTo(card.dataset.space),
    "Could not switch to that Space.",
    () => switchTo(card.dataset.space));
});
document.addEventListener("keydown", e => {
  const card = e.target.closest && e.target.closest("[data-space]");
  if (card && (e.key === "Enter" || e.key === " ")) {
    e.preventDefault();
    run(() => switchTo(card.dataset.space),
      "Could not switch to that Space.",
      () => switchTo(card.dataset.space));
  }
});
$("manage").addEventListener("click", () =>
  run(openManage, "Could not open Manage Spaces.", openManage));
$("closePanel").addEventListener("click", () => {
  /* Sidebar: close it. Popup: sidebarAction.close is absent/no-op,
     so fall back to closing the popup window itself. */
  if (api && api.sidebarAction && api.sidebarAction.close)
    Promise.resolve().then(() => api.sidebarAction.close())
      .catch(() => window.close());
  else window.close();
});

/* Live recolour (finding 18), slice-owned surfaces only: picking
   a colour recolours this create card, its button and the preview
   pill immediately, before anything is created. Recolouring the
   native tab strip/toolbar is native chrome's job — this slice
   has no theme permission and must not fight native theming. */
function paintCreate() {
  const form = $("createForm");
  form.style.setProperty("--pick", COLOR_HEX[createColor]);
  form.style.setProperty("--pick-tint", COLOR_TINT[createColor]);
  const name = $("createName").value.trim();
  $("createPreviewName").textContent = name || "New Space";
  $("createPreviewColour").textContent = COLOR_NAME[createColor];
}
function drawSwatches() {
  $("swatches").innerHTML = CREATE_COLORS.map(c =>
    `<button type="button" class="swatch${c === createColor ? " on" : ""}"
      data-color="${c}" role="radio" aria-checked="${c === createColor}"
      aria-label="${COLOR_NAME[c]}" data-tip="${COLOR_NAME[c]}"
      style="background:linear-gradient(135deg,${COLOR_TINT[c]} 0 50%,${COLOR_HEX[c]} 50% 100%);color:${COLOR_HEX[c]}">${c === createColor ? '<span class="swatch-check" aria-hidden="true"><svg viewBox="0 0 24 24"><path d="M20 6 9 17l-5-5"/></svg></span>' : ""}</button>`).join("");
  paintCreate();
}
$("swatches").addEventListener("click", e => {
  const b = e.target.closest("[data-color]");
  if (b) { createColor = b.dataset.color; drawSwatches(); }
});
$("createName").addEventListener("input", paintCreate);
$("newSpaceBtn").addEventListener("click", () => {
  $("createForm").hidden = false;
  $("newSpaceBtn").hidden = true;
  $("createName").focus();
});
$("createCancel").addEventListener("click", () => {
  $("createForm").hidden = true;
  $("newSpaceBtn").hidden = false;
  $("createNote").textContent = "";
});
function showCreateNote(msg, retry) {
  const note = $("createNote");
  note.textContent = msg;
  if (retry) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.textContent = "Retry";
    btn.style.color = "var(--ember)";
    btn.style.fontWeight = "650";
    btn.style.textDecoration = "underline";
    btn.addEventListener("click", () => {
      Promise.resolve().then(retry).catch(() =>
        showCreateNote("That still did not work. Please try again.", retry));
    });
    note.append(" ", btn);
  }
}
async function createSpace(name, color) {
  if (!api || !api.contextualIdentities) {
    $("previewChip").hidden = false;
    showCreateNote("Preview — open in Oxide to create a Space.");
    return;
  }
  let created;
  try {
    created = await api.contextualIdentities.create(
      { name, color, icon: "circle" });
  } catch { created = null; }
  if (!created || !created.cookieStoreId) {
    /* Form and name stay put, so Retry really is one tap. */
    showCreateNote("Could not create that Space. Nothing was created.",
      () => createSpace(name, color));
    return;
  }
  /* Created for real: only now clear/close the form. A refresh or
     open failure after this must never offer to create it again. */
  $("createName").value = "";
  paintCreate();
  $("createForm").hidden = true;
  $("newSpaceBtn").hidden = false;
  $("createNote").textContent = "";
  try {
    await loadLive(); render();
  } catch {
    showNote("Space created, but this list could not refresh.",
      async () => {
        await loadLive(); render(); clearNote();
        await newTabIn(created.cookieStoreId);
      });
    return;
  }
  await newTabIn(created.cookieStoreId);
}
$("createForm").addEventListener("submit", e => {
  e.preventDefault();
  const name = $("createName").value.trim();
  if (!name) { $("createNote").textContent = "Name the new Space first."; return; }
  if (/^tor$/i.test(name)) {
    $("createNote").textContent = "Tor is reserved — pick another name."; return;
  }
  run(() => createSpace(name, createColor),
    "Could not create that Space. Nothing was created.",
    () => createSpace(name, createColor));
});
drawSwatches();

if (api && api.tabs.onActivated) {
  api.tabs.onActivated.addListener(() => {
    run(async () => { await loadLive(); render(); },
      "Your Spaces could not be refreshed.",
      async () => { await loadLive(); render(); clearNote(); });
  });
}
(async () => {
  if (api) {
    try { await loadLive(); }
    catch {
      state.preview = true;
      render();
      showNote("Your Spaces could not be loaded.",
        async () => { await loadLive(); render(); clearNote(); });
      return;
    }
  }
  render();
})().catch(() => showNote("Your Spaces could not be loaded."));
/* PC-fix27 item 23: create form closes on Escape / outside click
   when nothing typed (typed name is never discarded silently). */
document.addEventListener("click", e => {
  const form = $("createForm");
  if (form.hidden || form.contains(e.target) ||
      e.target.closest("#newSpaceBtn")) return;
  if (!$("createName").value.trim()) $("createCancel").click();
}, true);
document.addEventListener("keydown", e => {
  if (e.key === "Escape" && !$("createForm").hidden) $("createCancel").click();
});
