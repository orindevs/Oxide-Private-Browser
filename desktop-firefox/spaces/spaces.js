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

/* Oxide Spaces (slice 5) — each Space is a container (contextualIdentities),
   tab groups = native tabGroups where available, sleeping = tabs.discard().
   Opened outside Oxide (file:// screenshot) there are no extension APIs, so
   an honest empty state is shown — no invented tabs, groups or Spaces. */

const ICONS = {
  home: '<path d="m3 10 9-7 9 7v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2Z"/><path d="M9 22v-8h6v8"/>',
  briefcase: '<rect x="2" y="7" width="20" height="14" rx="2"/><path d="M16 7V5a2 2 0 0 0-2-2h-4a2 2 0 0 0-2 2v2"/>',
  book: '<path d="M4 19.5A2.5 2.5 0 0 1 6.5 17H20V2H6.5A2.5 2.5 0 0 0 4 4.5Z"/><path d="M4 19.5A2.5 2.5 0 0 0 6.5 22H20v-5"/>',
  lock: '<rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>',
  cart: '<circle cx="9" cy="21" r="1"/><circle cx="20" cy="21" r="1"/><path d="M1 1h4l2.7 13.4a2 2 0 0 0 2 1.6h9.7a2 2 0 0 0 2-1.6L23 6H6"/>',
  moon: '<path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8Z"/>',
  pin: '<path d="M12 17v5"/><path d="M9 3h6l1 7 3 3H5l3-3Z"/>',
  volume: '<path d="M11 5 6 9H2v6h4l5 4Z"/><path d="M15.5 8.5a5 5 0 0 1 0 7"/>',
  x: '<path d="M18 6 6 18M6 6l12 12"/>',
  chev: '<path d="m6 9 6 6 6-6"/>',
  play: '<polygon points="6 3 20 12 6 21 6 3"/>',
  globe: '<circle cx="12" cy="12" r="10"/><path d="M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"/><path d="M2 12h20"/>',
  circle: '<circle cx="12" cy="12" r="9"/>',
  ungroup: '<rect x="3" y="3" width="8" height="8" rx="2"/><rect x="13" y="13" width="8" height="8" rx="2"/><path d="M13 7h6a2 2 0 0 1 2 2v4M11 17H5a2 2 0 0 1-2-2v-4"/>'
};
const svg = n => `<svg viewBox="0 0 24 24" aria-hidden="true">${ICONS[n]}</svg>`;

/* Space colours follow the desktop rule: Personal amber, Work blue. */
const SPACE_STYLE = {
  personal: { color: "#FF6B2B", icon: "home" },
  work:     { color: "#5b9bd5", icon: "briefcase" },
  study:    { color: "#7bc47f", icon: "book" },
  private:  { color: "#9E9EA8", icon: "lock" },
  banking:  { color: "#51CD00", icon: "lock" },
  shopping: { color: "#FF4BDA", icon: "cart" }
};
const COLOR_HEX = { blue: "#37ADFF", turquoise: "#00C79A", green: "#51CD00",
  yellow: "#FFCB00", orange: "#FF9F00", red: "#FF613D", pink: "#FF4BDA",
  purple: "#AF51F5" };
const GROUP_COLORS = ["#FF6B2B", "#2dd4bf", "#5b9bd5", "#7bc47f", "#e06c5b"];

const api = (typeof browser !== "undefined" && browser.tabs) ? browser : null;
let state = { spaces: [], activeSpace: null, groups: [], tabs: [], preview: !api };
let filter = "";
const $ = id => document.getElementById(id);
const esc = s => String(s ?? "").replace(/[&<>"']/g,
  c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
/* Plain subtitle for a tab row: never an internal identifier.
   Extension pages have a UUID hostname (moz-extension://<uuid>/…)
   which used to be shown raw as the subtitle. */
const domainOf = url => {
  try {
    const u = new URL(url);
    if (u.protocol === "moz-extension:" ||
        /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
          .test(u.hostname))
      return "Extension page";
    if (u.protocol === "about:" || u.protocol === "chrome:" ||
        u.protocol === "resource:")
      return "Browser page";
    if (u.protocol === "file:") return "File on this computer";
    if (u.protocol === "data:" || u.protocol === "blob:") return "";
    return u.hostname.replace(/^www\./, "");
  } catch { return ""; }
};

/* Plain note + optional Retry button. State is only changed after
   the browser confirms success (or after a live reload), so a
   failure never leaves the page claiming something happened. */
function showNote(msg, retry) {
  let note = $("spacesNote");
  if (!note) {
    note = document.createElement("p");
    note.id = "spacesNote";
    note.className = "meta";
    note.setAttribute("role", "status");
    note.setAttribute("aria-live", "polite");
    $("spaceMeta").after(note);
  }
  note.textContent = msg;
  if (retry) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "link";
    btn.textContent = "Retry";
    btn.addEventListener("click", () => {
      Promise.resolve().then(retry).catch(() =>
        showNote("That still did not work. Please try again.", retry));
    });
    note.append(" ", btn);
  }
}
function clearNote() { const n = $("spacesNote"); if (n) n.textContent = ""; }
/* Run an async handler; never leave a rejection unhandled. */
const run = (fn, msg, retry) => Promise.resolve().then(fn)
  .catch(() => showNote(msg, retry));

/* ---------------- live data (inside Oxide) ---------------- */
async function loadLive() {
  if (!api || !api.contextualIdentities) throw new Error("unavailable");
  const [identities, tabs] = await Promise.all([
    api.contextualIdentities.query({}),
    api.tabs.query({})
  ]);
  /* Personal listed ONCE: the default profile is Personal (Android
     parity) and the engine also ships a built-in "Personal"
     container. Listing both showed Personal twice with the tab
     count split between them. Merge same-named identities into the
     first Space and map their tabs onto it, so counts are whole.
     Same rule as OxideCore.mergeSpaces in the native panel. */
  /* Build locally first; state changes only once every live read
     has succeeded, so a failed reload keeps the last true list. */
  const spaces = [{ id: "firefox-default", name: "Personal" }];
  const spaceOfStore = { "firefox-default": "firefox-default" };
  const byName = new Map([["personal", spaces[0]]]);
  const torStores = new Set(identities
    .filter((i) => /^tor$/i.test(String(i.name || "").trim()))
    .map((i) => i.cookieStoreId));
  for (const i of identities) {
    const key = String(i.name || "").trim().toLowerCase();
    if (!key || key === "tor") continue; // Tor is not a Space
    if (byName.has(key)) {
      spaceOfStore[i.cookieStoreId] = byName.get(key).id;
      continue;
    }
    const space = { id: i.cookieStoreId, name: i.name, color: i.color, icon: i.icon };
    byName.set(key, space);
    spaceOfStore[i.cookieStoreId] = space.id;
    spaces.push(space);
  }
  const current = tabs.find(t => t.active);
  const activeSpace = current
    ? (spaceOfStore[current.cookieStoreId] || current.cookieStoreId)
    : "firefox-default";
  const liveTabs = tabs
    .filter((t) => !t.incognito && !torStores.has(t.cookieStoreId) &&
      !/\.onion([/?#]|$)/i.test(t.url || ""))
    .map(t => ({
      ...t, space: spaceOfStore[t.cookieStoreId] || t.cookieStoreId }));
  let groups = [];
  if (api.tabGroups) {
    const live = await api.tabGroups.query({});
    groups = live.map((g, i) => ({ id: g.id, title: g.title || "Group",
      color: GROUP_COLORS[i % GROUP_COLORS.length], collapsed: !!g.collapsed,
      space: activeSpace }));
  }
  state.spaces = spaces;
  state.activeSpace = activeSpace;
  state.tabs = liveTabs;
  state.groups = groups;
  state.preview = false;
}

/* ---------------- actions ---------------- */
async function sleepTab(tab, opts = {}) {
  if (!tab) return false;
  if (!api) { showNote("Preview — open in Oxide to sleep tabs."); return false; }
  try {
    if (!tab.active) await api.tabs.discard(tab.id);
  } catch {
    if (!opts.quiet) showNote("Could not sleep that tab. It is still awake.",
      () => sleepTab(tab));
    return false;
  }
  tab.discarded = true; render();
  return true;
}
async function wakeTab(tab) {
  if (!tab) return false;
  if (!api) { showNote("Preview — open in Oxide to wake tabs."); return false; }
  try {
    await api.tabs.update(tab.id, { active: true });
    await api.tabs.reload(tab.id);
  } catch {
    /* Part may have worked: reload the truth instead of guessing. */
    await loadLive().then(render).catch(() => {});
    showNote("Could not wake that tab.", () => wakeTab(tab));
    return false;
  }
  tab.discarded = false;
  state.tabs.forEach(t => t.active = t.id === tab.id); render();
  return true;
}
async function closeTab(tab) {
  if (!tab) return false;
  if (!api) { showNote("Preview — open in Oxide to close tabs."); return false; }
  try {
    await api.tabs.remove(tab.id);
  } catch {
    showNote("Could not close that tab. It is still open.",
      () => closeTab(tab));
    return false;
  }
  state.tabs = state.tabs.filter(t => t.id !== tab.id); render();
  return true;
}
function sleepable(tab) {
  if (tab.active || tab.discarded || tab.incognito) return false;
  if (/\.onion([/?#]|$)/i.test(tab.url || "")) return false;
  if ($("keepPinned").classList.contains("on") && tab.pinned) return false;
  if ($("keepAudio").classList.contains("on") && tab.audible) return false;
  return true;
}

/* ---------------- render ---------------- */
const spaceTabs = () => state.tabs.filter(t => t.space === state.activeSpace);
const matches = t => !filter ||
  (t.title + " " + domainOf(t.url)).toLowerCase().includes(filter);

function tabRow(tab, opts = {}) {
  const fav = tab.favIconUrl &&
      /^(https?:|data:image\/|moz-extension:)/i.test(tab.favIconUrl) &&
      tab.favIconUrl.length <= 4096
    ? `<img src="${esc(tab.favIconUrl)}" alt="" width="18" height="18" data-fav-fallback="${esc((domainOf(tab.url)[0] || "?").toUpperCase())}">`
    : `<span class="letter">${svg("globe")}</span>`;
  const badges = [
    tab.active ? `<span class="badge now">Open now</span>` : "",
    tab.pinned ? `<span class="badge pin">${svg("pin")}Pinned</span>` : "",
    tab.audible && !tab.discarded ? `<span class="badge pin">${svg("volume")}Playing</span>` : "",
    tab.discarded && !opts.hideSleepBadge ? `<span class="badge sleep">${svg("moon")}Sleeping</span>` : ""
  ].join("");
  const action = tab.discarded
    ? `<button class="tbtn" data-wake="${tab.id}" title="Wake tab" aria-label="Wake ${esc(tab.title)}">${svg("play")}</button>`
    : (!tab.active
      ? `<button class="tbtn" data-sleep="${tab.id}" title="Sleep tab" aria-label="Sleep ${esc(tab.title)}">${svg("moon")}</button>` : "");
  return `<div class="tab${tab.active ? " current" : ""}${tab.discarded ? " sleeping" : ""}">
    <span class="fav">${fav}</span>
    <span class="tt"><span class="title">${esc(tab.title)}</span>
      ${domainOf(tab.url).toLowerCase() !== String(tab.title || "").trim().toLowerCase() ? `<span class="domain" style="display:block">${esc(domainOf(tab.url))}</span>` : ""}</span>
    ${badges}${action}
    <button class="tbtn" data-close="${tab.id}" title="Close tab" aria-label="Close ${esc(tab.title)}">${svg("x")}</button>
  </div>`;
}

function render() {
  const keepY = scrollY; // PC-fix27 item 17
  const tabs = spaceTabs();
  const sleeping = tabs.filter(t => t.discarded);
  const space = state.spaces.find(s => s.id === state.activeSpace) || state.spaces[0];

  $("spaceList").innerHTML = state.spaces.map(s => {
    const named = SPACE_STYLE[s.name.toLowerCase()];
    const st = { color: s.id === "firefox-default" ? "#FF6B2B"
        : (COLOR_HEX[s.color] || (named && named.color) || "#FF6B2B"),
      icon: (named && named.icon) || s.icon || "circle" };
    const n = state.tabs.filter(t => t.space === s.id).length;
    const z = state.tabs.filter(t => t.space === s.id && t.discarded).length;
    return `<button class="space${s.id === state.activeSpace ? " active" : ""}" data-space="${esc(s.id)}">
      <span class="sicon" style="background:${st.color}22;color:${st.color}">${svg(st.icon)}</span>
      <span><span class="sname">${esc(s.name)}</span><br>
      <span class="scount">${n} tab${n === 1 ? "" : "s"}${z ? ` · ${z} sleeping` : ""}</span></span>
      <span class="sdot" style="background:${st.color}"></span></button>`;
  }).join("");

  $("spaceTitle").textContent = space ? space.name : "Spaces";
  $("spaceMeta").innerHTML =
    `${tabs.length} tab${tabs.length === 1 ? "" : "s"} · ${sleeping.length} sleeping · own logins &amp; cookies, separate from other Spaces`;
  $("previewChip").hidden = !state.preview;

  const groups = state.groups.filter(g => g.space === state.activeSpace);
  $("groups").innerHTML = groups.length ? groups.map(g => {
    const gt = tabs.filter(t => t.groupId === g.id && matches(t));
    const gz = gt.filter(t => t.discarded).length;
    return `<div class="card group${g.collapsed ? " closed" : ""}">
      <button class="group-head" data-group="${g.id}" aria-expanded="${!g.collapsed}">
        <span class="gdot" style="background:${/^#[0-9a-f]{6}$/i.test(g.color || "") ? g.color : "#FF6B2B"}"></span>
        <span class="gname">${esc(g.title)}</span>
        <span class="gcount">${gt.length} tab${gt.length === 1 ? "" : "s"}${gz ? ` · ${gz} sleeping` : ""}</span>
        <span class="chev">${svg("chev")}</span></button>
      <div class="tablist">${gt.map(tabRow).join("") || '<p class="empty">No tabs match.</p>'}</div>
      <div class="group-actions">
        <button class="chip-btn" data-sleep-group="${g.id}">${svg("moon")}Sleep group</button>
        <button class="chip-btn" data-ungroup="${g.id}">${svg("ungroup")}Ungroup</button>
      </div></div>`;
  }).join("") : '<div class="card"><p class="empty">No tab groups yet. Group tabs to keep projects together.</p></div>';

  const open = tabs.filter(t => t.groupId === -1 || t.groupId == null).filter(matches);
  const awake = open.filter(t => !t.discarded);
  $("openHint").textContent = `${awake.length} awake`;
  $("openTabs").innerHTML = awake.map(tabRow).join("") ||
    '<p class="empty">No awake tabs outside groups.</p>';

  $("sleepingTabs").innerHTML = sleeping.filter(matches)
    .map(t => tabRow(t, { hideSleepBadge: true })).join("") ||
    '<p class="empty">No sleeping tabs. Inactive tabs will rest here.</p>';
  if (scrollY !== keepY) scrollTo(0, keepY);
}
/* ---------------- wiring ---------------- */
async function toggleGroup(g) {
  if (!g) return;
  if (!api || !api.tabGroups) {
    showNote("Preview — open in Oxide to change tab groups."); return;
  }
  const next = !g.collapsed;
  try {
    await api.tabGroups.update(g.id, { collapsed: next });
  } catch {
    showNote("Could not change that group.", () => toggleGroup(g));
    return;
  }
  g.collapsed = next; render();
}
async function sleepMany(tabs) {
  let failed = 0;
  for (const t of tabs)
    if (!(await sleepTab(t, { quiet: true }))) failed++;
  if (failed) showNote(failed === 1
    ? "One tab could not sleep. It is still awake."
    : failed + " tabs could not sleep. They are still awake.",
    () => sleepMany(tabs.filter(sleepable)));
  else clearNote();
}
async function ungroup(gid) {
  if (!api || !api.tabs.ungroup) {
    showNote("Preview — open in Oxide to change tab groups."); return;
  }
  const ids = spaceTabs().filter(t => t.groupId === gid).map(t => t.id);
  try {
    await api.tabs.ungroup(ids);
  } catch {
    await loadLive().then(render).catch(() => {});
    showNote("Could not ungroup those tabs.", () => ungroup(gid));
    return;
  }
  state.tabs.forEach(t => { if (t.groupId === gid) t.groupId = -1; });
  state.groups = state.groups.filter(g => g.id !== gid); render();
}
document.addEventListener("click", e => {
  const el = e.target.closest("[data-space],[data-group],[data-sleep],[data-wake]," +
    "[data-close],[data-sleep-group],[data-ungroup]");
  if (!el) return;
  const byId = id => state.tabs.find(t => t.id === Number(id));
  if (el.dataset.space) {
    if (state.spaces.some(s => s.id === el.dataset.space)) {
      state.activeSpace = el.dataset.space; clearNote(); render();
    }
  }
  else if (el.dataset.group)
    run(() => toggleGroup(
      state.groups.find(x => x.id === Number(el.dataset.group))),
      "Could not change that group.");
  else if (el.dataset.sleep)
    run(() => sleepTab(byId(el.dataset.sleep)), "Could not sleep that tab.");
  else if (el.dataset.wake)
    run(() => wakeTab(byId(el.dataset.wake)), "Could not wake that tab.");
  else if (el.dataset.close)
    run(() => closeTab(byId(el.dataset.close)), "Could not close that tab.");
  else if (el.dataset.sleepGroup)
    run(() => sleepMany(spaceTabs().filter(t =>
      t.groupId === Number(el.dataset.sleepGroup) && sleepable(t))),
      "Could not sleep that group.");
  else if (el.dataset.ungroup)
    run(() => ungroup(Number(el.dataset.ungroup)),
      "Could not ungroup those tabs.");
});
$("filter").addEventListener("input", e => { filter = e.target.value.trim().toLowerCase(); render(); });
$("sleepInactive").addEventListener("click", () =>
  run(() => sleepMany(spaceTabs().filter(sleepable)),
    "Could not sleep those tabs."));
$("wakeAll").addEventListener("click", () => run(async () => {
  if (!api) { showNote("Preview — open in Oxide to wake tabs."); return; }
  let failed = 0;
  for (const t of spaceTabs().filter(t => t.discarded)) {
    try {
      await api.tabs.reload(t.id);
      t.discarded = false;
    } catch { failed++; }
  }
  render();
  if (failed) showNote(failed === 1
    ? "One tab could not wake. It is still sleeping."
    : failed + " tabs could not wake. They are still sleeping.",
    () => $("wakeAll").click());
  else clearNote();
}, "Could not wake those tabs."));
async function newTab() {
  if (!api) { showNote("Preview — open in Oxide to open a tab."); return; }
  const opts = {};
  if (state.activeSpace && state.activeSpace !== "firefox-default")
    opts.cookieStoreId = state.activeSpace;
  try {
    await api.tabs.create(opts);
  } catch {
    showNote("Could not open a new tab in this Space.", newTab);
    return;
  }
  clearNote();
  try { await loadLive(); render(); }
  catch {
    showNote("Tab opened, but this list could not refresh.",
      async () => { await loadLive(); render(); clearNote(); });
  }
}
$("newTab").addEventListener("click", () =>
  run(newTab, "Could not open a new tab in this Space.", newTab));
async function createSpace(name) {
  name = String(name || "").trim().slice(0, 64);
  if (!name || /^tor$/i.test(name) ||
      state.spaces.some((s) =>
        String(s.name).toLowerCase() === name.toLowerCase())) {
    showNote("That Space name is reserved or already used.");
    return;
  }
  if (!api || !api.contextualIdentities) {
    $("previewChip").hidden = false;
    showNote("Preview — open in Oxide to create a Space.");
    return;
  }
  try {
    await api.contextualIdentities.create(
      { name, color: "orange", icon: "circle" });
  } catch {
    showNote("Could not create that Space. Nothing was created.",
      () => createSpace(name));
    return;
  }
  clearNote();
  try { await loadLive(); render(); }
  catch {
    showNote("Space created, but this list could not refresh.",
      async () => { await loadLive(); render(); clearNote(); });
  }
}
$("newSpace").addEventListener("click", () => {
  const name = prompt("Name your Space", "New Space");
  if (!name || !name.trim()) return;
  run(() => createSpace(name.trim()),
    "Could not create that Space. Nothing was created.",
    () => createSpace(name.trim()));
});
/* New group opens a picker: the user chooses which ungrouped tabs
   in this Space go in (previously the first 3 inactive tabs were
   grouped with no choice). Nothing is grouped until Create. */
function newGroup() {
  if (!api || !api.tabs.group) {
    showNote("Preview — open in Oxide to make a tab group."); return;
  }
  const candidates = spaceTabs()
    .filter(t => t.groupId === -1 || t.groupId == null);
  if (!candidates.length) {
    showNote("Every tab in this Space is already in a group. " +
      "Open another tab first, then make a group.");
    return;
  }
  document.getElementById("groupPicker")?.remove();
  const picker = document.createElement("div");
  picker.id = "groupPicker";
  picker.className = "card group";
  picker.innerHTML =
    '<div class="group-head"><span class="gname">Choose tabs ' +
    'for the new group</span></div>' +
    '<div class="tablist">' + candidates.map(t =>
      `<label class="tab"><input type="checkbox" data-group-pick="${t.id}"` +
      ` aria-label="Add ${esc(t.title)} to the group">` +
      `<span class="tt"><span class="title">${esc(t.title)}</span>` +
      `<span class="domain" style="display:block">${esc(domainOf(t.url))}</span></span></label>`
    ).join("") + "</div>" +
    '<div class="group-actions">' +
    '<input type="text" id="groupPickName" placeholder="Group name" ' +
    'aria-label="Group name" maxlength="60">' +
    '<button class="chip-btn" id="groupPickCreate" disabled>Create group</button>' +
    '<button class="chip-btn" id="groupPickCancel">Cancel</button></div>';
  $("groups").before(picker);
  const create = picker.querySelector("#groupPickCreate");
  const picked = () => [...picker.querySelectorAll("[data-group-pick]:checked")]
    .map(c => Number(c.dataset.groupPick));
  picker.addEventListener("change", () => {
    create.disabled = !picked().length;
    create.textContent = picked().length
      ? `Create group (${picked().length} tab${picked().length === 1 ? "" : "s"})`
      : "Create group";
  });
  picker.querySelector("#groupPickCancel").addEventListener("click", () => {
    picker.remove(); clearNote();
  });
  create.addEventListener("click", () =>
    run(async () => {
      const ids = picked();
      if (!ids.length) return;
      const name = picker.querySelector("#groupPickName").value.trim()
        || "New group";
      let gid;
      try {
        gid = await api.tabs.group({ tabIds: ids });
      } catch {
        showNote("Could not make that tab group. Nothing was grouped.");
        return;
      }
      let titled = true;
      if (gid != null && api.tabGroups) {
        try { await api.tabGroups.update(gid, { title: name }); }
        catch { titled = false; }
      }
      picker.remove();
      try { await loadLive(); render(); }
      catch {
        showNote("Group made, but this list could not refresh.",
          async () => { await loadLive(); render(); clearNote(); });
        return;
      }
      if (!titled) showNote("Group made, but its name could not be set.");
      else clearNote();
    }, "Could not make that tab group."));
  picker.querySelector("[data-group-pick]")?.focus();
  /* PC-fix27 item 23: picker closes on outside click / Escape. */
  const closePicker = e => {
    if (e.type === "keydown" && e.key !== "Escape") return;
    if (e.type === "click" && (picker.contains(e.target) ||
        e.target.closest("#newGroup"))) return;
    picker.remove(); clearNote();
    document.removeEventListener("click", closePicker, true);
    document.removeEventListener("keydown", closePicker, true);
  };
  document.addEventListener("click", closePicker, true);
  document.addEventListener("keydown", closePicker, true);
}
$("newGroup").addEventListener("click", () =>
  run(newGroup, "Could not make that tab group.", newGroup));
const prefStore = {
  async get() {
    if (api && api.storage) {
      try { return await api.storage.local.get(["keepPinned", "keepAudio", "sleepAfter"]); }
      catch { /* fall through */ }
    }
    try { return JSON.parse(localStorage.getItem("oxide-spaces-prefs") || "{}"); }
    catch { return {}; }
  },
  async set(patch) {
    if (api && api.storage) {
      try { await api.storage.local.set(patch); return true; }
      catch { /* fall through */ }
    }
    try {
      const cur = JSON.parse(localStorage.getItem("oxide-spaces-prefs") || "{}");
      localStorage.setItem("oxide-spaces-prefs", JSON.stringify({ ...cur, ...patch }));
      return true;
    } catch { return false; }
  },
};
function syncToggleState(id) {
  const on = $(id).classList.contains("on");
  const el = $(id + "State");
  if (el) el.textContent = (on ? "On" : "Off") +
    " · set in Settings, under Performance";
  $(id).setAttribute("aria-label",
    $(id).dataset.label + " (" + (on ? "on" : "off") +
    ", set in Settings, under Performance)");
}
async function loadPrefs() {
  const prefs = await prefStore.get();
  for (const id of ["keepPinned", "keepAudio"]) {
    if (typeof prefs[id] === "boolean") {
      $(id).classList.toggle("on", prefs[id]);
      $(id).setAttribute("aria-checked", String(prefs[id]));
    }
    syncToggleState(id);
  }
  if ([0, 15, 30, 60, 240].includes(prefs.sleepAfter))
    $("sleepAfter").value = String(prefs.sleepAfter);
}
for (const id of ["keepPinned", "keepAudio"]) {
  $(id).addEventListener("click", () => run(async () => {
    const on = !$(id).classList.contains("on");
    if (!(await prefStore.set({ [id]: on }))) {
      showNote("Could not save that choice. It has not changed.",
        () => $(id).click());
      return;
    }
    $(id).classList.toggle("on", on);
    $(id).setAttribute("aria-checked", String(on));
    syncToggleState(id);
    clearNote();
  }, "Could not save that choice. It has not changed."));
}

/* Auto-sleep is owned by Settings > Performance (native syncs the
   choice to the spaces background). No second timer here. */

(async () => {
  try { await loadPrefs(); }
  catch { showNote("Your saved choices could not be loaded."); }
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
/* PC-fix27 item 18: broken favicon -> letter. */
document.addEventListener("error", e => {
  const img = e.target.closest?.("img[data-fav-fallback]");
  if (img) img.replaceWith(Object.assign(document.createElement("span"),
    { className: "letter", textContent: img.dataset.favFallback }));
}, true);
