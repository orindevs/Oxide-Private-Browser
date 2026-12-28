"use strict";
/* Oxide Reader engine. Toolbar click on a web page extracts the article
   from THAT tab (own Readability-style scorer, loaded content only —
   nothing is fetched, unlocked or invented) and opens reader.html in the
   same tab. The extracted text lives only in this background page's
   memory: never written to disk, so Private/Tor articles leave no trace.
   Toolbar click on an internal page opens Reader appearance inside the
   Settings window instead. Settings panel choices arrive by external
   message and are mapped to the storage keys reader.js reads. */
let currentArticle = null;
const ARTICLE_TTL_MS = 30 * 60 * 1000;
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

const EXTRACTOR = `(() => {
  const clean = (s) => (s || "").replace(/\\s+/g, " ").trim();
  const bad = /nav|header|footer|sidebar|menu|cookie|popup|banner|promo|related|comment|share|social|newsletter|advert/i;
  const candidates = [...document.querySelectorAll("article, main, [role=main], section, div")].slice(0, 2000);
  let best = null, bestScore = 0, scanned = 0;
  for (const el of candidates) {
    if (bad.test(el.className + " " + el.id) && el.tagName !== "ARTICLE") continue;
    let score = 0;
    for (const p of [...el.querySelectorAll(":scope p")].slice(0, 500)) {
      if (++scanned > 20000) break;
      const t = clean(p.textContent);
      if (t.length > 40) score += t.length;
    }
    if (el.tagName === "ARTICLE") score *= 1.5;
    if (score > bestScore) { bestScore = score; best = el; }
  }
  const rootEl = bestScore > 200 ? best : document.body;
  // Clone so style/script text (Wikipedia .mw-parser-output CSS)
  // never leaks into article blocks, without mutating the page.
  const root = rootEl.cloneNode(true);
  root.querySelectorAll("script, style, noscript").forEach((e) => e.remove());
  const blocks = [];
  const seen = new Set();
  for (const el of root.querySelectorAll("h2, h3, p, blockquote, li, pre")) {
    if (el.closest("nav, header, footer, aside, form")) continue;
    if (bad.test(el.className + " " + el.id)) continue;
    const text = clean(el.textContent);
    const min = el.tagName === "P" ? 25 : 3;
    if (text.length < min || seen.has(text)) continue;
    seen.add(text);
    blocks.push({ tag: el.tagName.toLowerCase(), text: text.slice(0, 4000) });
    if (blocks.length >= 300) break;
  }
  const title = clean(document.querySelector("h1")?.textContent) ||
    clean(document.title);
  let byline = clean(document.querySelector(
    "meta[name=author], meta[property='article:author']")?.content) ||
    clean(document.querySelector("[rel=author], .byline, [class*=author]")?.textContent)
      .slice(0, 80);
  // Reject navigation/authority-control junk masquerading as an
  // author (Wikipedia: "showAuthority control databases ...").
  if (/authority control/i.test(byline) ||
      (byline.length > 40 &&
        byline.length / Math.max(1, byline.split(" ").length) > 11))
    byline = "";
  const standfirst = clean(document.querySelector(
    "meta[name=description], meta[property='og:description']")?.content);
  const pageText = clean(document.body?.innerText).slice(0, 20000).toLowerCase();
  // Only call it gated when little readable text actually loaded;
  // a long article mentioning sign-in/subscribe (Wikipedia) is not
  // behind a wall.
  const extractedChars = blocks.reduce((n, b) => n + b.text.length, 0);
  const gated = extractedChars < 1500 &&
    /sign in to (continue|read)|subscribe to (continue|read)|already a subscriber|members? only|paywall/.test(pageText);
  return { title, byline, standfirst, blocks, gated,
    lang: document.documentElement.lang || "",
    url: location.href, host: location.hostname };
})()`;

async function extractFromTab(tab) {
  const [result] = await browser.tabs.executeScript(tab.id, { code: EXTRACTOR });
  if (!result || !result.blocks?.length)
    throw new Error("No readable article text found on this page.");
  currentArticle = { ...result, incognito: !!tab.incognito,
    tor: await isTorTab(tab), windowId: tab.windowId,
    extractedAt: Date.now() };
  return currentArticle;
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

if (typeof browser !== "undefined" && browser.browserAction) {
  browser.browserAction.onClicked.addListener(async (tab) => {
    if (tab && /^https?:/.test(tab.url || "")) {
      try {
        await extractFromTab(tab);
        return browser.tabs.update(tab.id,
          { url: browser.runtime.getURL("reader.html") });
      } catch (e) { /* fall through to appearance panel */ }
    }
    return openSettingsPanel(tab, "appearance/reader", "reader.html");
  });
  browser.runtime.onMessage.addListener((msg, sender) => {
    if (msg?.type === "oxide-reader-get") {
      if (currentArticle &&
          Date.now() - currentArticle.extractedAt > ARTICLE_TTL_MS)
        currentArticle = null;
      // Cross-context refusal: an article extracted in Private/Tor
      // is only readable from that same window/context.
      return (async () => {
        if (!currentArticle) return null;
        const tab = sender && sender.tab;
        if (!tab) return null;
        if (currentArticle.windowId != null &&
            tab.windowId !== currentArticle.windowId) return null;
        if (!!tab.incognito !== !!currentArticle.incognito) return null;
        if (await isTorTab(tab) !== !!currentArticle.tor &&
            currentArticle.tor) return null;
        return currentArticle;
      })();
    }
    if (msg?.type === "oxide-reader-extract-current") {
      return (async () => {
        const winId = sender?.tab?.windowId;
        const tabs = await browser.tabs.query(
          winId != null ? { windowId: winId } : { currentWindow: true });
        const web = [];
        for (const t of tabs)
          if (/^https?:/.test(t.url || "") && !t.incognito &&
              !await isTorTab(t)) web.push(t);
        const target = web.sort((a, b) =>
          (b.lastAccessed || 0) - (a.lastAccessed || 0))[0];
        if (!target) throw new Error("Open a web page first, then tap Read current page.");
        return extractFromTab(target);
      })();
    }
  });
  // Native main-menu "Reader view" door: storage command bridge
  // (chrome cannot message this background directly). Extracts the
  // named page if it is still the active tab, else the most recent
  // web tab; opens reader.html in that tab.
  if (browser.storage && browser.storage.onChanged) {
    browser.storage.onChanged.addListener(async (changes, area) => {
      if (area !== "local" || !changes.oxideReaderCommand) return;
      const cmd = changes.oxideReaderCommand.newValue;
      if (!cmd || cmd.type !== "extract-current") return;
      try { await browser.storage.local.remove("oxideReaderCommand"); }
      catch (e) {}
      try {
        const tabs = await browser.tabs.query({ currentWindow: true });
        const web = tabs.filter((x) => /^https?:/.test(x.url || ""));
        // Exact named active tab only: never extract a different
        // (possibly Private/Tor) tab than the user asked for.
        const target = web.find((x) => x.url === cmd.url && x.active);
        if (!target) throw new Error("no web tab");
        await extractFromTab(target);
        await browser.storage.local.set({ oxideReaderResult:
          { ok: true, url: cmd.url, at: Date.now() } });
        await browser.tabs.update(target.id,
          { url: browser.runtime.getURL("reader.html") });
      } catch (e) {
        // Never a silent no-op: native falls back / toasts.
        try { await browser.storage.local.set({ oxideReaderResult:
          { ok: false, url: cmd.url, at: Date.now(),
            error: String(e && e.message || e) } }); } catch (_) {}
      }
    });
  }
  // Settings Reader panel -> appearance storage keys reader.js reads.
  const SENDERS = new Set(["settings@oxide.orin", "onboarding@oxide.orin"]);
  browser.runtime.onMessageExternal.addListener(async (msg, sender) => {
    if (!SENDERS.has(sender?.id)) return;
    if (msg?.type !== "oxide-apply" || msg.scope !== "reader") return;
    const v = msg.values || {};
    const patch = {};
    const theme = { Obsidian: "dark", Black: "black", Sepia: "sepia", White: "light" }[v.background];
    if (theme) patch["oxideReader-theme"] = theme;
    if (v.font) patch["oxideReader-font"] = /serif/i.test(v.font) && !/sans/i.test(v.font) ? "serif" : "sans";
    const size = { Small: "16", Medium: "19", Large: "22", "Extra large": "25" }[v.size];
    if (size) patch["oxideReader-font-size"] = size;
    if (typeof v.listen === "boolean") patch["oxideReader-listen"] = v.listen ? "1" : "";
    if (Object.keys(patch).length) await browser.storage.local.set(patch);
    return true;
  });
}
