"use strict";
/* Oxide Shield ad-blocking engine (slice half).
   ONE source of truth: the native Shield panel owns the engine prefs
   (tracking, fingerprinting, cookies, JavaScript/security level,
   HTTPS-only, Global Privacy Control). This slice must NEVER write
   browser.privacy prefs: doing so on startup reverted the user's
   native choices. The slice only runs what the engine cannot:
   - adblock:    webRequest blocking of bundled + downloaded filter
                 lists (subresources only; direct navigation loads)
   - https:      webRequest http->https upgrade, only when native
                 HTTPS-only is on (synced in, localhost/IP/.onion exempt)
   - cookies:    strip third-party Set-Cookie headers, only when the
                 native cookie choice asks for it (synced in)
   - gpc:        Sec-GPC: 1 header, only when native GPC is on
   Native toggles sync INTO this slice's storage (oxideShield) via
   the native layer; the Settings/onboarding slices send the same
   shape by external message (sender whitelisted). Per-site Shields
   down = exception list, synced from native. Counts are per-tab,
   real, and reset on main-frame navigation. */

// Bundled starter list of well-known ad/tracker hosts (suffix match).
// Honest scope: this bundled starter list plus the downloaded
// EasyList/EasyPrivacy/first-party lists below are Oxide
// Shield's own blocking. No uBlock Origin is bundled; if the user
// installs it themselves it runs alongside, and Shield never
// claims its lists or counts.
const BLOCKED_SUFFIXES = [
  "doubleclick.net","googlesyndication.com","googleadservices.com",
  "google-analytics.com","googletagmanager.com","googletagservices.com",
  "adservice.google.com","pagead2.googlesyndication.com",
  "connect.facebook.net","facebook.net","graph.facebook.com",
  "analytics.twitter.com","ads.twitter.com","static.ads-twitter.com",
  "bat.bing.com","clarity.ms","c.bing.com",
  "amazon-adsystem.com","assoc-amazon.com",
  "adnxs.com","adsrvr.org","rubiconproject.com","pubmatic.com",
  "openx.net","criteo.com","criteo.net","taboola.com","outbrain.com",
  "scorecardresearch.com","quantserve.com","quantcount.com",
  "hotjar.com","hotjar.io","fullstory.com","mixpanel.com","segment.com",
  "segment.io","amplitude.com","heap.io","heapanalytics.com",
  "mouseflow.com","luckyorange.com","crazyegg.com","optimizely.com",
  "newrelic.com","nr-data.net","sentry.io","bugsnag.com",
  "yandex.ru","mc.yandex.ru","metrika.yandex.ru",
  "ads.yahoo.com","analytics.yahoo.com","gemini.yahoo.com",
  "smartadserver.com","adform.net","adform.com","yieldlab.net",
  "casalemedia.com","indexww.com","sharethrough.com","triplelift.com",
  "33across.com","teads.tv","smaato.net","inmobi.com","applovin.com",
  "unityads.unity3d.com","vungle.com","chartboost.com","ironsrc.com",
  "branch.io","appsflyer.com","adjust.com","kochava.com",
  "onesignal.com","pushwoosh.com","intercom.io","drift.com",
  "crisp.chat","tawk.to","zendesk.com","zdassets.com",
  "adroll.com","perfectaudience.com","retargetly.com",
  "bidswitch.net","contextweb.com","lijit.com","sovrn.com",
  "media.net","mgid.com","revcontent.com","zergnet.com",
  "disqus.com","disquscdn.com","addthis.com","sharethis.com",
  "sumome.com","privy.com","justuno.com","klaviyo.com",
  "mailchimp.com","list-manage.com","hubspot.com","hs-scripts.com",
  "marketo.net","pardot.com","eloqua.com","salesforce.com",
  "demdex.net","omtrdc.net","everesttech.net","bluekai.com",
  "exelator.com","rlcdn.com","agkn.com","crwdcntrl.net",
  "tapad.com","eyeota.net","lotame.com","permutive.com",
  "moatads.com","doubleverify.com","iasds01.com","adsafeprotected.com",
  "serving-sys.com","sizmek.com","flashtalking.com","adition.com",
  "undertone.com","gumgum.com","nativo.com","connatix.com",
  "spot.im","playbuzz.com","vidible.tv","springserve.com",
  "fingerprintjs.com","fpjs.io","devicecheck.io",
  "captcha-delivery.com","arkoselabs.com",
];
const DEFAULTS = { master: true, adblock: true, tracking: true,
  fingerprint: true, https: true, cookies: true, gpc: true,
  securityLevel: "standard" };
// Security levels (Tor/Mullvad pattern). The extension layer can flip
// JavaScript globally; JIT/WebAssembly/WebGL/font prefs are set by the
// native Shield panel (oxide-native.js applySecurityLevel), which is
// the primary surface. Both write the same level choice.
const SECURITY_LEVELS = ["standard", "safer", "safest"];
// Home only reads totals; it must never be able to turn Shield off.
const TOTALS_SENDERS = new Set(["settings@oxide.orin",
  "onboarding@oxide.orin", "shield@oxide.orin", "home@oxide.orin"]);
const APPLY_SENDERS = new Set(["settings@oxide.orin",
  "onboarding@oxide.orin", "shield@oxide.orin"]);

let state = { ...DEFAULTS };
let exceptions = []; // hosts where the user turned Shield off for that site
const counts = new Map(); // tabId -> {blocked, upgraded, cookies}
/* Cumulative real totals for the Home Shield card. Desktop has no
   ads-vs-trackers split source, so Home shows exactly these three
   counted things and nothing invented. */
let totals = { blocked: 0, upgraded: 0, cookies: 0 };
let totalsSaveTimer = null;
let totalsLoaded = false;
let loadPromise = null;
function saveTotals() {
  /* Never persist before the stored totals are read: a bump in
     the first moments used to overwrite the cumulative counts
     with near-zero, and load() then clobbered the bump. */
  if (!totalsLoaded || totalsSaveTimer) return;
  totalsSaveTimer = setTimeout(() => {
    totalsSaveTimer = null;
    try { browser.storage.local.set({ oxideShieldTotals: totals }); }
    catch { /* in-memory totals still serve Home */ }
  }, 2000);
}

const registrable = (h) => {
  if (!h) return "";
  const p = h.replace(/^www\./, "").split(".");
  const two = ["co.uk","org.uk","ac.uk","gov.uk","com.au","net.au",
    "org.au","co.nz","co.jp","co.kr","com.br","com.cn","com.tw",
    "com.hk","com.sg","co.in","com.pk","com.ae","github.io",
    "gitlab.io","pages.dev","workers.dev","vercel.app","netlify.app",
    "herokuapp.com","appspot.com","firebaseapp.com","web.app",
    "blogspot.com","wordpress.com","s3.amazonaws.com"];
  if (p.length > 2 && two.includes(p.slice(-2).join("."))) return p.slice(-3).join(".");
  return p.length > 2 ? p.slice(-2).join(".") : h.replace(/^www\./, "");
};
const isBlockedHost = (host) =>
  BLOCKED_SUFFIXES.some((s) => host === s || host.endsWith("." + s));
// Only loopback/private/link-local addresses are exempt from the
// HTTPS upgrade; a public IP gets upgraded like any public host.
const isLocalHost = (host) => {
  const h = String(host || "").toLowerCase();
  if (h === "localhost" || h.endsWith(".localhost") ||
      h.endsWith(".local") || h.endsWith(".onion")) return true;
  if (h.includes(":")) {
    const x = h.replace(/^\[|\]$/g, "");
    return x === "::1" || x.startsWith("fe8") || x.startsWith("fe9") ||
      x.startsWith("fea") || x.startsWith("feb") ||
      x.startsWith("fc") || x.startsWith("fd");
  }
  const m = h.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (!m) return false;
  const [a, b] = [Number(m[1]), Number(m[2])];
  return a === 0 || a === 10 || a === 127 ||
    (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127);
};
const cleanState = (v) => {
  const out = { ...DEFAULTS };
  if (v && typeof v === "object")
    for (const k of Object.keys(DEFAULTS))
      if (k === "securityLevel") {
        if (SECURITY_LEVELS.includes(v[k])) out[k] = v[k];
      } else if (typeof v[k] === "boolean") out[k] = v[k];
  return out;
};
function pageHost(details) {
  for (const u of [details.originUrl, details.documentUrl]) {
    try { if (u) return new URL(u).hostname; } catch { /* next */ }
  }
  try { return new URL(details.url).hostname; } catch { return ""; }
}
const PUBLIC_SUFFIXES = new Set(["com","net","org","io","co","uk","de",
  "co.uk","org.uk","ac.uk","gov.uk","com.au","net.au","org.au","co.nz",
  "com.br","com.cn","com.tw","com.hk","com.sg","co.jp","co.kr","co.in",
  "github.io","gitlab.io","pages.dev","workers.dev","vercel.app",
  "netlify.app","herokuapp.com","appspot.com","firebaseapp.com",
  "web.app","blogspot.com","wordpress.com","s3.amazonaws.com"]);
// An exception host must be a real registrable host: "com" or
// "co.uk" would switch Shield off for huge numbers of sites.
const validExceptionHost = (h) => {
  const host = String(h || "").toLowerCase().replace(/^www\./, "");
  return /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/.test(host) &&
    !PUBLIC_SUFFIXES.has(host) ? host : "";
};
const cleanExceptions = (list) => [...new Set((Array.isArray(list)
  ? list : []).map(validExceptionHost).filter(Boolean))].slice(0, 500);
const shieldOffFor = (host) =>
  !state.master || exceptions.some((h) => host === h || host.endsWith("." + h));
// Private tabs: Shield blocks there too, but nothing derived from
// a Private tab is ever persisted -- per-tab counts live in memory
// only and cumulative totals (storage.local) never move for them.
const incognitoTabs = new Set();
function trackIncognito(tab) {
  if (!tab || tab.id == null) return;
  // Container/Space/Tor tabs also never move persisted totals: this
  // slice cannot tell Tor clearnet from a Space, so only the
  // default store counts.
  if (tab.incognito || (tab.cookieStoreId &&
      tab.cookieStoreId !== "firefox-default"))
    incognitoTabs.add(tab.id);
  else incognitoTabs.delete(tab.id);
}
function bump(tabId, key, n, page) {
  if (tabId == null || tabId < 0) return;
  const inc = Number.isFinite(n) && n > 0 ? Math.floor(n) : 1;
  const c = counts.get(tabId) || { blocked: 0, upgraded: 0, cookies: 0 };
  c[key] += inc; counts.set(tabId, c);
  /* Cumulative totals persist, so Private tabs never move them;
     .onion pages neither (Tor clearnet tabs are indistinguishable
     from this slice -- native owns that boundary). */
  if (key in totals && !incognitoTabs.has(tabId) &&
      !/\.onion$/i.test(page || "")) {
    totals[key] += inc; saveTotals();
  }
}

function load() {
  if (loadPromise) return loadPromise; // once: a second load clobbered live counts
  loadPromise = (async () => {
    let delta = { blocked: 0, upgraded: 0, cookies: 0 };
    try {
      const r = await browser.storage.local.get(["oxideShield",
        "oxideShieldExceptions", "oxideShieldTotals"]);
      delta = { ...totals }; // bumps that landed while loading
      const stored = r.oxideShieldTotals || {};
      for (const k of Object.keys(totals))
        totals[k] = (Number(stored[k]) || 0) + (delta[k] || 0);
      if (r.oxideShield) state = cleanState(r.oxideShield);
      if (Array.isArray(r.oxideShieldExceptions)) exceptions = cleanExceptions(r.oxideShieldExceptions);
    } catch { /* defaults + delta */ }
    totalsLoaded = true;
    if (delta.blocked || delta.upgraded || delta.cookies) saveTotals();
  })();
  return loadPromise;
}
async function save() {
  try {
    await browser.storage.local.set(
      { oxideShield: state, oxideShieldExceptions: exceptions });
  } catch { /* ignore */ }
}
function applyValues(values) {
  if (!values || typeof values !== "object") return;
  const map = { ads: "adblock" }; // Settings panel calls it "ads"
  for (const [k, v] of Object.entries(values)) {
    const key = map[k] || k;
    if (key in DEFAULTS && typeof v === "boolean") state[key] = v;
  }
  if (typeof values.shield === "boolean") state.master = values.shield;
  if (SECURITY_LEVELS.includes(values.securityLevel))
    state.securityLevel = values.securityLevel;
  save();
  if (typeof values.fingerprint === "boolean" &&
      typeof browser !== "undefined" && browser.runtime?.sendMessage) {
    // Identity Shield does the mocking; Shield's toggle drives its preset.
    browser.runtime.sendMessage("identity@oxide.orin",
      { type: "oxide-apply", scope: "identity",
        // Boolean, not a preset: turning fingerprint back on must
        // not downgrade a Maximum/Custom identity to Balanced.
        values: { fingerprint: !!values.fingerprint } })
      .catch(() => {});
  }
}

if (typeof browser !== "undefined" && browser.webRequest) {
  load();
  browser.storage.onChanged.addListener((changes) => {
    if (changes.oxideShield?.newValue) {
      // Native panel synced its choices in; just read them. Never
      // write engine prefs back (that was the two-engines fight).
      state = cleanState(changes.oxideShield.newValue);
    }
    if (changes.oxideShieldExceptions)
      exceptions = cleanExceptions(changes.oxideShieldExceptions.newValue);
  });

  browser.webRequest.onBeforeRequest.addListener((details) => {
    let target;
    try { target = new URL(details.url); } catch { return {}; }
    if (!/^https?:$/.test(target.protocol)) return {};
    if (details.type === "main_frame") counts.delete(details.tabId);
    if (shieldOffFor(pageHost(details))) return {};
    if (state.https && target.protocol === "http:" && !isLocalHost(target.hostname)) {
      bump(details.tabId, "upgraded", 1, pageHost(details));
      return { redirectUrl: details.url.replace(/^http:/, "https:") };
    }
    if (state.adblock && details.type !== "main_frame" &&
        isBlockedHost(target.hostname) &&
        registrable(target.hostname) !== registrable(pageHost(details))) {
      bump(details.tabId, "blocked", 1, pageHost(details));
      return { cancel: true };
    }
    return {};
  }, { urls: ["<all_urls>"] }, ["blocking"]);

  browser.webRequest.onBeforeSendHeaders.addListener((details) => {
    if (!state.gpc || shieldOffFor(pageHost(details))) return {};
    const headers = (details.requestHeaders || [])
      .filter((h) => h.name.toLowerCase() !== "sec-gpc");
    headers.push({ name: "Sec-GPC", value: "1" });
    return { requestHeaders: headers };
  }, { urls: ["<all_urls>"] }, ["blocking", "requestHeaders"]);

  browser.webRequest.onHeadersReceived.addListener((details) => {
    if (!state.cookies || shieldOffFor(pageHost(details))) return {};
    let target;
    try { target = new URL(details.url); } catch { return {}; }
    if (registrable(target.hostname) === registrable(pageHost(details))) return {};
    const headers = details.responseHeaders || [];
    const kept = headers.filter((h) => h.name.toLowerCase() !== "set-cookie");
    if (kept.length === headers.length) return {};
    bump(details.tabId, "cookies",
      details.responseHeaders.length - kept.length, pageHost(details));
    return { responseHeaders: kept };
  }, { urls: ["<all_urls>"] }, ["blocking", "responseHeaders"]);

  browser.tabs?.onRemoved?.addListener((tabId) => {
    counts.delete(tabId); incognitoTabs.delete(tabId);
  });
  browser.tabs?.onCreated?.addListener(trackIncognito);
  browser.tabs?.onUpdated?.addListener((_id, _info, tab) =>
    trackIncognito(tab));
  browser.tabs?.query?.({}).then((tabs) =>
    tabs.forEach(trackIncognito)).catch(() => {});

  // Popup asks for real counts + per-site state.
  browser.runtime.onMessage.addListener((msg) => {
    if (msg?.type === "oxide-shield-totals")
      return load().then(() => ({ ...totals }));
    if (msg?.type === "oxide-shield-counts")
      return Promise.resolve(counts.get(msg.tabId) ||
        { blocked: 0, upgraded: 0, cookies: 0 });
    if (msg?.type === "oxide-shield-site") {
      const host = String(msg.host || "");
      return Promise.resolve({ state, offForSite: shieldOffFor(host),
        exception: exceptions.includes(host) });
    }
    if (msg?.type === "oxide-shield-set-site") {
      const host = validExceptionHost(msg.host);
      if (host) {
        exceptions = msg.on
          ? exceptions.filter((h) => h !== host)
          : [...new Set([...exceptions, host])];
        save();
      }
      return Promise.resolve(true);
    }
    if (msg?.type === "oxide-shield-apply") { applyValues(msg.values); return Promise.resolve(true); }
    if (msg?.type === "oxide-shield-fix-site") {
      // One-tap "site not working": Shields down for this site only,
      // then reload. Undo = master switch back on in the popup.
      const host = validExceptionHost(msg.host);
      if (host) {
        exceptions = cleanExceptions([...exceptions, host]);
        save();
        if (msg.tabId != null && browser.tabs?.reload)
          browser.tabs.reload(msg.tabId).catch(() => {});
      }
      return Promise.resolve(true);
    }
  });
  // Settings panel / onboarding (other Oxide extensions only).
  browser.runtime.onMessageExternal.addListener((msg, sender) => {
    if (msg?.type === "oxide-shield-totals" &&
        TOTALS_SENDERS.has(sender?.id))
      return load().then(() => ({ ...totals }));
    if (!APPLY_SENDERS.has(sender?.id)) return;
    if (msg?.type === "oxide-apply" && msg.scope === "shield")
      applyValues(msg.values);
    return Promise.resolve(true);
  });
}



/* Oxide Shield filter lists (adblock-rust compatible rules).
   Stock ESR cannot load the native adblock-rust binary, so this
   engine parses the same EasyList-format lists adblock-rust uses
   (||domain^ block, @@||domain^ exception) and blocks by host.
   The branded Oxide fork will embed adblock-rust itself; lists
   and the daily update cadence stay the same. Oxide Shield only:
   no third-party search or AI is bundled or contacted. */
const FILTER_LISTS = [
  ["easylist", "https://easylist.to/easylist/easylist.txt"],
  ["easyprivacy", "https://easylist.to/easylist/easyprivacy.txt"],
  // Upstream first-party list (same source the adblock-rust engine
  // ships); presented to the user only as part of Oxide Shield.
  ["firstparty", "https://raw.githubusercontent.com/brave/adblock-lists/master/brave-lists/brave-firstparty.txt"],
];
const FILTER_UPDATE_MS = 24 * 60 * 60 * 1000; // auto-update daily
const FILTER_CHECK_MINUTES = 60; // hourly due-check (see alarm below)
let filterHosts = new Set(), filterExceptions = new Set();
let filterMeta = { updatedAt: 0, counts: {}, lastAttemptAt: 0, failed: [] };
let filterUpdateInFlight = null;
function parseFilterList(text, hosts, exceptions) {
  for (const line of String(text).split("\n")) {
    const t = line.trim();
    const m = /^(@@)?\|\|([a-z0-9.-]+\.[a-z]{2,})\^/i.exec(t);
    if (!m) continue;
    const host = validExceptionHost(m[2]);
    if (!host) continue;
    if (m[1]) { if (exceptions.size < 50000) exceptions.add(host); }
    else if (hosts.size < 400000) hosts.add(host);
  }
}
async function loadFilterCache() {
  try {
    const r = await browser.storage.local.get(
      ["oxideFilterHosts", "oxideFilterExceptions", "oxideFilterMeta"]);
    if (Array.isArray(r.oxideFilterHosts))
      filterHosts = new Set(r.oxideFilterHosts
        .filter((h) => typeof h === "string").slice(0, 400000));
    if (Array.isArray(r.oxideFilterExceptions))
      filterExceptions = new Set(r.oxideFilterExceptions
        .filter((h) => typeof h === "string").slice(0, 50000));
    if (r.oxideFilterMeta) filterMeta = { ...filterMeta, ...r.oxideFilterMeta };
  } catch { /* bundled list still works */ }
}
async function fetchFilterList(url) {
  const ctrl = typeof AbortController !== "undefined"
    ? new AbortController() : null;
  const timer = ctrl ? setTimeout(() => ctrl.abort(), 30000) : null;
  try {
    const res = await fetch(url, { cache: "no-cache",
      credentials: "omit", referrerPolicy: "no-referrer",
      redirect: "error",
      signal: ctrl ? ctrl.signal : undefined });
    if (!res.ok) throw new Error("http " + res.status);
    if (res.url && !/^https:\/\//i.test(res.url))
      throw new Error("filter list redirected off https");
    const len = Number(res.headers?.get?.("content-length") || 0);
    if (len > 16 * 1024 * 1024) throw new Error("filter list too large");
    if (res.body && typeof res.body.getReader === "function") {
      const reader = res.body.getReader();
      const chunks = []; let total = 0;
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        total += value.byteLength;
        if (total > 16 * 1024 * 1024) {
          try { await reader.cancel(); } catch { /* */ }
          throw new Error("filter list too large");
        }
        chunks.push(value);
      }
      return new TextDecoder().decode(
        await new Blob(chunks).arrayBuffer());
    }
    const text = await res.text();
    if (text.length > 16 * 1024 * 1024)
      throw new Error("filter list too large");
    return text;
  } finally { if (timer) clearTimeout(timer); }
}
function updateFilterLists(force) {
  // Manual tap + daily alarm must never download twice at once.
  if (filterUpdateInFlight) return filterUpdateInFlight;
  filterUpdateInFlight = (async () => {
    const now = Date.now();
    if (!force) {
      if (!state.master || !state.adblock) return filterMeta;
      if (now - (filterMeta.updatedAt || 0) < FILTER_UPDATE_MS)
        return filterMeta;
    }
    const hosts = new Set(), exceptions = new Set(), counts = {};
    const failed = [];
    for (const [name, url] of FILTER_LISTS) {
      try {
        const before = hosts.size;
        parseFilterList(await fetchFilterList(url), hosts, exceptions);
        counts[name] = hosts.size - before;
        if (!counts[name] && name !== "firstparty") failed.push(name);
      } catch { failed.push(name); }
    }
    // A partial download never replaces a good cached set. On a
    // first install a partial set is better than none, but it is
    // not stamped as updated, so the hourly check retries soon.
    const apply = hosts.size > 0 &&
      (failed.length === 0 || filterHosts.size === 0);
    if (apply) { filterHosts = hosts; filterExceptions = exceptions; }
    filterMeta = {
      updatedAt: failed.length === 0 ? now : (filterMeta.updatedAt || 0),
      counts: apply ? counts : (filterMeta.counts || {}),
      lastAttemptAt: now, failed };
    try {
      const bag = { oxideFilterMeta: filterMeta };
      if (apply) {
        bag.oxideFilterHosts = [...filterHosts].slice(0, 200000);
        bag.oxideFilterExceptions = [...filterExceptions].slice(0, 50000);
      }
      await browser.storage.local.set(bag);
    } catch { /* in-memory still applies */ }
    return filterMeta;
  })().finally(() => { filterUpdateInFlight = null; });
  return filterUpdateInFlight;
}
const filterBlocked = (host) => {
  if (filterExceptions.has(host)) return false;
  // Walk parent domains instead of spreading the whole list per
  // request (the list can hold ~200k hosts).
  let h = host;
  while (h.includes(".")) {
    if (filterHosts.has(h)) return true;
    h = h.slice(h.indexOf(".") + 1);
  }
  return false;
};
if (typeof browser !== "undefined" && browser.webRequest) {
  // Daily auto-update in the background: check on startup, then an
  // hourly alarm due-check so a browser left open for days (or
  // asleep at the due time) still updates once a day, within an
  // hour of the lists turning 24h old. No user action needed.
  load().then(loadFilterCache).then(() => updateFilterLists(false));
  if (browser.alarms) {
    browser.alarms.create("oxide-filter-daily-check",
      { periodInMinutes: FILTER_CHECK_MINUTES });
    browser.alarms.onAlarm.addListener((alarm) => {
      if (alarm.name === "oxide-filter-daily-check")
        updateFilterLists(false);
    });
  } else {
    setInterval(() => updateFilterLists(false),
      FILTER_CHECK_MINUTES * 60 * 1000);
  }
  browser.webRequest.onBeforeRequest.addListener((details) => {
    if (!state.adblock || details.type === "main_frame") return {};
    let target;
    try { target = new URL(details.url); } catch { return {}; }
    if (shieldOffFor(pageHost(details))) return {};
    if (filterHosts.size && filterBlocked(target.hostname) &&
        registrable(target.hostname) !== registrable(pageHost(details))) {
      bump(details.tabId, "blocked", 1, pageHost(details));
      return { cancel: true };
    }
    return {};
  }, { urls: ["<all_urls>"] }, ["blocking"]);
  // Native Filter lists "Update now" writes this key; the slice
  // downloads and writes fresh counts back for the panel to read.
  browser.storage.onChanged.addListener((changes) => {
    if (changes.oxideFilterUpdateRequest?.newValue)
      updateFilterLists(true);
    // Ad blocking switched back on with stale lists: catch up now
    // instead of waiting for the next hourly check.
    if (changes.oxideShield?.newValue?.adblock)
      updateFilterLists(false);
  });
  browser.runtime.onMessage.addListener((msg) => {
    if (msg?.type === "oxide-filter-status")
      return Promise.resolve({ ...filterMeta, hosts: filterHosts.size,
        bundledHosts: BLOCKED_SUFFIXES.length,
        lists: FILTER_LISTS.map(([name]) => name),
        autoUpdate: "daily", adblock: state.adblock });
    if (msg?.type === "oxide-filter-update")
      return updateFilterLists(true);
  });
}
if (typeof module !== "undefined" && module.exports)
  module.exports = { BLOCKED_SUFFIXES, isBlockedHost, isLocalHost,
    registrable, SECURITY_LEVELS, DEFAULTS, parseFilterList,
    validExceptionHost, cleanExceptions,
    FILTER_LISTS, FILTER_UPDATE_MS, FILTER_CHECK_MINUTES,
    filterBlocked, updateFilterLists,
    _filterStateForTest: () => ({ meta: filterMeta,
      hosts: filterHosts.size }),
    _setFilterMetaForTest: (m) => { filterMeta = { ...filterMeta, ...m }; } };
