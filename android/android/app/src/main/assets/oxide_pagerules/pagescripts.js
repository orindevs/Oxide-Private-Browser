// Oxide page scripts (built-in extension, engine plan 12.21). The app sends one script text. This
// file registers it as a content script that runs in the PAGE's own JavaScript world, at document
// start, on every page and frame, the same way the WebView path injects its per-tab script.
// The app sends the text again whenever settings change, and an empty text turns the script off.
// Whether private tabs get the script is decided by the Kotlin side (privateAllowed), not here.
//
// one rejected unregister or a throwing ack can no longer poison
// the apply queue — every apply runs whether the previous one resolved or
// rejected, unregister failures are treated as success, and ack() never throws.
// matchAboutBlank registers the script in about:blank /
// srcdoc frames too. contentScripts.register still cannot inject into
// already-open documents; the app must reload open tabs or tell the user the
// change applies on reload (cross-batch). The watchdog ack now carries
// ok:false instead of pretending registration succeeded.
// the native port reconnects with backoff; the app re-sends the
// current script on every connect.

var APP = "oxide_pagerules";
var port = null;
var registration = null; // promise of the registered content script
var applyQueue = Promise.resolve();
var reconnectDelayMs = 250;
var reconnectTimer = null;

// A registration that never settles must not block the queue or leave a page load waiting forever.
var REGISTER_WATCHDOG_MS = 3000;

function unregisterOld() {
  var old = registration;
  registration = null;
  if (!old) return Promise.resolve();
  // Bounded too: a hung earlier registration must not block the queue.
  var guard = new Promise(function (resolve) { setTimeout(function () { resolve(null); }, REGISTER_WATCHDOG_MS); });
  return Promise.race([
    old.then(function (r) { if (r) return r.unregister(); }, function () {})
       .then(function () {}, function () {}),
    guard
  ]);
}

// Tells the app the outcome of registering (or turning off) the script, so the
// app can load pages. ok:false means registration failed or timed out; the app
// should log it and load anyway rather than wait forever.
function ack(ok) {
  if (!port) return;
  try { port.postMessage({ type: "registered", app: APP, ok: ok !== false }); } catch (e) {}
}

function apply(code) {
  function task() {
    return unregisterOld().then(function () {
      if (!code) { ack(true); return null; }
      var acked = false;
      function finish(r, ok) {
        if (!acked) { acked = true; ack(ok); }
        return r;
      }
      try {
        registration = browser.contentScripts.register({
          matches: ["<all_urls>"],
          excludeMatches: ["moz-extension://*/*", "about:*"],
          js: [{ code: code }],
          runAt: "document_start",
          world: "MAIN",
          allFrames: true,
          matchAboutBlank: true
        }).then(function (r) { return finish(r, true); }, function () { return finish(null, false); });
        var watchdog = new Promise(function (resolve) {
          setTimeout(function () { resolve(finish(null, false)); }, REGISTER_WATCHDOG_MS);
        });
        return Promise.race([registration, watchdog]);
      } catch (e) {
        finish(null, false);
        return null;
      }
    });
  }
  // Run this apply even if a previous apply rejected.
  applyQueue = applyQueue.then(task, task);
  return applyQueue;
}

function connectNative() {
  if (reconnectTimer !== null) { clearTimeout(reconnectTimer); reconnectTimer = null; }
  var p;
  try {
    p = browser.runtime.connectNative(APP);
  } catch (e) {
    scheduleReconnect();
    return;
  }
  port = p;
  p.onMessage.addListener(function (msg) {
    reconnectDelayMs = 250;
    if (msg && msg.type === "script") apply(msg.code || "");
  });
  if (p.onDisconnect && p.onDisconnect.addListener) {
    p.onDisconnect.addListener(function () {
      if (port === p) port = null;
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

if (typeof browser !== "undefined" && browser.runtime && browser.runtime.connectNative) {
  connectNative();
}
