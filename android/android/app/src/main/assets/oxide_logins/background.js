// Oxide Logins (background). Owns the native port to the app and routes
// between it and the per-tab content script (logins.js).
//
// Why a background script: a content script's browser.runtime.connectNative
// port never connects on GeckoView (the same failure Reader had), while a
// background script's connectNative works (Reader, Icons, Shield). So the
// content script talks to this background over runtime.connect, and only
// this background talks to the app. The extension is off in private
// browsing (incognito: not_allowed + app-side restriction), so private and
// Tor tabs get no content script and no route here; incognito senders and
// tabs are refused again below, fail closed.
//
// Routing app -> page (fill / fillProfile / action / video): the
// active tab's content port wins when its document origin matches the
// message origin (GeckoView has no browser windows, so tabs.query must not
// filter on currentWindow; query all and prefer the active one, as Reader
// does). Otherwise a single content port with a matching origin is used.
// Ambiguous (several tabs, same origin, none active) or missing targets
// never receive a credential: the app gets a synthesized failure result so
// its feedback stays truthful. If the active tab has no content port yet
// (page loaded before the extension installed), logins.js is injected with
// tabs.executeScript once and routing retries briefly.
//
// Routing page -> app (submit / fillResult / actionResult / video): only
// the latest content port for a tab may speak (a replaced document's port
// is dropped), message types are whitelisted, and the browser-supplied
// sender tab id / document URL are stamped over anything the content
// script claimed, so the app can bind a capture to its real document.
// Nothing here is logged; a submitted password only passes through.
var nativePort = null;
var reconnectDelayMs = 250;
var reconnectTimer = null;

// tabId -> { port, url, origin } for the latest document in that tab.
var contentPorts = new Map();

var FROM_CONTENT = { submit: true, fillResult: true, actionResult: true, video: true };
var TO_CONTENT = { fill: true, fillProfile: true, action: true, video: true };

function originOf(url) {
  try {
    var u = new URL(String(url || ""));
    if (u.protocol !== "http:" && u.protocol !== "https:") return null;
    return u.origin;
  } catch (e) {
    return null;
  }
}

function postNative(msg) {
  if (!nativePort) return false;
  try {
    nativePort.postMessage(msg);
    return true;
  } catch (e) {
    return false;
  }
}

function connectNative() {
  if (reconnectTimer !== null) { clearTimeout(reconnectTimer); reconnectTimer = null; }
  var p;
  try {
    p = browser.runtime.connectNative("oxide_logins");
  } catch (e) {
    scheduleReconnect();
    return;
  }
  nativePort = p;
  try { p.postMessage({ type: "hello" }); } catch (e) {}
  p.onMessage.addListener(function (msg) {
    reconnectDelayMs = 250;
    if (msg && TO_CONTENT[msg.type]) routeToTab(msg);
  });
  if (p.onDisconnect && p.onDisconnect.addListener) {
    p.onDisconnect.addListener(function () {
      if (nativePort === p) nativePort = null;
      scheduleReconnect();
    });
  }
}

function scheduleReconnect() {
  if (reconnectTimer !== null) return;
  var delay = reconnectDelayMs;
  reconnectDelayMs = Math.min(reconnectDelayMs * 2, 5000);
  reconnectTimer = setTimeout(function () {
    reconnectTimer = null;
    connectNative();
  }, delay);
}

// Content script ports. sender.tab / sender.url are supplied by the
// browser, not by the page, so they are the attribution of record.
function onContentConnect(port) {
  if (!port || port.name !== "oxide-logins-tab") return;
  var sender = port.sender || {};
  var tab = sender.tab || {};
  var origin = originOf(sender.url);
  if (tab.id === undefined || tab.id === null || tab.incognito === true || !origin) {
    try { port.disconnect(); } catch (e) {}
    return;
  }
  var entry = { port: port, url: String(sender.url), origin: origin };
  contentPorts.set(tab.id, entry);
  port.onMessage.addListener(function (msg) {
    // Only the current document's port for this tab may speak for it.
    if (contentPorts.get(tab.id) !== entry) return;
    if (!msg || !FROM_CONTENT[msg.type]) return;
    var out = {};
    for (var k in msg) {
      // A content script never legitimately sends credential fields back.
      if (k === "pass" || k === "user" || k === "fields") continue;
      out[k] = msg[k];
    }
    out.tabId = tab.id;
    out.senderUrl = entry.url;
    postNative(out);
  });
  if (port.onDisconnect && port.onDisconnect.addListener) {
    port.onDisconnect.addListener(function () {
      if (contentPorts.get(tab.id) === entry) contentPorts.delete(tab.id);
    });
  }
}

function deliver(entry, msg) {
  try {
    entry.port.postMessage(msg);
    return true;
  } catch (e) {
    return false;
  }
}

// The app must always hear back about a fill/action, even when no page can
// take it, or its "Filled login" feedback and page-action futures hang.
function failResult(msg) {
  if (msg.type === "fill" || msg.type === "fillProfile") {
    postNative({ type: "fillResult", ok: false, origin: msg.origin || "", id: msg.id });
  } else if (msg.type === "action") {
    postNative({ type: "actionResult", ok: false, value: "", id: msg.id });
  }
  // video has no reply; dropping it is the failure mode.
}

function routeToTab(msg) {
  var wantedOrigin = typeof msg.origin === "string" && msg.origin ? msg.origin : null;
  browser.tabs.query({}).then(function (tabs) {
    tabs = tabs || [];
    var active = null;
    // A fill/action aimed at the shown private/Tor tab must never land in a
    // background standard tab that happens to share the origin.
    for (var a = 0; a < tabs.length; a++) {
      if (tabs[a].active && tabs[a].incognito === true &&
          wantedOrigin && originOf(tabs[a].url) === wantedOrigin) {
        failResult(msg);
        return;
      }
    }
    for (var i = 0; i < tabs.length; i++) {
      if (tabs[i].active) { active = tabs[i]; break; }
    }
    // 1. The shown tab, when its document origin matches. This is the
    //    normal user-initiated fill/action case.
    if (active && active.incognito !== true) {
      var entry = contentPorts.get(active.id);
      if (entry && (!wantedOrigin || entry.origin === wantedOrigin)) {
        if (deliver(entry, msg)) return;
        contentPorts.delete(active.id);
      }
    }
    // 2. Exactly one tab document with the wanted origin.
    if (wantedOrigin) {
      var match = null;
      var matches = 0;
      contentPorts.forEach(function (candidate) {
        if (candidate.origin === wantedOrigin) { match = candidate; matches++; }
      });
      if (matches === 1 && deliver(match, msg)) return;
      if (matches > 1) {
        // Credentials stay fail-closed on ambiguity. The read-only
        // identity probe may use the most recently loaded same-origin
        // document: from Settings no tab is "active", so several tabs
        // on one origin (e.g. example.com twice) otherwise always failed.
        if (msg.type === "action" && msg.name === "fingerprintProbe" &&
            match && deliver(match, msg)) return;
        failResult(msg); return;
      }
    }
    // 3. Reader-style fallback: inject logins.js into the active tab
    //    (never a private/Tor tab, never a different origin) and retry
    //    once its content port registers.
    if (active && active.incognito !== true && wantedOrigin &&
        originOf(active.url) === wantedOrigin && browser.tabs.executeScript) {
      injectThenRoute(active.id, wantedOrigin, msg);
      return;
    }
    failResult(msg);
  }).catch(function () {
    failResult(msg);
  });
}

function injectThenRoute(tabId, wantedOrigin, msg) {
  var settled = false;
  function finish(ok) {
    if (settled) return;
    settled = true;
    if (!ok) failResult(msg);
  }
  var deadline = Date.now() + 1000;
  function poll() {
    if (settled) return;
    var entry = contentPorts.get(tabId);
    if (entry && entry.origin === wantedOrigin) {
      finish(deliver(entry, msg));
      return;
    }
    if (Date.now() >= deadline) { finish(false); return; }
    setTimeout(poll, 50);
  }
  try {
    var injected = browser.tabs.executeScript(tabId, { file: "logins.js" });
    if (injected && injected.catch) injected.catch(function () { finish(false); });
  } catch (e) {
    finish(false);
    return;
  }
  poll();
}

if (typeof browser !== "undefined" && browser.runtime && browser.runtime.connectNative) {
  if (browser.runtime.onConnect) browser.runtime.onConnect.addListener(onContentConnect);
  connectNative();
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = { originOf: originOf, contentPorts: contentPorts };
}
