"use strict";
/* Oxide Tools background: media detection (local only), userscript
   injection, toolbar/command/context-menu entry points.
   Nothing here sends data anywhere. */

const MEDIA_EXT = /\.(mp4|webm|mkv|mov|m4v|mp3|m4a|ogg|oga|opus|wav|flac|m3u8|mpd)(\?|#|$)/i;
// Streaming/DRM hosts are never sniffed or extracted.
const BLOCKED_HOST = /(^|\.)(youtube\.com|youtube-nocookie\.com|googlevideo\.com|netflix\.com|disneyplus\.com|hulu\.com|primevideo\.com|spotify\.com)$/i;

const isOnionUrl = (u) => { try {
  return new URL(u).hostname.toLowerCase().endsWith(".onion");
} catch { return false; } };
let torStoreCache = undefined;
async function isTorTab(tab) {
  if (!tab) return false;
  if (isOnionUrl(tab.url || "")) return true;
  if (!tab.cookieStoreId || !browser.contextualIdentities) return false;
  if (torStoreCache === undefined) {
    try {
      const ids = await browser.contextualIdentities.query({});
      const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
      torStoreCache = tor ? tor.cookieStoreId : null;
    } catch { torStoreCache = null; }
  }
  return !!torStoreCache && tab.cookieStoreId === torStoreCache;
}
async function openTools(hash) {
  // Toolbar/commands/context menus open the Tools page view named
  // by the hash (palette / translate / media / pdf / extensions /
  // userscripts). Redirecting to settings.html#extensions/tools
  // lost the palette/translate distinction and orphaned every
  // view except the Settings subpanel (graph audit 2026-12-27);
  // the shadow Settings surface is being retired in favour of
  // native Settings, so the slice page is the real door.
  const url = browser.runtime.getURL(
    "tools.html" + (hash ? "#" + hash : ""));
  const tabs = await browser.tabs.query({ active: true, currentWindow: true });
  if (tabs[0]) return browser.tabs.update(tabs[0].id, { url });
  return browser.tabs.create({ url }); // no tab exists at all: only fallback
}

browser.browserAction.onClicked.addListener(() => openTools("translate"));
browser.commands.onCommand.addListener(cmd => {
  if (cmd === "open-palette") openTools("palette");
  if (cmd === "open-tools") openTools("translate");
});

browser.runtime.onInstalled.addListener(() => {
  browser.contextMenus.create({
    id: "oxide-translate-selection", title: "Translate selection with Oxide",
    contexts: ["selection"],
  });
  browser.contextMenus.create({
    id: "oxide-open-tools", title: "Oxide Tools", contexts: ["page", "link"],
  });
});
browser.contextMenus.onClicked.addListener(async (info, tab) => {
  if (info.menuItemId === "oxide-open-tools") return openTools("translate");
  if (info.menuItemId === "oxide-translate-selection") {
    if (tab?.incognito || await isTorTab(tab)) return;
    await browser.storage.local.set({ pendingSelection:
      { text: String(info.selectionText || "").slice(0, 5000),
        at: Date.now() } });
    return openTools("translate");
  }
});

/* ---- Media detection -------------------------------------------------
   Observes response headers only (never request bodies, never cookies).
   A media file is recorded when its content type or extension says so.
   Detection only: streams (.m3u8/.mpd) are labelled, not downloaded,
   and DRM/streaming hosts above are skipped entirely. Private tabs are
   never recorded. */
async function recordMedia(details, kind, contentType) {
  try {
    const prefs = (await browser.storage.local.get("oxideToolsPrefs"))
      .oxideToolsPrefs || {};
    if (prefs.media === false) return; // Settings Tools panel master switch
    const u = new URL(details.url);
    if (!/^https?:$/.test(u.protocol) || BLOCKED_HOST.test(u.hostname) ||
        u.hostname.toLowerCase().endsWith(".onion")) return;
    if (details.tabId == null || details.tabId < 0) return;
    let title = u.hostname;
    if (details.tabId >= 0) {
      const tab = await browser.tabs.get(details.tabId).catch(() => null);
      if (!tab || tab.incognito || await isTorTab(tab)) return;
      title = tab.title || title;
    }
    if (details.url.length > 4096) return;
    u.username = ""; u.password = "";
    const cleanUrl = u.href;
    let rawName = u.pathname.split("/").filter(Boolean).pop() || u.hostname;
    try { rawName = decodeURIComponent(rawName); } catch { /* keep raw */ }
    const fileName = rawName.replace(/[\\/:*?"<>|\u0000-\u001f]/g, "_")
      .replace(/^\.+/, "").slice(0, 180) || "media";
    const store = await browser.storage.local.get({ detectedMedia: [] });
    const list = store.detectedMedia.filter(m => m.url !== cleanUrl);
    list.unshift({
      id: Date.now() + "-" + Math.random().toString(36).slice(2, 8),
      url: cleanUrl, pageTitle: String(title).slice(0, 200),
      host: u.hostname, fileName,
      kind, contentType: String(contentType || "").slice(0, 100),
      detectedAt: Date.now(),
    });
    await browser.storage.local.set({ detectedMedia: list.slice(0, 50) });
    const badge = Math.min(list.length, 99);
    browser.browserAction.setBadgeText({ text: badge ? String(badge) : "" });
    browser.browserAction.setBadgeBackgroundColor({ color: "#FF6B2B" });
  } catch (e) { /* detection must never break browsing */ }
}

browser.webRequest.onHeadersReceived.addListener(details => {
  const header = (details.responseHeaders || [])
    .find(h => h.name.toLowerCase() === "content-type");
  const type = header ? header.value.split(";")[0].trim().toLowerCase() : "";
  const ext = (details.url.match(MEDIA_EXT) || [])[1];
  let kind = null;
  if (type.startsWith("video/")) kind = "video";
  else if (type.startsWith("audio/")) kind = "audio";
  else if (type.includes("mpegurl") || ext === "m3u8" || ext === "mpd" ||
           type.includes("dash+xml")) kind = "stream";
  else if (ext) kind = /mp3|m4a|ogg|oga|opus|wav|flac/i.test(ext) ? "audio" : "video";
  if (kind) recordMedia(details, kind, type);
}, { urls: ["<all_urls>"], types: ["media", "object", "xmlhttprequest", "other", "sub_frame"] },
   ["responseHeaders"]);

/* ---- Userscripts ------------------------------------------------------
   User-written scripts stored locally, matched by a simple glob the user
   sets, injected with tabs.executeScript. Never in private tabs, never
   on browser/internal pages. This is not a full Greasemonkey engine:
   no GM_* APIs, no @require, no sandbox isolation (see README). */
function globToRegExp(glob) {
  const g = String(glob || "");
  // Cap wildcards: many .* segments against a long URL is a ReDoS.
  if (!g || g.length > 500 || (g.match(/\*/g) || []).length > 8)
    return /(?!)/;
  const esc = g.replace(/[.+^${}()|[\]\\]/g, "\\$&").replace(/\*/g, ".*");
  return new RegExp("^" + esc + "$", "i");
}
async function injectUserscripts(tab) {
  if (!tab || tab.incognito || !tab.url || !/^https?:/.test(tab.url) ||
      isOnionUrl(tab.url) || await isTorTab(tab)) return;
  const { userscripts, oxideToolsPrefs = {} } =
    await browser.storage.local.get({ userscripts: [], oxideToolsPrefs: {} });
  if (oxideToolsPrefs.userscripts === false) return; // master switch off
  for (const s of (Array.isArray(userscripts)
      ? userscripts.slice(0, 100) : [])) {
    if (!s.enabled || typeof s.code !== "string" || !s.code.trim() ||
        s.code.length > 512 * 1024 || !s.match ||
        String(s.match).length > 500) continue;
    let match = false;
    try { match = tab.url.length <= 4096 &&
      globToRegExp(s.match).test(tab.url); } catch (e) { match = false; }
    if (!match) continue;
    browser.tabs.executeScript(tab.id, { code: s.code, runAt: "document_idle" })
      .catch(() => { /* page may forbid injection (CSP etc.) — stay silent */ });
  }
}
browser.tabs.onUpdated.addListener((tabId, change, tab) => {
  if (change.status === "complete") injectUserscripts(tab);
});

/* ---- Messages from the Tools page ------------------------------------ */
browser.runtime.onMessage.addListener((msg, sender) => {
  if (!msg || typeof msg.type !== "string") return;
  if (msg.type === "clearMediaBadge") {
    browser.browserAction.setBadgeText({ text: "" });
    return Promise.resolve(true);
  }
  if (msg.type === "runUserscriptNow" && msg.scriptId) {
    return (async () => {
      const { userscripts } = await browser.storage.local.get({ userscripts: [] });
      const s = (Array.isArray(userscripts) ? userscripts : [])
        .find(x => x.id === msg.scriptId);
      if (!s) throw new Error("Script not found.");
      if (typeof s.code !== "string" || !s.code.trim() ||
          s.code.length > 512 * 1024)
        throw new Error("That script is too large to run.");
      const tabs = await browser.tabs.query({ currentWindow: true });
      const candidates = tabs.filter(t => /^https?:/.test(t.url || "") &&
        !t.incognito && !isOnionUrl(t.url))
        .sort((a, b) => (b.lastAccessed || 0) - (a.lastAccessed || 0));
      let target = null;
      for (const t of candidates)
        if (!await isTorTab(t)) { target = t; break; }
      if (!target) throw new Error("Open a web page first, then run the script.");
      await browser.tabs.executeScript(target.id, { code: s.code });
      return target.title || target.url;
    })();
  }
});

/* Cross-extension wiring: Settings Tools panel toggles arrive here.
   media/userscripts gate the engines above; translate gates tools.js;
   pdf is recorded for the PDF view (engine pref in the full build). */
browser.runtime.onMessageExternal.addListener(async (msg, sender) => {
  if (sender?.id !== "settings@oxide.orin") return;
  if (msg?.type !== "oxide-apply" || msg.scope !== "tools") return;
  const { oxideToolsPrefs = {} } = await browser.storage.local.get("oxideToolsPrefs");
  const next = { ...oxideToolsPrefs };
  for (const k of ["translate", "media", "pdf", "userscripts"])
    if (typeof msg.values?.[k] === "boolean") next[k] = msg.values[k];
  await browser.storage.local.set({ oxideToolsPrefs: next });
  if (next.media === false)
    browser.browserAction.setBadgeText({ text: "" });
  return true;
});
