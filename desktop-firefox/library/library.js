"use strict";
/* Oxide Library — Bookmarks (bookmarks API), History (history API),
   Reading List + RSS (encrypt-on-write storage, see
   oxide-library-store.js; RSS fetched directly after the
   user grants the optional host permission). Favicons come from open
   tabs where available; otherwise a letter tile from the real hostname
   is shown — never a fetched/guessed favicon. Outside the extension
   (no APIs) every panel shows its honest empty state. */
const api = (typeof browser !== "undefined" && browser.storage) ? browser : null;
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

/* Encrypted Library keys (readingList, pageWatches, rssFeeds,
   bookmarkTags, lastWebTab): oxideEnc: envelopes in storage.local,
   device key in IndexedDB; legacy plaintext migrated on first run. */
const libStore = (api && typeof OxideLibraryStore !== "undefined")
  ? OxideLibraryStore.forApi(api) : null;
const $ = id => document.getElementById(id);
const esc = s => String(s ?? "").replace(/[&<>"]/g,
  c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
const hostOf = url => { try { return new URL(url).hostname.replace(/^www\./, ""); } catch { return url || ""; } };
// esc() does not neutralise javascript:/data: schemes in hrefs.
const safeHref = (url) => {
  try {
    const u = new URL(String(url || ""));
    return /^https?:$/.test(u.protocol) ? esc(u.href) : "#";
  } catch { return "#"; }
};
/* PC-fix27 item 18: don't repeat the name when title == host. */
const subHost = (title, url, extra = "") => {
  const host = hostOf(url);
  const dup = host && host.toLowerCase() ===
    String(title || "").trim().toLowerCase().replace(/^www\./, "");
  return esc(dup ? extra.replace(/^ · /, "") : host + extra);
};
const LETTER_COLORS = ["#FF6B2B", "#2DD4BF", "#5B9BD5", "#7BC47F", "#E06C5B", "#A855F7", "#F5B942"];
let favByOrigin = {};
let filter = "";
let panel = "bookmarks";

const ICON = {
  trash: '<path d="M3 6h18"/><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"/><path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/>',
  pencil: '<path d="M17 3a2.85 2.83 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z"/>',
  check: '<path d="M20 6 9 17l-5-5"/>',
  undo: '<path d="M3 7v6h6"/><path d="M21 17a9 9 0 0 0-9-9 9 9 0 0 0-6 2.3L3 13"/>',
  folder: '<path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z"/>',
  rss: '<path d="M4 11a9 9 0 0 1 9 9"/><path d="M4 4a16 16 0 0 1 16 16"/><path d="M5 20h.01"/>'
};
const svg = n => `<svg viewBox="0 0 24 24" aria-hidden="true">${ICON[n]}</svg>`;

function favHtml(url) {
  let origin = "";
  try { origin = new URL(url).origin; } catch { /* keep empty */ }
  const fav = favByOrigin[origin];
  if (fav) return `<span class="fav"><img src="${esc(fav)}" alt="" width="18" height="18" data-fav-fallback="${esc((hostOf(url)[0] || "?").toUpperCase())}"></span>`;
  const host = hostOf(url);
  const letter = (host.replace(/^www\./, "")[0] || "?").toUpperCase();
  let h = 0; for (const ch of host) h = (h * 31 + ch.charCodeAt(0)) >>> 0;
  return `<span class="fav"><span class="letter" style="color:${LETTER_COLORS[h % LETTER_COLORS.length]}">${esc(letter)}</span></span>`;
}
const fmtDate = ts => ts ? new Date(ts).toLocaleDateString(undefined,
  { day: "numeric", month: "short", year: "numeric" }) : "";
const fmtTime = ts => ts ? new Date(ts).toLocaleTimeString(undefined,
  { hour: "numeric", minute: "2-digit" }) : "";
const matches = (title, url) => !filter ||
  `${title} ${hostOf(url)}`.toLowerCase().includes(filter);
const Core = (typeof OxideLibraryCore !== "undefined") ? OxideLibraryCore : null;
const isPrivateHost = (h) => {
  h = String(h || "").toLowerCase().replace(/\.$/, "");
  if (h === "localhost" || h.endsWith(".localhost") ||
      h.endsWith(".local") || h.endsWith(".internal") ||
      h.endsWith(".home.arpa") || h.endsWith(".onion")) return true;
  if (h.includes(":")) {
    const x = h.replace(/^\[|\]$/g, "");
    if (x === "::1" || x === "::" || /^fe[89ab]/.test(x) ||
        x.startsWith("fc") || x.startsWith("fd") ||
        x.startsWith("ff")) return true;
    const mapped = x.match(/::ffff:(\d+\.\d+\.\d+\.\d+)$/);
    return mapped ? isPrivateHost(mapped[1]) : false;
  }
  const m = h.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (!m) return false;
  const [a, b] = [Number(m[1]), Number(m[2])];
  return a === 0 || a === 10 || a === 127 || a >= 224 ||
    (a === 100 && b >= 64 && b <= 127) ||
    (a === 169 && b === 254) ||
    (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && (b === 168 || b === 0)) ||
    (a === 198 && (b === 18 || b === 19 || b === 51)) ||
    (a === 203 && b === 0);
};
async function fetchCappedText(url, maxBytes = 4 * 1024 * 1024) {
  let current = new URL(url);
  const originalHost = current.hostname.toLowerCase();
  for (let hop = 0; hop <= 5; hop++) {
    if (!/^https?:$/.test(current.protocol) ||
        current.username || current.password ||
        (isPrivateHost(current.hostname) &&
         current.hostname.toLowerCase() !== originalHost))
      throw new Error("That address redirected somewhere Oxide " +
        "will not fetch.");
    const res = await fetch(current.href, { credentials: "omit",
      referrerPolicy: "no-referrer", redirect: "manual",
      ...(typeof AbortSignal !== "undefined" && AbortSignal.timeout
        ? { signal: AbortSignal.timeout(30000) } : {}) });
    if (res.status >= 300 && res.status < 400) {
      const loc = res.headers.get("location");
      if (!loc) throw new Error("site answered " + res.status);
      current = new URL(loc, current.href);
      continue;
    }
    if (!res.ok) throw new Error("site answered " + res.status);
    const len = Number(res.headers?.get?.("content-length") || 0);
    if (len > maxBytes) throw new Error("That page is too large.");
    if (res.body && typeof res.body.getReader === "function") {
      const reader = res.body.getReader();
      const chunks = []; let total = 0;
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        total += value.byteLength;
        if (total > maxBytes) {
          try { await reader.cancel(); } catch { /* */ }
          throw new Error("That page is too large.");
        }
        chunks.push(value);
      }
      return new TextDecoder().decode(
        await new Blob(chunks).arrayBuffer());
    }
    const text = await res.text();
    if (text.length > maxBytes) throw new Error("That page is too large.");
    return text;
  }
  throw new Error("That address redirected too many times.");
}

async function loadFavicons() {
  if (!api || !api.tabs) return;
  try {
    let torStore = null;
    try {
      const ids = api.contextualIdentities
        ? await api.contextualIdentities.query({}) : [];
      const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
      if (tor) torStore = tor.cookieStoreId;
    } catch { /* onion check below still applies */ }
    for (const t of await api.tabs.query({})) {
      if (t.favIconUrl && t.url && !t.incognito &&
          t.cookieStoreId !== torStore &&
          !/\.onion([/?#]|$)/i.test(t.url)) {
        try {
          const origin = new URL(t.url).origin;
          // Only data: or same-origin favicons: a third-party icon
          // URL would leak this page view to that host.
          if (/^data:image\//i.test(t.favIconUrl) ||
              new URL(t.favIconUrl).origin === origin)
            favByOrigin[origin] = t.favIconUrl;
        } catch { /* skip */ }
      }
    }
  } catch { /* favicons are best-effort */ }
}

/* ---- Load / action errors: a failed load is an error state with
   Retry, never the honest empty state; a failed action says so on
   its panel's error line instead of a silent catch. ---- */
const errText = err => err && err.message ? err.message : String(err);
const loadErrors = {}; // panel -> message
function loadErrorHtml(panelName, label) {
  return loadErrors[panelName]
    ? `<div class="empty card load-error" role="alert"><h2>Could not load ${label}</h2>` +
      `<p>${esc(loadErrors[panelName])}</p>` +
      `<p><button class="ghost" type="button" data-load-retry="${panelName}">Retry</button></p></div>`
    : "";
}
const ACTION_HINTS = { bookmarks: "bm-hint", history: "hist-hint",
  reading: "read-hint", watch: "watch-hint", rss: "rss-hint" };
function showActionError(panelName, msg) {
  let el = $(ACTION_HINTS[panelName]);
  if (!el) { // history panel ships no hint line; add one
    el = document.createElement("p");
    el.className = "hint"; el.id = ACTION_HINTS[panelName];
    const panelEl = $(`panel-${panelName}`);
    panelEl.insertBefore(el, panelEl.children[1] || null);
  }
  el.setAttribute("role", "alert");
  el.style.color = "#FF7A59";
  el.textContent = msg;
  el.hidden = false;
}
function clearActionError(panelName) {
  const el = $(ACTION_HINTS[panelName]);
  if (el && el.getAttribute("role") === "alert") {
    el.hidden = true; el.textContent = "";
    el.removeAttribute("role"); el.style.color = "";
  }
}

/* ---- Chrome-grammar row menu (⋮) + bottom-left Undo toast ----
   Menus are anchored to their button, flat hover fill, Esc/outside
   closes. The toast is only for reversible destructive actions
   (bookmark delete) — no confirm dialog, Undo instead. */
let openMenuEl = null, openMenuAnchor = null;
function closeMenu(refocus) {
  if (!openMenuEl) return;
  openMenuEl.remove(); openMenuEl = null;
  if (refocus) openMenuAnchor?.focus();
  openMenuAnchor = null;
}
function showMenu(anchor, items) {
  closeMenu();
  const menu = document.createElement("div");
  menu.className = "row-menu"; menu.setAttribute("role", "menu");
  for (const it of items) {
    if (it === "-") { const hr = document.createElement("div");
      hr.className = "row-menu-sep"; menu.appendChild(hr); continue; }
    const b = document.createElement("button");
    b.type = "button"; b.className = "row-menu-item";
    b.setAttribute("role", "menuitem"); b.textContent = it.label;
    b.disabled = !!it.disabled;
    b.addEventListener("click", () => { closeMenu(); it.run(); });
    menu.appendChild(b);
  }
  document.body.appendChild(menu);
  const r = anchor.getBoundingClientRect();
  menu.style.top = Math.min(r.bottom + 4,
    innerHeight - menu.offsetHeight - 8) + "px";
  menu.style.left = Math.max(8,
    Math.min(r.right - menu.offsetWidth, innerWidth - menu.offsetWidth - 8)) + "px";
  openMenuEl = menu; openMenuAnchor = anchor;
  menu.addEventListener("keydown", e => {
    const items = [...menu.querySelectorAll(".row-menu-item:not(:disabled)")];
    const i = items.indexOf(document.activeElement);
    if (e.key === "ArrowDown") { e.preventDefault(); items[(i + 1) % items.length]?.focus(); }
    else if (e.key === "ArrowUp") { e.preventDefault(); items[(i - 1 + items.length) % items.length]?.focus(); }
    else if (e.key === "Home") { e.preventDefault(); items[0]?.focus(); }
    else if (e.key === "End") { e.preventDefault(); items[items.length - 1]?.focus(); }
  });
  menu.querySelector(".row-menu-item:not(:disabled)")?.focus();
}
document.addEventListener("click", e => {
  if (openMenuEl && !e.target.closest(".row-menu,[data-bm-menu],[data-hist-menu],[data-bm-organise]"))
    closeMenu();
});
document.addEventListener("keydown", e => {
  if (e.key === "Escape") closeMenu(true);
});
// Anchored menus are instant: scrolling/resizing closes, never drifts.
addEventListener("scroll", () => closeMenu(), true);
addEventListener("resize", () => closeMenu());
let toastTimer = null;
function showUndoToast(message, onUndo) {
  document.querySelector(".undo-toast")?.remove();
  clearTimeout(toastTimer);
  const toast = document.createElement("div");
  toast.className = "undo-toast"; toast.setAttribute("role", "status");
  const span = document.createElement("span"); span.textContent = message;
  const undo = document.createElement("button");
  undo.type = "button"; undo.textContent = "Undo";
  undo.addEventListener("click", async () => {
    clearTimeout(toastTimer); toast.remove(); await onUndo();
  });
  toast.append(span, undo);
  document.body.appendChild(toast);
  toastTimer = setTimeout(() => toast.remove(), 8000);
}
const dotsSvg = '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="5" r="1.6" fill="currentColor" stroke="none"/><circle cx="12" cy="12" r="1.6" fill="currentColor" stroke="none"/><circle cx="12" cy="19" r="1.6" fill="currentColor" stroke="none"/></svg>';
const starSvg = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 2.5l2.9 6 6.6.9-4.8 4.6 1.2 6.5L12 17.4l-5.9 3.1 1.2-6.5L2.5 9.4l6.6-.9z"/></svg>';
async function copyLink(url, panelName) {
  try { await navigator.clipboard.writeText(url); clearActionError(panelName); }
  catch (err) { showActionError(panelName,
    `Could not copy that link: ${errText(err)}`); }
}

/* ---------------- Bookmarks ---------------- */
let bmFolderId = null; // null = all
let bmFolders = [], bmAll = [];
let bmTags = {}; // bookmarkId -> [tags], stored on this device
let activeTag = null;
let bmSort = "date"; // "date" | "name" (view only, organise menu)
let bmClipboard = null; // {mode:"cut"|"copy", id, title, url, parentId}
let bmSelectedId = null;
async function loadBmTags() {
  if (!libStore) {
    if (api) loadErrors.bookmarks =
      "Bookmark tags could not be loaded: Library storage is not available in this build.";
    return;
  }
  try {
    bmTags = await libStore.get("bookmarkTags", {});
  } catch (err) {
    loadErrors.bookmarks = `Bookmark tags could not be loaded: ${errText(err)}`;
    renderBookmarks();
  }
}
async function saveBmTags() {
  if (!libStore) throw new Error("Library storage is not available in this build.");
  await libStore.set("bookmarkTags", bmTags);
}
const ROOT_NAMES = { "toolbar_____": "Bookmarks bar", "menu________": "Bookmarks Menu", "unfiled_____": "Other bookmarks", "mobile______": "Mobile bookmarks" };

async function loadBookmarks() {
  const folders = [], all = [];
  if (api && !api.bookmarks) {
    loadErrors.bookmarks = "Bookmarks are not available in this build.";
    renderBookmarks(); return;
  }
  if (api && api.bookmarks) {
    let tree;
    try {
      tree = await api.bookmarks.getTree();
      if (!String(loadErrors.bookmarks || "").startsWith("Bookmark tags"))
        delete loadErrors.bookmarks;
    } catch (err) {
      // Keep whatever was already shown; this is not "no bookmarks".
      loadErrors.bookmarks = `Your bookmarks could not be read: ${errText(err)}`;
      renderBookmarks(); return;
    }
    let walked = 0;
    const walk = (node, depth, folderName) => {
      if (depth > 32 || walked > 20000) return;
      for (const child of node.children || []) {
        if (++walked > 20000) return;
        if (child.url) all.push({ ...child, folderName });
        else {
          const name = ROOT_NAMES[child.id] || child.title || "Folder";
          if (child.id !== "root________")
            folders.push({ id: child.id, name, depth });
          walk(child, depth + 1, name);
        }
      }
    };
    tree.forEach(n => walk(n, 0, ""));
    all.sort((a, b) => (b.dateAdded || 0) - (a.dateAdded || 0));
  }
  bmFolders = folders; bmAll = all;
  renderBookmarks();
}
function renderBookmarks() {
  const inFolder = bmFolderId
    ? bmAll.filter(b => b.parentId === bmFolderId) : bmAll;
  const shown = inFolder.filter(b => matches(b.title, b.url) ||
    (Core && Core.bookmarkMatchesTags(bmTags[b.id], null, filter) && filter))
    .filter(b => !activeTag || (bmTags[b.id] || []).includes(activeTag))
    .sort((a, b) => bmSort === "name"
      ? String(a.title || a.url).localeCompare(String(b.title || b.url))
      : (b.dateAdded || 0) - (a.dateAdded || 0));
  $("count-bookmarks").textContent = bmAll.length || "";
  const folder = bmFolders.find(f => f.id === bmFolderId);
  $("bm-folder-name").textContent = folder ? folder.name : "All bookmarks";
  $("bm-meta").textContent = bmAll.length
    ? `${shown.length} of ${bmAll.length} bookmark${bmAll.length === 1 ? "" : "s"} · stored on this device`
    : "Stored on this device";
  const countIn = id => bmAll.filter(b => b.parentId === id).length;
  $("bm-folders").innerHTML =
    `<button class="folder${bmFolderId === null ? " active" : ""}" data-folder="">${svg("folder")}All bookmarks<span class="count">${bmAll.length || ""}</span></button>` +
    bmFolders.map(f =>
      `<button class="folder${bmFolderId === f.id ? " active" : ""}" data-folder="${esc(f.id)}" style="padding-left:${10 + f.depth * 16}px">${svg("folder")}${esc(f.name)}<span class="count">${countIn(f.id) || ""}</span></button>`
    ).join("");
  $("bm-folder").innerHTML = bmFolders
    .filter(f => f.id !== "root________")
    .map(f => `<option value="${esc(f.id)}">${esc(f.name)}</option>`).join("");
  const tags = Core ? Core.allTags(bmTags) : [];
  $("bm-tagbar").innerHTML = tags.length
    ? `<button class="tagchip${activeTag ? "" : " active"}" data-tag="">All tags</button>` +
      tags.map(t => `<button class="tagchip${activeTag === t.tag ? " active" : ""}" data-tag="${esc(t.tag)}">#${esc(t.tag)} · ${t.count}</button>`).join("")
    : "";
  $("bm-list").innerHTML = loadErrorHtml("bookmarks", "bookmarks") +
    (shown.length ? `<div class="rows">${shown.map(b => `
    <div class="row${bmSelectedId === b.id ? " selected" : ""}" data-bm-row="${esc(b.id)}">${favHtml(b.url)}
      <div class="meta"><div class="title"><a href="${safeHref(b.url)}">${esc(b.title || b.url)}</a>${(bmTags[b.id] || []).length ? `<span class="rowtags">${bmTags[b.id].map(t => `<button class="rowtag" data-tag="${esc(t)}">#${esc(t)}</button>`).join("")}</span>` : ""}</div>
      <div class="sub">${bmSelectedId === b.id ? esc(b.url) : subHost(b.title || b.url, b.url, b.folderName ? ` · ${b.folderName}` : "")}</div></div>
      <span class="when">${fmtDate(b.dateAdded)}</span>
      <button class="icon-btn" data-bm-tags="${esc(b.id)}" title="Edit tags" aria-label="Edit tags for ${esc(b.title || b.url)}"><svg viewBox="0 0 24 24"><path d="M12 2H2v10l9.3 9.3a1 1 0 0 0 1.4 0l8.6-8.6a1 1 0 0 0 0-1.4Z"/><circle cx="7" cy="7" r="1.5"/></svg></button>
      <button class="icon-btn" data-bm-menu="${esc(b.id)}" title="Bookmark actions" aria-label="Actions for ${esc(b.title || b.url)}" aria-haspopup="menu">${dotsSvg}</button>
    </div>`).join("")}</div>` : "");
  $("bm-empty").hidden = shown.length > 0 || !!loadErrors.bookmarks;
  if (!shown.length && (filter || activeTag)) {
    $("bm-empty").querySelector("h2").textContent = "No bookmarks match";
    $("bm-empty").querySelector("p").textContent =
      "Nothing here matches your search. Try different words, or clear the search above.";
  } else {
    $("bm-empty").querySelector("h2").textContent = "No bookmarks here yet";
    $("bm-empty").querySelector("p").innerHTML =
      "Press the star in the address bar on any page, or use<br>Add bookmark above. Bookmarks stay on this device.";
  }
}

/* ---------------- History ---------------- */
let histAll = [];
async function loadHistory() {
  if (api && !api.history) {
    loadErrors.history = "History is not available in this build.";
    renderHistory(); return;
  }
  if (api && api.history) {
    try {
      const found = await api.history.search(
        { text: "", startTime: 0, maxResults: 1000 });
      histAll = found.filter(h => /^https?:/i.test(h.url || ""));
      delete loadErrors.history;
    } catch (err) {
      loadErrors.history = `Your history could not be read: ${errText(err)}`;
    }
  }
  renderHistory();
}
function dayLabel(ts) {
  const d = new Date(ts), now = new Date();
  const start = x => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
  const diff = Math.round((start(now) - start(d)) / 86400000);
  const full = d.toLocaleDateString(undefined,
    { weekday: "long", day: "numeric", month: "long", year: "numeric" });
  if (diff === 0) return `Today – ${full}`;
  if (diff === 1) return `Yesterday – ${full}`;
  return full;
}
const histSelected = new Set(); // urls ticked for multi-remove
function renderHistory() {
  const shown = histAll.filter(h => matches(h.title, h.url));
  $("count-history").textContent = histAll.length || "";
  $("hist-meta").textContent = histAll.length
    ? `${shown.length} page${shown.length === 1 ? "" : "s"} · private and Tor tabs are never recorded`
    : "Private and Tor tabs are never recorded";
  const bookmarked = new Set(bmAll.map(b => b.url));
  let html = "", lastDay = "";
  if (histSelected.size)
    html += `<div class="select-bar" role="status"><span>${histSelected.size} selected</span>` +
      `<button class="danger-ghost" type="button" data-hist-remove-selected>Remove selected</button>` +
      `<button class="ghost" type="button" data-hist-clear-selection>Clear selection</button></div>`;
  for (const h of shown) {
    const day = dayLabel(h.lastVisitTime || Date.now());
    if (day !== lastDay) {
      if (html) html += "</div>";
      html += `<div class="group-head">${esc(day)}</div><div class="rows">`;
      lastDay = day;
    }
    html += `<div class="row">
      <input type="checkbox" class="hist-check" data-hist-check="${esc(h.url)}"${histSelected.has(h.url) ? " checked" : ""} aria-label="Select ${esc(h.title || h.url)}">
      <span class="when hist-time">${fmtTime(h.lastVisitTime)}</span>
      ${favHtml(h.url)}
      <div class="meta"><div class="title"><a href="${safeHref(h.url)}">${esc(h.title || h.url)}</a></div>
      <div class="sub">${subHost(h.title || h.url, h.url, h.visitCount > 1 ? ` · visited ${h.visitCount} times` : "")}</div></div>
      <span class="bm-star${bookmarked.has(h.url) ? "" : " bm-star-empty"}"${bookmarked.has(h.url) ? ' title="Bookmarked" aria-label="Bookmarked"' : ' aria-hidden="true"'}>${starSvg}</span>
      <button class="icon-btn" data-hist-menu="${esc(h.url)}" title="History actions" aria-label="Actions for ${esc(h.title || h.url)}" aria-haspopup="menu">${dotsSvg}</button>
    </div>`;
  }
  if (html) html += "</div>";
  $("hist-list").innerHTML = loadErrorHtml("history", "history") + html;
  $("hist-empty").hidden = shown.length > 0 || !!loadErrors.history;
  if (!shown.length && filter) {
    $("hist-empty").querySelector("h2").textContent = "No history matches";
    $("hist-empty").querySelector("p").textContent =
      "Nothing in your history matches your search. Try different words, or clear the search above.";
  } else {
    $("hist-empty").querySelector("h2").textContent = "No history yet";
    $("hist-empty").querySelector("p").innerHTML =
      "Pages you visit in normal tabs will appear here, grouped by day.<br>Private and Tor tabs never appear in history.";
  }
}

/* ---------------- Reading List ---------------- */
let reading = [], readFilter = "all";
async function loadReading() {
  // Canonical store is the native pref (Library surface); this
  // fallback panel shows items still queued for native merge.
  if (api) {
    try {
      const cur = await api.storage.local.get("oxideReadingQueue");
      reading = (Array.isArray(cur.oxideReadingQueue)
        ? cur.oxideReadingQueue : []).slice(0, 200)
        .filter(i => i && /^https?:/i.test(i.url || ""))
        .map(i => ({ ...i,
          title: String(i.title || i.url).slice(0, 500),
          url: String(i.url).slice(0, 4096) }));
      delete loadErrors.reading;
    } catch (err) {
      loadErrors.reading = `Your reading list could not be read: ${errText(err)}`;
    }
  } else reading = [];
  renderReading();
}
function renderReading() {
  const unread = reading.filter(i => !i.read).length;
  $("count-reading").textContent = unread || "";
  $("read-meta").textContent = reading.length
    ? `${unread} unread · ${reading.length} saved · stored on this device`
    : "Stored on this device";
  const shown = reading.filter(i =>
    (readFilter === "all" || (readFilter === "unread") !== !!i.read) &&
    matches(i.title, i.url));
  $("read-list").innerHTML = loadErrorHtml("reading", "your reading list") +
    (shown.length ? `<div class="rows">${shown.map(i => `
    <div class="row">${favHtml(i.url)}
      <div class="meta"><div class="title"><a href="${safeHref(i.url)}">${esc(i.title || i.url)}</a></div>
      <div class="sub">${subHost(i.title || i.url, i.url, ` · saved ${fmtDate(i.addedAt)}`)}</div></div>
      <span class="badge ${i.read ? "read" : "unread"}">${i.read ? "Read" : "Unread"}</span>
      <button class="icon-btn" data-read-toggle="${esc(i.id)}" title="${i.read ? "Mark unread" : "Mark read"}" aria-label="${i.read ? "Mark unread" : "Mark read"}">${svg(i.read ? "undo" : "check")}</button>
      <button class="icon-btn danger" data-read-del="${esc(i.id)}" title="Remove" aria-label="Remove ${esc(i.title || i.url)}">${svg("trash")}</button>
    </div>`).join("")}</div>` : "");
  $("read-empty").hidden = shown.length > 0 || !!loadErrors.reading;
}
async function saveReading() {
  if (!api) throw new Error("Library storage is not available in this build.");
  await api.storage.local.set({ oxideReadingQueue: reading });
  renderReading();
}

/* ---------------- RSS ---------------- */
let feeds = [];
async function loadFeeds() {
  if (!libStore) {
    if (api) loadErrors.rss =
      "Your feeds could not be loaded: Library storage is not available in this build.";
    renderFeeds(); return;
  }
  try {
    const rawFeeds = await libStore.get("rssFeeds", []);
    feeds = (Array.isArray(rawFeeds) ? rawFeeds : [])
      .slice(0, 100)
      .filter(f => f && /^https?:/i.test(f.url || ""))
      .map(f => ({ ...f,
        title: String(f.title || "").slice(0, 200),
        url: String(f.url).slice(0, 4096),
        error: String(f.error || "").slice(0, 300),
        items: (Array.isArray(f.items) ? f.items : [])
          .slice(0, 50) }));
    delete loadErrors.rss;
  } catch (err) {
    loadErrors.rss = `Your feeds could not be read: ${errText(err)}`;
  }
  renderFeeds();
}
function renderFeeds() {
  $("count-rss").textContent = feeds.length || "";
  const total = feeds.reduce((n, f) => n + (f.items || []).length, 0);
  $("rss-meta").textContent = feeds.length
    ? `${feeds.length} feed${feeds.length === 1 ? "" : "s"} · ${total} posts · fetched directly, no account`
    : "Fetched directly from each site — no account, no middleman";
  $("rss-list").innerHTML = loadErrorHtml("rss", "your feeds") + feeds.map(f => {
    const items = (f.items || []).filter(i => matches(i.title, i.link));
    return `<div class="card feed">
      <div class="feed-head"><span class="fav" style="color:#FF6B2B">${svg("rss")}</span>
        <div class="meta"><strong>${esc(f.title || hostOf(f.url))}</strong>
        <div class="sub">${esc(hostOf(f.url))}${f.lastFetched ? ` · updated ${fmtDate(f.lastFetched)} ${fmtTime(f.lastFetched)}` : " · not fetched yet"}</div></div>
        <button class="ghost" data-rss-refresh="${esc(f.id)}">Refresh</button>
        <button class="icon-btn danger" data-rss-del="${esc(f.id)}" title="Unsubscribe" aria-label="Unsubscribe from ${esc(f.title || f.url)}">${svg("trash")}</button>
      </div>
      ${f.error ? `<div class="feed-error">Could not fetch this feed: ${esc(f.error)}</div>` : ""}
      ${items.length ? `<div class="rows">${items.slice(0, 20).map(i => `
        <div class="row"><div class="meta">
          <div class="title"><a href="${safeHref(i.link)}">${esc(i.title || i.link)}</a></div>
          <div class="sub">${subHost(i.title || i.link, i.link)}</div></div>
          <span class="when">${i.date ? fmtDate(i.date) : ""}</span>
        </div>`).join("")}</div>` : ""}
    </div>`;
  }).join("");
  $("rss-empty").hidden = feeds.length > 0 || !!loadErrors.rss;
}
async function saveFeeds() {
  if (!libStore) throw new Error("Library storage is not available in this build.");
  await libStore.set("rssFeeds", feeds);
  renderFeeds();
}
function parseFeed(xmlText, feedUrl) {
  // Reject DTDs outright: entity expansion has no place in a feed.
  if (/<!DOCTYPE[^>]*\[|<!ENTITY/i.test(
      String(xmlText).slice(0, 65536)))
    throw new Error("not a valid RSS or Atom feed");
  const doc = new DOMParser().parseFromString(xmlText, "text/xml");
  if (doc.querySelector("parsererror")) throw new Error("not a valid RSS or Atom feed");
  const text = (el, sel) => el.querySelector(sel)?.textContent?.trim() || "";
  const channel = doc.querySelector("channel") || doc.querySelector("feed");
  const title = channel ? text(channel, ":scope > title") : "";
  const nodes = [...doc.querySelectorAll("item, entry")].slice(0, 200);
  const items = nodes.map(n => {
    let link = text(n, "link");
    if (!link) link = n.querySelector("link")?.getAttribute("href") || "";
    const dateText = text(n, "pubDate") || text(n, "published") || text(n, "updated");
    const date = dateText ? Date.parse(dateText) : NaN;
    return { title: (text(n, "title") || link).slice(0, 500),
      link: link.slice(0, 4096), date: isNaN(date) ? null : date };
  }).filter(i => /^https?:/i.test(i.link))
    .map(i => { try {
      const u = new URL(i.link); u.username = ""; u.password = "";
      return { ...i, link: u.href };
    } catch { return i; } });
  if (!items.length && !title) throw new Error("no posts found in this feed");
  return { title: title || hostOf(feedUrl), items };
}
async function fetchFeed(feed) {
  const parsed = parseFeed(await fetchCappedText(feed.url), feed.url);
  feed.title = parsed.title;
  feed.items = parsed.items;
  feed.lastFetched = Date.now();
  feed.error = "";
}
async function ensureFeedPermission(url) {
  if (!api || !api.permissions) return true;
  const origin = new URL(url).origin + "/*";
  if (await api.permissions.contains({ origins: [origin] })) return true;
  return api.permissions.request({ origins: [origin] });
}

/* ---------------- Page Watch ---------------- */
let watches = [];
async function loadWatches() {
  if (!libStore) {
    if (api) loadErrors.watch =
      "Watched pages could not be loaded: Library storage is not available in this build.";
    renderWatches(); return;
  }
  try {
    const rawWatches = await libStore.get("pageWatches", []);
    watches = (Array.isArray(rawWatches) ? rawWatches : [])
      .slice(0, 100);
    if (Core) watches = watches.map(w => Core.normalizeWatch(w)).filter(Boolean);
    delete loadErrors.watch;
  } catch (err) {
    loadErrors.watch = `Watched pages could not be read: ${errText(err)}`;
  }
  renderWatches();
}
async function saveWatches() {
  if (!libStore) throw new Error("Library storage is not available in this build.");
  await libStore.set("pageWatches", watches);
  renderWatches();
}
function renderWatches() {
  const changed = watches.filter(w => w.changed).length;
  $("count-watch").textContent = changed || watches.length || "";
  $("watch-meta").textContent = watches.length
    ? `${watches.length} watched · checked on this device${changed ? ` · ${changed} changed` : ""}`
    : "Checked on this device — no account, no server";
  const shown = watches.filter(w => matches(w.title, w.url));
  $("watch-list").innerHTML = loadErrorHtml("watch", "watched pages") +
    (shown.length ? `<div class="rows">${shown.map(w => `
    <div class="row">${favHtml(w.url)}
      <div class="meta"><div class="title"><a href="${safeHref(w.url)}">${esc(w.title)}</a></div>
      <div class="sub">${esc(hostOf(w.url))} · every ${w.intervalMin >= 1440 ? "day" : w.intervalMin >= 360 ? "6 hours" : w.intervalMin >= 60 ? "hour" : "15 minutes"}${w.lastChecked ? ` · checked ${fmtDate(w.lastChecked)} ${fmtTime(w.lastChecked)}` : " · not checked yet"}${w.error ? ` · ${esc(w.error)}` : ""}</div></div>
      ${w.changed ? `<span class="badge changed">Changed</span>
      <button class="ghost" data-watch-seen="${esc(w.id)}">Seen</button>` : ""}
      <button class="ghost" data-watch-check="${esc(w.id)}">Check now</button>
      <button class="icon-btn danger" data-watch-del="${esc(w.id)}" title="Stop watching" aria-label="Stop watching ${esc(w.title)}">${svg("trash")}</button>
    </div>`).join("")}</div>` : "");
  $("watch-empty").hidden = shown.length > 0 || !!loadErrors.watch;
}
async function checkWatch(w) {
  // Same fetch the background alarm runs; permission per origin.
  try {
    // Contains-only here: requesting needs a user gesture, which the
    // add/check handlers do first. Never hang on a prompt.
    if (api && api.permissions &&
        !await api.permissions.contains({ origins: [new URL(w.url).origin + "/*"] }))
      throw new Error("allow Oxide to fetch this site to check it");
    const { watch } = Core.applyWatchResult(
      w, await fetchCappedText(w.url), Date.now());
    Object.assign(w, watch);
  } catch (err) {
    w.error = err.message || String(err); w.lastChecked = Date.now();
  }
}
async function addWatch(rawUrl, title, intervalMin) {
  const hint = $("watch-hint");
  let url = "";
  try {
    const u = new URL(String(rawUrl || "").trim());
    if (!/^https?:$/.test(u.protocol) || u.href.length > 4096)
      throw new Error("bad url");
    u.username = ""; u.password = ""; url = u.href;
  } catch {
    hint.textContent = "Enter a full http or https address.";
    hint.hidden = false; return false;
  }
  if (watches.length >= 100) {
    hint.textContent = "You are watching 100 pages already — remove one first.";
    hint.hidden = false; return false;
  }
  if (watches.some(w => w.url === url)) {
    hint.textContent = "You are already watching that page."; hint.hidden = false; return false;
  }
  const w = Core.normalizeWatch({ id: Date.now().toString(36), url,
    title: title || hostOf(url), intervalMin });
  watches.unshift(w);
  hint.hidden = true;
  try {
    await saveWatches();
  } catch (err) {
    watches = watches.filter(x => x !== w);
    renderWatches();
    showActionError("watch", `Could not start watching that page: ${errText(err)}`);
    return false;
  }
  // Baseline hash; first check never notifies. Permission is asked
  // here (add/check handlers are user gestures) but never blocks
  // the list from showing the new watch.
  await ensureFeedPermission(url).catch(() => false);
  await checkWatch(w);
  try { await saveWatches(); }
  catch (err) {
    renderWatches();
    showActionError("watch",
      `That page is being watched, but its first check could not be saved: ${errText(err)}`);
  }
  return true;
}
$("watch-form").addEventListener("submit", async e => {
  e.preventDefault();
  const url = $("watch-url").value.trim();
  const interval = Number($("watch-interval").value) || 60;
  // Only clear the form once the watch is actually saved.
  if (await addWatch(url, "", interval)) $("watch-form").reset();
});
$("watch-add-current").addEventListener("click", async () => {
  const hint = $("watch-hint");
  if (!libStore) return;
  const lastWebTab = await libStore.get("lastWebTab");
  if (!lastWebTab || !/^https?:/i.test(lastWebTab.url)) {
    hint.textContent = "Open a web page first, then come back here to watch it. Private and Tor pages cannot be watched.";
    hint.hidden = false; return;
  }
  await addWatch(lastWebTab.url, lastWebTab.title, 60);
});
$("watch-check-all").addEventListener("click", async e => {
  e.target.disabled = true;
  try {
    for (const w of watches) await checkWatch(w);
    await saveWatches();
    clearActionError("watch");
  } catch (err) {
    renderWatches();
    showActionError("watch", `Check results could not be saved: ${errText(err)}`);
  } finally {
    e.target.disabled = false;
  }
});

/* ---------------- Panel switching / search ---------------- */
const TITLES = { bookmarks: "Bookmarks", history: "History", reading: "Reading List", watch: "Page Watch", rss: "RSS Feeds" };
const PLACEHOLDERS = { bookmarks: "Search bookmarks or #tags", history: "Search history", reading: "Search reading list", watch: "Search watched pages", rss: "Search feed posts" };
function showPanel(name) {
  panel = name;
  document.querySelectorAll(".nav").forEach(b =>
    b.classList.toggle("active", b.dataset.panel === name));
  document.querySelectorAll(".panel").forEach(p =>
    p.classList.toggle("active", p.id === `panel-${name}`));
  $("page-title").textContent = TITLES[name];
  $("filter").placeholder = PLACEHOLDERS[name];
  document.title = `${TITLES[name]} — Oxide`;
  history.replaceState(null, "", `#${name}`);
}
const renderers = { bookmarks: renderBookmarks, history: renderHistory, reading: renderReading, watch: renderWatches, rss: renderFeeds };
document.querySelectorAll(".nav[data-panel]").forEach(b =>
  b.addEventListener("click", () => showPanel(b.dataset.panel)));
// Chrome History rail entry: jumps to the clear controls in History.
$("nav-clear-data")?.addEventListener("click", () => {
  showPanel("history");
  $("hist-range").focus();
  $("hist-clear").scrollIntoView({ block: "center" });
});
$("filter").addEventListener("input", e => {
  filter = e.target.value.trim().toLowerCase();
  const keepY = scrollY; renderers[panel](); // PC-fix27 item 17
  if (scrollY !== keepY) scrollTo(0, keepY);
});

/* ---------------- Bookmark / history actions ---------------- */
async function deleteBookmarkWithUndo(id) {
  const b = bmAll.find(x => x.id === id);
  if (!b || !api?.bookmarks) return;
  const tags = bmTags[id] ? [...bmTags[id]] : null;
  try {
    await api.bookmarks.remove(id);
    clearActionError("bookmarks");
  } catch (err) {
    showActionError("bookmarks",
      `Could not delete that bookmark: ${errText(err)} It has not been removed.`);
    return;
  }
  if (bmSelectedId === id) bmSelectedId = null;
  await loadBookmarks();
  // Chrome grammar: no confirm dialog — black bottom-left toast + Undo.
  showUndoToast(`“${b.title || b.url}” deleted`, async () => {
    try {
      const created = await api.bookmarks.create({
        title: b.title, url: b.url, parentId: b.parentId, index: b.index });
      if (tags && created) { bmTags[created.id] = tags; await saveBmTags(); }
      clearActionError("bookmarks");
    } catch (err) {
      showActionError("bookmarks",
        `Could not restore that bookmark: ${errText(err)}`);
    }
    loadBookmarks();
  });
}
let bmEditingId = null;
function setBmFormMode(editing) {
  bmEditingId = editing ? editing.id : null;
  $("bm-form").querySelector('button[type="submit"]').textContent =
    editing ? "Save changes" : "Save";
  $("bm-add-toggle").textContent = editing ? "Edit bookmark" : "Add bookmark";
}
function editBookmark(id, focusTags) {
  const b = bmAll.find(x => x.id === id);
  if (!b || !api?.bookmarks) return;
  setBmFormMode(b);
  $("bm-title").value = b.title || "";
  $("bm-url").value = b.url || "";
  if (b.parentId) $("bm-folder").value = b.parentId;
  $("bm-tags").value = (bmTags[id] || []).join(", ");
  $("bm-form").hidden = false;
  $(focusTags ? "bm-tags" : "bm-title").focus();
  $("bm-form").scrollIntoView({ block: "nearest" });
}
async function pasteBookmark() {
  if (!bmClipboard || !api?.bookmarks) return;
  const clip = bmClipboard;
  const other = bmFolders.find(f => f.id === "unfiled_____");
  const target = bmFolderId || (other && other.id) || clip.parentId;
  if (!target) {
    showActionError("bookmarks",
      "Choose a folder on the left first, then paste the bookmark into it.");
    return;
  }
  try {
    if (clip.mode === "cut") {
      if (target === clip.parentId) {
        showActionError("bookmarks", "That bookmark is already in this folder.");
        return;
      }
      await api.bookmarks.move(clip.id, { parentId: target });
      bmClipboard = null;
    } else {
      await api.bookmarks.create(
        { title: clip.title, url: clip.url, parentId: target });
    }
    clearActionError("bookmarks"); loadBookmarks();
  } catch (err) {
    showActionError("bookmarks", `Could not paste that bookmark: ${errText(err)}`);
  }
}
function openUrl(url, how, panelName) {
  if (!api) return;
  const run = how === "tab" ? api.tabs?.create({ url })
    : api.windows?.create({ url, incognito: how === "private" });
  Promise.resolve(run).catch(err => showActionError(panelName,
    `Could not open that page: ${errText(err)}`));
}
function bookmarkMenu(anchor, id) {
  const b = bmAll.find(x => x.id === id);
  if (!b) return;
  showMenu(anchor, [
    { label: "Edit…", run: () => editBookmark(id) },
    { label: "Delete", run: () => deleteBookmarkWithUndo(id) },
    "-",
    { label: "Cut", run: () => { bmClipboard =
        { mode: "cut", id, title: b.title, url: b.url, parentId: b.parentId };
        copyLink(b.url, "bookmarks"); } },
    { label: "Copy", run: () => { bmClipboard =
        { mode: "copy", id, title: b.title, url: b.url, parentId: b.parentId };
        copyLink(b.url, "bookmarks"); } },
    { label: "Paste", disabled: !bmClipboard, run: pasteBookmark },
    "-",
    { label: "Open in new tab", run: () => openUrl(b.url, "tab", "bookmarks") },
    { label: "Open in new window", run: () => openUrl(b.url, "window", "bookmarks") },
    { label: "Open in private window", run: () => openUrl(b.url, "private", "bookmarks") },
  ]);
}
function historyMenu(anchor, url) {
  const h = histAll.find(x => x.url === url);
  const bm = bmAll.find(x => x.url === url);
  showMenu(anchor, [
    { label: "Open in new tab", run: () => openUrl(url, "tab", "history") },
    { label: "Copy link", run: () => copyLink(url, "history") },
    bm ? { label: "Remove bookmark", run: () => deleteBookmarkWithUndo(bm.id) }
       : { label: "Bookmark this page", run: async () => {
           if (!api?.bookmarks) return;
           try {
             await api.bookmarks.create(
               { title: (h && h.title) || hostOf(url), url });
             clearActionError("history"); loadBookmarks().then(renderHistory);
           } catch (err) { showActionError("history",
             `Could not bookmark that page: ${errText(err)}`); }
         } },
    "-",
    { label: "Remove from history", run: () => removeHistoryUrls([url]) },
  ]);
}
async function removeHistoryUrls(urls) {
  if (!api?.history || !urls.length) return;
  const gone = histAll.filter(h => urls.includes(h.url));
  let failed = 0;
  for (const url of urls) {
    try { await api.history.deleteUrl({ url }); histSelected.delete(url); }
    catch { failed++; }
  }
  if (failed) showActionError("history",
    `${failed} of ${urls.length} page${urls.length === 1 ? "" : "s"} could not be removed from history.`);
  else clearActionError("history");
  await loadHistory();
  // Reversible, so Chrome grammar: bottom-left toast + Undo, no confirm.
  if (!failed && gone.length && api.history.addUrl)
    showUndoToast(gone.length === 1
      ? `“${gone[0].title || gone[0].url}” removed from history`
      : `${gone.length} pages removed from history`, async () => {
      try {
        for (const h of gone) await api.history.addUrl(
          { url: h.url, title: h.title || h.url,
            visitTime: h.lastVisitTime || Date.now() });
        clearActionError("history");
      } catch (err) { showActionError("history",
        `Could not restore that history: ${errText(err)}`); }
      loadHistory();
    });
}

/* ---------------- Actions ---------------- */
document.addEventListener("click", async e => {
  const el = e.target.closest("[data-load-retry],[data-folder],[data-tag],[data-bm-menu],[data-bm-organise],[data-bm-tags],[data-hist-menu],[data-hist-remove-selected],[data-hist-clear-selection],[data-read-toggle],[data-read-del],[data-rss-del],[data-rss-refresh],[data-watch-del],[data-watch-check],[data-watch-seen]");
  if (!el) {
    // Clicking a bookmark row selects it and reveals its full address.
    const row = e.target.closest("[data-bm-row]");
    if (row && !e.target.closest("a,button,input")) {
      bmSelectedId = bmSelectedId === row.dataset.bmRow
        ? null : row.dataset.bmRow;
      const keepY = scrollY; renderBookmarks();
      if (scrollY !== keepY) scrollTo(0, keepY);
    }
    return;
  }
  const d = el.dataset;
  if (d.loadRetry) {
    const loaders = { bookmarks: async () => { delete loadErrors.bookmarks;
        await loadBmTags(); await loadBookmarks(); },
      history: loadHistory, reading: loadReading,
      watch: loadWatches, rss: loadFeeds };
    el.disabled = true;
    try { await loaders[d.loadRetry]?.(); }
    finally { el.disabled = false; }
  } else if (d.tag !== undefined) {
    activeTag = d.tag || null; renderBookmarks();
  } else if (d.bmTags) {
    editBookmark(d.bmTags, true);
  } else if (d.watchDel) {
    const prevWatches = watches;
    watches = watches.filter(w => w.id !== d.watchDel);
    try { await saveWatches(); clearActionError("watch"); }
    catch (err) {
      watches = prevWatches; renderWatches();
      showActionError("watch", `Could not stop watching that page: ${errText(err)}`);
    }
  } else if (d.watchSeen) {
    const w = watches.find(x => x.id === d.watchSeen);
    if (w) {
      w.changed = false;
      try { await saveWatches(); clearActionError("watch"); }
      catch (err) {
        w.changed = true; renderWatches();
        showActionError("watch", `Could not mark that page as seen: ${errText(err)}`);
      }
    }
  } else if (d.watchCheck) {
    const w = watches.find(x => x.id === d.watchCheck);
    if (w) {
      el.disabled = true;
      await ensureFeedPermission(w.url).catch(() => false);
      await checkWatch(w);
      try { await saveWatches(); clearActionError("watch"); }
      catch (err) {
        renderWatches();
        showActionError("watch", `Check result could not be saved: ${errText(err)}`);
      }
    }
  } else if (d.folder !== undefined && el.classList.contains("folder")) {
    bmFolderId = d.folder || null; renderBookmarks();
  } else if (d.bmMenu) {
    bookmarkMenu(el, d.bmMenu);
  } else if (d.bmOrganise !== undefined) {
    showMenu(el, [
      { label: (bmSort === "name" ? "✓ " : "") + "Sort by name",
        run: () => { bmSort = "name"; renderBookmarks(); } },
      { label: (bmSort === "date" ? "✓ " : "") + "Sort by date added",
        run: () => { bmSort = "date"; renderBookmarks(); } },
      "-",
      { label: "Paste bookmark", disabled: !bmClipboard, run: pasteBookmark },
      { label: "Add bookmark…", run: () => $("bm-add-toggle").click() },
      { label: "Import bookmarks…", run: () => $("bm-import").click() },
      { label: "Export bookmarks", run: () => $("bm-export").click() },
    ]);
  } else if (d.histMenu) {
    historyMenu(el, d.histMenu);
  } else if (d.histClearSelection !== undefined) {
    histSelected.clear(); renderHistory();
  } else if (d.histRemoveSelected !== undefined && api?.history) {
    await removeHistoryUrls([...histSelected]);
  } else if (d.readToggle) {
    const i = reading.find(x => x.id === d.readToggle);
    if (i) {
      i.read = !i.read;
      try { await saveReading(); clearActionError("reading"); }
      catch (err) {
        i.read = !i.read; renderReading();
        showActionError("reading", `Could not save that change: ${errText(err)}`);
      }
    }
  } else if (d.readDel) {
    const prevReading = reading;
    reading = reading.filter(x => x.id !== d.readDel);
    try { await saveReading(); clearActionError("reading"); }
    catch (err) {
      reading = prevReading; renderReading();
      showActionError("reading",
        `Could not remove that item: ${errText(err)} It has not been removed.`);
    }
  } else if (d.rssDel) {
    const prevFeeds = feeds;
    feeds = feeds.filter(f => f.id !== d.rssDel);
    try { await saveFeeds(); clearActionError("rss"); }
    catch (err) {
      feeds = prevFeeds; renderFeeds();
      showActionError("rss",
        `Could not unsubscribe from that feed: ${errText(err)} It has not been removed.`);
    }
  } else if (d.rssRefresh) {
    const f = feeds.find(x => x.id === d.rssRefresh);
    if (!f) return;
    el.disabled = true; el.textContent = "Refreshing…";
    try {
      if (!await ensureFeedPermission(f.url)) throw new Error("permission not granted");
      await fetchFeed(f);
    } catch (err) { f.error = err.message; }
    try { await saveFeeds(); clearActionError("rss"); }
    catch (err) {
      renderFeeds();
      showActionError("rss", `That feed update could not be saved: ${errText(err)}`);
    }
  }
});

document.addEventListener("change", e => {
  const box = e.target.closest("[data-hist-check]");
  if (!box) return;
  if (box.checked) histSelected.add(box.dataset.histCheck);
  else histSelected.delete(box.dataset.histCheck);
  // Update the selection bar in place: a full re-render would drop
  // keyboard focus from the checkbox just ticked.
  const bar = document.querySelector(".select-bar");
  if (bar && histSelected.size)
    bar.querySelector("span").textContent = `${histSelected.size} selected`;
  else if (bar) bar.remove();
  else if (histSelected.size) {
    const keepY = scrollY; renderHistory();
    if (scrollY !== keepY) scrollTo(0, keepY);
    document.querySelector(
      `[data-hist-check="${CSS.escape(box.dataset.histCheck)}"]`)?.focus();
  }
});
$("bm-add-toggle").addEventListener("click", () => {
  if (bmEditingId) { setBmFormMode(null); $("bm-form").reset(); }
  $("bm-form").hidden = !$("bm-form").hidden;
  if (!$("bm-form").hidden) $("bm-url").focus();
});
$("bm-cancel").addEventListener("click", () => {
  $("bm-form").hidden = true; setBmFormMode(null); $("bm-form").reset();
});
$("bm-form").addEventListener("submit", async e => {
  e.preventDefault();
  if (!api?.bookmarks) {
    showActionError("bookmarks",
      "Bookmarks can only be added inside Oxide Browser. Your entries are still here.");
    return;
  }
  const url = $("bm-url").value.trim();
  if (bmEditingId) {
    let parsed;
    try { parsed = new URL(url); } catch { parsed = null; }
    if (!parsed || !/^https?:$/.test(parsed.protocol)) {
      showActionError("bookmarks",
        "That address is not a web address, so the bookmark was not changed.");
      return;
    }
    const id = bmEditingId, before = bmAll.find(x => x.id === id);
    try {
      await api.bookmarks.update(id,
        { title: $("bm-title").value.trim() || hostOf(parsed.href), url: parsed.href });
      const folder = $("bm-folder").value;
      if (folder && before && folder !== before.parentId)
        await api.bookmarks.move(id, { parentId: folder });
      const tags = Core ? Core.parseTags($("bm-tags").value) : [];
      if (tags.length) bmTags[id] = tags; else delete bmTags[id];
      await saveBmTags();
      clearActionError("bookmarks");
    } catch (err) {
      showActionError("bookmarks",
        `Could not save those changes: ${errText(err)} Your entries are still here.`);
      loadBookmarks(); return;
    }
    setBmFormMode(null); $("bm-form").reset(); $("bm-form").hidden = true;
    loadBookmarks(); return;
  }
  let created;
  try {
    created = await api.bookmarks.create({
      title: $("bm-title").value.trim() || hostOf(url),
      url, parentId: $("bm-folder").value || undefined
    });
  } catch (err) {
    // Keep the form open with everything typed, so nothing is lost.
    showActionError("bookmarks",
      `Could not save that bookmark: ${errText(err)} Your entries are still here — try again.`);
    return;
  }
  const tags = Core ? Core.parseTags($("bm-tags").value) : [];
  if (created && tags.length) {
    bmTags[created.id] = tags;
    try { await saveBmTags(); }
    catch (err) {
      // The bookmark itself saved; resetting avoids a duplicate on retry.
      delete bmTags[created.id];
      showActionError("bookmarks",
        `Bookmark saved, but its tags could not be saved: ${errText(err)}`);
    }
  } else clearActionError("bookmarks");
  $("bm-form").reset(); $("bm-form").hidden = true;
  loadBookmarks();
});
$("bm-export").addEventListener("click", () => {
  const blob = new Blob([JSON.stringify(
    bmAll.map(b => ({ title: b.title, url: b.url, folder: b.folderName, tags: bmTags[b.id] || [], dateAdded: b.dateAdded })),
    null, 2)], { type: "application/json" });
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob);
  a.download = "oxide-bookmarks.json";
  a.click();
  URL.revokeObjectURL(a.href);
});

$("hist-clear").addEventListener("click", async () => {
  if (!api?.history) return;
  const range = $("hist-range").value;
  const label = { hour: "the last hour", day: "the last 24 hours", week: "the last 7 days", all: "all time" }[range];
  if (!confirm(`Clear browsing history for ${label}? This cannot be undone.`)) return;
  const now = Date.now();
  const start = { hour: now - 3600e3, day: now - 86400e3, week: now - 7 * 86400e3, all: 0 }[range];
  try {
    await api.history.deleteRange({ startTime: start, endTime: now });
    clearActionError("history");
    loadHistory();
  } catch (err) {
    showActionError("history",
      `Could not clear browsing history for ${label}: ${errText(err)} Nothing was cleared.`);
  }
});

document.querySelectorAll("[data-read-filter]").forEach(b =>
  b.addEventListener("click", () => {
    readFilter = b.dataset.readFilter;
    document.querySelectorAll("[data-read-filter]").forEach(x =>
      x.classList.toggle("active", x === b));
    renderReading();
  }));
$("read-add-current").addEventListener("click", async () => {
  const hint = $("read-hint");
  if (!libStore) return;
  const lastWebTab = await libStore.get("lastWebTab");
  if (!lastWebTab || !/^https?:/i.test(lastWebTab.url)) {
    hint.textContent = "Open a web page first, then come back here to save it. Private and Tor pages cannot be saved.";
    hint.hidden = false; return;
  }
  if (reading.some(i => i.url === lastWebTab.url)) {
    hint.textContent = `“${lastWebTab.title}” is already in your Reading List.`;
    hint.hidden = false; return;
  }
  hint.hidden = true;
  const item = { id: Date.now().toString(36), title: lastWebTab.title,
    url: lastWebTab.url, addedAt: Date.now(), read: false };
  reading.unshift(item);
  try { await saveReading(); clearActionError("reading"); }
  catch (err) {
    reading = reading.filter(x => x !== item);
    renderReading();
    showActionError("reading", `Could not save that page: ${errText(err)}`);
  }
});

$("rss-form").addEventListener("submit", async e => {
  e.preventDefault();
  const hint = $("rss-hint");
  let url = "";
  try {
    const u = new URL($("rss-url").value.trim());
    if (!/^https?:$/.test(u.protocol) || u.href.length > 4096)
      throw new Error("bad url");
    u.username = ""; u.password = ""; url = u.href;
  } catch {
    hint.textContent = "Enter a full http or https feed address.";
    hint.hidden = false; return;
  }
  if (feeds.length >= 100) {
    hint.textContent = "You have 100 feeds already — remove one first.";
    hint.hidden = false; return;
  }
  if (feeds.some(f => f.url === url)) {
    hint.textContent = "You are already subscribed to this feed.";
    hint.hidden = false; return;
  }
  const feed = { id: Date.now().toString(36), url, title: "", items: [], lastFetched: null, error: "" };
  feeds.unshift(feed);
  $("rss-form").reset();
  try {
    if (!await ensureFeedPermission(url))
      throw new Error("permission to fetch this site was not granted");
    await fetchFeed(feed);
    hint.hidden = true;
  } catch (err) {
    feed.error = err.message;
    hint.textContent = `Subscribed, but the first fetch failed: ${err.message}. Use Refresh to try again.`;
    hint.hidden = false;
  }
  try { await saveFeeds(); }
  catch (err) {
    renderFeeds();
    showActionError("rss",
      `That subscription could not be saved on this device: ${errText(err)}`);
  }
});
$("rss-refresh").addEventListener("click", async () => {
  for (const f of feeds) {
    try {
      if (!await ensureFeedPermission(f.url)) throw new Error("permission not granted");
      await fetchFeed(f);
    } catch (err) { f.error = err.message; }
  }
  try { await saveFeeds(); clearActionError("rss"); }
  catch (err) {
    renderFeeds();
    showActionError("rss", `Feed updates could not be saved: ${errText(err)}`);
  }
});

/* Live updates while the Library tab is open */
if (api) {
  api.bookmarks?.onCreated?.addListener(loadBookmarks);
  api.bookmarks?.onRemoved?.addListener(loadBookmarks);
  api.history?.onVisited?.addListener(loadHistory);
  api.storage.onChanged.addListener(changes => {
    // Values are ciphertext envelopes now: reload through the store.
    if (changes["oxideEnc:readingList"]) loadReading();
    if (changes["oxideEnc:rssFeeds"]) loadFeeds();
    if (changes["oxideEnc:bookmarkTags"])
      loadBmTags().then(renderBookmarks);
    if (changes["oxideEnc:pageWatches"]) loadWatches();
  });
}

// Open on the panel in the address (#history etc.) straight away, and
// follow later hash changes (same-document navigation included).
const panelFromHash = () => location.hash.replace("#", "");
if (TITLES[panelFromHash()]) showPanel(panelFromHash());
addEventListener("hashchange", () => {
  if (TITLES[panelFromHash()] && panelFromHash() !== panel)
    showPanel(panelFromHash());
});
(async () => {
  await loadFavicons();
  await Promise.allSettled([loadBmTags(), loadBookmarks(), loadHistory(), loadReading(), loadWatches(), loadFeeds()]);
  const start = location.hash.replace("#", "");
  showPanel(TITLES[start] ? start : "bookmarks");
})();

/* ---------------- Bookmark import (HTML / JSON file) ---------------- */
$("bm-import").addEventListener("click", () => $("bm-import-file").click());
$("bm-import-file").addEventListener("change", async (e) => {
  const file = e.target.files[0];
  e.target.value = "";
  const hint = $("bm-hint");
  const say = (msg) => { hint.textContent = msg; hint.hidden = false; };
  if (!file) return;
  if (!api?.bookmarks) { say("Import runs inside Oxide Browser."); return; }
  try {
    if (file.size > 16 * 1024 * 1024)
      throw new Error("That bookmark file is too large.");
    const tree = OxideBookmarkImport.parseBookmarkFile(await file.text(), file.name);
    const existing = new Set(bmAll.map(b => b.url));
    let added = 0, skipped = 0;
    const walk = async (nodes, parentId) => {
      for (const node of nodes) {
        if (node.url) {
          if (existing.has(node.url)) { skipped++; continue; }
          await api.bookmarks.create({ title: node.title, url: node.url, parentId });
          existing.add(node.url); added++;
        } else {
          const folder = await api.bookmarks.create({ title: node.title, parentId });
          await walk(node.children || [], folder.id);
        }
      }
    };
    // Import under Other Bookmarks so nothing lands on the toolbar unasked.
    const other = bmFolders.find(f => f.id === "unfiled_____") || bmFolders[0];
    await walk(tree, other ? other.id : undefined);
    await loadBookmarks();
    say(`Imported ${added} bookmark${added === 1 ? "" : "s"} from ${file.name}` +
      (skipped ? ` (${skipped} already saved, skipped).` : "."));
  } catch (err) {
    say(`Import failed: ${err.message || err}`);
  }
});

/* ---------------- RSS discovery from the current site ---------------- */
$("rss-discover").addEventListener("click", async () => {
  const hint = $("rss-hint");
  const say = (msg) => { hint.textContent = msg; hint.hidden = false; };
  if (!libStore) { say("Feed discovery runs inside Oxide Browser."); return; }
  const lastWebTab = await libStore.get("lastWebTab");
  if (!lastWebTab?.url) { say("Open a website first, then come back here to find its feeds."); return; }
  say(`Looking for feeds on ${hostOf(lastWebTab.url)}…`);
  try {
    if (!await ensureFeedPermission(lastWebTab.url))
      throw new Error("permission to fetch this site was not granted");
    const doc = new DOMParser().parseFromString(
      await fetchCappedText(lastWebTab.url), "text/html");
    const found = [...doc.querySelectorAll(
      'link[rel~="alternate"][type*="rss"], link[rel~="alternate"][type*="atom"], link[rel~="alternate"][type*="xml"]')]
      .map(l => ({ title: l.getAttribute("title") || "Feed",
        url: new URL(l.getAttribute("href"), lastWebTab.url).href }))
      .filter(f => /^https?:/i.test(f.url));
    if (!found.length) {
      say(`No RSS or Atom feed advertised by ${hostOf(lastWebTab.url)}. You can still paste a feed address above.`);
      return;
    }
    hint.hidden = false;
    hint.textContent = "";
    const label = document.createElement("span");
    label.textContent = `Feeds on ${hostOf(lastWebTab.url)}: `;
    hint.appendChild(label);
    for (const f of found) {
      const b = document.createElement("button");
      b.className = "ghost"; b.type = "button";
      b.textContent = feeds.some(x => x.url === f.url)
        ? `${f.title} (subscribed)` : `Subscribe: ${f.title}`;
      b.disabled = feeds.some(x => x.url === f.url);
      b.addEventListener("click", async () => {
        $("rss-url").value = f.url;
        $("rss-form").requestSubmit();
        b.disabled = true; b.textContent = `${f.title} (subscribed)`;
      });
      hint.appendChild(b);
    }
  } catch (err) {
    say(`Could not look for feeds: ${err.message || err}`);
  }
});
/* PC-fix27 items 18/23: broken favicon -> letter; add-bookmark form
   closes on Escape / outside click when empty. */
document.addEventListener("error", e => {
  const img = e.target.closest?.("img[data-fav-fallback]");
  if (img) img.replaceWith(Object.assign(document.createElement("span"),
    { className: "letter", textContent: img.dataset.favFallback }));
}, true);
document.addEventListener("click", e => {
  const form = $("bm-form");
  if (!form || form.hidden || form.contains(e.target) ||
      e.target.closest("#bm-add-toggle")) return;
  if (!$("bm-title").value.trim() && !$("bm-url").value.trim())
    form.hidden = true;
}, true);
document.addEventListener("keydown", e => {
  if (e.key === "Escape" && !$("bm-form").hidden) { $("bm-form").hidden = true; setBmFormMode(null); $("bm-form").reset(); }
});
