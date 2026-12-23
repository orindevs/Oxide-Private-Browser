// Oxide Userscripts (built-in extension, engine plan E3 item 13, owner decision: sandbox).
// The app sends one bundle of enabled userscripts (already matched by the app's own rules,
// see UserscriptBundle in userscripts.dart). This file registers it as a content script, so the
// scripts run in the extension sandbox: they cannot see the page's own JavaScript variables.
// Private and onion tabs never get them: the app turns this extension off in private browsing.
//
// a rejected unregister can no longer poison the apply queue.
// scripts now run in all frames (many userscripts
// target embedded players/widgets) and in about:blank/srcdoc frames. The
// bundle's own match rules still decide per-URL whether a script body runs.
// Already-open documents still need a reload to pick up a new bundle.
// the native port reconnects with backoff; the app re-sends the
// current bundle on every connect.

var port = null;
var registration = null; // promise of the registered content script
var applyQueue = Promise.resolve();
var reconnectDelayMs = 250;
var reconnectTimer = null;

function unregisterOld() {
  var old = registration;
  registration = null;
  if (!old) return Promise.resolve();
  return old.then(function (r) { if (r) return r.unregister(); }, function () {})
            .then(function () {}, function () {});
}

function apply(code) {
  function task() {
    return unregisterOld().then(function () {
      if (!code) return null;
      try {
        registration = browser.contentScripts.register({
          matches: ["<all_urls>"],
          excludeMatches: ["moz-extension://*/*", "about:*"],
          js: [{ code: code }],
          runAt: "document_start",
          allFrames: true,
          matchAboutBlank: true
        }).then(function (r) { return r; }, function () { return null; });
      } catch (e) {
        registration = Promise.resolve(null);
      }
      return registration;
    });
  }
  applyQueue = applyQueue.then(task, task);
  return applyQueue;
}

function connectNative() {
  if (reconnectTimer !== null) { clearTimeout(reconnectTimer); reconnectTimer = null; }
  var p;
  try {
    p = browser.runtime.connectNative("oxide_userscripts");
  } catch (e) {
    scheduleReconnect();
    return;
  }
  port = p;
  p.onMessage.addListener(function (msg) {
    reconnectDelayMs = 250;
    if (msg && msg.type === "bundle") apply(msg.code || "");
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
