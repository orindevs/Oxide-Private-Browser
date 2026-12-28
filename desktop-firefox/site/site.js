"use strict";
/* Oxide Site: controls, boosts, permissions, certificate/domain.
   Real wiring: browser.tabs / cookies / browsingData / storage; blocking and
   boost injection live in background.js (webRequest + tabs.insertCSS). */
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
    try { return JSON.parse(localStorage.getItem("oxide-site:" + key)) ?? fallback; }
    catch { return fallback; }
  },
  async set(key, value) {
    // Writes must land in extension storage: the background engine
    // reads there, so a localStorage fallback would look saved while
    // changing nothing. Fail plainly instead; callers revert their
    // switch/button and say so.
    if (!api?.storage?.local)
      throw new Error("extension storage unavailable");
    return api.storage.local.set({ [key]: value });
  },
};
const PREVIEW = "Preview only — this change was not saved or applied. " +
  "Open Site controls from the Oxide toolbar.";
const saveError = (what) => api?.storage?.local
  ? `Couldn't save ${what}, so it is back where it was. Try again.`
  : PREVIEW;

const LOAD_RULES = [
  ["blockScripts", "Block JavaScript", "Stops this site's scripts. Many sites will break — that is the point of the switch.",
   '<path d="m8 6-6 6 6 6M16 6l6 6-6 6"/>'],
  ["blockImages", "Block images", "Text-only loading. Saves data and removes image trackers.",
   '<rect x="3" y="3" width="18" height="18" rx="2"/><circle cx="9" cy="9" r="2"/><path d="m21 15-4.5-4.5L6 21"/>'],
  ["blockMedia", "Block audio & video", "No media files load, so nothing can autoplay.",
   '<path d="m10 8 6 4-6 4V8z"/><rect x="3" y="4" width="18" height="16" rx="2"/>'],
  ["blockThirdParty", "Block third-party requests", "Only this site's own domain may load anything. Embeds and trackers stop here.",
   '<circle cx="12" cy="12" r="10"/><path d="m4.9 4.9 14.2 14.2"/>'],
  ["httpsUpgrade", "Always use HTTPS here", "Upgrades this site's plain-HTTP requests to HTTPS before they leave.",
   '<rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>'],
];
const BOOSTS = [
  ["darken", "Darken", "A dark version of bright sites, images kept true to colour.",
   '<path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8Z"/>'],
  ["largerText", "Larger text", "Bigger type and looser lines, without zooming the layout.",
   '<path d="M4 7V5h16v2M12 5v14M9 19h6"/>'],
  ["readingWidth", "Comfortable width", "Keeps paragraphs at a readable line length.",
   '<path d="M4 6h16M4 12h10M4 18h13"/>'],
  ["hideSticky", "Hide sticky bars", "Removes headers and banners that follow you down the page.",
   '<rect x="3" y="4" width="18" height="5" rx="1"/><path d="M5 14h14M5 19h9"/>'],
  ["reduceMotion", "Reduce motion", "Stops animations, transitions and smooth scrolling.",
   '<path d="M13 2 4.5 13.5H11L9.5 22 19 10h-6.5L13 2z"/><path d="m3 3 18 18"/>'],
  ["contrast", "High contrast", "Black background, white text, ember links.",
   '<circle cx="12" cy="12" r="10"/><path d="M12 2a10 10 0 0 1 0 20z" fill="currentColor" stroke="none"/>'],
];
const PERMS = [
  ["camera", "Camera", "Video calls and scanning.", "ask", '<path d="m22 8-6 4 6 4V8z"/><rect x="2" y="6" width="14" height="12" rx="2"/>'],
  ["microphone", "Microphone", "Calls and voice notes.", "ask", '<rect x="9" y="2" width="6" height="12" rx="3"/><path d="M5 10a7 7 0 0 0 14 0M12 19v3"/>'],
  ["location", "Location", "Where you are. Blocked unless you allow a site.", "block", '<path d="M20 10c0 6-8 12-8 12S4 16 4 10a8 8 0 0 1 16 0z"/><circle cx="12" cy="10" r="3"/>'],
  ["notifications", "Notifications", "Sites asking to ping you. Blocked by default.", "block", '<path d="M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9M10.3 21a2 2 0 0 0 3.4 0"/>'],
  ["autoplay", "Autoplay sound", "Audio or video that starts on its own.", "block", '<path d="M11 5 6 9H2v6h4l5 4zM15.5 8.5a5 5 0 0 1 0 7M18.5 5.5a9 9 0 0 1 0 13"/>'],
  ["popups", "Pop-ups & redirects", "New windows a site opens without your tap.", "block", '<rect x="3" y="5" width="14" height="14" rx="2"/><path d="M17 5h3a1 1 0 0 1 1 1v3M21 5l-7 7"/>'],
  ["clipboard", "Clipboard", "Reading what you copied.", "ask", '<rect x="8" y="2" width="8" height="4" rx="1"/><path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"/>'],
  ["sensors", "Motion sensors", "Device movement and orientation.", "block", '<path d="M5 12a7 7 0 0 1 14 0M8.5 12a3.5 3.5 0 0 1 7 0"/><circle cx="12" cy="12" r="1.4"/>'],
];

let webTabs = [];        // real open http(s) tabs
let current = null;      // selected tab {id,url,title,favIconUrl,mutedInfo,pinned,incognito}
let origin = null;       // https://host
let host = null;
let clearArmedFor = null; // origin the Clear button is armed for (two-tap)
let clearArmTimer = null;

const SHARED_SUFFIXES = ["github.io","gitlab.io","pages.dev",
  "workers.dev","vercel.app","netlify.app","herokuapp.com",
  "appspot.com","firebaseapp.com","web.app","blogspot.com",
  "wordpress.com","s3.amazonaws.com","azurewebsites.net","fly.dev",
  "render.com","onrender.com","deno.dev","run.app","r2.dev"];
// Cookie scope: for shared-hosting suffixes the registrable domain
// is the suffix itself, so counting/clearing by it would touch
// every tenant. Use the exact host there.
function cookieDomain(h) {
  const host = String(h || "").toLowerCase();
  if (SHARED_SUFFIXES.some((sfx) => host === sfx ||
      host.endsWith("." + sfx))) return host;
  return registrable(host);
}
const hostLabel = (o) => {
  try { return new URL(o).hostname; } catch { return String(o).slice(0, 80); }
};
let torStoreId = undefined;
async function currentIsTor() {
  if (!current) return false;
  if ((host || "").endsWith(".onion")) return true;
  if (!current.cookieStoreId || !api?.contextualIdentities) return false;
  if (torStoreId === undefined) {
    try {
      const ids = await api.contextualIdentities.query({});
      const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
      torStoreId = tor ? tor.cookieStoreId : null;
    } catch { torStoreId = null; }
  }
  return !!torStoreId && current.cookieStoreId === torStoreId;
}
function registrable(h) {
  if (!h) return h;
  const parts = h.replace(/^www\./, "").split(".");
  const twoLevel = ["co.uk", "org.uk", "com.au", "co.nz", "co.jp", "com.br", "co.in", "com.pk", "com.ae"];
  if (parts.length > 2 && twoLevel.includes(parts.slice(-2).join(".")))
    return parts.slice(-3).join(".");
  return parts.length > 2 ? parts.slice(-2).join(".") : h.replace(/^www\./, "");
}
const icon = (p) => `<svg viewBox="0 0 24 24">${p}</svg>`;
function status(id, msg) { const el = $(id); if (el) el.textContent = msg;
  if (msg) window.OxideState?.announce(msg); }

async function loadTabs() {
  if (!api?.tabs?.query) return;
  let tabs;
  try { tabs = await api.tabs.query({}); }
  catch { return; /* keep last known tabs; controls stay honest below */ }
  webTabs = tabs.filter((t) => /^https?:/.test(t.url || ""));
  // Most recently used web tab that is not this page.
  webTabs.sort((a, b) => (b.lastAccessed || 0) - (a.lastAccessed || 0));
  current = webTabs[0] || null;
  if (current) {
    const u = new URL(current.url);
    origin = u.origin; host = u.hostname;
  }
}

function setClearLabel(text) {
  const btn = $("#clearData");
  if (!btn) return;
  // Keep the icon: only the trailing text node changes.
  const node = [...btn.childNodes].reverse()
    .find((n) => n.nodeType === 3 && n.textContent.trim());
  if (node) node.textContent = text;
  else btn.append(document.createTextNode(text));
}
function disarmClear() {
  clearArmedFor = null;
  clearTimeout(clearArmTimer);
  setClearLabel("Clear cookies & site data");
}

function renderSiteHead() {
  // A confirm armed for one site must never fire on another.
  if (clearArmedFor && clearArmedFor !== origin) disarmClear();
  const picker = $("#tabPicker");
  if (webTabs.length > 1) {
    picker.hidden = false;
    picker.innerHTML = webTabs.map((t) => {
      const h = new URL(t.url).hostname;
      const label = t.title && t.title.trim().toLowerCase() !== h.toLowerCase()
        ? `${h} — ${t.title.trim().slice(0, 60)}` : h;
      return `<option value="${t.id}" ${current && t.id === current.id ? "selected" : ""}>${esc(label)}</option>`;
    }).join("");
  } else picker.hidden = true;

  if (!current) return;
  const u = new URL(current.url);
  $("#siteHost").textContent = host;
  $("#siteHost").title = host; /* full host when ellipsised */
  $("#siteTitle").textContent =
    current.title && current.title.trim().toLowerCase() !== host.toLowerCase()
      ? current.title : "";
  $("#siteTitle").title = $("#siteTitle").textContent;
  $("#controlsHost").textContent = host;
  $("#boostsHost").textContent = host;
  const chip = $("#schemeChip");
  if (u.protocol === "https:") { chip.className = "chip ok"; chip.innerHTML = icon('<rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>') + "HTTPS"; }
  else { chip.className = "chip warn"; chip.textContent = "Not secure (HTTP)"; }
  if (current.incognito) chip.textContent += " · Private";
  if (current.favIconUrl &&
      /^(https?:|data:image\/|moz-extension:)/i.test(current.favIconUrl) &&
      current.favIconUrl.length <= 4096)
    $("#favBox").innerHTML = `<img src="${esc(current.favIconUrl)}" alt="" width="20" height="20" data-fav-fallback="${esc((host[0] || "?").toUpperCase())}">`;
  $("#muteTab").querySelector("span").textContent = current.mutedInfo?.muted ? "Unmute tab" : "Mute tab";
  $("#pinTab").querySelector("span").textContent = current.pinned ? "Unpin tab" : "Pin tab";
  $("#dHost").textContent = host;
  $("#dDomain").textContent = registrable(host);
  $("#dScheme").textContent = u.protocol.replace(":", "").toUpperCase();
  $("#dPort").textContent = u.port || (u.protocol === "https:" ? "443 (default)" : "80 (default)");
}

/* ---------- site controls ---------- */
async function renderControls() {
  const rules = await store.get("siteRules", {});
  const mine = (origin && rules[origin]) || {};
  $("#loadRows").innerHTML = LOAD_RULES.map(([key, name, desc, ic]) => `
    <div class="row"><span class="ic">${icon(ic)}</span>
      <div class="tx"><strong>${name}</strong><span>${desc}</span></div>
      <label class="switch"><input type="checkbox" data-rule="${key}" ${mine[key] ? "checked" : ""} ${origin ? "" : "disabled"}><i></i></label>
    </div>`).join("");
  document.querySelectorAll("[data-rule]").forEach((el) =>
    el.addEventListener("change", async () => {
      const intended = el.checked;
      el.disabled = true;
      try {
        const all = await store.get("siteRules", {});
        all[origin] = { ...(all[origin] || {}), [el.dataset.rule]: intended };
        if (!Object.values(all[origin]).some(Boolean)) delete all[origin];
        await store.set("siteRules", all);
        status("#controlsStatus", `Saved for ${host}. Reload the site to apply.`);
        renderRulesList(all);
      } catch {
        el.checked = !intended;
        status("#controlsStatus", saveError("that rule"));
      } finally { el.disabled = false; }
    }));
  renderRulesList(rules);
  renderCookies();
}
function renderRulesList(rules) {
  const entries = Object.entries(rules || {});
  $("#rulesList").innerHTML = entries.length ? entries.map(([o, r]) => {
    const on = LOAD_RULES.filter(([k]) => r[k]).map(([, n]) => n.replace(/^Block |^Always use /, ""));
    return `<div class="list-row"><span class="grow"><strong>${esc(hostLabel(o))}</strong>
      <span class="muted"> — ${esc(on.join(", "))}</span></span>
      <button class="btn sm" data-clear-rule="${esc(o)}">Reset</button></div>`;
  }).join("") : `<div class="empty">No site rules yet. Turn something off above and the site will appear here.</div>`;
  document.querySelectorAll("[data-clear-rule]").forEach((b) =>
    b.addEventListener("click", async () => {
      b.disabled = true;
      try {
        const all = await store.get("siteRules", {});
        delete all[b.dataset.clearRule];
        await store.set("siteRules", all);
        await renderControls();
        status("#controlsStatus", "Rules reset. Reload the site to apply.");
      } catch {
        b.disabled = false;
        status("#controlsStatus", saveError("that reset"));
      }
    }));
}
async function renderCookies() {
  if (!host) return;
  if (!api?.cookies?.getAll) {
    $("#cookieDesc").textContent =
      "Cookie count isn't available here, so Oxide can't show how many are stored.";
    return;
  }
  try {
    const cookies = await api.cookies.getAll({ domain: cookieDomain(host) });
    $("#cookieDesc").textContent =
      `${cookies.length} cookie${cookies.length === 1 ? "" : "s"} stored for ${registrable(host)} on this device.`;
  } catch {
    $("#cookieDesc").textContent =
      `Couldn't count the cookies stored for ${cookieDomain(host)}.`;
  }
}

/* ---------- boosts ---------- */
async function renderBoosts() {
  const boosts = await store.get("boosts", {});
  const mine = (origin && boosts[origin]) || {};
  $("#boostGrid").innerHTML = BOOSTS.map(([key, name, desc, ic]) => `
    <div class="boost ${mine[key] ? "on" : ""}"><div class="top"><span class="ic">${icon(ic)}</span>
      <label class="switch"><input type="checkbox" data-boost="${key}" ${mine[key] ? "checked" : ""} ${origin ? "" : "disabled"}><i></i></label></div>
      <strong>${name}</strong><p>${desc}</p></div>`).join("");
  document.querySelectorAll("[data-boost]").forEach((el) =>
    el.addEventListener("change", async () => {
      const intended = el.checked;
      el.disabled = true;
      try {
        const all = await store.get("boosts", {});
        all[origin] = { ...(all[origin] || {}), [el.dataset.boost]: intended };
        await store.set("boosts", all);
      } catch {
        el.checked = !intended;
        el.closest(".boost").classList.toggle("on", !intended);
        status("#boostsStatus", saveError("that boost"));
        el.disabled = false;
        return;
      }
      el.closest(".boost").classList.toggle("on", intended);
      el.disabled = false;
      // Saved is confirmed; updating open tabs is not — the
      // background swallows per-tab injection failures, so never
      // claim the open tabs changed.
      const asked = await applyBoosts();
      status("#boostsStatus", intended
        ? (asked
          ? `On for ${host} and saved for every future visit. If an open tab doesn't change, reload it.`
          : `On for ${host} and saved for every future visit, but its open tabs couldn't be updated. Reload them to apply.`)
        : `Off for ${host}. Reload the site to see it as published.`);
    }));
  $("#customCss").value = mine.customCss || "";
  renderZap(mine.zap || []);
}
function renderZap(selectors) {
  $("#zapList").innerHTML = selectors.length ? selectors.map((s, i) => `
    <div class="list-row"><span class="grow" title="${esc(s)}">${esc(s)}</span>
    <button class="btn sm" data-unzap="${i}">Show again</button></div>`).join("")
    : `<div class="empty">Nothing hidden on this site yet.</div>`;
  document.querySelectorAll("[data-unzap]").forEach((b) =>
    b.addEventListener("click", async () => {
      b.disabled = true;
      try {
        const all = await store.get("boosts", {});
        if (!all[origin]?.zap) throw new Error("nothing hidden");
        all[origin].zap.splice(Number(b.dataset.unzap), 1);
        await store.set("boosts", all);
        renderZap(all[origin].zap);
        status("#boostsStatus", "Removed. Reload the site to bring it back.");
      } catch {
        b.disabled = false;
        status("#boostsStatus", saveError("that removal"));
      }
    }));
}
// True only when the apply message was delivered and answered. Even
// then the background may have failed on a restricted tab, so callers
// say "saved; reload if it doesn't show", never "applied".
async function applyBoosts() {
  if (!api?.runtime?.sendMessage || !origin) return false;
  try {
    await api.runtime.sendMessage({ type: "oxide-apply-boosts", origin });
    return true;
  } catch { return false; }
}

/* ---------- permissions ---------- */
async function renderPerms() {
  const saved = await store.get("permDefaults", {});
  $("#permRows").innerHTML = PERMS.map(([key, name, desc, def, ic]) => {
    const val = saved[key] || def;
    return `<div class="row"><span class="ic">${icon(ic)}</span>
      <div class="tx"><strong>${name}</strong><span>${desc}</span></div>
      <div class="seg" data-perm="${key}" role="group" aria-label="${name}">
        ${["ask", "block", "allow"].map((v) =>
          `<button data-val="${v}" class="${val === v ? "on" + (v === "block" ? " block" : "") : ""}">${v[0].toUpperCase() + v.slice(1)}</button>`).join("")}
      </div></div>`;
  }).join("");
  document.querySelectorAll("[data-perm] button").forEach((b) =>
    b.addEventListener("click", async () => {
      const key = b.parentElement.dataset.perm;
      const prev = b.parentElement.querySelector("button.on");
      b.disabled = true;
      try {
        const all = await store.get("permDefaults", {});
        all[key] = b.dataset.val;
        await store.set("permDefaults", all);
        b.parentElement.querySelectorAll("button").forEach((x) =>
          x.className = x === b ? "on" + (x.dataset.val === "block" ? " block" : "") : "");
        status("#permStatus", "Saved on this device. Applies to sites without their own exception.");
      } catch {
        // Selection only moves after a confirmed save, so the old
        // choice is still showing; just say it didn't save.
        if (prev && !prev.classList.contains("on"))
          prev.className = "on" + (prev.dataset.val === "block" ? " block" : "");
        status("#permStatus", saveError("that permission"));
      } finally { b.disabled = false; }
    }));
  const exc = await store.get("permExceptions", {});
  const rows = Object.entries(exc);
  $("#permExceptions").innerHTML = rows.length ? rows.map(([o, p]) => `
    <div class="list-row"><span class="grow"><strong>${esc(hostLabel(o))}</strong>
    <span class="muted"> — ${esc(Object.entries(p).map(([k, v]) => `${k}: ${v}`).join(", "))}</span></span>
    <button class="btn sm" data-clear-exc="${esc(o)}">Remove</button></div>`).join("")
    : `<div class="empty">No exceptions yet. When a site asks and you answer “always”, it will be listed here.</div>`;
  document.querySelectorAll("[data-clear-exc]").forEach((b) =>
    b.addEventListener("click", async () => {
      b.disabled = true;
      try {
        const all = await store.get("permExceptions", {});
        delete all[b.dataset.clearExc];
        await store.set("permExceptions", all);
        await renderPerms();
        status("#permStatus", "Exception removed.");
      } catch {
        b.disabled = false;
        status("#permStatus", saveError("that removal"));
      }
    }));
}

/* ---------- certificate & WHOIS ---------- */
async function renderCert() {
  const certs = await store.get("certs", {});
  let certKey = host;
  try { const u = new URL(current.url);
    certKey = u.port ? u.hostname + ":" + u.port : u.hostname;
  } catch { /* host key */ }
  const c = host && (certs[certKey] || certs[host]);
  if (!c) return;
  const chip = $("#certChip");
  const valid = c.state === "secure";
  chip.className = "chip " + (valid ? "ok" : "warn");
  chip.innerHTML = icon('<rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/>') +
    (valid ? "Secure connection" : esc(c.state || "Connection"));
  $("#certDesc").textContent = `Certificate presented by ${host} when it loaded.`;
  const fmt = (t) => t ? new Date(t).toLocaleDateString(undefined,
    { year: "numeric", month: "short", day: "numeric" }) : "—";
  $("#certBody").innerHTML = `<dl class="kv">
    <dt>Issued to</dt><dd>${esc(c.subject || host)}</dd>
    <dt>Issued by</dt><dd>${esc(c.issuer || "—")}</dd>
    <dt>Valid</dt><dd>${fmt(c.validFrom)} – ${fmt(c.validTo)}</dd>
    <dt>Protocol</dt><dd>${esc([c.protocol, c.cipher].filter(Boolean).join(" · ") || "—")}</dd>
    <dt>Also covers</dt><dd>${esc((c.sans || []).slice(0, 6).join(", ") || "—")}</dd>
    <dt>SHA-256</dt><dd class="mono">${esc(c.fingerprint || "—")}</dd>
  </dl>`;
}
async function renderWhois() {
  const on = await store.get("whoisOptIn", false);
  $("#whoisToggle").checked = !!on;
  updateWhoisGate();
}
async function updateWhoisGate() {
  const on = $("#whoisToggle").checked;
  // Tor-container clearnet tabs count too: RDAP from here would
  // leak a Tor-visited domain over the clearnet.
  const priv = current?.incognito || await currentIsTor();
  $("#whoisBtn").disabled = !on || !host || priv;
  const chip = $("#whoisChip");
  if (priv && host) { chip.className = "chip warn"; chip.textContent = "Unavailable in Private/Tor"; }
  else if (!on) { chip.className = "chip"; chip.textContent = "Lookup is off"; }
  else { chip.className = "chip ember"; chip.textContent = "Ready — nothing sent yet"; }
}
async function whoisLookup() {
  if (current?.incognito || await currentIsTor()) {
    updateWhoisGate(); return;
  }
  const domain = registrable(host);
  const body = $("#whoisBody");
  if (window.OxideState?.isOffline()) {
    body.innerHTML = `<div class="empty">You appear to be offline, so no lookup was sent. Try again when the connection is back.</div>`;
    status("#certStatus", "Offline — domain lookup not sent.");
    return;
  }
  body.innerHTML = `<div class="empty">Asking the registry about ${esc(domain)}…</div>`;
  try {
    const r = await fetch(`https://rdap.org/domain/${encodeURIComponent(domain)}`,
      { headers: { Accept: "application/rdap+json" },
        credentials: "omit", referrerPolicy: "no-referrer",
        ...(typeof AbortSignal !== "undefined" && AbortSignal.timeout
          ? { signal: AbortSignal.timeout(20000) } : {}) });
    if (!r.ok) throw new Error(`registry answered ${r.status}`);
    if (r.url && !/^https:\/\//i.test(r.url))
      throw new Error("registry redirected off https");
    const text = await r.text();
    if (text.length > 1024 * 1024) throw new Error("registry answer too large");
    const d = JSON.parse(text);
    const ev = (action) => (d.events || []).find((e) => e.eventAction === action)?.eventDate;
    const registrar = (d.entities || [])
      .find((e) => (e.roles || []).includes("registrar"))
      ?.vcardArray?.[1]?.find((v) => v[0] === "fn")?.[3];
    const fmt = (t) => t ? new Date(t).toLocaleDateString(undefined,
      { year: "numeric", month: "short", day: "numeric" }) : "—";
    body.innerHTML = `<dl class="kv">
      <dt>Domain</dt><dd>${esc(d.ldhName || domain)}</dd>
      <dt>Registrar</dt><dd>${esc(registrar || "Not published")}</dd>
      <dt>Registered</dt><dd>${fmt(ev("registration"))}</dd>
      <dt>Expires</dt><dd>${fmt(ev("expiration"))}</dd>
      <dt>Status</dt><dd>${esc((d.status || []).join(", ") || "—")}</dd>
      <dt>Name servers</dt><dd>${esc((d.nameservers || []).map((n) => n.ldhName).join(", ") || "—")}</dd>
    </dl>`;
    status("#certStatus", "Lookup complete. Result is shown only here — it is not stored.");
  } catch (e) {
    body.innerHTML = `<div class="empty">The lookup failed (${esc(e.message)}). Nothing was stored; try again when you are online.</div>`;
  }
}

/* ---------- wiring ---------- */
function route() {
  const name = (location.hash || "#controls").slice(1);
  const valid = ["controls", "boosts", "permissions", "certificate"];
  const show = valid.includes(name) ? name : "controls";
  document.querySelectorAll("[data-screen]").forEach((s) =>
    s.hidden = s.dataset.screen !== show);
  document.querySelectorAll("[data-route]").forEach((a) =>
    a.classList.toggle("on", a.dataset.route === show));
  document.title = { controls: "Site controls — Oxide", boosts: "Boosts — Oxide",
    permissions: "Permissions — Oxide", certificate: "Certificate & domain — Oxide" }[show];
}
window.addEventListener("hashchange", route);

$("#tabPicker").addEventListener("change", async (e) => {
  current = webTabs.find((t) => t.id === Number(e.target.value)) || current;
  const u = new URL(current.url); origin = u.origin; host = u.hostname;
  renderSiteHead();
  renderControls().catch(() => {}); renderBoosts().catch(() => {});
  renderCert().catch(() => {}); updateWhoisGate();
});
$("#reloadTab").addEventListener("click", async () => {
  if (!current || !api?.tabs?.reload) {
    status("#controlsStatus", current ? PREVIEW
      : "Open a website first, then reload it from here.");
    return;
  }
  try { await api.tabs.reload(current.id); }
  catch { status("#controlsStatus", `Couldn't reload ${host}. Try again.`); }
});
$("#muteTab").addEventListener("click", async () => {
  if (!current || !api?.tabs?.update) {
    status("#controlsStatus", current ? PREVIEW
      : "Open a website first.");
    return;
  }
  const muted = !current.mutedInfo?.muted;
  try {
    await api.tabs.update(current.id, { muted });
    current.mutedInfo = { muted }; renderSiteHead();
  } catch {
    status("#controlsStatus",
      `Couldn't ${muted ? "mute" : "unmute"} this tab. Try again.`);
  }
});
$("#pinTab").addEventListener("click", async () => {
  if (!current || !api?.tabs?.update) {
    status("#controlsStatus", current ? PREVIEW
      : "Open a website first.");
    return;
  }
  try {
    await api.tabs.update(current.id, { pinned: !current.pinned });
    current.pinned = !current.pinned; renderSiteHead();
  } catch {
    status("#controlsStatus",
      `Couldn't ${current.pinned ? "unpin" : "pin"} this tab. Try again.`);
  }
});
$("#clearData").addEventListener("click", async (e) => {
  const btn = e.currentTarget;
  if (!origin || !host) {
    status("#controlsStatus",
      "Open a website first — there is no site data to clear here.");
    return;
  }
  // Two-tap confirm: the first tap only arms, naming the site and
  // the sign-out. The second tap, for the same origin, clears.
  if (clearArmedFor !== origin) {
    clearArmedFor = origin;
    setClearLabel(`Tap again to clear ${host}`);
    status("#controlsStatus",
      `This clears cookies and site data for ${host} and signs you ` +
      `out of ${host}. Tap the button again to do it.`);
    clearTimeout(clearArmTimer);
    clearArmTimer = setTimeout(() => {
      if (clearArmedFor === origin) {
        disarmClear();
        status("#controlsStatus", `Nothing was cleared for ${host}.`);
      }
    }, 8000);
    return;
  }
  disarmClear();
  if (!api?.cookies?.getAll && !api?.browsingData?.remove) {
    status("#controlsStatus",
      `Preview only — nothing was cleared for ${host}. ` +
      "Open Site controls from the Oxide toolbar.");
    return;
  }
  btn.disabled = true;
  // Track each half separately so a partial failure is reported as
  // partial, never as "cleared".
  let cookiePart;
  if (!api?.cookies?.getAll || !api?.cookies?.remove) {
    cookiePart = "cookies couldn't be cleared here (no cookie access), " +
      "so you may still be signed in";
  } else {
    try {
      const cookies = await api.cookies.getAll({ domain: cookieDomain(host) });
      let removed = 0, failed = 0;
      for (const c of cookies) {
        const url = `http${c.secure ? "s" : ""}://${c.domain.replace(/^\./, "")}${c.path}`;
        try {
          if (await api.cookies.remove({ url, name: c.name, storeId: c.storeId }))
            removed++;
          else failed++;
        } catch { failed++; }
      }
      cookiePart = failed
        ? `${removed} of ${cookies.length} cookie${cookies.length === 1 ? "" : "s"} cleared, ${failed} couldn't be removed`
        : `${removed} cookie${removed === 1 ? "" : "s"} cleared`;
    } catch {
      cookiePart = "cookies couldn't be cleared";
    }
  }
  let dataPart;
  if (!api?.browsingData?.remove) {
    dataPart = "site data couldn't be cleared here (no site-data access)";
  } else {
    try {
      await api.browsingData.remove({ origins: [origin] },
        { cache: true, localStorage: true, indexedDB: true, serviceWorkers: true });
      dataPart = "site data cleared";
    } catch {
      dataPart = "site data couldn't be cleared";
    }
  }
  btn.disabled = false;
  const done = !cookiePart.includes("couldn't") &&
    !dataPart.includes("couldn't");
  status("#controlsStatus",
    `${done ? "Done for" : "Partly done for"} ${host}: ${cookiePart}; ${dataPart}.` +
    (done ? "" : " Try again for the rest."));
  renderCookies();
});
$("#zoomSeg").addEventListener("click", async (e) => {
  const b = e.target.closest("[data-zoom]"); if (!b) return;
  if (!api?.tabs?.setZoom || !origin) {
    status("#controlsStatus", origin ? PREVIEW : "Open a website first.");
    return;
  }
  const prev = document.querySelector("#zoomSeg button.on");
  const targets = webTabs.filter((t) => new URL(t.url).origin === origin);
  let failed = 0;
  for (const t of targets) {
    try { await api.tabs.setZoom(t.id, Number(b.dataset.zoom)); }
    catch { failed++; }
  }
  if (failed && failed === targets.length) {
    if (prev) document.querySelectorAll("#zoomSeg button")
      .forEach((x) => x.classList.toggle("on", x === prev));
    status("#controlsStatus", `Couldn't change zoom for ${host}. Try again.`);
    return;
  }
  document.querySelectorAll("#zoomSeg button").forEach((x) => x.classList.toggle("on", x === b));
  if (failed)
    status("#controlsStatus",
      `Zoom changed on ${targets.length - failed} of ${targets.length} open ${host} tabs; the rest couldn't be changed.`);
});
$("#saveCss").addEventListener("click", async () => {
  if (!origin) {
    status("#boostsStatus", "Open a website first.");
    return;
  }
  try {
    const all = await store.get("boosts", {});
    all[origin] = { ...(all[origin] || {}),
      customCss: $("#customCss").value.slice(0, 20000) };
    await store.set("boosts", all);
  } catch {
    status("#boostsStatus", saveError("that CSS"));
    return;
  }
  const asked = await applyBoosts();
  status("#boostsStatus", asked
    ? `Saved for ${host}. If an open tab doesn't change, reload it.`
    : `Saved for ${host}, but its open tabs couldn't be updated. Reload them to apply.`);
});
$("#clearCss").addEventListener("click", async () => {
  if (!origin) {
    status("#boostsStatus", "Open a website first.");
    return;
  }
  try {
    const all = await store.get("boosts", {});
    if (all[origin]) delete all[origin].customCss;
    await store.set("boosts", all);
  } catch {
    status("#boostsStatus", saveError("that removal"));
    return;
  }
  $("#customCss").value = "";
  status("#boostsStatus", "Removed. Reload the site to drop the styling.");
});
$("#zapBtn").addEventListener("click", async () => {
  if (!current || !api?.runtime?.sendMessage || !api?.tabs?.update) {
    status("#boostsStatus", current ? PREVIEW : "Open a website first.");
    return;
  }
  try {
    await api.tabs.update(current.id, { active: true });
    await api.runtime.sendMessage({ type: "oxide-zap-start", tabId: current.id, origin });
  } catch {
    status("#boostsStatus",
      `Couldn't start the picker on ${host}. Reload the site and try again.`);
    return;
  }
  // The background swallows picker-injection failures, so this asks
  // rather than asserts the picker is showing.
  status("#boostsStatus",
    "Click the part of the page you want hidden. Esc cancels. " +
    "If no picker appears, reload the site and try again.");
});
$("#whoisToggle").addEventListener("change", async (e) => {
  const intended = e.target.checked;
  try {
    await store.set("whoisOptIn", intended);
  } catch {
    e.target.checked = !intended;
    updateWhoisGate();
    status("#certStatus", saveError("that choice"));
    return;
  }
  updateWhoisGate();
  status("#certStatus", intended
    ? "Lookup enabled. Nothing is sent until you press “Look up domain”."
    : "Lookup off. Oxide will not contact any registry.");
});
$("#whoisBtn").addEventListener("click", (e) =>
  OxideState.busy(e.currentTarget, whoisLookup(), "Looking up domain"));
if (api?.storage?.onChanged)
  api.storage.onChanged.addListener((changes) => {
    if (changes.boosts) renderBoosts().catch(() => {});
    if (changes.certs) renderCert().catch(() => {});
  });

/* Keep the selected site honest as tabs load/close in other tabs. */
let refreshTimer = null;
function scheduleRefresh() {
  clearTimeout(refreshTimer);
  refreshTimer = setTimeout(async () => {
    const prevHost = host;
    await loadTabs();
    renderSiteHead();
    if (host !== prevHost) {
      renderControls().catch(() => {}); renderBoosts().catch(() => {});
    }
    renderCert().catch(() => {}); renderCookies(); updateWhoisGate();
  }, 400);
}
if (api?.tabs?.onUpdated)
  api.tabs.onUpdated.addListener((id, change) => {
    if (change.status === "complete" || change.title || change.favIconUrl)
      scheduleRefresh();
  });
if (api?.tabs?.onRemoved) api.tabs.onRemoved.addListener(scheduleRefresh);

OxideState.busy(document.querySelector("main"), (async () => {
  route();
  await loadTabs();
  renderSiteHead();
  // One section failing to load must not blank the rest.
  const results = await Promise.allSettled(
    [renderControls(), renderBoosts(), renderPerms(), renderCert(), renderWhois()]);
  if (!api?.storage?.local)
    status("#controlsStatus", PREVIEW);
  else if (results.some((r) => r.status === "rejected"))
    status("#controlsStatus",
      "Some site settings couldn't be loaded. Close and reopen Site controls to try again.");
})(), "Loading site controls");
/* PC-fix27 item 18: broken favicon -> letter tile. */
document.addEventListener("error", (e) => {
  const img = e.target.closest?.("img[data-fav-fallback]");
  if (img) img.replaceWith(Object.assign(document.createElement("span"),
    { textContent: img.dataset.favFallback }));
}, true);

/* Chrome whole-row click: label/description toggles the row's switch
   or opens its dropdown (guarded against double-toggle). */
document.addEventListener("click", (e) => {
  if (e.target.closest("button,a,input,select,textarea,label")) return;
  const row = e.target.closest(".row"); if (!row) return;
  const sel = row.querySelector("select");
  if (sel && !sel.disabled) { sel.focus();
    try { sel.showPicker(); } catch { sel.click(); } return; }
  const box = row.querySelector('input[type="checkbox"]');
  if (box && !box.disabled) { box.checked = !box.checked;
    box.dispatchEvent(new Event("change", { bubbles: true })); }
});
