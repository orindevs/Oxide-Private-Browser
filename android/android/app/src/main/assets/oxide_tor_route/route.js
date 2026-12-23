// Oxide Tor Route (built-in extension, engine plan section 12.10 and 12.12).
//
// Rule (owner's instruction): a request goes through Tor only when its tab is a
// Tor tab. Every other request, including regular Private tabs, connects directly.
// Tor tabs are registered by their extension tab id when the app opens them, and
// removed when the app closes them, or when the tab is gone (tabs.onRemoved).
//
// If Tor is not ready, a Tor tab's request goes to port 1 (nothing listens there)
// and fails. It is never sent directly.
//
// Tor sessions are private-mode sessions, so a tabless request with
// incognito:true cannot be told apart from a Tor tab's service-worker / prefetch
// request (Firefox reports those with tabId:-1). While any Tor tab is open such a
// request therefore fails closed, unless its cookieStoreId is a specific store
// recorded for a registered Tor tab, in which case it is routed through Tor.
// Tradeoff: tabless private-context requests (e.g. an ordinary Private tab's
// service worker) are blocked while a Tor tab is open. That is deliberate:
// privacy (no direct IP/DNS leak) over that narrow availability loss. A tabless
// incognito:false request cannot belong to a Tor (private) session and still
// goes direct, as does everything when no Tor tab is open.

// Port 1 is never open, so requests using this route fail.
var FAIL_CLOSED = { type: "socks", host: "127.0.0.1", port: 1, proxyDNS: true };

// Cookie stores shared by many tabs. A Tor tab reporting one of these proves
// nothing about a tabless request, so they are never recorded as Tor stores.
function isGenericCookieStore(id) {
  return typeof id !== "string" || id === "" ||
    id === "firefox-default" || id === "firefox-private" ||
    id.indexOf("firefox-container-") === 0;
}

function torRoute(socksPort) {
  return socksPort > 0
    ? { type: "socks", host: "127.0.0.1", port: socksPort, proxyDNS: true }
    : FAIL_CLOSED;
}

// Pure routing decision. torTabIds is a Set of tab ids; socksPort is 0 when Tor
// is not ready; torCookieStoreIds (optional) is a Set of specific cookie stores
// recorded for registered Tor tabs.
function decideRoute(details, torTabIds, socksPort, torCookieStoreIds, awaitingReregistration) {
  // Extension and about: pages are local. They never go through a proxy.
  // Tradeoff: the URL of a moz-extension: page carries Firefox's internal UUID, not the add-on id,
  // so this rule cannot tell built-in extensions from installed ones. It covers every moz-extension: URL. Those URLs
  // are local resources of an extension, so no network traffic leaves by this route. Network requests an extension
  // makes are decided by the tab rules below (a Tor tab's request still goes through Tor).
  if (details && typeof details.url === "string" && (details.url.indexOf("moz-extension:") === 0 || details.url.indexOf("about:") === 0)) {
    return { type: "direct" };
  }
  if (!details || typeof details.tabId !== "number" || details.tabId < 0) {
    // after a background restart the app may know Tor tabs exist
    // (reregister) before any of them has re-registered here. Until they do,
    // a tabless private/unknown request cannot be told apart from Tor
    // traffic, so it fails closed even with an empty torTabIds set.
    if ((!torTabIds || torTabIds.size === 0) && !awaitingReregistration) return { type: "direct" };
    // Known normal context: cannot be a Tor (private-mode) session.
    if (details && details.incognito === false) return { type: "direct" };
    // A specific store recorded for a Tor tab: this is Tor traffic.
    if (details && torCookieStoreIds && !isGenericCookieStore(details.cookieStoreId) &&
        torCookieStoreIds.has(details.cookieStoreId)) {
      return torRoute(socksPort);
    }
    // incognito:true or unknown while a Tor tab is open: fail closed.
    return FAIL_CLOSED;
  }
  if (torTabIds.has(details.tabId)) return torRoute(socksPort);
  // an unregistered tab while re-registration is outstanding might
  // be a Tor tab whose registration was lost in a background restart.
  // Private/unknown-context requests fail closed; a known normal-context
  // tab cannot be a Tor (private-mode) session and still goes direct.
  if (awaitingReregistration && details.incognito !== false) return FAIL_CLOSED;
  return { type: "direct" };
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = { decideRoute: decideRoute, FAIL_CLOSED: FAIL_CLOSED, isGenericCookieStore: isGenericCookieStore };
}

// Background page only (not run when the test script loads this file).
if (typeof browser !== "undefined" && browser.runtime && browser.runtime.connectNative) {
  var torTabIds = new Set();
  var tokenToTab = new Map();
  var tabRegisteredAt = new Map(); // tabId -> Date.now() of latest registration
  var tabCookieStore = new Map(); // tabId -> specific cookieStoreId (never generic)
  var socksPort = 0;
  var expectedTorTabs = 0; // Tor tabs the app believes are live
  var awaitingReregistration = false;
  var nativePort = null;
  var reconnectDelayMs = 250;
  var reconnectTimer = null;
  // Tokens whose "registered" ack could not be sent (port down); replayed on reconnect.
  var pendingRegistered = new Set();

  function torCookieStoreIds() {
    var out = new Set();
    tabCookieStore.forEach(function (store, tabId) {
      if (torTabIds.has(tabId)) out.add(store);
    });
    return out;
  }

  function refreshAwaiting() {
    awaitingReregistration = expectedTorTabs > torTabIds.size;
  }

  // Ask every tab's content script to re-ask the app whether it is a Tor
  // tab. Only Tor tabs get a token back; other tabs stay silent.
  function requestReregistration() {
    if (!browser.tabs || !browser.tabs.query || !browser.tabs.sendMessage) return;
    browser.tabs.query({}).then(function (tabs) {
      (tabs || []).forEach(function (t) {
        try {
          var sent = browser.tabs.sendMessage(t.id, { type: "oxide-tor-reregister" });
          if (sent && sent.catch) sent.catch(function () {});
        } catch (e) {}
      });
    }, function () {});
  }

  function forgetTab(tabId) {
    torTabIds.delete(tabId);
    tabRegisteredAt.delete(tabId);
    tabCookieStore.delete(tabId);
    tokenToTab.forEach(function (id, token) {
      if (id === tabId) { tokenToTab.delete(token); pendingRegistered.delete(token); }
    });
    refreshAwaiting();
  }

  function sendNative(msg) {
    if (!nativePort) return false;
    try { nativePort.postMessage(msg); return true; } catch (e) { return false; }
  }

  // Counts of tabless requests by {tabId, incognito, cookieStoreId}. No URLs. Sent to the app every
  // TABLESS_REPORT_EVERY requests, then reset, so the Debug logs show what reaches the route without the addresses.
  var tablessCounts = {};
  var tablessSeen = 0;
  var TABLESS_REPORT_EVERY = 25;

  function countTabless(details) {
    var key = "tabId=" + (details.tabId === undefined ? "none" : String(details.tabId)) +
      " incognito=" + String(details.incognito) +
      " cookieStoreId=" + (typeof details.cookieStoreId === "string" ? details.cookieStoreId : "none");
    tablessCounts[key] = (tablessCounts[key] || 0) + 1;
    tablessSeen += 1;
    if (tablessSeen >= TABLESS_REPORT_EVERY) {
      var report = tablessCounts;
      tablessCounts = {};
      tablessSeen = 0;
      sendNative({ type: "tabless", counts: report });
    }
  }

  // Drops tab ids of tabs that no longer exist. Runs on every config from the app.
  // only ids that were already registered when the query was issued
  // may be pruned, so a Tor tab registered while tabs.query was in flight (and
  // therefore missing from its snapshot) is never deleted by a stale result.
  function resync() {
    if (!browser.tabs || !browser.tabs.query) return;
    var issuedAt = Date.now();
    var snapshot = new Set(torTabIds);
    browser.tabs.query({}).then(function (tabs) {
      var live = new Set((tabs || []).map(function (t) { return t.id; }));
      snapshot.forEach(function (id) {
        if (!live.has(id) && (tabRegisteredAt.get(id) || 0) <= issuedAt) forgetTab(id);
      });
      sendNative({ type: "resynced", tor: torTabIds.size });
    }, function () {});
  }

  function connectNative() {
    if (reconnectTimer !== null) { clearTimeout(reconnectTimer); reconnectTimer = null; }
    var port;
    try {
      port = browser.runtime.connectNative("oxide");
    } catch (e) {
      scheduleReconnect();
      return;
    }
    nativePort = port;
    port.onMessage.addListener(function (msg) {
      reconnectDelayMs = 250;
      if (!msg) return;
      if (msg.type === "config") {
        var p = msg.socksPort;
        socksPort = (typeof p === "number" && p > 0 && p < 65536 && p % 1 === 0) ? p : 0;
        // explicit acknowledgement of the applied port, sent before
        // resync() so Tor readiness never depends on tabs.query succeeding
        // (or existing). The app only treats the route as ready when the
        // acked port equals the port it asked for; an invalid config acks 0.
        sendNative({ type: "configAck", socksPort: socksPort });
        // the app reports how many Tor tabs it believes are live
        // and whether registrations are unconfirmed (background restart /
        // port loss). If more Tor tabs exist than are registered here,
        // fail closed for private/unknown requests and ask tabs to
        // re-register instead of letting Tor traffic go direct.
        var expected = (typeof msg.torTabs === "number" && msg.torTabs > 0) ? Math.floor(msg.torTabs) : 0;
        expectedTorTabs = expected;
        refreshAwaiting();
        if (msg.reregister === true && expected > torTabIds.size) requestReregistration();
        resync();
      } else if (msg.type === "release") {
        var tab = tokenToTab.get(msg.token);
        tokenToTab.delete(msg.token);
        pendingRegistered.delete(msg.token);
        if (tab !== undefined) forgetTab(tab);
      }
    });
    if (port.onDisconnect && port.onDisconnect.addListener) {
      port.onDisconnect.addListener(function () {
        if (nativePort === port) nativePort = null;
        // If the app side goes away, Tor is treated as not ready (fail closed),
        // and we reconnect with backoff instead of freezing until restart.
        socksPort = 0;
        scheduleReconnect();
      });
    }
    // Replay registration acks that were lost while the port was down. The app
    // re-sends "config" on every connect, which also re-runs resync().
    pendingRegistered.forEach(function (token) {
      if (sendNative({ type: "registered", token: token })) pendingRegistered.delete(token);
    });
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

  connectNative();

  // A tab that closes is no longer a Tor tab.
  if (browser.tabs && browser.tabs.onRemoved) {
    browser.tabs.onRemoved.addListener(function (tabId) { forgetTab(tabId); });
  }

  function recordCookieStore(tabId, storeId) {
    if (!isGenericCookieStore(storeId) && torTabIds.has(tabId)) {
      tabCookieStore.set(tabId, storeId);
    }
  }

  // A Tor tab's content script connects here with the token the app gave it.
  browser.runtime.onConnect.addListener(function (port) {
    if (port.name !== "oxide-tor-tab") return;
    var tabId = port.sender && port.sender.tab ? port.sender.tab.id : -1;
    if (typeof tabId !== "number" || tabId < 0) {
      port.disconnect();
      return;
    }
    port.onMessage.addListener(function (msg) {
      if (!msg || typeof msg.token !== "string") return;
      torTabIds.add(tabId);
      refreshAwaiting();
      tabRegisteredAt.set(tabId, Date.now());
      tokenToTab.set(msg.token, tabId);
      recordCookieStore(tabId, port.sender && port.sender.tab && port.sender.tab.cookieStoreId);
      if (browser.tabs && browser.tabs.get) {
        try {
          browser.tabs.get(tabId).then(function (tab) {
            recordCookieStore(tabId, tab && tab.cookieStoreId);
          }, function () {});
        } catch (e) {}
      }
      if (!sendNative({ type: "registered", token: msg.token })) {
        pendingRegistered.add(msg.token);
        if (!nativePort) scheduleReconnect();
      }
    });
  });

  browser.proxy.onRequest.addListener(function (details) {
    if (typeof details.tabId !== "number" || details.tabId < 0) countTabless(details);
    return decideRoute(details, torTabIds, socksPort, torCookieStoreIds(), awaitingReregistration);
  }, { urls: ["<all_urls>"] });

  // Proxy errors go to the app's Debug logs screen. Capped at 50 so a burst of
  // failed requests cannot flood the log. Only the error code is sent; the text
  // can quote the request's address, and that must not reach the debug log.
  var proxyErrorsSent = 0;
  if (browser.proxy.onError) {
    browser.proxy.onError.addListener(function (info) {
      proxyErrorsSent += 1;
      if (proxyErrorsSent > 50) return;
      var raw = info && typeof info.error === "string" ? info.error : String(info);
      var code = /NS_ERROR_[A-Z_]+/.exec(raw);
      sendNative({ type: "proxyError", message: code ? code[0] : "proxy error" });
    });
  }
}
