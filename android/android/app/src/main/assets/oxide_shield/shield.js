// Oxide Shield (built-in extension). Asks the app's own filter engine about each request.
// The engine is the same one the WebView path uses (ShieldFilterEngine), so the lists,
// per-site shield-off settings and the Standard level all apply on every site.
//
// If the app does not answer in time, the request is allowed (fail open).
// Shield is about blocking ads, not privacy routing (that is Oxide Tor Route).
//
// the deadline now covers the app's 300 ms CNAME-cloaking wait
// plus IPC margin (it was 100 ms, so a CNAME block could essentially never
// land on the first request, yet was still counted). The payload carries
// deadlineMs so the app can suppress the blocked counter for a decision that
// settles after this deadline, and deadline expiries are reported (throttled)
// on the config port instead of failing silently. Tradeoff: a request whose
// decision is slow can now wait up to 500 ms instead of 100 ms; ordinary
// decisions answer immediately, so this only affects the slow tail.
//
// Adblock-rust cosmetics: the verdict reply may also carry
// {redirect, csp, removeparam} beside {blocked}; cosmetics.js (content
// script) asks this background page for cosmetic resources, which are
// forwarded to the app on the same native channel ("oxide") as
// {type:"cosmetic", url} / {type:"hiddenSelectors", url, classes, ids,
// exceptions}. Content scripts cannot use nativeMessaging, hence the hop.
// Everything fails open: a late/missing native answer means no cosmetics
// and an unmodified request, never a broken page.
//
// pageUrl is the top-level page URL (last frame ancestor, or the
// request URL itself for main_frame), not the triggering iframe document.
// documentUrl is sent separately for frame-level diagnostics. The app's
// per-site shield-off list, first/third-party classification and blocked
// counter are properties of the visited site, so they must key off the top.

// The longest webRequest waits for the app's reply. Past it the request is allowed (fail open).
var SHIELD_WAIT_MS = 500;

// Pure: resolves with the promise's value, or with [fallback] when it is late or fails.
// onTimeout (optional) runs once if the deadline wins.
function withDeadline(promise, ms, fallback, onTimeout) {
  return new Promise(function (resolve) {
    var done = false;
    var timer = setTimeout(function () {
      if (!done) {
        done = true;
        if (onTimeout) { try { onTimeout(); } catch (e) {} }
        resolve(fallback);
      }
    }, ms);
    promise.then(function (value) {
      if (!done) { done = true; clearTimeout(timer); resolve(value); }
    }, function () {
      if (!done) { done = true; clearTimeout(timer); resolve(fallback); }
    });
  });
}

// ---- Verdict extensions: redirect / removeparam / csp ----
// Caps mirror cosmetics.js (separate JS contexts, no shared module; keep in
// sync). Native replies are app-generated, but filter lists are third-party
// data, so every string is still bounded before use.
var MAX_REDIRECT_LEN = 1048576;
var MAX_CSP_LEN = 4096;
var MAX_REMOVE_PARAMS = 64;
var COSMETIC_WAIT_MS = 1000;
var COSMETIC_CACHE_TTL_MS = 60000;
var COSMETIC_CACHE_MAX = 200;

// Pure: a redirect target we will honour. $redirect resources are data:
// URIs (or extension resources); a filter list must never be able to bounce
// a request to an arbitrary web URL.
function cleanRedirect(redirect) {
  if (typeof redirect !== "string" || !redirect || redirect.length > MAX_REDIRECT_LEN) return "";
  if (/^(data:|moz-extension:)/i.test(redirect)) return redirect;
  if (redirect === "about:blank") return redirect;
  return "";
}

// Pure: URL with the named query parameters removed, or "" when nothing
// changes. Entries are exact parameter names or /regex/flags matched
// against the name (adblock-rust removeparam). Loop-safe by construction:
// the rewritten URL has no matching parameter left, so if the engine asks
// again on the redirected request this returns "" and the request proceeds.
function applyRemoveParam(url, removeparam) {
  var entries = Array.isArray(removeparam) ? removeparam
    : (typeof removeparam === "string" && removeparam ? [removeparam] : []);
  if (!entries.length || typeof url !== "string") return "";
  var parsed;
  try { parsed = new URL(url); } catch (e) { return ""; }
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return "";
  var matchers = [];
  entries.slice(0, MAX_REMOVE_PARAMS).forEach(function (entry) {
    if (typeof entry !== "string" || !entry || entry.length > 256) return;
    var m = entry.match(/^\/(.+)\/([a-z]*)$/);
    if (m) {
      try { matchers.push(new RegExp(m[1], m[2].indexOf("i") !== -1 ? "i" : "")); }
      catch (e) { /* bad pattern from a list: skip it, keep the rest */ }
    } else {
      matchers.push(entry);
    }
  });
  if (!matchers.length) return "";
  var names = [];
  parsed.searchParams.forEach(function (value, name) {
    if (names.indexOf(name) === -1) names.push(name);
  });
  var changed = false;
  names.forEach(function (name) {
    var hit = matchers.some(function (m) {
      return typeof m === "string" ? m === name : m.test(name);
    });
    if (hit) { parsed.searchParams.delete(name); changed = true; }
  });
  return changed ? parsed.toString() : "";
}

// Pure: a CSP directive string safe to put in a response header (no header
// injection via CR/LF), or "".
function cleanCsp(csp) {
  if (typeof csp !== "string" || !csp) return "";
  var s = csp.replace(/[\r\n\u0000-\u001f\u007f]/g, " ").trim().slice(0, MAX_CSP_LEN);
  return s;
}

// Pure: turns the app's reply into the webRequest answer. {blocked} is the
// existing field; {block} is accepted as an alias for the adblock-rust
// verdict shape. Priority: block > redirect > removeparam.
function blockingAnswer(reply, requestUrl) {
  if (!reply) return {};
  if (reply.blocked === true || reply.block === true) return { cancel: true };
  var redirect = cleanRedirect(reply.redirect);
  if (redirect) return { redirectUrl: redirect };
  var rewritten = applyRemoveParam(requestUrl, reply.removeparam);
  if (rewritten && rewritten !== requestUrl) return { redirectUrl: rewritten };
  return {};
}

// Pure: normalize a native cosmetic reply to the one shape cosmetics.js
// consumes, accepting alias field names so the Kotlin side has slack.
// {hide:[selectors], style, injectedScript, generichide, exceptions:[]}
function normalizeCosmeticReply(reply) {
  if (!reply || typeof reply !== "object") return null;
  function strList(v) {
    return (Array.isArray(v) ? v : [])
      .filter(function (x) { return typeof x === "string" && x.length <= 512; })
      .slice(0, 2000);
  }
  function str(v, cap) { return typeof v === "string" ? v.slice(0, cap) : ""; }
  var script = str(reply.injectedScript, 262144) || str(reply.scriptlet, 262144);
  if (!script && Array.isArray(reply.scriptlets)) {
    script = reply.scriptlets.filter(function (x) { return typeof x === "string"; })
      .join("\n").slice(0, 262144);
  }
  return {
    hide: strList(reply.hide || reply.hideSelectors || reply.selectors),
    style: str(reply.style, 262144),
    injectedScript: script,
    generichide: reply.generichide === true || reply.genericHide === true,
    exceptions: strList(reply.exceptions || reply.hideExceptions),
    procedural: strList(reply.procedural)
  };
}

// Pure: class/id tokens safe to forward to native (mirrors cosmetics.js).
function cleanTokens(list) {
  var seen = {}, out = [];
  (Array.isArray(list) ? list : []).forEach(function (t) {
    if (typeof t === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(t) && !seen[t] && out.length < 1000) {
      seen[t] = true; out.push(t);
    }
  });
  return out;
}

// Cosmetic message router: content script -> background -> native app.
// deps: sendNative(msg)->Promise, executeScript(tabId, frameId, code)->
// Promise, now() (optional), waitMs/cacheTtlMs (optional overrides).
// handleMessage returns a Promise for our messages, null for anything else.
// Every path resolves (fail open) rather than rejecting into the page.
function createCosmeticRouter(deps) {
  var waitMs = deps.waitMs || COSMETIC_WAIT_MS;
  var cacheTtlMs = deps.cacheTtlMs || COSMETIC_CACHE_TTL_MS;
  var now = deps.now || function () { return Date.now(); };
  // Keyed by top site + frame url (audit F-ec55109df7): the reply depends
  // on the top site's shield-off setting, so a frame URL embedded under
  // two top sites must not share an entry. Never incognito.
  var cache = new Map(); // topUrl + "\n" + url -> {reply, expires}

  function native(msg) {
    return withDeadline(
      Promise.resolve().then(function () { return deps.sendNative(msg); }),
      waitMs, null
    );
  }

  function cosmetic(msg, sender) {
    var url = typeof msg.url === "string" ? msg.url : "";
    if (!/^https?:\/\//i.test(url)) return Promise.resolve(null);
    var incognito = !!(sender && sender.tab && sender.tab.incognito);
    var topUrl = sender && sender.tab && typeof sender.tab.url === "string"
      ? sender.tab.url : "";
    // No known top site: do not cache (the reply is top-site-dependent).
    var cacheKey = topUrl ? topUrl + "\n" + url : "";
    if (!incognito && cacheKey) {
      var hit = cache.get(cacheKey);
      if (hit && hit.expires > now()) return Promise.resolve(hit.reply);
      if (hit) cache.delete(cacheKey);
    }
    return native({ type: "cosmetic", url: url, pageUrl: topUrl, topUrl: topUrl })
      .then(function (reply) {
        var normalized = normalizeCosmeticReply(reply);
        if (normalized && !incognito && cacheKey) {
          if (cache.size >= COSMETIC_CACHE_MAX) {
            cache.delete(cache.keys().next().value); // evict oldest
          }
          cache.set(cacheKey, { reply: normalized, expires: now() + cacheTtlMs });
        }
        return normalized;
      });
  }

  function hiddenSelectors(msg) {
    var url = typeof msg.url === "string" ? msg.url : "";
    if (!/^https?:\/\//i.test(url)) return Promise.resolve(null);
    var classes = cleanTokens(msg.classes);
    var ids = cleanTokens(msg.ids);
    if (!classes.length && !ids.length) return Promise.resolve({ selectors: [] });
    var exceptions = (Array.isArray(msg.exceptions) ? msg.exceptions : [])
      .filter(function (x) { return typeof x === "string" && x.length <= 512; })
      .slice(0, 2000);
    return native({
      type: "hiddenSelectors", url: url,
      classes: classes, ids: ids, exceptions: exceptions
    }).then(function (reply) {
      if (!reply || typeof reply !== "object") return null;
      var selectors = reply.selectors || reply.hide || [];
      return {
        selectors: (Array.isArray(selectors) ? selectors : [])
          .filter(function (x) { return typeof x === "string" && x.length <= 512; })
          .slice(0, 2000)
      };
    });
  }

  // Scriptlet fallback (tier 3 in cosmetics.js): page CSP blocked inline
  // injection and wrappedJSObject was unavailable. tabs.executeScript is
  // extension-privileged (CSP-immune) but runs in the isolated world.
  function scriptletFallback(msg, sender) {
    var code = typeof msg.code === "string" ? msg.code : "";
    var tabId = sender && sender.tab && sender.tab.id;
    var senderUrl = sender && typeof sender.url === "string" ? sender.url : "";
    if (!code || code.length > 262144 || typeof tabId !== "number" ||
        !/^https?:\/\//i.test(senderUrl)) {
      return Promise.resolve({ ran: false });
    }
    var frameId = typeof sender.frameId === "number" ? sender.frameId : 0;
    return withDeadline(
      Promise.resolve().then(function () {
        return deps.executeScript(tabId, frameId, code);
      }),
      waitMs, null
    ).then(function (r) { return { ran: r !== null && r !== undefined }; });
  }

  return {
    handleMessage: function (msg, sender) {
      if (!msg || typeof msg.type !== "string") return null;
      if (msg.type === "oxide-cosmetic") return cosmetic(msg, sender);
      if (msg.type === "oxide-hidden-selectors") return hiddenSelectors(msg);
      if (msg.type === "oxide-scriptlet-fallback") return scriptletFallback(msg, sender);
      return null;
    },
    cacheSize: function () { return cache.size; }
  };
}

// Pure: the top-level page URL for a webRequest details object.
function topPageUrl(details) {
  if (!details) return "";
  if (details.type === "main_frame") return details.url || "";
  var ancestors = details.frameAncestors;
  if (ancestors && ancestors.length) {
    var top = ancestors[ancestors.length - 1];
    if (top && typeof top.url === "string" && top.url) return top.url;
  }
  return details.documentUrl || details.originUrl || "";
}

// Pure: the request headers with Global Privacy Control added (or unchanged when off).
// Any old Sec-GPC or DNT header is replaced, so the answer is always exactly one of each.
function withGpcHeaders(headers, on) {
  var list = headers || [];
  if (!on) return list;
  var kept = list.filter(function (h) {
    var n = String(h.name || "").toLowerCase();
    return n !== "sec-gpc" && n !== "dnt";
  });
  kept.push({ name: "Sec-GPC", value: "1" });
  kept.push({ name: "DNT", value: "1" });
  return kept;
}

// Set from the app's config port (Settings > Global Privacy Control).
// Defaults on, matching the app's default, until the app says otherwise.
var gpcOn = true;
var liteOn = false;
var configPort = null;
var configReconnectDelayMs = 250;
var configReconnectTimer = null;
var shieldTimeoutsSent = 0;
var pendingWebRtcReport = null;

function sendConfig(msg) {
  if (!configPort) return false;
  try { configPort.postMessage(msg); return true; } catch (e) { return false; }
}

function reportShieldTimeout() {
  shieldTimeoutsSent += 1;
  // Throttled: first expiry and then every 100th, so a slow engine cannot
  // flood the native port. The app logs it; unknown types are ignored by
  // older app builds.
  if (shieldTimeoutsSent === 1 || shieldTimeoutsSent % 100 === 0) {
    sendConfig({ type: "shieldTimeout", count: shieldTimeoutsSent, deadlineMs: SHIELD_WAIT_MS });
  }
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = {
    blockingAnswer: blockingAnswer,
    withGpcHeaders: withGpcHeaders,
    withDeadline: withDeadline,
    topPageUrl: topPageUrl,
    cleanRedirect: cleanRedirect,
    applyRemoveParam: applyRemoveParam,
    cleanCsp: cleanCsp,
    normalizeCosmeticReply: normalizeCosmeticReply,
    cleanTokens: cleanTokens,
    createCosmeticRouter: createCosmeticRouter,
    SHIELD_WAIT_MS: SHIELD_WAIT_MS,
    COSMETIC_WAIT_MS: COSMETIC_WAIT_MS
  };
}

// Extension pages and about: pages are never filtered, rewritten or proxied.
function isExcludedPageUrl(u) {
  return typeof u === "string" && (u.indexOf("moz-extension:") === 0 || u.indexOf("about:") === 0);
}

// Background page only (not run when the test script loads this file).
if (typeof browser !== "undefined" && browser.webRequest && browser.runtime.sendNativeMessage) {
  browser.webRequest.onBeforeRequest.addListener(function (details) {
    if (isExcludedPageUrl(details.url)) return {};
    var top = topPageUrl(details);
    var payload = {
      type: "shield",
      url: details.url,
      requestType: details.type,
      pageUrl: top,
      topUrl: top,
      documentUrl: details.documentUrl || "",
      deadlineMs: SHIELD_WAIT_MS
    };
    return withDeadline(
      browser.runtime.sendNativeMessage("oxide", payload).then(function (reply) {
        rememberCsp(details, reply);
        return blockingAnswer(reply, details.url);
      }, function () { return {}; }),
      SHIELD_WAIT_MS,
      {},
      reportShieldTimeout
    );
  }, { urls: ["<all_urls>"] }, ["blocking"]);
}

// Config port from the app (engine plan 12.18 and 12.24). Applies the cookie mode from Settings
// ("reject_all" or "reject_third_party", needs the "privacy" permission) and the GPC switch.
// Created before the WebRTC block below so its report can never be dropped by
// script ordering (JS side), and reconnects with backoff; the
// app re-sends cookie mode and GPC on every connect.
function connectConfigPort() {
  if (configReconnectTimer !== null) { clearTimeout(configReconnectTimer); configReconnectTimer = null; }
  var p;
  try {
    p = browser.runtime.connectNative("oxide_shield_config");
  } catch (e) {
    scheduleConfigReconnect();
    return;
  }
  configPort = p;
  p.onMessage.addListener(function (msg) {
    configReconnectDelayMs = 250;
    if (msg && msg.type === "gpc") gpcOn = msg.on === true;
    if (msg && msg.type === "lite") liteOn = msg.on === true;
    if (msg && msg.type === "cookies" && browser.privacy && browser.privacy.websites && browser.privacy.websites.cookieConfig) {
      browser.privacy.websites.cookieConfig.set({ value: { behavior: msg.behavior } }).catch(function () {});
    }
  });
  if (p.onDisconnect && p.onDisconnect.addListener) {
    p.onDisconnect.addListener(function () {
      if (configPort === p) configPort = null;
      scheduleConfigReconnect();
    });
  }
  if (pendingWebRtcReport) {
    var report = pendingWebRtcReport;
    pendingWebRtcReport = null;
    sendConfig(report);
  }
}

function scheduleConfigReconnect() {
  if (configReconnectTimer !== null) return;
  var delay = configReconnectDelayMs;
  configReconnectDelayMs = Math.min(configReconnectDelayMs * 2, 5000);
  configReconnectTimer = setTimeout(function () {
    configReconnectTimer = null;
    connectConfigPort();
  }, delay);
}

if (typeof browser !== "undefined" && browser.runtime && browser.runtime.connectNative) {
  connectConfigPort();
}

// WebRTC off everywhere (owner decision, engine plan 12.16). GeckoView can only set this for the
// whole app, so it is set once when the extension starts. Sets media.peerconnection.enabled.
// Needs the "privacy" permission. The outcome is reported to the app (type "webrtc"), so the
// debug log shows whether WebRTC is really off. The text is a short error name only.
function reportWebRtc(applied, reason) {
  var msg = { type: "webrtc", applied: applied === true, reason: String(reason || "").slice(0, 80) };
  if (!sendConfig(msg)) pendingWebRtcReport = msg;
}
if (typeof browser !== "undefined" && browser.privacy && browser.privacy.network && browser.privacy.network.peerConnectionEnabled) {
  browser.privacy.network.peerConnectionEnabled.set({ value: false }).then(
    function () { reportWebRtc(true, ""); },
    function (e) { reportWebRtc(false, (e && e.name) || "refused"); }
  );
} else if (typeof browser !== "undefined") {
  reportWebRtc(false, "no privacy API");
}

// Network prediction OFF (privacy-safe speed policy): DNS prefetch, TCP/TLS
// preconnect and prerender would contact hosts the user has not chosen to
// visit and leak browsing intent. Speed comes from Fetch Priority, the HTTP
// cache, connection reuse and fast anycast DoH instead.
if (typeof browser !== "undefined" && browser.privacy && browser.privacy.network && browser.privacy.network.networkPredictionEnabled) {
  browser.privacy.network.networkPredictionEnabled.set({ value: false }).catch(function () {});
}

// Global Privacy Control on main-frame page loads (12.24). The header is added only while the
// Settings switch is on, the same as the WebView path (load headers on the page request only).
if (typeof browser !== "undefined" && browser.webRequest && browser.webRequest.onBeforeSendHeaders) {
  browser.webRequest.onBeforeSendHeaders.addListener(function (details) {
    if (!gpcOn || isExcludedPageUrl(details.url)) return {};
    return { requestHeaders: withGpcHeaders(details.requestHeaders, true) };
  }, { urls: ["<all_urls>"], types: ["main_frame"] }, ["blocking", "requestHeaders"]);
}

// Lite / data-saver: block images and media subresources when on.
if (typeof browser !== "undefined" && browser.webRequest && browser.webRequest.onBeforeRequest) {
  browser.webRequest.onBeforeRequest.addListener(function (details) {
    if (!liteOn) return {};
    if (details.type === "image" || details.type === "media" || details.type === "object") return { cancel: true };
    return {};
  }, { urls: ["<all_urls>"] }, ["blocking"]);
}

// $csp verdicts: onBeforeRequest learns the directives, onHeadersReceived
// (same requestId) adds them as a Content-Security-Policy response header.
// Documents only. Entries expire so a request that never completes cannot
// leak memory or apply stale CSP to a reused requestId.
var pendingCsp = new Map(); // requestId -> {csp, expires}
var CSP_TTL_MS = 30000;

function rememberCsp(details, reply) {
  if (!details || !reply) return;
  if (details.type !== "main_frame" && details.type !== "sub_frame") return;
  if (reply.blocked === true || reply.block === true) return;
  var csp = cleanCsp(reply.csp);
  if (!csp || typeof details.requestId !== "string") return;
  if (pendingCsp.size >= 500) {
    var nowMs = Date.now();
    pendingCsp.forEach(function (v, k) { if (v.expires <= nowMs) pendingCsp.delete(k); });
    if (pendingCsp.size >= 500) pendingCsp.delete(pendingCsp.keys().next().value);
  }
  pendingCsp.set(details.requestId, { csp: csp, expires: Date.now() + CSP_TTL_MS });
}

if (typeof browser !== "undefined" && browser.webRequest && browser.webRequest.onHeadersReceived) {
  browser.webRequest.onHeadersReceived.addListener(function (details) {
    var entry = pendingCsp.get(details.requestId);
    if (!entry) return {};
    pendingCsp.delete(details.requestId);
    if (entry.expires <= Date.now() || isExcludedPageUrl(details.url)) return {};
    var headers = (details.responseHeaders || []).slice();
    headers.push({ name: "Content-Security-Policy", value: entry.csp });
    return { responseHeaders: headers };
  }, { urls: ["<all_urls>"], types: ["main_frame", "sub_frame"] },
  ["blocking", "responseHeaders"]);

  var forgetCsp = function (details) { pendingCsp.delete(details.requestId); };
  if (browser.webRequest.onCompleted) {
    browser.webRequest.onCompleted.addListener(forgetCsp, { urls: ["<all_urls>"] });
  }
  if (browser.webRequest.onErrorOccurred) {
    browser.webRequest.onErrorOccurred.addListener(forgetCsp, { urls: ["<all_urls>"] });
  }
}

// Cosmetic routing for cosmetics.js content scripts. Returning the promise
// from onMessage is the Firefox way to answer asynchronously; unknown
// message types return undefined so other listeners are unaffected.
if (typeof browser !== "undefined" && browser.runtime && browser.runtime.onMessage &&
    browser.runtime.sendNativeMessage) {
  var cosmeticRouter = createCosmeticRouter({
    sendNative: function (msg) { return browser.runtime.sendNativeMessage("oxide", msg); },
    executeScript: function (tabId, frameId, code) {
      if (!browser.tabs || !browser.tabs.executeScript) {
        return Promise.reject(new Error("no tabs.executeScript"));
      }
      return browser.tabs.executeScript(tabId, {
        code: code, frameId: frameId, runAt: "document_start"
      });
    }
  });
  browser.runtime.onMessage.addListener(function (msg, sender) {
    var result = cosmeticRouter.handleMessage(msg, sender);
    return result === null ? undefined : result;
  });
}
