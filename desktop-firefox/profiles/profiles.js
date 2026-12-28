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

/* Oxide Profiles: Personal/Work + containers via browser.contextualIdentities
   (real cookie-store isolation), site assignment, and split view by tiling
   two real windows (browser.windows) — sites are never framed. */
const api = typeof browser !== "undefined" ? browser : null;
const $ = (s) => document.querySelector(s);
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) =>
  ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const store = {
  async get(key, fallback) {
    if (api?.storage?.local) {
      const r = await api.storage.local.get(key);
      return r[key] ?? fallback;
    }
    try { return JSON.parse(localStorage.getItem("oxide-profiles:" + key)) ?? fallback; }
    catch { return fallback; }
  },
  async set(key, value) {
    if (api?.storage?.local) return api.storage.local.set({ [key]: value });
    localStorage.setItem("oxide-profiles:" + key, JSON.stringify(value));
  },
};
const COLOR_HEX = { blue: "#37ADFF", turquoise: "#00C79A", green: "#51CD00",
  yellow: "#FFCB00", orange: "#FF6B2B", red: "#FF613D", pink: "#FF4BDA",
  purple: "#A855F7", toolbar: "#9E9EA8" };
/* Chrome customize-profile grammar (finding 18): split two-tone
   circles, selected ring + check badge, hover name tooltip, and
   live recolour of this card before anything is created. Native
   tab-strip/toolbar recolour is native chrome's job (no theme
   permission in this slice). */
const CREATE_COLORS = ["orange", "blue", "turquoise", "green", "pink", "purple", "red", "yellow"];
const COLOR_TINT = { orange: "#FFC59E", blue: "#BFE6FF", turquoise: "#A7EBD9",
  green: "#CDEFA8", pink: "#FFC4F2", purple: "#E3C6FC", red: "#FFC9B8",
  yellow: "#FFECA8" };
const COLOR_NAME = { orange: "Ember", blue: "Blue", turquoise: "Turquoise",
  green: "Green", pink: "Pink", purple: "Purple", red: "Red", yellow: "Yellow" };
let newColor = "orange";
function paintNewContainer() {
  const card = $("#newContainerCard");
  if (!card) return;
  card.style.setProperty("--pick", COLOR_HEX[newColor]);
  card.style.setProperty("--pick-tint", COLOR_TINT[newColor]);
  $("#newPreviewName").textContent = $("#newName").value.trim() || "New profile";
  $("#newPreviewColour").textContent = COLOR_NAME[newColor];
}
function drawNewColorSwatches() {
  $("#newColorSwatches").innerHTML = CREATE_COLORS.map((c) =>
    `<button type="button" class="swatch${c === newColor ? " on" : ""}"
      data-color="${c}" role="radio" aria-checked="${c === newColor}"
      aria-label="${COLOR_NAME[c]}" data-tip="${COLOR_NAME[c]}"
      style="background:linear-gradient(135deg,${COLOR_TINT[c]} 0 50%,${COLOR_HEX[c]} 50% 100%);color:${COLOR_HEX[c]}">${c === newColor ? '<span class="swatch-check" aria-hidden="true"><svg viewBox="0 0 24 24"><path d="M20 6 9 17l-5-5"/></svg></span>' : ""}</button>`).join("");
  paintNewContainer();
}
/* Plain status + optional Retry button. State is only changed
   after the browser confirms success (or after a live reload), so
   a failure never leaves the page claiming something happened. */
function status(id, msg, retry) {
  const el = $(id);
  if (!el) return;
  el.textContent = msg;
  if (retry) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "btn sm";
    btn.textContent = "Retry";
    btn.addEventListener("click", () => {
      Promise.resolve().then(retry).catch(() =>
        status(id, "That still did not work. Please try again.", retry));
    });
    el.append(" ", btn);
  }
}
/* Run an async handler; never leave a rejection unhandled. */
const run = (fn, id, msg, retry) => Promise.resolve().then(fn)
  .catch(() => status(id, msg, retry));

let containers = [];
let allTabs = [];

async function loadContainers() {
  if (!api?.contextualIdentities) {
    $("#containerList").innerHTML =
      `<div class="empty">Separate logins and cookies are not available here. Open this page in Oxide to use Personal, Work and your other containers.</div>`;
    $("#personalMeta").textContent = "Not available here";
    $("#workMeta").textContent = "Not available here";
    return;
  }
  /* Build locally first; shared state changes only once every live
     read has succeeded, so a failed reload keeps the last true list. */
  const live = await api.contextualIdentities.query({});
  // Oxide identity: Personal is ember/home, Work is blue/briefcase (Android
  // parity). Align the built-in containers' colour/icon to match.
  for (const [name, color, icon] of [["Personal", "orange", "circle"],
                                     ["Work", "blue", "briefcase"]]) {
    const c = live.find((x) => x.name.toLowerCase() === name.toLowerCase());
    if (c && (c.color !== color || c.icon !== icon)) {
      try {
        const updated = await api.contextualIdentities.update(
          c.cookieStoreId, { name: c.name, color, icon });
        live[live.indexOf(c)] = updated;
      } catch { /* keep the container as-is */ }
    }
  }
  const liveTabs = api?.tabs ? await api.tabs.query({}) : [];
  containers = live;
  allTabs = liveTabs;
  const countFor = (id) => allTabs.filter((t) => t.cookieStoreId === id).length;

  for (const [name, metaId] of [["Personal", "#personalMeta"], ["Work", "#workMeta"]]) {
    const c = containers.find((x) => x.name.toLowerCase() === name.toLowerCase());
    $(metaId).textContent = c
      ? `${countFor(c.cookieStoreId)} open tab${countFor(c.cookieStoreId) === 1 ? "" : "s"} · own logins & cookies`
      : "Not set up yet — the button below creates it";
  }
  $("#containerList").innerHTML = containers.length ? containers.map((c) => `
    <div class="list-row">
      <span class="dot" style="background:${COLOR_HEX[c.color] || (/^#[0-9a-f]{6}$/i.test(c.colorCode || "") ? c.colorCode : "#9E9EA8")}"></span>
      <span class="grow"><strong>${esc(c.name)}</strong>
        <span class="muted"> — ${countFor(c.cookieStoreId)} open tab${countFor(c.cookieStoreId) === 1 ? "" : "s"}</span></span>
      <button class="btn sm" data-open="${esc(c.cookieStoreId)}">New tab</button>
      ${/^tor$/i.test(c.name) ? "" :
        `<button class="btn sm danger" data-delete="${esc(c.cookieStoreId)}" data-name="${esc(c.name)}">Delete</button>`}
    </div>`).join("")
    : `<div class="empty">No containers yet. Create Personal or Work above, or make your own below.</div>`;
  document.querySelectorAll("[data-open]").forEach((b) =>
    b.addEventListener("click", () => run(
      () => openInContainer(b.dataset.open), "#containersStatus",
      "Could not open a tab in that container.",
      () => openInContainer(b.dataset.open))));
  document.querySelectorAll("[data-delete]").forEach((b) =>
    b.addEventListener("click", () => {
      if (!confirm(`Delete the ${b.dataset.name} container? Its tabs close and its cookies and logins are removed.`)) return;
      const remove = async () => {
        try {
          await api.contextualIdentities.remove(b.dataset.delete);
        } catch {
          status("#containersStatus",
            `Could not delete the ${b.dataset.name} container. Nothing was removed.`,
            remove);
          return;
        }
        try {
          await loadContainers();
          await renderAssignments();
        } catch {
          status("#containersStatus",
            `${b.dataset.name} container deleted, but this list could not refresh.`,
            async () => { await loadContainers(); await renderAssignments(); });
          return;
        }
        status("#containersStatus", `${b.dataset.name} container deleted.`);
      };
      run(remove, "#containersStatus",
        `Could not delete the ${b.dataset.name} container.`, remove);
    }));
  $("#assignContainer").innerHTML = containers.map((c) =>
    `<option value="${esc(c.cookieStoreId)}">${esc(c.name)}</option>`).join("");
}
let refreshFailedAfterCreate = false;
async function ensureContainer(name, color, icon) {
  refreshFailedAfterCreate = false;
  let c = containers.find((x) => x.name.toLowerCase() === name.toLowerCase());
  if (!c && api?.contextualIdentities) {
    /* Throws on failure: caller shows note + Retry, and no local
       state has been touched. */
    c = await api.contextualIdentities.create({ name, color, icon });
    try { await loadContainers(); }
    catch { refreshFailedAfterCreate = true; }
  }
  return c;
}
async function openInContainer(cookieStoreId) {
  if (!api?.tabs) throw new Error("unavailable");
  await api.tabs.create({ cookieStoreId, url: "about:blank" });
  const c = containers.find((x) => x.cookieStoreId === cookieStoreId);
  status("#containersStatus", c
    ? `${c.name} tab opened — its logins stay in ${c.name}.`
    : "Tab opened in that container.");
}
async function openNamed(name, color, icon) {
  const retry = () => openNamed(name, color, icon);
  let c;
  try {
    c = await ensureContainer(name, color, icon);
  } catch {
    status("#containersStatus",
      `Could not create the ${name} container. Nothing was created.`, retry);
    return;
  }
  if (!c) {
    status("#containersStatus",
      "Separate logins and cookies are not available here. Open this page in Oxide.");
    return;
  }
  try {
    await openInContainer(c.cookieStoreId);
  } catch {
    /* Container exists now; Retry reuses it instead of recreating. */
    status("#containersStatus", `Could not open a ${name} tab.`, retry);
    return;
  }
  if (refreshFailedAfterCreate)
    status("#containersStatus",
      `${name} tab opened, but this list could not refresh.`,
      async () => { await loadContainers(); await renderAssignments(); });
}
$("#openPersonal").addEventListener("click", () => run(
  () => openNamed("Personal", "orange", "circle"), "#containersStatus",
  "Could not open a Personal tab.",
  () => openNamed("Personal", "orange", "circle")));
$("#openWork").addEventListener("click", () => run(
  () => openNamed("Work", "blue", "briefcase"), "#containersStatus",
  "Could not open a Work tab.",
  () => openNamed("Work", "blue", "briefcase")));
async function createContainer(name, color, icon) {
  const retry = () => createContainer(name, color, icon);
  name = String(name || "").trim().slice(0, 64);
  if (!name || /^tor$/i.test(name) ||
      containers.some((c) =>
        String(c.name).toLowerCase() === name.toLowerCase())) {
    status("#containersStatus",
      "That container name is reserved or already used.");
    return;
  }
  if (!api?.contextualIdentities) {
    status("#containersStatus",
      "Separate logins and cookies are not available here. Open this page in Oxide.");
    return;
  }
  try {
    await api.contextualIdentities.create({ name, color, icon });
  } catch {
    /* Name stays in the box; nothing was created. */
    status("#containersStatus",
      "Could not create that container. Nothing was created.", retry);
    return;
  }
  $("#newName").value = "";
  paintNewContainer();
  try {
    await loadContainers();
  } catch {
    status("#containersStatus",
      `${name} container created, but this list could not refresh.`,
      async () => { await loadContainers(); await renderAssignments(); });
    return;
  }
  status("#containersStatus", `${name} container created.`);
}
$("#newColorSwatches").addEventListener("click", (e) => {
  const b = e.target.closest("[data-color]");
  if (b) { newColor = b.dataset.color; drawNewColorSwatches(); }
});
$("#newName").addEventListener("input", paintNewContainer);
drawNewColorSwatches();
$("#createBtn").addEventListener("click", () => {
  const name = $("#newName").value.trim();
  if (!name) { status("#containersStatus", "Give the container a name first."); return; }
  const color = newColor, icon = $("#newIcon").value;
  run(() => createContainer(name, color, icon), "#containersStatus",
    "Could not create that container. Nothing was created.",
    () => createContainer(name, color, icon));
});

/* ---- site assignment ---- */
async function renderAssignments() {
  /* Read everything before touching the page. */
  const map = await store.get("siteContainers", {});
  const autoOpen = !!(await store.get("autoOpenAssigned", false));
  const rows = Object.entries(map);
  const nameOf = (id) => containers.find((c) => c.cookieStoreId === id)?.name || "a deleted container";
  $("#assignList").innerHTML = rows.length ? rows.map(([site, id]) => `
    <div class="list-row"><span class="grow"><strong>${esc(site)}</strong>
    <span class="muted"> → ${esc(nameOf(id))}</span></span>
    <button class="btn sm" data-unassign="${esc(site)}">Remove</button></div>`).join("") : "";
  document.querySelectorAll("[data-unassign]").forEach((b) =>
    b.addEventListener("click", () => {
      const site = b.dataset.unassign;
      const remove = async () => {
        try {
          const m = await store.get("siteContainers", {});
          delete m[site];
          await store.set("siteContainers", m);
        } catch {
          status("#containersStatus",
            "Could not remove that assignment. It is still saved.", remove);
          return;
        }
        try { await renderAssignments(); }
        catch {
          status("#containersStatus",
            "Assignment removed, but this list could not refresh.",
            renderAssignments);
          return;
        }
        status("#containersStatus", `${site} assignment removed.`);
      };
      run(remove, "#containersStatus",
        "Could not remove that assignment.", remove);
    }));
  $("#autoOpen").checked = autoOpen;
}
async function assignSite(site, containerId) {
  const retry = () => assignSite(site, containerId);
  if (!containerId) {
    status("#containersStatus", "Create a container first, then assign the site.");
    return;
  }
  try {
    const m = await store.get("siteContainers", {});
    m[site] = containerId;
    await store.set("siteContainers", m);
  } catch {
    status("#containersStatus",
      "Could not assign that site. Nothing was saved.", retry);
    return;
  }
  $("#assignSite").value = "";
  try { await renderAssignments(); }
  catch {
    status("#containersStatus",
      `${site} is assigned, but this list could not refresh.`,
      renderAssignments);
    return;
  }
  status("#containersStatus", `${site} is assigned. Turn on auto-open to make it automatic.`);
}
$("#assignBtn").addEventListener("click", () => {
  const site = $("#assignSite").value.trim().toLowerCase()
    .replace(/^https?:\/\//, "").replace(/\/.*$/, "").replace(/^www\./, "")
    .replace(/:\d+$/, "").replace(/\.$/, "");
  const SUFFIXES = ["github.io", "gitlab.io", "pages.dev", "workers.dev",
    "vercel.app", "netlify.app", "herokuapp.com", "appspot.com",
    "firebaseapp.com", "web.app", "blogspot.com", "wordpress.com",
    "co.uk", "org.uk", "com.au", "co.nz", "com.br", "co.jp"];
  if (!site || !site.includes(".") ||
      !/^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/.test(site) ||
      SUFFIXES.includes(site)) {
    status("#containersStatus",
      "Enter a site like example.com (not a shared hosting suffix).");
    return;
  }
  const containerId = $("#assignContainer").value;
  run(() => assignSite(site, containerId), "#containersStatus",
    "Could not assign that site. Nothing was saved.",
    () => assignSite(site, containerId));
});
$("#autoOpen").addEventListener("change", (e) => {
  const wanted = e.target.checked;
  const save = async () => {
    try {
      await store.set("autoOpenAssigned", wanted);
    } catch {
      /* The switch already flipped in the page: put it back so it
         never claims a choice that was not saved. */
      e.target.checked = !wanted;
      status("#containersStatus",
        "Could not save that choice. It has not changed.",
        () => { e.target.checked = wanted; return save(); });
      return;
    }
    status("#containersStatus", wanted
      ? "Assigned sites will reopen in their container."
      : "Auto-open off. Assignments are kept, just not enforced.");
  };
  run(save, "#containersStatus", "Could not save that choice.");
});

/* ---- split view ---- */
let layout = "side";
async function loadSplitTabs() {
  if (!api?.tabs) return;
  const liveTabs = await api.tabs.query({});
  allTabs = liveTabs;
  let torStore = null;
  try {
    const ids = api?.contextualIdentities
      ? await api.contextualIdentities.query({}) : [];
    const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
    torStore = tor && tor.cookieStoreId;
  } catch {}
  const isTorTab = (t) => t.incognito ||
    (torStore && t.cookieStoreId === torStore) ||
    /^https?:\/\/[^/]*\.onion(?::\d+)?(?:[/?#]|$)/i
      .test(t.url || "");
  const usable = allTabs.filter((t) => !isTorTab(t) &&
    (!(t.url || "").startsWith("moz-extension://") ||
    (t.url || "").includes(location.hostname)));
  const opts = (sel) => usable.map((t) =>
    `<option value="${t.id}" ${t.id === sel ? "selected" : ""}>${esc(t.title || t.url)}</option>`).join("");
  const web = usable.filter((t) => /^https?:/.test(t.url || ""));
  /* Keep the user's chosen tabs across a live reload. */
  const prevLeft = Number($("#leftTab").value);
  const prevRight = Number($("#rightTab").value);
  const left = usable.some((t) => t.id === prevLeft)
    ? prevLeft : (web[0] || usable[0])?.id;
  const right = usable.some((t) => t.id === prevRight && t.id !== left)
    ? prevRight : (web.find((t) => t.id !== left) ||
      usable.find((t) => t.id !== left))?.id;
  $("#leftTab").innerHTML = opts(left);
  $("#rightTab").innerHTML = opts(right);
  if (usable.length < 2)
    $("#splitDesc").textContent = "Open at least two tabs, then come back to arrange them.";
  renderPreview();
}
function tabById(id) { return allTabs.find((t) => t.id === Number(id)); }
function renderPreview() {
  const ratio = Number($("#ratio").value);
  $("#ratioLabel").textContent = `${ratio} / ${100 - ratio}`;
  const preview = $("#splitPreview");
  preview.classList.toggle("stacked", layout === "stacked");
  for (const [paneId, selId, side] of [["#paneLeft", "#leftTab", "Left"], ["#paneRight", "#rightTab", "Right"]]) {
    const pane = $(paneId);
    const t = tabById($(selId).value);
    pane.querySelector(".side").textContent =
      (layout === "stacked" ? (side === "Left" ? "Top" : "Bottom") : side) + " window";
    pane.querySelector(".t").textContent = t ? (t.title || t.url) : "No tab chosen";
    pane.querySelector(".u").textContent = t ? t.url : "";
    const share = side === "Left" ? ratio : 100 - ratio;
    pane.style.flex = `${share} 1 0`;
  }
}
$("#leftTab").addEventListener("change", renderPreview);
$("#rightTab").addEventListener("change", renderPreview);
$("#ratio").addEventListener("input", renderPreview);
$("#swapBtn").addEventListener("click", () => {
  const l = $("#leftTab").value;
  $("#leftTab").value = $("#rightTab").value;
  $("#rightTab").value = l;
  renderPreview();
});
$("#layoutSeg").addEventListener("click", (e) => {
  const b = e.target.closest("[data-layout]"); if (!b) return;
  layout = b.dataset.layout;
  document.querySelectorAll("#layoutSeg button").forEach((x) =>
    x.classList.toggle("on", x === b));
  renderPreview();
});
async function arrangeSplit() {
  if (!api?.windows) {
    status("#splitStatus", "Split view is not available here. Open this page in Oxide.");
    return;
  }
  const left = tabById($("#leftTab").value);
  const right = tabById($("#rightTab").value);
  if (!left || !right || left.id === right.id) {
    status("#splitStatus", "Choose two different tabs first."); return;
  }
  const ratio = Number($("#ratio").value) / 100;
  const W = screen.availWidth, H = screen.availHeight;
  const x0 = screen.availLeft || 0, y0 = screen.availTop || 0;
  const a = layout === "side"
    ? { left: x0, top: y0, width: Math.round(W * ratio), height: H }
    : { left: x0, top: y0, width: W, height: Math.round(H * ratio) };
  const b = layout === "side"
    ? { left: x0 + a.width, top: y0, width: W - a.width, height: H }
    : { left: x0, top: y0 + a.height, width: W, height: H - a.height };
  try {
    // Right tab gets its own window (unless it already has one to itself).
    let rightWindowId = right.windowId;
    if (right.windowId === left.windowId) {
      const win = await api.windows.create({ tabId: right.id, focused: false });
      rightWindowId = win.id;
    }
    await api.windows.update(left.windowId, { ...a, state: "normal", focused: true });
    await api.windows.update(rightWindowId, { ...b, state: "normal", focused: false });
    await store.set("splitPair", { leftTab: left.id, rightTab: right.id, leftWindow: left.windowId });
  } catch {
    /* Part may have worked: reload the truth, then offer Retry
       from the fresh tab/window list. */
    await loadSplitTabs().catch(() => {});
    status("#splitStatus",
      "Could not arrange split view. Your tabs are still open.",
      arrangeSplit);
    return;
  }
  status("#splitStatus", "Split view arranged. Both tabs are live in their own windows.");
  await loadSplitTabs().catch(() =>
    status("#splitStatus",
      "Split view arranged, but this list could not refresh.",
      loadSplitTabs));
}
$("#arrangeBtn").addEventListener("click", () => run(arrangeSplit,
  "#splitStatus", "Could not arrange split view.", arrangeSplit));
async function restoreSplit() {
  if (!api?.tabs) {
    status("#splitStatus", "Split view is not available here. Open this page in Oxide.");
    return;
  }
  const right = tabById($("#rightTab").value);
  const left = tabById($("#leftTab").value);
  if (!right || !left || right.windowId === left.windowId) {
    status("#splitStatus", "Those tabs are already in the same window."); return;
  }
  try {
    await api.tabs.move(right.id, { windowId: left.windowId, index: -1 });
    await api.tabs.update(right.id, { active: true });
  } catch {
    await loadSplitTabs().catch(() => {});
    status("#splitStatus",
      "Could not bring those tabs back together. They are still open.",
      restoreSplit);
    return;
  }
  try { await loadSplitTabs(); }
  catch {
    status("#splitStatus",
      "Tabs are back together, but this list could not refresh.",
      loadSplitTabs);
    return;
  }
  status("#splitStatus", "Tabs are back together in one window.");
}
$("#restoreBtn").addEventListener("click", () => run(restoreSplit,
  "#splitStatus", "Could not bring those tabs back together.", restoreSplit));

/* ---- routing ---- */
function route() {
  const name = (location.hash || "#containers").slice(1);
  const show = name === "split" ? "split" : "containers";
  document.querySelectorAll("[data-screen]").forEach((s) =>
    s.hidden = s.dataset.screen !== show);
  document.querySelectorAll("[data-route]").forEach((a) =>
    a.classList.toggle("on", a.dataset.route === show));
  document.title = show === "split" ? "Split view — Oxide" : "Profiles — Oxide";
  if (show === "split") run(loadSplitTabs, "#splitStatus",
    "Your tabs could not be loaded.", loadSplitTabs);
}
window.addEventListener("hashchange", route);
if (api?.tabs?.onUpdated) api.tabs.onUpdated.addListener(() => {
  if (!document.querySelector('[data-screen="containers"]').hidden)
    run(loadContainers, "#containersStatus",
      "Your containers could not be refreshed.", loadContainers);
});

(async () => {
  route();
  try { await loadContainers(); }
  catch {
    status("#containersStatus", "Your containers could not be loaded.",
      async () => { await loadContainers(); await renderAssignments(); });
  }
  try { await renderAssignments(); }
  catch {
    status("#containersStatus", "Your site assignments could not be loaded.",
      renderAssignments);
  }
  try { await loadSplitTabs(); }
  catch {
    status("#splitStatus", "Your tabs could not be loaded.", loadSplitTabs);
  }
})().catch(() =>
  status("#containersStatus", "This page could not finish loading."));
