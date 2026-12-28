"use strict";
/* Oxide Library background: toolbar button opens the Library tab;
   context menu saves the current page to the Reading List; tracks the
   last real web tab so "Add current page" works from the Library tab
   itself (where the active tab is the Library). Private-window tabs
   are never recorded. */
const api = typeof browser !== "undefined" ? browser : null;
/* readingList/pageWatches/rssFeeds/bookmarkTags/lastWebTab are
   encrypt-on-write (oxideEnc: envelopes in storage.local, device key
   in IndexedDB) via oxide-library-store.js; legacy plaintext under
   the bare keys is migrated encrypt-verify-delete on first run. */
const libStore = (api && typeof OxideLibraryStore !== "undefined")
  ? OxideLibraryStore.forApi(api) : null;

const isOnionUrl = (u) => { try {
  return new URL(u).hostname.toLowerCase().endsWith(".onion");
} catch { return false; } };
let torStoreCache = undefined;
async function isTorTab(tab) {
  if (!tab) return false;
  if (isOnionUrl(tab.url || "")) return true;
  if (!tab.cookieStoreId || !api.contextualIdentities) return false;
  if (torStoreCache === undefined) {
    try {
      const ids = await api.contextualIdentities.query({});
      const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
      torStoreCache = tor ? tor.cookieStoreId : null;
    } catch { torStoreCache = null; }
  }
  return !!torStoreCache && tab.cookieStoreId === torStoreCache;
}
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
/* User-granted feed/watch fetch: redirects are followed manually so
   a public feed cannot bounce the request into the LAN or onto an
   .onion, and the body is size-capped before parsing. */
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

if (libStore) libStore.ready().then(async () => {
  // One-time migration: old encrypted readingList -> native queue,
  // then clear it so no second live store remains (CRIT-08).
  try {
    const old = await libStore.get("readingList", []);
    if (Array.isArray(old) && old.length) {
      const cur = await api.storage.local.get("oxideReadingQueue");
      const queue = Array.isArray(cur.oxideReadingQueue)
        ? cur.oxideReadingQueue : [];
      const seen = new Set(queue.map(i => i.url));
      for (const item of old)
        if (item && item.url && !seen.has(item.url)) queue.push(item);
      await api.storage.local.set(
        { oxideReadingQueue: queue.slice(0, 500) });
      await libStore.set("readingList", []);
    }
  } catch (e) { /* retry next startup; nothing deleted on failure */ }
}).catch(() => {});
if (api) {
  // Toolbar button opens the Library page itself in the SAME
  // tab. (It used to jump to settings.html#tabs/library, a hash
  // that no longer exists after the Settings restructure, so
  // the click appeared to do nothing. On desktop the native
  // layer intercepts the toolbar click and opens Oxide's
  // Library surface; this is the slice-only fallback.)
  async function openLibrary(tab) {
    const url = api.runtime.getURL("library.html");
    if (tab && tab.id != null) return api.tabs.update(tab.id, { url });
    const [active] = await api.tabs.query({ active: true, currentWindow: true });
    if (active) return api.tabs.update(active.id, { url });
    return api.tabs.create({ url }); // no tab exists at all: only fallback
  }
  api.browserAction.onClicked.addListener(tab => openLibrary(tab));

  if (api.contextMenus) {
    api.contextMenus.create({
      id: "oxide-reading-list-add",
      title: "Save to Reading List",
      contexts: ["page", "link"]
    });
    api.contextMenus.create({
      id: "oxide-page-watch-add",
      title: "Watch this page for changes",
      contexts: ["page", "link"]
    });
    api.contextMenus.onClicked.addListener(async (info, tab) => {
      if (info.menuItemId === "oxide-page-watch-add") {
        const url = info.linkUrl || (tab && tab.url);
        if (!url || !/^https?:/i.test(url) || isOnionUrl(url) ||
            tab?.incognito || await isTorTab(tab)) return;
        const pageWatches = await libStore.get("pageWatches", []);
        if (pageWatches.some(w => w.url === url)) return;
        pageWatches.unshift(OxideLibraryCore.normalizeWatch({
          id: Date.now().toString(36), url,
          title: info.linkUrl ? (info.linkText || url) : ((tab && tab.title) || url),
          intervalMin: 60 }));
        await libStore.set("pageWatches", pageWatches);
        return;
      }
      if (info.menuItemId !== "oxide-reading-list-add") return;
      const url = info.linkUrl || (tab && tab.url);
      if (!url || !/^https?:/i.test(url) || isOnionUrl(url) ||
          tab?.incognito || await isTorTab(tab)) return;
      // Single Reading List store: native pref oxide.readingList.
      // Slices cannot write prefs, so enqueue; native merges.
      const cur = await api.storage.local.get("oxideReadingQueue");
      const queue = Array.isArray(cur.oxideReadingQueue)
        ? cur.oxideReadingQueue : [];
      if (queue.some(i => i.url === url)) return;
      let cleanReadingUrl = url;
      try { const u = new URL(url); u.username = ""; u.password = "";
        cleanReadingUrl = u.href; } catch { return; }
      if (cleanReadingUrl.length > 4096) return;
      queue.unshift({
        id: Date.now().toString(36),
        title: String(info.linkUrl ? (info.linkText || url)
          : ((tab && tab.title) || url)).slice(0, 500),
        url: cleanReadingUrl, addedAt: Date.now(), read: false
      });
      await api.storage.local.set(
        { oxideReadingQueue: queue.slice(0, 500) });
    });
  }

  // Native context-menu "Watch this page" door: the native menu
  // replaces the stock one, so this slice's context-menu item is
  // never shown. Chrome writes oxideLibraryCommand into this
  // slice's storage; the watch lands in the encrypted store here
  // (single store, never a plaintext copy from native).
  if (api.storage && api.storage.onChanged && libStore) {
    api.storage.onChanged.addListener(async (changes, area) => {
      if (area !== "local" || !changes.oxideLibraryCommand) return;
      const cmd = changes.oxideLibraryCommand.newValue;
      if (!cmd || cmd.type !== "watch-page") return;
      try { await api.storage.local.remove("oxideLibraryCommand"); }
      catch (e) {}
      if (!cmd.url || !/^https?:/i.test(cmd.url) ||
          isOnionUrl(cmd.url)) return;
      const pageWatches = await libStore.get("pageWatches", []);
      if (pageWatches.some(w => w.url === cmd.url)) return;
      pageWatches.unshift(OxideLibraryCore.normalizeWatch({
        id: Date.now().toString(36), url: cmd.url,
        title: cmd.title || cmd.url, intervalMin: 60 }));
      await libStore.set("pageWatches", pageWatches);
    });
  }

  const remember = async tabId => {
    try {
      const tab = await api.tabs.get(tabId);
      if (!tab || tab.incognito || !tab.url ||
          !/^https?:/i.test(tab.url) || isOnionUrl(tab.url) ||
          await isTorTab(tab)) return;
      const fav = typeof tab.favIconUrl === "string" &&
        /^(https?:|data:image\/|moz-extension:)/i.test(tab.favIconUrl) &&
        tab.favIconUrl.length <= 4096 ? tab.favIconUrl : "";
      await libStore.set("lastWebTab",
        { title: String(tab.title || tab.url).slice(0, 500),
          url: String(tab.url).slice(0, 4096), favIconUrl: fav });
    } catch (e) { /* tab already gone */ }
  };
  api.tabs.onActivated.addListener(({ tabId }) => remember(tabId));
  api.tabs.onUpdated.addListener((tabId, change, tab) => {
    if (tab.active && change.status === "complete") remember(tabId);
  });
}

/* RSS auto-refresh: every 6 hours, only feeds whose origin permission the
   user already granted (background cannot prompt). Fetched directly,
   credentials omitted, same parser shape as library.js. */
if (api && api.alarms) {
  api.alarms.create("oxide-rss-refresh", { periodInMinutes: 360 });
  api.alarms.onAlarm.addListener(async (alarm) => {
    if (alarm.name !== "oxide-rss-refresh") return;
    const rssFeeds = await libStore.get("rssFeeds", []);
    if (!rssFeeds.length) return;
    let changed = false;
    for (const feed of rssFeeds) {
      try {
        const origin = new URL(feed.url).origin + "/*";
        if (api.permissions &&
            !await api.permissions.contains({ origins: [origin] })) continue;
        const doc = new DOMParser().parseFromString(
          await fetchCappedText(feed.url), "text/xml");
        if (doc.querySelector("parsererror")) throw new Error("not a valid feed");
        const text = (el, sel) => el.querySelector(sel)?.textContent?.trim() || "";
        const channel = doc.querySelector("channel") || doc.querySelector("feed");
        feed.title = (channel && text(channel, ":scope > title")) || feed.title;
        feed.items = [...doc.querySelectorAll("item, entry")]
          .slice(0, 200).map((n) => {
          let link = text(n, "link");
          if (!link) link = n.querySelector("link")?.getAttribute("href") || "";
          const d = text(n, "pubDate") || text(n, "published") || text(n, "updated");
          const date = d ? Date.parse(d) : NaN;
          return { title: (text(n, "title") || link).slice(0, 500),
            link: link.slice(0, 4096),
            date: isNaN(date) ? null : date };
        }).filter((i) => /^https?:/i.test(i.link));
        feed.lastFetched = Date.now(); feed.error = ""; changed = true;
      } catch (err) {
        feed.error = err.message || String(err); changed = true;
      }
    }
    if (changed) await libStore.set("rssFeeds", rssFeeds);
  });
}

/* Page Watch: check due watches every 15 minutes (each watch keeps
   its own interval), hash visible text, notify on change. Fetched
   directly from this device, credentials omitted, only origins the
   user already granted. Private/Tor pages are never added. */
if (api && api.alarms && typeof OxideLibraryCore !== "undefined") {
  api.alarms.create("oxide-page-watch", { periodInMinutes: 15 });
  api.alarms.onAlarm.addListener(async (alarm) => {
    if (alarm.name !== "oxide-page-watch") return;
    const pageWatches = await libStore.get("pageWatches", []);
    if (!pageWatches.length) return;
    let changed = false;
    for (let i = 0; i < pageWatches.length; i++) {
      const w = OxideLibraryCore.normalizeWatch(pageWatches[i]);
      if (!w || !OxideLibraryCore.watchDue(w, Date.now())) continue;
      try {
        const origin = new URL(w.url).origin + "/*";
        if (api.permissions &&
            !await api.permissions.contains({ origins: [origin] })) continue;
        const { watch, notify } = OxideLibraryCore.applyWatchResult(
          w, await fetchCappedText(w.url), Date.now());
        pageWatches[i] = watch; changed = true;
        if (notify && api.notifications) {
          api.notifications.create("oxide-watch-" + w.id, {
            type: "basic", iconUrl: "icon.svg",
            title: "Page changed",
            message: (w.title || w.url) + " has changed since you last looked.",
          }).catch(() => {});
        }
      } catch (err) {
        pageWatches[i] = { ...w, error: err.message || String(err),
          lastChecked: Date.now() };
        changed = true;
      }
    }
    if (changed) await libStore.set("pageWatches", pageWatches);
  });
  if (api.notifications?.onClicked) {
    api.notifications.onClicked.addListener(async (id) => {
      if (!id.startsWith("oxide-watch-")) return;
      const pageWatches = await libStore.get("pageWatches", []);
      const w = pageWatches.find(x => "oxide-watch-" + x.id === id);
      if (w && /^https?:/i.test(w.url) && !isOnionUrl(w.url))
        api.tabs.create({ url: w.url }).catch(() => {});
    });
  }
}
