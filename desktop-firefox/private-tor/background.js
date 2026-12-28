"use strict";
/* Oxide Private / Tor background.
   Private: real Firefox private window (separate window by engine design).
   Tor: a dedicated container whose traffic is routed via SOCKS
   (browser.proxy.onRequest, proxyDNS) to a local Tor process — started
   by the Oxide Tor helper (native messaging, see native-host/) or one
   the user already runs. Fail-closed: Tor-container traffic routes
   only when the helper reports bootstrap 100 (or manual mode is on);
   before that, navigations get the blocked page and subresources are
   cancelled — never direct, never a hopeful SOCKS attempt. .onion
   outside the container is redirected to the landing page, never
   resolved on the clearnet. No Tor state is claimed that the
   helper/user has not actually established. */
/* global OxideTorCore */
const Core = OxideTorCore;
const STORE_KEY = "oxideTor";
let state = { manualTor: false, socksHost: "127.0.0.1", socksPort: 9050,
  torStoreId: null, securityLevel: "standard" };
let helper = { state: "unavailable", bootstrap: null,
  message: "This window stays blocked until Tor connects — it never uses your normal connection." };
let helperPort = null;
const tabStores = new Map(); // tabId -> cookieStoreId

async function loadState() {
  const r = await browser.storage.local.get(STORE_KEY);
  if (r[STORE_KEY]) state = { ...state, ...r[STORE_KEY] };
  const ep = Core.validSocks(state.socksHost, state.socksPort);
  state.socksHost = ep.host; state.socksPort = ep.port;
  state.manualTor = state.manualTor === true;
  if (!["standard", "safer", "safest"].includes(state.securityLevel))
    state.securityLevel = "standard";
  return state;
}
async function saveState(patch) {
  state = { ...state, ...patch };
  await browser.storage.local.set({ [STORE_KEY]: state });
  return state;
}
const readyInfo = () => Core.torReady({ helper, manualTor: state.manualTor });
const torActive = () => readyInfo().ready;

async function ensureTorContainer() {
  await loadState();
  if (state.torStoreId && browser.contextualIdentities) {
    try {
      const found = await browser.contextualIdentities.get(state.torStoreId);
      if (found) return found;
    } catch { /* recreate below */ }
  }
  if (!browser.contextualIdentities)
    throw new Error("Containers are not available in this build, so a Tor tab cannot be isolated.");
  const all = await browser.contextualIdentities.query({});
  let tor = all.find((c) => c.name === "Tor");
  if (!tor) tor = await browser.contextualIdentities.create(
    { name: "Tor", color: "purple", icon: "circle" });
  await saveState({ torStoreId: tor.cookieStoreId });
  return tor;
}

/* ---- tab -> container cache for proxy/webRequest decisions ---- */
async function refreshTabStores() {
  try {
    const tabs = await browser.tabs.query({});
    tabStores.clear();
    for (const t of tabs) tabStores.set(t.id, t.cookieStoreId);
  } catch { /* */ }
}
if (browser.tabs) {
  browser.tabs.onCreated.addListener((t) => tabStores.set(t.id, t.cookieStoreId));
  browser.tabs.onUpdated.addListener((id, _info, t) =>
    tabStores.set(id, t.cookieStoreId));
  browser.tabs.onRemoved.addListener(async (id) => {
    const wasTor = state.torStoreId &&
      tabStores.get(id) === state.torStoreId;
    tabStores.delete(id);
    // Closing the last Tor tab/window discards the Tor session
    // cookies (Incognito/InPrivate/Brave-Tor pattern).
    if (wasTor) {
      try {
        const left = (await browser.tabs.query({}))
          .filter((t) => t.cookieStoreId === state.torStoreId);
        if (!left.length) await clearTorCookies();
      } catch { /* */ }
    }
  });
  refreshTabStores();
}
// Create/adopt the Tor container at startup so its id is known
// to the request guard before any Tor window opens; otherwise a
// first Tor tab sits outside the container and outside the guard.
loadState().then(() => ensureTorContainer())
  .then(() => status()).catch(() => {});

/* ---- proxy routing + request guard: Tor container, fail-closed ---- */
if (browser.proxy && browser.proxy.onRequest) {
  browser.proxy.onRequest.addListener((details) => {
    const decision = Core.proxyDecision({
      url: details.url,
      cookieStoreId: details.cookieStoreId ||
        tabStores.get(details.tabId),
      torStoreId: state.torStoreId,
      helper, manualTor: state.manualTor,
      socksHost: state.socksHost, socksPort: state.socksPort });
    return Core.proxyInfo(decision);
  }, { urls: ["<all_urls>"] });
}
/* Blocked Tor-container requests (not ready yet) and .onion outside
   the container: main frame -> honest blocked page, rest cancelled.
   The blocked page carries no target URL (nothing to leak into
   history/sync); the user retries after connecting. */
if (browser.webRequest && browser.webRequest.onBeforeRequest) {
  browser.webRequest.onBeforeRequest.addListener((details) => {
    const verdict = Core.requestGuard({
      url: details.url, type: details.type,
      cookieStoreId: details.cookieStoreId ||
        tabStores.get(details.tabId),
      torStoreId: state.torStoreId,
      helper, manualTor: state.manualTor });
    if (verdict === "allow") return {};
    if (verdict === "blocked-page")
      return { redirectUrl: browser.runtime.getURL(
        "private-tor.html?mode=tor&blocked=1") };
    return { cancel: true };
  }, { urls: ["<all_urls>"] }, ["blocking"]);
}

/* ---- leak guards the extension CAN set (fork prefs: tor-live.md) ----
   WebRTC: no non-proxied UDP, so ICE cannot reveal the real IP from
   a Tor tab. Network prediction/prefetch off. Applied once; these
   are safe for normal tabs too and never loosened by Tor state. */
async function applyLeakGuards() {
  const net = browser.privacy && browser.privacy.network;
  if (!net) return;
  try {
    if (net.webRTCIPHandlingPolicy)
      await net.webRTCIPHandlingPolicy.set(
        { value: "disable_non_proxied_udp" });
  } catch { /* fork pref covers it; see build/patches/tor-live.md */ }
  try {
    if (net.networkPredictionEnabled)
      await net.networkPredictionEnabled.set({ value: false });
  } catch { /* profile pref already off */ }
}
applyLeakGuards();

/* ---- native helper (starts/stops the bundled Tor process) ---- */
/* Snapshot for the native Tor Home (chrome reads slice storage; it
   cannot message this slice directly). MUST be republished on
   every helper update, not only when a command finishes: a Tor
   connect streams bootstrap % for up to ~3 minutes while
   helperCommand("start") is still awaiting, and the native
   landing only ever sees this snapshot. Publishing only at the
   end left Qasim's PC showing "not connected" with no % and no
   error for the whole attempt (0.1.2 defect 25). Deduped so the
   health replies status() provokes do not churn storage, and it
   never posts "health" itself, so it cannot loop. */
let lastPublished = "";
let lastTorTabs = 0;
async function publishSnapshot() {
  const ready = readyInfo();
  const snap = { helper, manualTor: state.manualTor,
    torActive: ready.ready, torReady: ready.ready,
    torVerified: ready.verified, torVia: ready.via,
    socksHost: state.socksHost, socksPort: state.socksPort,
    torContainer: !!state.torStoreId, torTabs: lastTorTabs,
    securityLevel: state.securityLevel };
  const key = JSON.stringify(snap);
  if (key === lastPublished) return snap;
  lastPublished = key;
  try {
    await browser.storage.local.set({ oxideTorStatus: snap });
  } catch { lastPublished = ""; }
  return snap;
}
function helperGoneMessage(err) {
  const raw = String((err && err.message) || err || "");
  // Plain, actionable detail per failure class; never a raw
  // engine string (it can carry install paths).
  if (/no such native application|not found|no such host/i.test(raw))
    return "Tor's helper is not registered on this computer, so " +
      "Tor cannot start. Reinstalling Oxide usually fixes this. " +
      "Tor tabs stay blocked; nothing went over your normal " +
      "connection.";
  if (raw)
    return "Tor's helper stopped before Tor could connect. " +
      "Antivirus or firewall software sometimes blocks it. " +
      "Try again; Tor tabs stay blocked and nothing went over " +
      "your normal connection.";
  return "Tor stopped, so Tor tabs are blocked until you " +
    "connect again. Nothing went over your normal connection.";
}
function connectHelper() {
  if (helperPort) return helperPort;
  if (!browser.runtime.connectNative)
    throw new Error("Native messaging is not available in this build.");
  const port = browser.runtime.connectNative("oxide_tor");
  helperPort = port;
  port.onMessage.addListener((msg) => {
    const status = Core.normalizeHelperStatus(msg);
    if (status) { helper = status; publishSnapshot(); }
  });
  port.onDisconnect.addListener(() => {
    const err = browser.runtime.lastError;
    helperPort = null;
    // Helper gone = Tor state unknown = not ready. Tor tabs block
    // immediately; a stale "running" must never keep routing.
    helper = { state: "unavailable", bootstrap: null,
      circuitEstablished: null, message: helperGoneMessage(err) };
    publishSnapshot();
  });
  return port;
}
async function helperCommand(cmd) {
  let port;
  try {
    port = connectHelper();
  } catch (e) {
    helper = { state: "unavailable", bootstrap: null,
      circuitEstablished: null, message: helperGoneMessage(e) };
    await publishSnapshot();
    return status();
  }
  let extra = {};
  if (cmd === "start") {
    // Bridge lines (user-entered, sensitive): stored only in this
    // slice's local storage, never synced/logged, sent only to the
    // local helper which validates them fail-closed. The Bridges UI
    // that writes oxideTorBridges is not shipped yet (native Tor
    // Home says so honestly); this is the plumbing for it.
    try {
      const r = await browser.storage.local.get("oxideTorBridges");
      if (Array.isArray(r.oxideTorBridges) && r.oxideTorBridges.length)
        extra = { bridges: r.oxideTorBridges };
    } catch { /* no bridges = direct Tor, as before */ }
  }
  if (cmd === "start") {
    // A retry starts at 0, never at the last attempt's stale %.
    const already = helper.state === "starting";
    helper = { ...helper, state: "starting",
      bootstrap: already ? (helper.bootstrap ?? 0) : 0,
      circuitEstablished: false, message: "Starting Tor…" };
    await publishSnapshot();
  }
  try {
    port.postMessage({ cmd, ...extra });
  } catch (e) {
    helperPort = null;
    helper = { state: "unavailable", bootstrap: null,
      circuitEstablished: null, message: helperGoneMessage(e) };
    await publishSnapshot();
    return status();
  }
  if (cmd !== "start") {
    await new Promise((r) => setTimeout(r, 400));
    return status();
  }
  // The helper streams bootstrap %; wait until it settles (running /
  // error / unavailable) so callers never act on a half-open Tor.
  // Cap the wait: the UI keeps polling tor:status either way.
  const deadline = Date.now() + 120000;
  while (Date.now() < deadline) {
    if (!helperPort) break;
    if (helper.state === "running" && helper.bootstrap === 100) break;
    if (helper.state === "error" || helper.state === "unavailable") break;
    await new Promise((r) => setTimeout(r, 500));
  }
  return status();
}

async function status() {
  await loadState();
  if (helperPort) {
    try { helperPort.postMessage({ cmd: "health" }); } catch { /* */ }
    await new Promise((r) => setTimeout(r, 150));
  }
  if (state.torStoreId) {
    try {
      lastTorTabs = (await browser.tabs.query({}))
        .filter((t) => t.cookieStoreId === state.torStoreId).length;
    } catch { /* */ }
  }
  return publishSnapshot();
}

/* Native Tor Home command bridge: chrome writes oxideTorCommand
   into this slice's storage; run it and republish the snapshot. */
if (browser.storage && browser.storage.onChanged) {
  browser.storage.onChanged.addListener(async (changes, area) => {
    if (area !== "local" || !changes.oxideTorCommand) return;
    const cmd = changes.oxideTorCommand.newValue &&
      changes.oxideTorCommand.newValue.cmd;
    try {
      if (cmd === "connect") await helperCommand("start");
      else if (cmd === "disconnect") {
        await helperCommand("stop").catch(() => {});
        await saveState({ manualTor: false });
      } else if (cmd === "manualOn") {
        await ensureTorContainer();
        await saveState({ manualTor: true });
      } else if (cmd === "manualOff")
        await saveState({ manualTor: false });
      else if (cmd === "newIdentity")
        await handle({ type: "tor:newIdentity" });
      else if (cmd === "burn")
        await handle({ type: "tor:burn" });
    } catch { /* snapshot below says the honest state */ }
    await status();
  });
}

/* Tor opens a completely NEW window (Qasim 2026-12-26), its tab
   in the Tor container. A navigation asked from inside that
   window (sender tab already in the container) stays there. */
async function openTorWindow(msg, sender) {
  await loadState();
  if (msg.url && !Core.isWebUrl(msg.url))
    throw new Error("Tor windows only open web addresses.");
  if (msg.url && !torActive())
    throw new Error("Connect Tor first — Tor windows never load " +
      "over your normal connection.");
  const tor = await ensureTorContainer();
  const url = msg.url ||
    browser.runtime.getURL("private-tor.html?mode=tor");
  const senderTab = sender && sender.tab;
  if (msg.url && senderTab &&
      senderTab.cookieStoreId === tor.cookieStoreId) {
    const tab = await browser.tabs.update(senderTab.id, { url });
    return { tabId: tab.id, windowId: senderTab.windowId,
      status: await status() };
  }
  // Land on the extension page first and verify the container
  // before any target URL loads: if the engine ignores
  // cookieStoreId, the target must never start loading clearnet.
  const landing = browser.runtime.getURL("private-tor.html?mode=tor");
  let win = null;
  try {
    win = await browser.windows.create(
      { url: landing, cookieStoreId: tor.cookieStoreId });
  } catch { /* older engine: create then add a container tab */ }
  let tab = win && win.tabs && win.tabs[0];
  if (!tab || tab.cookieStoreId !== tor.cookieStoreId) {
    if (!win) win = await browser.windows.create({ url: landing });
    tab = await browser.tabs.create(
      { url: landing, cookieStoreId: tor.cookieStoreId,
        windowId: win.id });
    if (tab.cookieStoreId !== tor.cookieStoreId)
      throw new Error("Tor tab could not be isolated, so nothing " +
        "was opened over your normal connection.");
    for (const t of (win.tabs || []))
      if (t.id !== tab.id) {
        try { await browser.tabs.remove(t.id); } catch { /* */ }
      }
  }
  tabStores.set(tab.id, tor.cookieStoreId);
  if (msg.url) await browser.tabs.update(tab.id, { url });
  return { tabId: tab.id, windowId: win.id, status: await status() };
}

async function clearTorCookies() {
  if (!state.torStoreId || !browser.cookies) return 0;
  const cookies = await browser.cookies.getAll({ storeId: state.torStoreId });
  for (const c of cookies) {
    const url = (c.secure ? "https://" : "http://") +
      c.domain.replace(/^\./, "") + c.path;
    try { await browser.cookies.remove(
      { url, name: c.name, storeId: state.torStoreId }); } catch { /* */ }
  }
  return cookies.length;
}

async function handle(msg, sender) {
  switch (msg && msg.type) {
    case "tor:status": return status();
    case "tor:connect": return helperCommand("start");
    case "tor:disconnect": {
      const s = await helperCommand("stop").catch(() => status());
      await saveState({ manualTor: false });
      return s;
    }
    case "tor:setManual": {
      const ep = Core.validSocks(state.socksHost,
        Number(msg.socksPort) || state.socksPort);
      await saveState({ manualTor: !!msg.on, socksPort: ep.port });
      return status();
    }
    // tor:openTab kept as an alias: it opens a new Tor WINDOW.
    case "tor:openTab":
    case "tor:openTorWindow": return openTorWindow(msg, sender);
    case "tor:openPrivate": {
      if (msg.url && !Core.isWebUrl(msg.url))
        throw new Error("Private windows only open web addresses.");
      const win = await browser.windows.create(
        { incognito: true, url: msg.url || undefined });
      return { windowId: win.id };
    }
    case "tor:getConfig": {
      const r = await browser.storage.local.get(
        ["oxideTorBridges", "oxideTorSecurityLevel"]);
      return {
        bridges: Array.isArray(r.oxideTorBridges) ? r.oxideTorBridges : [],
        securityLevel: ["standard", "safer", "safest"]
          .includes(r.oxideTorSecurityLevel)
          ? r.oxideTorSecurityLevel : "standard",
      };
    }
    case "tor:setBridges": {
      // Same shape gate as the native Bridges sheet; the helper
      // re-validates strictly and refuses to start on a bad line
      // (never a silent direct fallback). Stored local-only.
      const lines = (Array.isArray(msg.lines) ? msg.lines : [])
        .map((l) => String(l).trim()).filter(Boolean).slice(0, 32);
      const bad = lines.find((l) =>
        !/^(obfs4|snowflake|meek_lite|webtunnel|scramblesuit)\s+\S+|^[A-Za-z0-9.-]+:\d+\s+[0-9A-Fa-f]{40}/.test(l) ||
        /[\r\n;|&$`]/.test(l));
      if (bad) throw new Error("That line does not look like a " +
        "bridge line. Copy the full line from bridges.torproject.org.");
      await browser.storage.local.set({ oxideTorBridges: lines });
      return { saved: lines.length };
    }
    case "tor:setSecurityLevel": {
      const level = ["standard", "safer", "safest"].includes(msg.level)
        ? msg.level : "standard";
      // Slice storage is the bridge: native chrome applies it via
      // applySecurityLevel (oxide.security.level pref) -- see the
      // native patch note; the snapshot carries it either way.
      await browser.storage.local.set({ oxideTorSecurityLevel: level });
      await saveState({ securityLevel: level });
      await publishSnapshot();
      return { securityLevel: level };
    }
    case "tor:newCircuit": {
      // New circuit for this tab != New identity: fresh route,
      // cookies/sign-ins kept, only the asking tab reloads.
      if (!(helper.state === "running" && helper.bootstrap === 100 &&
          helperPort))
        throw new Error("Connect Tor first — a new circuit needs " +
          "a live Tor connection.");
      helperPort.postMessage({ cmd: "newnym" });
      let reloaded = false;
      const tab = sender && sender.tab;
      if (tab && state.torStoreId &&
          tab.cookieStoreId === state.torStoreId) {
        try {
          await browser.tabs.reload(tab.id, { bypassCache: true });
          reloaded = true;
        } catch { /* */ }
      }
      return { reloaded,
        note: "New circuit requested for this tab. You stay signed in." };
    }
    case "tor:newIdentity": {
      let viaHelper = false;
      if (helper.state === "running" && helper.bootstrap === 100 && helperPort) {
        helperPort.postMessage({ cmd: "newnym" });
        viaHelper = true;
      }
      const cleared = await clearTorCookies();
      let reloaded = 0;
      if (state.torStoreId) {
        const tabs = (await browser.tabs.query({}))
          .filter((t) => t.cookieStoreId === state.torStoreId);
        for (const t of tabs) {
          try { await browser.tabs.reload(t.id, { bypassCache: true }); reloaded++; }
          catch { /* */ }
        }
      }
      return { viaHelper, cookiesCleared: cleared, tabsReloaded: reloaded,
        note: viaHelper
          ? "New Tor circuit requested; Tor cookies cleared and tabs reloaded."
          : "Tor cookies cleared and tabs reloaded. A fresh circuit needs Tor connected." };
    }
    case "tor:burn": {
      let closed = 0;
      if (state.torStoreId) {
        const tabs = (await browser.tabs.query({}))
          .filter((t) => t.cookieStoreId === state.torStoreId);
        for (const t of tabs) {
          try { await browser.tabs.remove(t.id); closed++; } catch { /* */ }
        }
      }
      const cleared = await clearTorCookies();
      let historyCleared = 0;
      if (browser.history) {
        try {
          const items = await browser.history.search(
            { text: ".onion", maxResults: 10000, startTime: 0 });
          for (const i of items)
            if (Core.isOnion(i.url)) {
              await browser.history.deleteUrl({ url: i.url });
              historyCleared++;
            }
        } catch { /* history API unavailable: cookies/tabs still done */ }
      }
      return { tabsClosed: closed, cookiesCleared: cleared,
        historyCleared };
    }
    case "tor:burnPrivate": {
      const wins = await browser.windows.getAll();
      let closed = 0;
      for (const w of wins) {
        if (w.incognito) {
          try { await browser.windows.remove(w.id); closed++; } catch { /* */ }
        }
      }
      return { windowsClosed: closed };
    }
    default: throw new Error("Unknown Private/Tor request.");
  }
}
const wrap = (fn) => (msg, sender, sendResponse) => {
  fn(msg, sender).then(
    (result) => sendResponse({ ok: true, result }),
    (err) => sendResponse({ ok: false, error: String(err && err.message || err) }));
  return true;
};
browser.runtime.onMessage.addListener(
  wrap((msg, sender) => handle(msg, sender)));
if (browser.runtime.onMessageExternal) {
  browser.runtime.onMessageExternal.addListener(wrap(async (msg, sender) => {
    if (sender.id !== "settings@oxide.orin") throw new Error("Not allowed.");
    return handle(msg, sender);
  }));
}

async function openSettingsPanel(tab, hash, fallbackPage) {
  let url = browser.runtime.getURL(fallbackPage);
  try {
    const all = await browser.management.getAll();
    const settings = all.find(e =>
      e.id === "settings@oxide.orin" && e.enabled !== false && e.optionsUrl);
    if (settings && /^moz-extension:\/\/[^/]+\/settings\.html$/i
        .test(settings.optionsUrl.split("#")[0]))
      url = settings.optionsUrl.split("#")[0] + "#" + hash;
  } catch (e) { /* own page */ }
  if (tab && tab.id != null) return browser.tabs.update(tab.id, { url });
  const [active] = await browser.tabs.query({ active: true, currentWindow: true });
  if (active) return browser.tabs.update(active.id, { url });
  return browser.tabs.create({ url });
}
if (browser.browserAction) {
  browser.browserAction.onClicked.addListener(tab =>
    openSettingsPanel(tab, "privacy/private-tor", "private-tor.html"));
}
