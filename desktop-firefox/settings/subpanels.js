// Oxide Settings — in-window subpanels (Chrome/Brave/Firefox pattern).
// History, Bookmarks, Shield, Identity, Burn, Vault, Downloads, Tools,
// Sync etc. open INSIDE this Settings window: the left nav stays, only
// the right-hand content panel swaps. Nothing here navigates to a
// separate HTML page. Real browser data via WebExtension APIs; choices
// persist on-device in this extension's storage.
"use strict";
(() => {
  const host = document.querySelector("#subpanel");
  if (!host) return;
  const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) =>
    ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  const api = globalThis.browser || null;
  const store = {
    async get() {
      try {
        if (api?.storage?.local)
          return (await api.storage.local.get("oxidePanels")).oxidePanels || {};
      } catch { /* plain page */ }
      try { return JSON.parse(localStorage.getItem("oxidePanels") || "{}"); }
      catch { return {}; }
    },
    async set(patch) {
      const cur = { ...(await store.get()), ...patch };
      try {
        if (api?.storage?.local) { await api.storage.local.set({ oxidePanels: cur }); return cur; }
      } catch { /* plain page */ }
      try { localStorage.setItem("oxidePanels", JSON.stringify(cur)); } catch { /* private */ }
      return cur;
    },
  };
  const fmtDate = (ms) => ms ? new Date(ms).toLocaleDateString(undefined,
    { day: "numeric", month: "short", year: "numeric" }) : "";
  const hostOf = (url) => { try { return new URL(url).hostname.replace(/^www\./, ""); }
    catch { return url || ""; } };
  const letter = (s) => esc((s || "?").trim().charAt(0).toUpperCase() || "?");
  const safeHref = (url) => {
    try {
      const u = new URL(String(url || ""));
      return /^https?:$/.test(u.protocol) ? esc(u.href) : "#";
    } catch { return "#"; }
  };
  // Real site favicon, letter fallback via capture-phase error
  // handler (extension CSP blocks inline onerror).
  const favicon = (url, title) => {
    const host = hostOf(url);
    const hl = host.toLowerCase();
    const privateHost = hl === "localhost" || hl.endsWith(".local") ||
      hl.endsWith(".onion") || hl === "::1" ||
      /^(127|10|0)\./.test(hl) || /^192\.168\./.test(hl) ||
      /^169\.254\./.test(hl) || /^172\.(1[6-9]|2\d|3[01])\./.test(hl) ||
      /^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\./.test(hl);
    return host && /^https?:/.test(url || "") && !privateHost
      ? `<img src="https://${esc(host)}/favicon.ico" alt="" width="20" height="20" data-fallback-letter="${letter(title || host)}">`
      : letter(title || host);
  };
  host.addEventListener("error", (e) => {
    const img = e.target.closest?.("img[data-fallback-letter]");
    if (img) img.replaceWith(document.createTextNode(img.dataset.fallbackLetter));
  }, true);

  const TITLES = {
    history: ["History", "Pages you visited, on this device only. Private and Tor tabs are never saved here."],
    bookmarks: ["Bookmarks", "Everything you saved, stored on this device."],
    library: ["Bookmarks, history & reading list", "Everything you saved, in one place on this device."],
    groups: ["Tab groups & sleeping tabs", "Group tabs together; inactive tabs sleep to save memory."],
    spaces: ["Spaces", "Each Space keeps its own tabs, logins and cookies."],
    profiles: ["Profiles & containers", "Personal and Work, plus containers that wall sites off from each other."],
    shield: ["Oxide Shield", "Ad & tracker blocking, fingerprint identity, tracking, HTTPS-only, cookies and Global Privacy Control."],
    identity: ["Oxide Shield", "Ad & tracker blocking, fingerprint identity, tracking, HTTPS-only, cookies and Global Privacy Control."],
    site: ["Site permissions & controls", "What each site may load, and camera / microphone / location / notification rules."],
    "private-tor": ["Private & Tor windows", "Private forgets everything. Tor also hides your IP address and opens .onion sites."],
    burn: ["Burn", "Clear browsing data now, and choose how far back Burn reaches."],
    vault: ["Passwords & autofill", "Oxide vault, Bitwarden / Vaultwarden fetch-on-tap, or an external manager."],
    list: ["Download list", "Pause, resume and show-in-folder for files you downloaded."],
    tools: ["Extensions, translate, media & tools", "Installed extensions and Oxide tools, in this window."],
    sync: ["Sync between your devices", "Directly, on the same Wi-Fi. No account, no Oxide server, end-to-end encrypted."],
    reader: ["Reader appearance", "Font, size and background for Reader view."],
  };
  let currentParent = "general";

  function shell(id, bodyHtml) {
    const [title, sub] = TITLES[id] || [id, ""];
    host.innerHTML = `
      <div class="sub-head">
        <button type="button" class="back-btn" id="sub-back" aria-label="Back to Settings">&#8249;</button>
        <div><h2>${esc(title)}</h2><p>${esc(sub)}</p></div>
      </div>${bodyHtml}`;
    host.querySelector("#sub-back").addEventListener("click", () => {
      location.hash = "#" + currentParent;
    });
  }
  const toggleRow = (key, label, desc, on) => `
    <div class="row"><div class="grow"><b>${esc(label)}</b><span>${esc(desc)}</span></div>
    <label class="toggle-wrap"><input type="checkbox" data-toggle="${esc(key)}" ${on ? "checked" : ""}>
    <i aria-hidden="true"></i></label></div>`;
  // Panel choices must change behaviour, not just persist: each scope is
  // pushed to the owning Oxide extension by external message (its
  // background whitelists settings@oxide.orin). Vault/Sync scopes are
  // deliberately absent — another agent owns those panels.
  const DISPATCH = {
    shield: ["shield@oxide.orin", "shield"],
    identityToggles: ["identity@oxide.orin", "identity"],
    site: ["site@oxide.orin", "site"],
    tools: ["tools@oxide.orin", "tools"],
    reader: ["reader@oxide.orin", "reader"],
    tabsPanel: ["tabs@oxide.orin", "tabs"],
  };
  function dispatch(scope, values) {
    const target = DISPATCH[scope];
    if (!target || !api?.runtime?.sendMessage) return;
    api.runtime.sendMessage(target[0],
      { type: "oxide-apply", scope: target[1], values }).catch(() => {});
    if (scope === "shield")
      api.runtime.sendMessage("home@oxide.orin",
        { type: "oxide-apply", scope: "home", values }).catch(() => {});
  }
  host.addEventListener("click", (e) => {
    if (e.target.closest("button,a,input,select,textarea,label")) return;
    const row = e.target.closest(".row"); if (!row) return;
    const sel = row.querySelector("select");
    if (sel) { sel.focus(); try { sel.showPicker(); } catch { sel.click(); } return; }
    const box = row.querySelector('.toggle-wrap input[type="checkbox"]');
    if (box && !box.disabled) { box.checked = !box.checked;
      box.dispatchEvent(new Event("change", { bubbles: true })); }
  });
  function wireToggles(scope, container) {
    (container || host).querySelectorAll("[data-toggle]").forEach((el) =>
      el.addEventListener("change", async () => {
        const cur = await store.get();
        const bag = { ...(cur[scope] || {}), [el.dataset.toggle]: el.checked };
        await store.set({ [scope]: bag });
        dispatch(scope, bag);
        status("Saved on this device.");
      }));
  }
  function status(msg) {
    // Chrome grammar: generic settings saves get no status line —
    // the toggle/select state itself is the feedback. Specific
    // results and errors still show.
    const el = document.querySelector("#saved");
    if (el) el.textContent = msg === "Saved on this device." ? "" : msg;
  }
  const empty = (msg) => `<div class="card"><p class="empty">${esc(msg)}</p></div>`;

  /* ---------- History / Bookmarks / Library (real data) ---------- */
  async function historyItems(query) {
    if (!api?.history?.search) return null;
    return api.history.search({ text: query || "", maxResults: 200,
      startTime: 0 });
  }
  function historyHtml(items) {
    if (!items) return empty("History is not available in this build yet.");
    if (!items.length) return empty("No history yet. Pages you visit will appear here, inside this window.");
    return `<div class="card">${items.map((it) => `
      <div class="item"><span class="mono" aria-hidden="true">${favicon(it.url, it.title)}</span>
        <span class="grow"><a href="${safeHref(it.url)}"><b>${esc(it.title || hostOf(it.url))}</b></a>
        <small>${esc(hostOf(it.url))}${it.lastVisitTime ? " · " + fmtDate(it.lastVisitTime) : ""}</small></span>
        <button type="button" class="icon-btn" data-del-history="${esc(it.url)}" aria-label="Remove from history">×</button>
      </div>`).join("")}</div>`;
  }
  async function renderHistory(id) {
    shell(id, `<label class="sub-search"><input id="sub-q" type="search"
      placeholder="Search history" autocomplete="off"></label><div id="sub-list"></div>`);
    const list = host.querySelector("#sub-list");
    const draw = async (q) => {
      list.innerHTML = historyHtml(await historyItems(q).catch(() => null));
      list.querySelectorAll("[data-del-history]").forEach((b) =>
        b.addEventListener("click", async () => {
          try { await api.history.deleteUrl({ url: b.dataset.delHistory }); } catch { /* gone */ }
          draw(host.querySelector("#sub-q").value);
        }));
    };
    host.querySelector("#sub-q").addEventListener("input", (e) => draw(e.target.value));
    await draw("");
  }
  async function bookmarkItems(query) {
    if (!api?.bookmarks) return null;
    if (query) return api.bookmarks.search(query);
    const tree = await api.bookmarks.getTree();
    const out = [];
    const walk = (nodes) => (nodes || []).forEach((n) => {
      if (n.url) out.push(n); if (n.children) walk(n.children);
    });
    walk(tree);
    return out;
  }
  async function renderBookmarks(id) {
    shell(id, `<label class="sub-search"><input id="sub-q" type="search"
      placeholder="Search bookmarks" autocomplete="off"></label><div id="sub-list"></div>`);
    const list = host.querySelector("#sub-list");
    const draw = async (q) => {
      const items = await bookmarkItems(q).catch(() => null);
      if (!items) { list.innerHTML = empty("Bookmarks are not available in this build yet."); return; }
      list.innerHTML = items.length ? `<div class="card">${items.map((it) => `
        <div class="item"><span class="mono" aria-hidden="true">${favicon(it.url, it.title)}</span>
          <span class="grow"><a href="${safeHref(it.url)}"><b>${esc(it.title || hostOf(it.url))}</b></a>
          <small>${esc(hostOf(it.url))}${it.dateAdded ? " · " + fmtDate(it.dateAdded) : ""}</small></span>
          <button type="button" class="icon-btn" data-del-bm="${esc(it.id)}" aria-label="Remove bookmark">×</button>
        </div>`).join("")}</div>`
        : empty("No bookmarks yet. Press the star in the address bar on any page to save it here.");
      list.querySelectorAll("[data-del-bm]").forEach((b) =>
        b.addEventListener("click", async () => {
          try { await api.bookmarks.remove(b.dataset.delBm); } catch { /* gone */ }
          draw(host.querySelector("#sub-q").value);
        }));
    };
    host.querySelector("#sub-q").addEventListener("input", (e) => draw(e.target.value));
    await draw("");
  }
  async function renderLibrary() {
    shell("library", `
      <div class="seg" role="tablist">
        <button type="button" data-lib="bookmarks">Bookmarks</button>
        <button type="button" data-lib="history" class="on">History</button>
        <button type="button" data-lib="reading">Reading list</button>
      </div><div id="sub-list"></div>`);
    const list = host.querySelector("#sub-list");
    const draw = async (kind) => {
      host.querySelectorAll("[data-lib]").forEach((b) =>
        b.classList.toggle("on", b.dataset.lib === kind));
      if (kind === "history") list.innerHTML = historyHtml(await historyItems("").catch(() => null));
      else if (kind === "bookmarks") {
        const items = await bookmarkItems("").catch(() => null);
        list.innerHTML = items && items.length ? `<div class="card">${items.map((it) => `
          <div class="item"><span class="mono">${favicon(it.url, it.title)}</span>
          <span class="grow"><a href="${safeHref(it.url)}"><b>${esc(it.title || hostOf(it.url))}</b></a>
          <small>${esc(hostOf(it.url))}</small></span></div>`).join("")}</div>`
          : empty("No bookmarks yet.");
      } else {
        // Single Reading List store lives in native Library
        // (oxide.readingList); no shadow copy here (CRIT-08).
        list.innerHTML = empty(
          "Your Reading List lives in Library. Open Library from " +
          "the toolbar to see saved articles.");
      }
    };
    host.querySelectorAll("[data-lib]").forEach((b) =>
      b.addEventListener("click", () => draw(b.dataset.lib)));
    await draw("history");
  }

  /* ---------- Tabs / Spaces / Profiles ---------- */
  async function renderGroups() {
    let tabs = [];
    try { tabs = await api.tabs.query({ currentWindow: true }); } catch { /* none */ }
    shell("groups", `
      <div class="card"><p class="empty">Sleep timing is set in Settings, under Performance. Tab groups are made from the tab bar.</p></div>
      <div class="card"><div class="card-head"><div><h2>Open tabs in this window</h2>
      <p>${tabs.length} tab${tabs.length === 1 ? "" : "s"} — sleep one from here, it stays in the tab bar.</p></div></div>
      ${tabs.length ? tabs.map((t) => `
        <div class="item"><span class="mono">${t.favIconUrl && /^(https?:|data:image\/|moz-extension:)/i.test(t.favIconUrl) && t.favIconUrl.length <= 4096 ? `<img src="${esc(t.favIconUrl)}" alt="" width="20" height="20" data-fallback-letter="${letter(t.title || hostOf(t.url))}">` : favicon(t.url, t.title)}</span>
          <span class="grow"><b>${esc(t.title || hostOf(t.url))}</b>
          <small>${esc(hostOf(t.url))}${t.discarded ? " · Sleeping" : ""}${t.active ? " · Current tab" : ""}</small></span>
          ${t.active || t.discarded ? "" : `<button type="button" class="btn" data-sleep="${t.id}">Sleep</button>`}
        </div>`).join("") : `<p class="empty">No tabs to show.</p>`}
      </div>`);
    host.querySelectorAll("[data-sleep]").forEach((b) =>
      b.addEventListener("click", async () => {
        try { await api.tabs.discard(Number(b.dataset.sleep)); status("Tab is sleeping."); renderGroups(); }
        catch { status("That tab could not sleep right now."); }
      }));
  }
  async function renderContainers(id) {
    let list = [];
    try { list = await api.contextualIdentities.query({}); } catch { /* none */ }
    shell(id, `<div class="card">
      ${list.length ? list.map((c) => `
        <div class="item"><span class="mono">${letter(c.name)}</span>
          <span class="grow"><b>${esc(c.name)}</b>
          <small>Own tabs, logins and cookies — walled off from the others.</small></span>
          <span class="pill">${esc(c.color || "container")}</span></div>`).join("")
        : `<p class="empty">No ${id === "spaces" ? "Spaces" : "containers"} yet in this build. Personal and Work are created by the full Oxide build; each keeps its own tabs, logins and cookies.</p>`}
      </div>
      <p class="honest">Opening a tab inside a Space or container creates that tab in its own cookie jar — a tab's container cannot be changed in place. Everything else stays in this window.</p>`);
  }

  /* ---------- Oxide Shield (Shield + Identity merged, Qasim
     2026-12-26) / Site ---------- */
  // One Oxide Shield panel: Shield toggles first, Identity Shield
  // (Balanced/Maximum/Custom + full customization) as a section in
  // the same panel — no separate Identity panel. oxide://shield
  // lands at the top, oxide://identity (#privacy/identity) lands on
  // the Identity section of this same panel.
  async function renderOxideShield(section) {
    const all = await store.get();
    const shieldSaved = all.shield || {};
    const on = (k, d = true) => (k in shieldSaved ? !!shieldSaved[k] : d);
    const saved = all.identity || {};
    const idToggles = all.identityToggles || {};
    const idOn = (k, d) => (k in idToggles ? !!idToggles[k] : d);
    const preset = saved.preset || "balanced";
    const sel = (key, label, options, value) => `
      <div class="row"><div class="grow"><b>${esc(label)}</b></div>
      <select data-id-select="${esc(key)}" aria-label="${esc(label)}">
      ${options.map((o) => `<option ${o === value ? "selected" : ""}>${esc(o)}</option>`).join("")}
      </select></div>`;
    shell("shield", `
      <div id="shield-section">
      <h2 class="panel-title">Shield</h2>
      <div class="card">
      ${toggleRow("ads", "Ad & tracker blocking", "Oxide Shield filter lists, updated daily. uBlock Origin is not included.", on("ads"))}
      ${toggleRow("tracking", "Tracking protection", "Blocks known trackers and social trackers.", on("tracking"))}
      ${toggleRow("fingerprint", "Fingerprint protection", "Makes this browser harder to single out.", on("fingerprint"))}
      ${toggleRow("https", "Secure connections only", "Upgrades connections where possible and warns before unsecured sites.", on("https"))}
      ${toggleRow("cookies", "Cookie protection", "Limits third-party cookies.", on("cookies"))}
      ${toggleRow("gpc", "Do not sell or share my data", "Tells sites not to sell or share your data.", on("gpc"))}
      </div>
      <p class="honest">Shield on — blocked counts for the current site appear in the toolbar Shield popup.</p>
      <h2 class="panel-title">Security level</h2>
      <div class="seg" role="radiogroup" aria-label="Security level">
        ${[["standard", "Standard"], ["safer", "Safer"], ["safest", "Safest"]].map(([v, label]) =>
          `<button type="button" data-security="${v}" class="${v === (shieldSaved.securityLevel || "standard") ? "on" : ""}">${label}</button>`).join("")}
      </div>
      <p class="honest">${(shieldSaved.securityLevel || "standard") === "safest"
        ? "Safest: JavaScript is off on every site. Many sites will not work."
        : (shieldSaved.securityLevel || "standard") === "safer"
          ? "Safer: JavaScript stays on; JIT, WebAssembly and downloadable fonts are off."
          : "Standard: everything on. Safer turns off JIT/WebAssembly/fonts; Safest turns JavaScript off everywhere."}</p>
      </div>
      <div id="identity-section">
      <h2 class="panel-title">Identity Shield</h2>
      <div class="seg" role="radiogroup" aria-label="Fingerprint preset">
        ${["balanced", "maximum", "custom"].map((p) =>
          `<button type="button" data-preset="${p}" class="${p === preset ? "on" : ""}">
           ${p[0].toUpperCase() + p.slice(1)}</button>`).join("")}
      </div>
      <div class="card">
        ${toggleRow("canvas", "Canvas", "Adds per-site noise so canvas drawings cannot identify you.", idOn("canvas", true))}
        ${toggleRow("webgl", "WebGL renderer", "Reports a common graphics renderer instead of your exact GPU.", idOn("webgl", true))}
        ${toggleRow("audio", "Audio context", "Slight per-site variation in audio fingerprinting.", idOn("audio", true))}
        ${toggleRow("fonts", "Installed fonts", "Only common system fonts are visible to sites.", idOn("fonts", true))}
        ${toggleRow("screen", "Screen size", "Rounds window size to common buckets.", idOn("screen", preset !== "balanced"))}
        ${toggleRow("hardware", "Hardware details", "Limits CPU cores and memory sites can read.", idOn("hardware", true))}
        ${toggleRow("timezone", "Timezone & language", "Matches your chosen region, not your exact location.", idOn("timezone", preset !== "balanced"))}
        ${toggleRow("battery", "Battery & sensors", "Battery level and motion sensors stay hidden.", idOn("battery", true))}
        ${toggleRow("letterbox", "Letterboxing", "Grey margins round the page to a common size so your exact window size cannot identify you. Active with Maximum and in Private windows.", idOn("letterbox", preset === "maximum"))}
      </div>
      <div class="card"><div class="card-head"><div><h2>Custom identity</h2>
      <p>Used by the Custom preset. You decide which PC sites see.</p></div></div>
        ${sel("pc", "PC profile", ["Common Windows laptop", "Windows desktop", "Linux desktop", "Mac"], saved.pc || "Common Windows laptop")}
        ${sel("ram", "RAM sites see", ["4 GB", "8 GB", "16 GB", "32 GB"], saved.ram || "8 GB")}
        ${sel("cpu", "CPU cores sites see", ["2 cores", "4 cores", "8 cores", "16 cores"], saved.cpu || "4 cores")}
        ${sel("gpu", "Graphics sites see", ["Intel UHD (common)", "Intel Iris Xe", "NVIDIA RTX 4060", "AMD Radeon", "Apple M1"], saved.gpu || "Intel UHD (common)")}
        ${sel("tz", "Timezone sites see", ["UTC", "Europe/London", "America/New_York", "Asia/Dubai", "Asia/Karachi"], saved.tz || "UTC")}
      </div>
      <p class="honest">Never mocked: your IP address, cookies, network and mouse movement. Use a Private or Tor tab to change your IP.</p>
      </div>`);
    wireToggles("shield", host.querySelector("#shield-section"));
    host.querySelectorAll("[data-security]").forEach((b) =>
      b.addEventListener("click", async () => {
        const cur = await store.get();
        await store.set({ shield: { ...(cur.shield || {}), securityLevel: b.dataset.security } });
        dispatch("shield", { securityLevel: b.dataset.security });
        renderOxideShield(section);
      }));
    wireToggles("identityToggles", host.querySelector("#identity-section"));
    host.querySelectorAll("[data-preset]").forEach((b) =>
      b.addEventListener("click", async () => {
        const cur = await store.get();
        await store.set({ identity: { ...(cur.identity || {}), preset: b.dataset.preset } });
        dispatch("identityToggles", { preset: b.dataset.preset });
        renderOxideShield("identity");
      }));
    host.querySelectorAll("[data-id-select]").forEach((el) =>
      el.addEventListener("change", async () => {
        const cur = await store.get();
        await store.set({ identity: { ...(cur.identity || {}), preset: "custom",
          [el.dataset.idSelect]: el.value } });
        dispatch("identityToggles",
          { preset: "custom", [el.dataset.idSelect]: el.value });
        status("Custom identity saved on this device.");
        host.querySelectorAll("[data-preset]").forEach((b) =>
          b.classList.toggle("on", b.dataset.preset === "custom"));
      }));
    if (section === "identity")
      host.querySelector("#identity-section")?.scrollIntoView({ block: "start" });
  }
  async function renderSite() {
    const saved = (await store.get()).site || {};
    const on = (k, d) => (k in saved ? !!saved[k] : d);
    shell("site", `<div class="card">
      ${toggleRow("javascript", "JavaScript", "Allowed by default; turn off for a site from the address bar.", on("javascript", true))}
      ${toggleRow("cookies", "Cookies", "Third-party cookies are limited by Shield.", on("cookies", true))}
      ${toggleRow("location", "Location", "Sites must ask first. Never shared silently.", on("location", false))}
      ${toggleRow("camera", "Camera & microphone", "Sites must ask first, every time.", on("camera", false))}
      ${toggleRow("notifications", "Notifications", "Off unless you allow a site.", on("notifications", false))}
      ${toggleRow("popups", "Pop-ups", "Blocked; allowed pop-ups open as a tab in this same window.", on("popups", false))}
      ${toggleRow("whois", "Domain lookup (WHOIS)", "Off by default. Never in Private or Tor.", on("whois", false))}
      </div>
      <p class="honest">Per-site choices are made from the lock icon in the address bar and remembered here.</p>`);
    wireToggles("site");
  }

  /* ---------- Private/Tor, Burn ---------- */
  async function renderPrivateTor() {
    // Wired to private-tor@oxide.orin: real private window, Tor container
    // routed via SOCKS (helper or user's own Tor), fail-closed.
    const call = (msg) => api.runtime.sendMessage("private-tor@oxide.orin", msg)
      .then((r) => { if (!r || !r.ok) throw new Error((r && r.error) || "Private/Tor unavailable."); return r.result; });
    let st = null;
    try { st = await call({ type: "tor:status" }); } catch { /* slice missing */ }
    const torLine = !st ? "Tor controls are unavailable in this build."
      : st.torActive ? (st.helper.state === "running"
          ? "Tor connected. Tor tabs hide your IP and open .onion sites."
          : "This window uses the Tor you already run. If Tor is not running, pages stay blocked — never direct.")
      : st.helper.state === "starting"
        ? "Connecting to Tor…" + (st.helper.bootstrap != null ? " " + st.helper.bootstrap + "%" : "")
        : "Tor is not connected yet." + (st.helper.message ? " " + st.helper.message : "");
    shell("private-tor", `<div class="card">
      <div class="row"><div class="grow"><b>Private window</b>
        <span>Forgets everything when closed. Private is a separate window by engine design — the one exception to the one-window rule.</span></div>
        <button type="button" class="btn primary" id="open-private">Open private window</button></div>
      <div class="row"><div class="grow"><b>Tor window</b>
        <span>${esc(torLine)}</span></div>
        ${st && st.torActive
          ? `<button type="button" class="btn primary" id="open-tor">Open Tor window</button>`
          : `<button type="button" class="btn primary" id="connect-tor">Connect Tor</button>
             <button type="button" class="btn" id="open-tor">Open Tor window</button>`}</div>
      <div class="row"><div class="grow"><b>I already run Tor on this computer</b>
        <span>Route Tor windows through the Tor you already run. .onion sites only ever open in a Tor window.</span></div>
        <label class="toggle-wrap"><input type="checkbox" id="manual-tor" ${st && st.manualTor ? "checked" : ""}>
        <i aria-hidden="true"></i></label></div>
      <div class="row"><div class="grow"><b>New identity</b>
        <span>Fresh Tor circuit (with the helper running), Tor cookies cleared, Tor tabs reloaded.</span></div>
        <button type="button" class="btn" id="new-identity">New identity</button></div>
      <div class="row"><div class="grow"><b>Burn Tor session</b>
        <span>Close Tor tabs and clear their cookies.</span></div>
        <button type="button" class="btn danger" id="burn-tor">Burn</button></div>
      </div>`);
    const on = (id, fn) => { const el = host.querySelector(id);
      if (el) el.addEventListener("click", async () => {
        try { await fn(); } catch (e) { status(e.message); } }); };
    on("#open-private", async () => {
      try { await call({ type: "tor:openPrivate" }); }
      catch { await api.windows.create({ incognito: true }); }
      status("Private window opened.");
    });
    on("#connect-tor", async () => {
      status("Starting the Tor helper…");
      const next = await call({ type: "tor:connect" });
      status(next.torActive ? "Tor connected."
        : (next.helper.message || "Tor helper is not installed in this build yet."));
      renderPrivateTor();
    });
    on("#open-tor", async () => { await call({ type: "tor:openTorWindow" }); });
    on("#new-identity", async () => {
      const r = await call({ type: "tor:newIdentity" }); status(r.note); });
    on("#burn-tor", async () => {
      const r = await call({ type: "tor:burn" });
      status("Burned: " + r.tabsClosed + " Tor tab(s) closed, " +
        r.cookiesCleared + " cookies cleared."); renderPrivateTor(); });
    const manual = host.querySelector("#manual-tor");
    if (manual) manual.addEventListener("change", async () => {
      try {
        await call({ type: "tor:setManual", on: manual.checked });
        status(manual.checked
          ? "Tor windows use the Tor you already run and stay blocked if Tor is not running."
          : "Manual Tor off.");
        renderPrivateTor();
      } catch (e) { status(e.message); }
    });
  }
  async function renderBurn() {
    const saved = (await store.get()).burn || {};
    // Same range ids as native Burn (all, not everything).
    const ranges = [["1h", "Last hour"], ["24h", "Last 24 hours"],
      ["7d", "Last 7 days"], ["14d", "Last 14 days"],
      ["21d", "Last 21 days"], ["4w", "Last 4 weeks"],
      ["all", "Everything"]];
    // Unknown/legacy ids fall back to Everything (native default),
    // never to an unlabelled range.
    const range = ranges.some(([v]) => v === saved.range)
      ? saved.range : "all";
    shell("burn", `<div class="card">
      <div class="card-head"><div><h2>History range</h2>
      <p>How far back Burn clears standard history and recently closed tabs.</p></div></div>
      <div class="seg">${ranges.map(([v, l]) =>
        `<button type="button" data-range="${v}" class="${v === range ? "on" : ""}">${l}</button>`).join("")}</div>
      <p class="honest">Cookies, cache and site data are always cleared fully — they cannot be cleared by age. Private and Tor always burn the whole session.</p>
      <div class="actions"><button type="button" class="btn danger" id="burn-now">Burn now</button></div>
      </div>`);
    host.querySelectorAll("[data-range]").forEach((b) =>
      b.addEventListener("click", async () => {
        await store.set({ burn: { range: b.dataset.range } });
        api?.runtime?.sendMessage("burn@oxide.orin",
          { type: "oxide-apply", scope: "burn",
            values: { range: b.dataset.range } }).catch(() => {});
        renderBurn();
      }));
    let armed = false;
    host.querySelector("#burn-now").addEventListener("click", async (e) => {
      if (!armed) { armed = true; e.target.textContent = "Yes, burn it"; return; }
      const ms = { "1h": 3600e3, "24h": 86400e3, "7d": 7 * 86400e3,
        "14d": 14 * 86400e3, "21d": 21 * 86400e3,
        "4w": 28 * 86400e3, all: 0, everything: 0 }[range];
      try {
        // Native Burn semantics: range limits history only;
        // cookies/cache/site data always clear in full.
        await api.browsingData.remove(
          { since: ms ? Date.now() - ms : 0 }, { history: true });
        await api.browsingData.remove({ since: 0 },
          { cookies: true, cache: true, downloads: true,
            formData: true, localStorage: true, indexedDB: true,
            serviceWorkers: true });
        status("Burned. History in range, plus all cookies, cache and site data, are gone.");
      } catch { status("Burn could not run in this build — nothing was erased."); }
      armed = false; e.target.textContent = "Burn now";
    });
  }

  /* ---------- Vault / Downloads / Tools / Sync / Reader ---------- */
  async function renderVault() {
    // Wired to vault@oxide.orin, which owns the unlocked vault in memory.
    // This panel never stores passwords; list shows names only.
    const call = (msg) => api.runtime.sendMessage("vault@oxide.orin", msg)
      .then((r) => { if (!r || !r.ok) throw new Error((r && r.error) || "Vault unavailable."); return r.result; });
    const INP = 'style="font:inherit;font-size:14px;color:var(--text);background:var(--surface2);border:1px solid var(--line);border-radius:10px;padding:9px 12px"';
    let st = null;
    try { st = await call({ type: "vault:status" }); } catch { /* slice missing */ }
    const ui = st ? st.ui : { provider: "oxide" };
    const provider = ui.provider || "oxide";
    const providers = [
      ["oxide", "Oxide vault", "On this computer, encrypted. Works offline."],
      ["bitwarden", "Bitwarden / Vaultwarden", "Fetch-on-tap — nothing is stored in Oxide."],
      ["external", "External password manager", "Your own app fills logins; Oxide stays out of it."]];
    let body = "";
    if (!st) {
      body = `<div class="card"><p class="empty">The Vault is unavailable in this build.</p></div>`;
    } else if (st.pendingSave) {
      body += `<div class="card"><div class="row"><div class="grow">
        <b>Save login for ${esc(st.pendingSave.title)}?</b>
        <span>${esc(st.pendingSave.username || "No username")} · held in memory only${st.locked ? " · unlock first" : ""}</span></div>
        <button type="button" class="btn" id="pend-dismiss">Not now</button>
        <button type="button" class="btn primary" id="pend-confirm">Save</button></div></div>`;
    }
    if (st && provider === "oxide") {
      body += st.locked ? `<div class="card"><div class="row">
        <div class="grow"><b>${st.exists ? "Vault is locked" : "Create your Oxide vault"}</b>
        <span>${st.exists ? "Enter your master password. It is never stored."
          : "Choose a master password (8+ characters). If you forget it, the vault cannot be opened."}</span></div>
        <input type="password" id="master-pw" placeholder="Master password" ${INP}>
        <button type="button" class="btn primary" id="unlock">${st.exists ? "Unlock" : "Create vault"}</button>
        </div></div>`
      : `<div class="card">
        <div class="row"><div class="grow"><b>${st.count} saved login${st.count === 1 ? "" : "s"}</b>
        <span>Encrypted on this computer. Passwords are never listed here.</span></div>
        <input type="search" id="vault-q" placeholder="Search logins" ${INP}>
        <button type="button" class="btn" id="lock">Lock</button>
        <button type="button" class="btn primary" id="add-login">Add login</button></div>
        <div id="login-list"></div>
        <div id="login-form" hidden>
          <div class="row" style="flex-wrap:wrap;gap:10px">
            <input id="f-title" placeholder="Name" ${INP}>
            <input id="f-url" placeholder="Site (https://…)" ${INP}>
            <input id="f-user" placeholder="Username" ${INP}>
            <input id="f-pw" type="password" placeholder="Password" ${INP}>
            <button type="button" class="btn" id="gen-pw">Generate</button>
            <button type="button" class="btn primary" id="save-login">Save login</button>
          </div></div>
        <div class="row"><div class="grow"><b>Backup</b>
        <span>Encrypted export — still needs your master password to open.</span></div>
        <button type="button" class="btn" id="export-vault">Export backup</button></div>
        </div>`;
    }
    if (st && provider === "bitwarden") {
      body += `<div class="card">
        <div class="row"><div class="grow"><b>Server</b>
        <span>Bitwarden cloud, or your Vaultwarden address.</span></div>
        <input type="url" id="bw-server" value="${esc(ui.server || "")}" ${INP}></div>
        <div class="row"><div class="grow"><b>Account email</b>
        <span>No password is asked for here. On a login page, tap Oxide fill.</span></div>
        <input type="text" id="bw-email" value="${esc(ui.email || "")}" placeholder="Not set" ${INP}>
        <button type="button" class="btn" id="bw-save">Save</button>
        <button type="button" class="btn" id="bw-check">Check server</button></div>
        <p class="honest">Server and email are saved on this device. Your Bitwarden password is only asked on the Oxide Vault page — never on a website — and is never stored in Oxide.</p></div>`;
    }
    if (st && provider === "external") {
      body += `<div class="card">
        <div class="row"><div class="grow"><b>External password manager</b>
        <span>Your own app (for example 1Password, KeePassXC or Bitwarden desktop) fills logins. Oxide does not save, fill or see passwords while this is chosen.</span></div>
        <select id="ext-manager" aria-label="External password manager">
          ${["Not chosen", "1Password", "Bitwarden desktop", "KeePassXC", "Dashlane", "LastPass", "Other"].map((m) =>
            `<option ${ui.externalManager === m ? "selected" : ""}>${m}</option>`).join("")}
        </select></div>
        <p class="honest">Picking a name here only records your choice on this device — install that manager's own browser extension or app to fill logins. Switch back to Oxide vault or Bitwarden above any time.</p></div>`;
    }
    if (st) {
      body += `<div class="card">
        <div class="row"><div class="grow"><b>Save passwords</b>
        <span>Ask before saving a new login.</span></div>
        <select id="save-mode" aria-label="Save passwords">
          ${["Ask", "Always", "Never"].map((m) =>
            `<option ${ui.saveMode === m ? "selected" : ""}>${m}</option>`).join("")}
        </select></div>
        <div class="row"><div class="grow"><b>Auto sign-in</b>
        <span>Exactly one saved login only. Never private/Tor, never submits.</span></div>
        <label class="toggle-wrap"><input type="checkbox" id="auto-signin" ${ui.autoSignin ? "checked" : ""}>
        <i aria-hidden="true"></i></label></div></div>`;
    }
    shell("vault", `<div class="card">
      <div class="card-head"><div><h2>Password provider</h2>
      <p>Choose one. Private and Tor tabs never autofill silently.</p></div></div>
      ${providers.map(([v, l, d]) => `
        <button type="button" class="pick${v === provider ? " on" : ""}" data-provider="${v}">
          <span class="glyph">${letter(l)}</span>
          <span><b>${esc(l)}</b><small>${esc(d)}</small></span></button>`).join("")}
      </div>${body}`);
    host.querySelectorAll("[data-provider]").forEach((b) =>
      b.addEventListener("click", async () => {
        await store.set({ vault: { provider: b.dataset.provider } });
        try { await call({ type: "vault:setUi", patch: { provider: b.dataset.provider } }); }
        catch { /* slice missing */ }
        renderVault();
      }));
    const on = (id, ev, fn) => { const el = host.querySelector(id);
      if (el) el.addEventListener(ev, async (e) => {
        try { await fn(e); } catch (err) { status(err.message); } }); };
    on("#unlock", "click", async () => {
      const pw = host.querySelector("#master-pw").value;
      await call({ type: st.exists ? "vault:unlock" : "vault:create", password: pw });
      status("Vault unlocked."); renderVault();
    });
    on("#lock", "click", async () => { await call({ type: "vault:lock" }); renderVault(); });
    on("#pend-confirm", "click", async () => {
      await call({ type: "vault:confirmSave" }); status("Login saved."); renderVault(); });
    on("#pend-dismiss", "click", async () => {
      await call({ type: "vault:dismissSave" }); renderVault(); });
    on("#add-login", "click", () => { host.querySelector("#login-form").hidden = false; });
    on("#gen-pw", "click", async () => {
      const { password } = await call({ type: "vault:generate", options: {} });
      const f = host.querySelector("#f-pw"); f.type = "text"; f.value = password;
    });
    on("#save-login", "click", async () => {
      await call({ type: "vault:add", item: {
        title: host.querySelector("#f-title").value,
        url: host.querySelector("#f-url").value,
        username: host.querySelector("#f-user").value,
        password: host.querySelector("#f-pw").value } });
      status("Saved, encrypted on this computer."); renderVault();
    });
    on("#export-vault", "click", async () => {
      const { filename, text } = await call({ type: "vault:export" });
      const url = URL.createObjectURL(
        new Blob([text], { type: "application/json" }));
      try {
        /* Finding 10 (Chrome study): Save As is the OS dialog, no
           custom picker. downloads.download({saveAs:true}) opens the
           native dialog with the filename pre-filled (basename
           pre-selected by the OS) and the JSON type filter derived
           from the extension — an <a download> click bypassed it and
           silently dropped the backup in the downloads folder. */
        if (api?.downloads?.download) {
          await api.downloads.download(
            { url, filename, saveAs: true, conflictAction: "uniquify" });
          status("Encrypted backup saved.");
        } else {
          const a = document.createElement("a");
          a.href = url; a.download = filename; a.click();
          status("Encrypted backup downloaded.");
        }
      } catch {
        /* User cancelled the native dialog (or it failed): say so,
           never claim a backup exists when none was written. */
        status("Backup not saved — the save dialog was cancelled.");
      } finally {
        setTimeout(() => URL.revokeObjectURL(url), 5000);
      }
    });
    on("#bw-save", "click", async () => {
      await call({ type: "vault:setUi", patch: {
        server: host.querySelector("#bw-server").value.trim(),
        email: host.querySelector("#bw-email").value.trim() } });
      status("Bitwarden server and email saved on this device.");
    });
    on("#ext-manager", "change", async (e) => {
      await call({ type: "vault:setUi",
        patch: { externalManager: e.target.value } });
      status("External manager choice saved on this device.");
    });
    on("#bw-check", "click", async () => {
      const server = host.querySelector("#bw-server").value.trim();
      await call({ type: "vault:setUi", patch: { server,
        email: host.querySelector("#bw-email").value.trim() } });
      const r = await call({ type: "vault:bitwardenCheck", server });
      status(r.reachable ? "Server answered. Fetch happens on the login page."
        : "Server answered with an error (" + r.status + ").");
    });
    on("#save-mode", "change", async (e) =>
      call({ type: "vault:setUi", patch: { saveMode: e.target.value } }));
    on("#auto-signin", "change", async (e) =>
      call({ type: "vault:setUi", patch: { autoSignin: e.target.checked } }));
    const listEl = host.querySelector("#login-list");
    if (listEl) {
      const draw = async () => {
        const { items } = await call({ type: "vault:list",
          query: host.querySelector("#vault-q").value });
        listEl.innerHTML = items.length ? items.map((i) => `
          <div class="item"><span class="mono">${letter(i.title)}</span>
          <span class="grow"><b>${esc(i.title)}</b>
          <small>${esc(i.username || "No username")}${i.url ? " · " + esc(i.url) : ""}</small></span>
          <button type="button" class="btn" data-copy="${esc(i.id)}">Copy password</button>
          <button type="button" class="icon-btn" data-del="${esc(i.id)}" aria-label="Delete login">×</button>
          </div>`).join("")
          : `<p class="empty">No saved logins yet. Add one, or sign in on a site and accept the save prompt.</p>`;
        listEl.querySelectorAll("[data-copy]").forEach((b) =>
          b.addEventListener("click", async () => {
            const { password } = await call({ type: "vault:reveal", id: b.dataset.copy });
            try {
              await navigator.clipboard.writeText(password);
              status("Password copied.");
            } catch {
              status("Could not copy — the clipboard was unavailable.");
            }
          }));
        listEl.querySelectorAll("[data-del]").forEach((b) =>
          b.addEventListener("click", async () => {
            if (b.dataset.armed) { await call({ type: "vault:delete", id: b.dataset.del }); renderVault(); }
            else { b.dataset.armed = "1"; b.textContent = "Delete?"; }
          }));
      };
      host.querySelector("#vault-q").addEventListener("input", draw);
      await draw();
    }
  }
  async function renderDownloads() {
    let items = null;
    try { items = await api.downloads.search({ orderBy: ["-startTime"], limit: 100 }); }
    catch { /* unavailable */ }
    shell("list", items && items.length ? `<div class="card">${items.map((d) => `
      <div class="item"><span class="mono">${letter((d.filename || "?").split(/[\\/]/).pop())}</span>
        <span class="grow"><b>${esc((d.filename || "Download").split(/[\\/]/).pop())}</b>
        <small>${esc(d.state || "")}${d.startTime ? " · " + fmtDate(Date.parse(d.startTime)) : ""}</small></span>
        ${d.state === "in_progress" && !d.paused ? `<button type="button" class="btn" data-dl-pause="${d.id}">Pause</button>` : ""}
        ${d.canResume ? `<button type="button" class="btn" data-dl-resume="${d.id}">Resume</button>` : ""}
        <button type="button" class="icon-btn" data-dl-erase="${d.id}" aria-label="Remove from list">×</button>
      </div>`).join("")}</div>`
      : empty("No downloads yet. Files you download will appear here, inside this window."));
    const wire = (attr, fn) => host.querySelectorAll(`[${attr}]`).forEach((b) =>
      b.addEventListener("click", async () => {
        try { await fn(Number(b.getAttribute(attr))); } catch { /* gone */ }
        renderDownloads();
      }));
    wire("data-dl-pause", (id) => api.downloads.pause(id));
    wire("data-dl-resume", (id) => api.downloads.resume(id));
    wire("data-dl-erase", (id) => api.downloads.erase({ id }));
  }
  async function renderTools() {
    let exts = [];
    try { exts = (await api.management.getAll())
      .filter((x) => !/@oxide\.orin$/.test(x.id || "")); } catch { /* none */ }
    const saved = (await store.get()).tools || {};
    shell("tools", `
      <div class="card"><div class="card-head"><div><h2>Extensions</h2>
      <p>Installed in this browser. Turn one off here — no separate page.</p></div></div>
      ${exts.length ? exts.map((x) => `
        <div class="row"><div class="grow"><b>${esc(x.name)}</b>
        <span>${esc(x.description || x.version || "")}</span></div>
        <label class="toggle-wrap"><input type="checkbox" data-ext="${esc(x.id)}"
          ${x.enabled ? "checked" : ""} ${x.mayDisable === false ? "disabled" : ""}>
        <i aria-hidden="true"></i></label></div>`).join("")
        : `<p class="empty">No extensions listed in this build.</p>`}
      </div>
      <div class="card">
        ${toggleRow("translate", "Translate pages", "On-device translation first; never in Private or Tor.", saved.translate !== false)}
        ${toggleRow("media", "Media detection", "Finds downloadable media on the page. Off in Private and Tor.", saved.media !== false)}
        ${toggleRow("userscripts", "Userscripts", "Scripts you add yourself. Never in Private or Tor.", saved.userscripts !== false)}
      </div>`);
    wireToggles("tools");
    host.querySelectorAll("[data-ext]").forEach((el) =>
      el.addEventListener("change", async () => {
        try { await api.management.setEnabled(el.dataset.ext, el.checked);
          status(el.checked ? "Extension on." : "Extension off."); }
        catch { el.checked = !el.checked; status("That extension cannot be changed here."); }
      }));
  }
  async function renderSync() {
    // Wired to sync@oxide.orin: on/off switch, pairing code
    // create/join/answer, SAS confirm, sync now. Same-Wi-Fi,
    // end-to-end encrypted, no account, no Oxide server.
    const call = (msg) => api.runtime.sendMessage("sync@oxide.orin", msg)
      .then((r) => { if (!r || !r.ok)
        throw new Error((r && r.error) || "Sync unavailable."); return r.result; });
    let st = null;
    try { st = await call({ type: "sync:status" }); } catch { /* slice missing */ }
    const INP = 'style="font:inherit;font-size:13px;color:var(--text);background:var(--surface2);border:1px solid var(--line);border-radius:10px;padding:8px 11px;min-width:260px"';
    const enabled = !!(st && st.enabled);
    const pair = (st && st.pair) || { state: "idle" };
    shell("sync", `
      <div class="card">
        <div class="row"><div class="grow"><b>Sync</b>
        <span>Directly between your devices on the same Wi-Fi. No account, no Oxide server, end-to-end encrypted. Passwords never sync.</span></div>
        <label class="toggle-wrap"><input type="checkbox" id="sync-enabled" ${enabled ? "checked" : ""} ${st ? "" : "disabled"}>
        <i aria-hidden="true"></i></label></div>
        ${st ? "" : `<p class="empty">Sync is unavailable in this build.</p>`}
      </div>
      <div class="card" ${enabled ? "" : "hidden"} id="sync-pair-card">
        <div class="card-head"><div><h2>Pair a device</h2>
        <p>Start pairing here, then enter the code on your other device — or join with a code from it. Both devices must be on the same Wi-Fi.</p></div></div>
        <div class="row"><div class="grow"><b>Start pairing</b>
        <span id="sync-pair-state">${esc(pair.state === "idle" ? "Not pairing." : "Pairing: " + pair.state)}</span></div>
        <button type="button" class="btn primary" id="sync-pair-start">Start pairing</button>
        <button type="button" class="btn" id="sync-pair-close">Cancel</button></div>
        <div class="row" id="sync-code-row" hidden><div class="grow"><b>Pairing code</b>
        <span>Copy this to your other device. It works once and expires when you cancel.</span></div>
        <input type="text" id="sync-code" readonly ${INP}>
        <button type="button" class="btn" id="sync-code-copy">Copy</button></div>
        <div class="row"><div class="grow"><b>Join with a code</b>
        <span>Paste the code from your other device.</span></div>
        <input type="text" id="sync-join-code" placeholder="Paste pairing code" ${INP}>
        <button type="button" class="btn" id="sync-join">Join</button></div>
        <div class="row"><div class="grow"><b>Answer code</b>
        <span>If the other device shows an answer code, paste it here to finish connecting.</span></div>
        <input type="text" id="sync-answer-code" placeholder="Paste answer code" ${INP}>
        <button type="button" class="btn" id="sync-answer">Connect</button></div>
        <div class="row" id="sync-sas-row" hidden><div class="grow"><b>Check the numbers match</b>
        <span id="sync-sas"></span></div>
        <button type="button" class="btn primary" id="sync-sas-ok">They match</button></div>
        <div class="row"><div class="grow"><b>Sync now</b>
        <span>Send and receive bookmarks, history and settings with the paired device.</span></div>
        <button type="button" class="btn" id="sync-now">Sync now</button></div>
      </div>`);
    const on = (id, ev, fn) => { const el = host.querySelector(id);
      if (el) el.addEventListener(ev, async (e) => {
        try { await fn(e); } catch (err) { status(err.message); } }); };
    on("#sync-enabled", "change", async (e) => {
      await call({ type: "sync:setEnabled", enabled: e.target.checked });
      status(e.target.checked ? "Sync on." : "Sync off. Pairing cancelled.");
      renderSync();
    });
    on("#sync-pair-start", "click", async () => {
      const r = await call({ type: "sync:pairCreate" });
      const code = r && (r.code || r.offer || r.pairingCode);
      if (code) {
        host.querySelector("#sync-code-row").hidden = false;
        host.querySelector("#sync-code").value = code;
        status("Pairing started — enter the code on your other device.");
      } else status("Pairing started.");
      const ps = await call({ type: "sync:pairStatus" }).catch(() => null);
      if (ps) host.querySelector("#sync-pair-state").textContent =
        "Pairing: " + ps.state;
    });
    on("#sync-code-copy", "click", async () => {
      try {
        await navigator.clipboard.writeText(host.querySelector("#sync-code").value);
        status("Pairing code copied.");
      } catch {
        status("Could not copy — select the code and copy it manually.");
      }
    });
    on("#sync-join", "click", async () => {
      const code = host.querySelector("#sync-join-code").value.trim();
      if (!code) { status("Paste the pairing code first."); return; }
      const r = await call({ type: "sync:pairJoin", code });
      const answer = r && (r.code || r.answer || r.answerCode);
      if (answer) {
        host.querySelector("#sync-code-row").hidden = false;
        host.querySelector("#sync-code").value = answer;
        status("Copy this answer code back to the other device.");
      } else status("Joining…");
    });
    on("#sync-answer", "click", async () => {
      const code = host.querySelector("#sync-answer-code").value.trim();
      if (!code) { status("Paste the answer code first."); return; }
      await call({ type: "sync:pairAcceptAnswer", code });
      status("Connecting…");
      const ps = await call({ type: "sync:pairStatus" }).catch(() => null);
      if (ps && ps.sas) {
        host.querySelector("#sync-sas-row").hidden = false;
        host.querySelector("#sync-sas").textContent =
          "Both devices should show: " + ps.sas;
      }
    });
    on("#sync-sas-ok", "click", async () => {
      await call({ type: "sync:pairConfirmSas" });
      status("Paired. You can sync now.");
    });
    on("#sync-now", "click", async () => {
      await call({ type: "sync:pairSync" });
      status("Sync finished.");
    });
    on("#sync-pair-close", "click", async () => {
      await call({ type: "sync:pairClose" });
      status("Pairing cancelled."); renderSync();
    });
  }
  async function renderReader() {
    const saved = (await store.get()).reader || {};
    const sel = (key, label, options, value) => `
      <div class="row"><div class="grow"><b>${esc(label)}</b></div>
      <select data-reader="${esc(key)}" aria-label="${esc(label)}">
      ${options.map((o) => `<option ${o === value ? "selected" : ""}>${esc(o)}</option>`).join("")}
      </select></div>`;
    shell("reader", `<div class="card">
      ${sel("font", "Reader font", ["Google Sans Flex", "Serif", "Sans-serif"], saved.font || "Google Sans Flex")}
      ${sel("size", "Text size", ["Small", "Medium", "Large", "Extra large"], saved.size || "Medium")}
      ${sel("background", "Background", ["Obsidian", "Black", "Sepia", "White"], saved.background || "Obsidian")}
      ${toggleRow("listen", "Listen button", "Read articles aloud from Reader view.", !!saved.listen)}
      </div>`);
    wireToggles("reader");
    host.querySelectorAll("[data-reader]").forEach((el) =>
      el.addEventListener("change", async () => {
        const cur = await store.get();
        await store.set({ reader: { ...(cur.reader || {}), [el.dataset.reader]: el.value } });
        dispatch("reader", { [el.dataset.reader]: el.value });
        status("Saved on this device.");
      }));
  }

  const RENDER = {
    history: () => renderHistory("history"),
    bookmarks: () => renderBookmarks("bookmarks"),
    library: renderLibrary,
    groups: renderGroups,
    spaces: () => renderContainers("spaces"),
    profiles: () => renderContainers("profiles"),
    shield: () => renderOxideShield("shield"),
    identity: () => renderOxideShield("identity"),
    site: renderSite,
    "private-tor": renderPrivateTor,
    burn: renderBurn,
    vault: renderVault,
    list: renderDownloads,
    tools: renderTools,
    sync: renderSync,
    reader: renderReader,
  };

  function open(id, parent) {
    if (!RENDER[id]) return;
    currentParent = parent || currentParent;
    // Swap only the content area: category panels hide, this panel
    // shows, the Settings window stays untouched. Inside a panel the
    // side menu collapses to icons (hover/focus expands it again) and
    // the main "Settings" heading + Search settings bar hide — those
    // belong to the main Settings screen only (Qasim 2026-12-26).
    document.body.classList.add("in-subpanel");
    document.querySelectorAll("[data-panel]").forEach((p) => { p.hidden = true; });
    document.querySelectorAll("[data-nav]").forEach((a) => {
      const on = a.dataset.nav === currentParent &&
        (a.getAttribute("href") === "#" + currentParent + "/" + id ||
         !document.querySelector(`[data-nav][href="#${currentParent}/${id}"]`));
      a.classList.toggle("on", !!on);
    });
    host.hidden = false;
    RENDER[id]();
  }
  globalThis.OxideSubpanels = { open };

  // Direct load / refresh on #tabs/history etc.: open inside the window.
  const parts = (location.hash || "").slice(1).split("/");
  if (parts[1] && RENDER[parts[1]]) open(parts[1], parts[0]);
})();
