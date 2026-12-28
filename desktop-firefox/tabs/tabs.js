"use strict";
/* Oxide Tabs — Tab Groups (native tabGroups + tabs.group where the
   engine provides them; honest notice where it does not) and
   Sleeping/Inactive tabs (tabs.discard, lastAccessed). Favicons are
   the real tab favIconUrl; tabs without one get a letter tile from
   the real hostname. Outside the extension both panels are empty. */
const api = (typeof browser !== "undefined" && browser.tabs) ? browser : null;
const $ = id => document.getElementById(id);
const esc = s => String(s ?? "").replace(/[&<>"]/g,
  c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
const hostOf = url => { try { return new URL(url).hostname.replace(/^www\./, ""); } catch { return ""; } };
const subLabel = tab => /^moz-extension:/.test(tab.url || "") ? "Oxide page"
  : /^about:/.test(tab.url || "") ? "Browser page"
  : (hostOf(tab.url) || tab.url || "");
const LETTER_COLORS = ["#FF6B2B", "#2DD4BF", "#5B9BD5", "#7BC47F", "#E06C5B", "#A855F7", "#F5B942"];
/* Chrome-style group colours, mapped to the engine's colour names. */
const GROUP_COLORS = [
  ["orange", "#FF6B2B"], ["blue", "#5B9BD5"], ["green", "#22C55E"],
  ["purple", "#A855F7"], ["red", "#E06C5B"], ["cyan", "#2DD4BF"],
  ["yellow", "#F5B942"], ["pink", "#EC7FA5"], ["grey", "#9E9EA8"]
];
const colorHex = name => (GROUP_COLORS.find(c => c[0] === name) || GROUP_COLORS[0])[1];

const ICON = {
  moon: '<path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8Z"/>',
  play: '<polygon points="6 3 20 12 6 21 6 3"/>',
  x: '<path d="M18 6 6 18M6 6l12 12"/>',
  pin: '<path d="M12 17v5"/><path d="M9 3h6l1 7 3 3H5l3-3Z"/>',
  volume: '<path d="M11 5 6 9H2v6h4l5 4Z"/><path d="M15.5 8.5a5 5 0 0 1 0 7"/>',
  globe: '<circle cx="12" cy="12" r="10"/><path d="M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"/><path d="M2 12h20"/>',
  chev: '<path d="m6 9 6 6 6-6"/>',
  ungroup: '<rect x="3" y="3" width="8" height="8" rx="2"/><rect x="13" y="13" width="8" height="8" rx="2"/><path d="M13 7h6a2 2 0 0 1 2 2v4M11 17H5a2 2 0 0 1-2-2v-4"/>'
};
const svg = n => `<svg viewBox="0 0 24 24" aria-hidden="true">${ICON[n]}</svg>`;

let tabs = [], groups = [], filter = "", panel = "groups";
const selected = new Set();
const groupsSupported = !!(api && api.tabGroups && api.tabs.group);

function favHtml(tab) {
  const host0 = hostOf(tab.url);
  if (tab.favIconUrl && /^(https?:|data:image\/|moz-extension:)/i.test(tab.favIconUrl) &&
      tab.favIconUrl.length <= 4096)
    return `<span class="fav"><img src="${esc(tab.favIconUrl)}" alt="" width="18" height="18" data-fav-fallback="${esc((host0[0] || "?").toUpperCase())}"></span>`;
  const host = hostOf(tab.url);
  if (!host) return `<span class="fav" style="color:#686873">${svg("globe")}</span>`;
  let h = 0; for (const ch of host) h = (h * 31 + ch.charCodeAt(0)) >>> 0;
  return `<span class="fav"><span class="letter" style="color:${LETTER_COLORS[h % LETTER_COLORS.length]}">${esc(host[0].toUpperCase())}</span></span>`;
}
const matches = t => !filter ||
  `${t.title || ""} ${hostOf(t.url)}`.toLowerCase().includes(filter);
function inactiveFor(tab) {
  const mins = Math.max(0, Math.round((Date.now() - (tab.lastAccessed || Date.now())) / 60000));
  if (mins < 1) return "just now";
  if (mins < 60) return `${mins} min`;
  const hrs = Math.floor(mins / 60);
  return hrs < 24 ? `${hrs} hr ${mins % 60} min` : `${Math.floor(hrs / 24)} days`;
}
function tabRow(tab, opts = {}) {
  const badges = [
    tab.active ? '<span class="badge unread">Open now</span>' : "",
    tab.pinned ? `<span class="badge">${svg("pin")} Pinned</span>` : "",
    tab.audible && !tab.discarded ? `<span class="badge">${svg("volume")} Playing</span>` : "",
    tab.discarded ? `<span class="badge">${svg("moon")} Sleeping</span>` : ""
  ].join("");
  const check = opts.checkbox
    ? `<input type="checkbox" class="check" data-select="${tab.id}" ${selected.has(tab.id) ? "checked" : ""} aria-label="Select ${esc(tab.title || tab.url)}">` : "";
  const sleepBtn = tab.discarded
    ? `<button class="icon-btn" data-wake="${tab.id}" title="Wake tab" aria-label="Wake ${esc(tab.title || "")}">${svg("play")}</button>`
    : (!tab.active
      ? `<button class="icon-btn" data-sleep="${tab.id}" title="Sleep tab" aria-label="Sleep ${esc(tab.title || "")}">${svg("moon")}</button>` : "");
  return `<div class="row${tab.discarded ? " sleeping" : ""}">${check}${favHtml(tab)}
    <div class="meta"><div class="title" title="${esc(tab.title || tab.url)}">${esc(tab.title || tab.url)}</div>
    ${subLabel(tab) && subLabel(tab).toLowerCase() !== String(tab.title || "").trim().toLowerCase() ? `<div class="sub">${esc(subLabel(tab))}</div>` : ""}</div>
    ${opts.inactive ? `<span class="when">inactive ${inactiveFor(tab)}</span>` : ""}
    ${badges}${sleepBtn}
    <button class="icon-btn danger" data-close="${tab.id}" title="Close tab" aria-label="Close ${esc(tab.title || "")}">${svg("x")}</button>
  </div>`;
}

async function load() {
  tabs = []; groups = [];
  if (api) {
    const win = await api.windows.getCurrent().catch(() => null);
    tabs = await api.tabs.query(win ? { windowId: win.id } : {}).catch(() => []);
    if (api.tabGroups)
      groups = await api.tabGroups.query(win ? { windowId: win.id } : {}).catch(() => []);
  }
  render();
}

function render() {
  const keepY = scrollY; // PC-fix27 item 17: re-render must not jump
  const sleeping = tabs.filter(t => t.discarded);
  const inactive = tabs.filter(t => !t.active && !t.discarded)
    .sort((a, b) => (a.lastAccessed || 0) - (b.lastAccessed || 0));
  $("count-groups").textContent = groups.length || "";
  $("count-sleeping").textContent = sleeping.length || "";
  $("groups-meta").textContent = tabs.length
    ? `${tabs.length} tab${tabs.length === 1 ? "" : "s"} open · ${groups.length} group${groups.length === 1 ? "" : "s"} · ${sleeping.length} sleeping`
    : "Groups keep related tabs together under one name and colour";
  $("sleep-meta").textContent = tabs.length
    ? `${inactive.length} inactive · ${sleeping.length} sleeping · sleeping tabs use no memory until opened`
    : "Sleeping tabs use no memory until opened";
  const hint = $("groups-hint");
  if (api && !groupsSupported) {
    hint.textContent = "Tab groups are not available in this engine build yet — your tabs are still listed below and can be put to sleep.";
    hint.hidden = false;
  } else hint.hidden = true;

  $("group-list").innerHTML = groups.map(g => {
    const gt = tabs.filter(t => t.groupId === g.id && matches(t));
    const gz = gt.filter(t => t.discarded).length;
    const hex = colorHex(g.color);
    return `<div class="card group-card${g.collapsed ? " collapsed" : ""}">
      <div class="group-bar">
        <span class="group-pill" style="background:${hex}"><span class="gdot"></span>${esc(g.title || "Group")}</span>
        <span class="group-count">${gt.length} tab${gt.length === 1 ? "" : "s"}${gz ? ` · ${gz} sleeping` : ""}</span>
        <span class="spacer"></span>
        <span class="swatches">${GROUP_COLORS.map(([name, c]) =>
          `<button class="swatch${g.color === name ? " current" : ""}" style="background:${c}" data-group-color="${g.id}:${name}" title="${name}" aria-label="Colour group ${name}"></button>`).join("")}</span>
        <button class="chip-btn" data-group-rename="${g.id}">Rename</button>
        <button class="chip-btn" data-group-sleep="${g.id}">${svg("moon")}Sleep group</button>
        <button class="chip-btn" data-group-ungroup="${g.id}">${svg("ungroup")}Ungroup</button>
        <button class="icon-btn" data-group-collapse="${g.id}" title="${g.collapsed ? "Expand" : "Collapse"} group" aria-label="${g.collapsed ? "Expand" : "Collapse"} group">${svg("chev")}</button>
      </div>
      <div class="rows">${gt.map(t => tabRow(t)).join("") || '<div class="row"><div class="meta"><div class="sub">No tabs match.</div></div></div>'}</div>
    </div>`;
  }).join("");

  const ungrouped = tabs.filter(t =>
    (t.groupId === -1 || t.groupId == null) && matches(t));
  $("ungrouped-head").hidden = !ungrouped.length;
  $("ungrouped-list").innerHTML = ungrouped.length
    ? `<div class="rows">${ungrouped.map(t => tabRow(t, { checkbox: groupsSupported })).join("")}</div>` : "";
  $("groups-empty").hidden = tabs.length > 1 || groups.length > 0;
  $("new-group").disabled = !groupsSupported || selected.size === 0;
  $("new-group").textContent = selected.size
    ? `New group from ${selected.size} selected` : "New group from selected";

  $("inactive-list").innerHTML = inactive.filter(matches).length
    ? `<div class="rows">${inactive.filter(matches).map(t => tabRow(t, { inactive: true })).join("")}</div>`
    : '<div class="card"><div class="row"><div class="meta"><div class="sub">No inactive tabs — every open tab is in use or already sleeping.</div></div></div></div>';
  $("sleeping-list").innerHTML = sleeping.filter(matches).length
    ? `<div class="rows">${sleeping.filter(matches).map(t => tabRow(t)).join("")}</div>`
    : '<div class="card"><div class="row"><div class="meta"><div class="sub">No sleeping tabs yet. Sleep inactive tabs to free memory without closing them.</div></div></div></div>';
  if (scrollY !== keepY) scrollTo(0, keepY);
}
/* ---------------- Sleep settings ---------------- */
async function loadSettings() {
  const s = api
    ? (await api.storage.local.get("sleepSettings")).sleepSettings || {} : {};
  $("sleep-after").value = String(s.afterMinutes || 0);
  $("keep-pinned").checked = s.keepPinned !== false;
  $("keep-audible").checked = s.keepAudible !== false;
}
async function saveSettings() {
  if (!api) return;
  await api.storage.local.set({ sleepSettings: {
    afterMinutes: Number($("sleep-after").value),
    keepPinned: $("keep-pinned").checked,
    keepAudible: $("keep-audible").checked
  }});
}
["sleep-after", "keep-pinned", "keep-audible"].forEach(id =>
  $(id).addEventListener("change", saveSettings));

/* ---------------- Actions ---------------- */
const byId = id => tabs.find(t => t.id === Number(id));
async function sleepTab(tab) {
  if (api && tab && !tab.active) await api.tabs.discard(tab.id).catch(() => {});
  load();
}
document.addEventListener("change", e => {
  const box = e.target.closest("[data-select]");
  if (!box) return;
  const id = Number(box.dataset.select);
  box.checked ? selected.add(id) : selected.delete(id);
  $("new-group").disabled = !groupsSupported || selected.size === 0;
  $("new-group").textContent = selected.size
    ? `New group from ${selected.size} selected` : "New group from selected";
});
document.addEventListener("click", async e => {
  const el = e.target.closest("[data-sleep],[data-wake],[data-close],[data-group-collapse],[data-group-rename],[data-group-sleep],[data-group-ungroup],[data-group-color]");
  if (!el || !api) return;
  const d = el.dataset;
  if (d.sleep) sleepTab(byId(d.sleep));
  else if (d.wake) {
    await api.tabs.update(Number(d.wake), { active: true }).catch(() => {});
    await api.tabs.reload(Number(d.wake)).catch(() => {});
    load();
  } else if (d.close) {
    selected.delete(Number(d.close));
    await api.tabs.remove(Number(d.close)).catch(() => {});
    load();
  } else if (d.groupCollapse && api.tabGroups) {
    const g = groups.find(x => x.id === Number(d.groupCollapse));
    if (g) await api.tabGroups.update(g.id, { collapsed: !g.collapsed }).catch(() => {});
    load();
  } else if (d.groupRename && api.tabGroups) {
    const g = groups.find(x => x.id === Number(d.groupRename));
    const name = prompt("Group name", g ? g.title : "");
    if (name !== null) await api.tabGroups.update(g.id, { title: name }).catch(() => {});
    load();
  } else if (d.groupColor && api.tabGroups) {
    const [gid, color] = d.groupColor.split(":");
    await api.tabGroups.update(Number(gid), { color }).catch(() => {});
    load();
  } else if (d.groupSleep) {
    for (const t of tabs.filter(t => t.groupId === Number(d.groupSleep) && !t.active && !t.discarded))
      await api.tabs.discard(t.id).catch(() => {});
    load();
  } else if (d.groupUngroup && api.tabs.ungroup) {
    const ids = tabs.filter(t => t.groupId === Number(d.groupUngroup)).map(t => t.id);
    if (ids.length) await api.tabs.ungroup(ids).catch(() => {});
    load();
  }
});
$("new-group").addEventListener("click", async () => {
  if (!groupsSupported || !selected.size) return;
  const name = prompt("Group name", "Group");
  if (name === null) return;
  try {
    const gid = await api.tabs.group({ tabIds: [...selected] });
    await api.tabGroups.update(gid, { title: name || "Group", color: "orange" });
  } catch (err) {
    const hint = $("groups-hint");
    hint.textContent = `Could not create the group: ${err.message}`;
    hint.hidden = false;
    window.OxideState?.announce(hint.textContent, true);
  }
  selected.clear();
  load();
});
$("sleep-all").addEventListener("click", async () => {
  if (!api) return;
  for (const t of tabs) {
    if (t.active || t.discarded) continue;
    if ($("keep-pinned").checked && t.pinned) continue;
    if ($("keep-audible").checked && t.audible) continue;
    await api.tabs.discard(t.id).catch(() => {});
  }
  load();
});
$("wake-all").addEventListener("click", async () => {
  if (!api) return;
  for (const t of tabs.filter(t => t.discarded))
    await api.tabs.reload(t.id).catch(() => {});
  load();
});

/* ---------------- Panel switching / search ---------------- */
const TITLES = { groups: "Tab Groups", sleeping: "Sleeping & Inactive" };
function showPanel(name) {
  panel = name;
  document.querySelectorAll(".nav").forEach(b =>
    b.classList.toggle("active", b.dataset.panel === name));
  document.querySelectorAll(".panel").forEach(p =>
    p.classList.toggle("active", p.id === `panel-${name}`));
  $("page-title").textContent = TITLES[name];
  document.title = `${TITLES[name]} — Oxide`;
  history.replaceState(null, "", `#${name}`);
}
document.querySelectorAll(".nav").forEach(b =>
  b.addEventListener("click", () => showPanel(b.dataset.panel)));
$("filter").addEventListener("input", e => {
  filter = e.target.value.trim().toLowerCase();
  render();
});
if (api) {
  api.tabs.onUpdated.addListener(load);
  api.tabs.onRemoved.addListener(load);
  api.tabs.onCreated.addListener(load);
  api.tabs.onActivated.addListener(load);
  if (api.tabGroups) {
    api.tabGroups.onCreated?.addListener(load);
    api.tabGroups.onUpdated?.addListener(load);
    api.tabGroups.onRemoved?.addListener(load);
  }
}
OxideState.busy(document.querySelector("main"), (async () => {
  await loadSettings();
  await load();
  const start = location.hash.replace("#", "");
  showPanel(TITLES[start] ? start : "groups");
})(), "Loading tabs");
/* PC-fix27 item 18: broken real favicon -> letter tile, never a broken img. */
document.addEventListener("error", e => {
  const img = e.target.closest?.("img[data-fav-fallback]");
  if (img) img.replaceWith(Object.assign(document.createElement("span"),
    { className: "letter", textContent: img.dataset.favFallback }));
}, true);
