// Oxide AMO brand (background). Owns the native port to the app and relays
// installed-state / remove requests from the AMO content script.
//
// Why a background script: a content script's browser.runtime.connectNative
// port never connects on GeckoView (the Reader/Logins lesson), while a
// background script's connectNative works. The content script talks to this
// background over runtime.connect, and only this background talks to the app.
//
// The page itself never gets a route here: only this extension's content
// script can open the runtime port, and every sender is checked again below
// (AMO https document, standard tab). Requests are whitelisted to the shapes
// the content script sends, carrying only an add-on ID and a request id; the
// app answers for that one ID only and never sends the installed inventory
// into the page. The extension is off in private browsing
// (incognito: not_allowed + app-side restriction), so private and Tor tabs
// get no content script and no route here.
//
// This background also resolves the page slug to the add-on ID (guid)
// through AMO's API. That fetch used to run in the content script, where
// it is subject to the page's CSP and to Shield/uBlock page rules, and
// the slug regex there missed AMO's /android/addon/ storefront path
// entirely: either way no state request was ever made and the button
// stayed on "Add to Oxide" (v41b). Here the fetch runs with the
// extension's AMO host permission, outside page CSP.
//
// v41 root cause (fixed in 1.2.0): the manifest lacked the privileged
// "geckoViewAddons" permission. Gecko's ProxyMessenger.openNative only
// routes connectNative to the embedder's MessageDelegate when that
// permission is present; without it a background script falls into the
// desktop native-manifest path, which throws "Native manifests are not
// supported on android", so the port disconnected and reconnected forever
// and no request ever reached AmoBrandExtension. Every other Oxide
// built-in carries geckoViewAddons + nativeMessaging; this one must too.
// tools/amo_brand_check.js pins both permissions in the manifest.
"use strict";

var nativePort = null;
var reconnectDelayMs = 250;
var reconnectTimer = null;
var nativeDisconnects = 0;
var lastNativeError = null;

// Native requestId -> {port, requestId, msg, timer} waiting for that one
// reply. The native id is minted here, never taken from the content script:
// every tab numbers its own requests from 1, so two AMO tabs would
// otherwise collide and a reply (including a remove confirmation) could
// land in the wrong tab. msg is kept only while the native port is down,
// so a request made during a reconnect is flushed when the port returns
// instead of failing the button until the content script's next poll.
var pending = new Map();
var nextNativeRequestId = 1;
var QUEUE_TIMEOUT_MS = 8000;

var FROM_CONTENT = { amoState: true, amoRemove: true, amoDiag: true };
var FROM_NATIVE = { amoState: true, amoRemoved: true };
// Diagnostics stages the content script may report (once per page each).
// Stage names only: no slug, add-on ID, name or inventory ever rides along.
var DIAG_STAGES = {
  "content-start": true, "slug-ok": true, "slug-none": true,
  "guid-ok": true, "guid-fail": true,
  "state-ok-installed": true, "state-ok-not-installed": true,
  "state-fail": true, "port-disconnect": true,
  "mozapi-present": true, "mozapi-absent": true,
  "mozapi-hit": true, "mozapi-miss": true,
  "content-connect": true, "sender-reject": true
};
// Background-originated stages already reported (once per background life).
var bgDiagSent = {};
function reportBgDiag(stage) {
  if (bgDiagSent[stage] || !DIAG_STAGES[stage]) return;
  // Only mark sent once a native port actually took it, so a stage that
  // fires before the delegate registers is retried on the next connect.
  if (postNative({ type: "amoDiag", stage: stage })) bgDiagSent[stage] = true;
}

function isAmoUrl(url) {
  try {
    var u = new URL(String(url || ""));
    return u.protocol === "https:" && u.hostname === "addons.mozilla.org";
  } catch (e) {
    return false;
  }
}

// Extension IDs are short, printable and whitespace-free (GUIDs, emails,
// jetpack ids). Anything else never reaches the app.
function validAddonId(id) {
  return typeof id === "string" && id.length > 0 && id.length <= 255 &&
    !/[\s\u0000-\u001f\u007f]/.test(id);
}

// Store slugs are short and URL-safe; anything else never reaches the API.
function validSlug(slug) {
  return typeof slug === "string" && slug.length > 0 && slug.length <= 128 &&
    /^[A-Za-z0-9._-]+$/.test(slug);
}

// The add-on ID (guid) from AMO API JSON for a slug, or null.
function guidFromApi(data) {
  if (!data || typeof data !== "object") return null;
  var guid = data.guid;
  if (typeof guid !== "string") return null;
  guid = guid.trim();
  if (!guid || guid.length > 255 || /[\s\u0000-\u001f\u007f]/.test(guid)) return null;
  return guid;
}

// slug -> {guid, at} (guid null = recent failure, retried after the TTL).
var guidCache = new Map();
var guidInFlight = new Map();
var GUID_FAIL_TTL_MS = 15000;

function resolveGuid(slug) {
  var hit = guidCache.get(slug);
  if (hit && (hit.guid || Date.now() - hit.at < GUID_FAIL_TTL_MS)) {
    return Promise.resolve(hit.guid);
  }
  if (guidInFlight.has(slug)) return guidInFlight.get(slug);
  var promise;
  if (typeof fetch !== "function") {
    promise = Promise.resolve(null);
  } else {
    promise = fetch(
      "https://addons.mozilla.org/api/v5/addons/addon/" +
        encodeURIComponent(slug) + "/",
      { credentials: "omit", headers: { Accept: "application/json" } }
    ).then(function (res) {
      if (!res || !res.ok) return null;
      return res.json();
    }).then(function (data) {
      return guidFromApi(data);
    }).catch(function () { return null; });
  }
  promise = promise.then(function (guid) {
    guidInFlight.delete(slug);
    guidCache.set(slug, { guid: guid, at: Date.now() });
    reportBgDiag(guid ? "guid-ok" : "guid-fail");
    return guid;
  });
  guidInFlight.set(slug, promise);
  return promise;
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

function hasConnectNative() {
  return typeof browser !== "undefined" && !!browser.runtime &&
    typeof browser.runtime.connectNative === "function";
}

function failWaiting(nativeRequestId, waiting) {
  if (waiting.timer !== null) { clearTimeout(waiting.timer); waiting.timer = null; }
  pending.delete(nativeRequestId);
  try {
    waiting.port.postMessage(
      { type: "amoState", requestId: waiting.requestId, ok: false,
        id: waiting.id || "" });
  } catch (e) {}
}

// Sends every queued request now that a native port exists. A request that
// still cannot be posted is failed at once rather than left to time out.
function flushPending() {
  pending.forEach(function (waiting, nativeRequestId) {
    if (!waiting.msg) return;
    var msg = waiting.msg;
    waiting.msg = null;
    if (waiting.timer !== null) { clearTimeout(waiting.timer); waiting.timer = null; }
    if (!postNative(msg)) failWaiting(nativeRequestId, waiting);
  });
}

function connectNative() {
  if (reconnectTimer !== null) { clearTimeout(reconnectTimer); reconnectTimer = null; }
  if (!hasConnectNative()) {
    // No native-messaging API at all (missing permission): keep retrying on
    // the backoff so a fixed manifest/profile recovers without a restart,
    // and keep the content-port listener registered either way (below).
    lastNativeError = "connectNative unavailable";
    scheduleReconnect();
    return;
  }
  var p;
  try {
    p = browser.runtime.connectNative("oxide_amo_brand");
  } catch (e) {
    lastNativeError = String((e && e.message) || e).slice(0, 120);
    scheduleReconnect();
    return;
  }
  nativePort = p;
  // Diagnostics for the app log: API presence and how often the port has
  // dropped (with the last disconnect reason) before this connect. Counts
  // and a bounded error string only; nothing about the user or add-ons.
  try {
    p.postMessage({
      type: "hello",
      diag: {
        connectNative: true,
        version: (browser.runtime.getManifest &&
          browser.runtime.getManifest().version) || "",
        disconnects: nativeDisconnects,
        lastError: lastNativeError
      }
    });
  } catch (e) {}
  flushPending();
  p.onMessage.addListener(function (msg) {
    reconnectDelayMs = 250;
    if (!msg || !FROM_NATIVE[msg.type]) return;
    var waiting = pending.get(msg.requestId);
    if (!waiting) return;
    if (waiting.timer !== null) clearTimeout(waiting.timer);
    pending.delete(msg.requestId);
    msg.requestId = waiting.requestId;
    try { waiting.port.postMessage(msg); } catch (e) {}
  });
  if (p.onDisconnect && p.onDisconnect.addListener) {
    p.onDisconnect.addListener(function (disconnected) {
      if (nativePort === p) nativePort = null;
      nativeDisconnects++;
      var err = disconnected && disconnected.error;
      lastNativeError = err
        ? String(err.message || err).slice(0, 120)
        : "disconnected";
      // Requests already posted to the dead port will never be answered:
      // fail those waiters so no button hangs in a half-state. Requests
      // still queued (msg kept) survive for the reconnect flush, bounded
      // by their queue timer.
      pending.forEach(function (waiting, nativeRequestId) {
        if (!waiting.msg) failWaiting(nativeRequestId, waiting);
      });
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

function onContentConnect(port) {
  if (!port || port.name !== "oxide-amo-brand-tab") return;
  var sender = port.sender || {};
  var tab = sender.tab || {};
  // Only this extension's own content script may connect (no
  // externally_connectable is declared, so this is belt and braces).
  if (browser.runtime.id && sender.id && sender.id !== browser.runtime.id) {
    try { port.disconnect(); } catch (e) {}
    return;
  }
  // sender.url is the document URL Gecko fills in for a content script;
  // sender.tab.url is the same page when the host permission exposes it.
  // tab.id is NOT required: it comes from GeckoView's tab tracker, and a
  // session the tracker has not numbered would silently lose the whole
  // relay. Private/Tor is still refused (incognito tab), and the
  // extension is incognito:not_allowed plus app-restricted, so no
  // content script exists there to connect in the first place.
  if (tab.incognito === true ||
      !(isAmoUrl(sender.url) || isAmoUrl(tab.url))) {
    reportBgDiag("sender-reject");
    try { port.disconnect(); } catch (e) {}
    return;
  }
  reportBgDiag("content-connect");
  watchContentDisconnect(port);
  port.onMessage.addListener(function (msg) { onContentMessage(port, msg); });
}

function onContentMessage(port, msg) {
    if (!msg || !FROM_CONTENT[msg.type]) return;
    if (msg.type === "amoDiag") {
      // Fire-and-forget stage report for the app log. Whitelisted stage
      // names only; anything else the content script attached is dropped.
      if (DIAG_STAGES[msg.stage]) {
        postNative({ type: "amoDiag", stage: msg.stage });
      }
      return;
    }
    if (typeof msg.requestId !== "number" || !isFinite(msg.requestId)) return;
    var id = validAddonId(msg.id) ? msg.id : null;
    if (!id && validSlug(msg.slug)) {
      // Resolve slug -> guid here (extension fetch), then re-enter with
      // the guid. The content script's own requestId is preserved.
      resolveGuid(msg.slug).then(function (guid) {
        if (!guid) {
          try {
            port.postMessage(
              { type: "amoState", requestId: msg.requestId, ok: false, id: "" });
          } catch (e) {}
          return;
        }
        onContentMessage(port, { type: msg.type, id: guid, requestId: msg.requestId });
      });
      return;
    }
    if (!id) return;
    // Bounded: a page spamming requests cannot grow this without limit.
    if (pending.size > 32) {
      try {
        port.postMessage({ type: "amoState", requestId: msg.requestId, ok: false, id: id });
      } catch (e) {}
      return;
    }
    var nativeRequestId = nextNativeRequestId++;
    var nativeMsg = { type: msg.type, id: id, requestId: nativeRequestId };
    var waiting = { port: port, requestId: msg.requestId, id: id, msg: null, timer: null };
    pending.set(nativeRequestId, waiting);
    if (postNative(nativeMsg)) return;
    // Native port down (still installing, or reconnecting after a drop):
    // queue briefly and nudge a reconnect instead of failing the button
    // until the content script's next 10s poll. The queue timer bounds it;
    // the content script's own 10s request timeout stays the outer limit.
    waiting.msg = nativeMsg;
    waiting.timer = setTimeout(function () {
      if (pending.get(nativeRequestId) === waiting) {
        failWaiting(nativeRequestId, waiting);
      }
    }, QUEUE_TIMEOUT_MS);
    if (!nativePort && reconnectTimer === null) connectNative();
}

function watchContentDisconnect(port) {
  if (port.onDisconnect && port.onDisconnect.addListener) {
    port.onDisconnect.addListener(function () {
      pending.forEach(function (waiting, nativeRequestId) {
        if (waiting.port === port) {
          if (waiting.timer !== null) clearTimeout(waiting.timer);
          pending.delete(nativeRequestId);
        }
      });
    });
  }
}

// The content-port listener is registered unconditionally: gating it on
// connectNative existing (the old shape) meant a missing native-messaging
// permission silently removed the whole relay, leaving no listener, no
// error and a button that never left "Add to Oxide".
if (typeof browser !== "undefined" && browser.runtime &&
    browser.runtime.onConnect) {
  browser.runtime.onConnect.addListener(onContentConnect);
  connectNative();
}
