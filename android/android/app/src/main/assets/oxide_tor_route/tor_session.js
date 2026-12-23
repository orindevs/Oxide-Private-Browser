// Oxide Tor session hook (content script, runs on every page and about:blank).
// It only acts when the app says this tab is a Tor tab. Normal tabs get no reply
// from the app, so they do nothing. The app's reply carries a random token,
// which this script passes to the background page to register the tab.
//
// the token is used once and every native port is closed as
// soon as it arrives; retries now cover the app's whole ~10 s registration
// window instead of giving up after ~3.3 s on a slow extension install. The
// app side must still stop re-issuing the token after first registration
// (Kotlin, cross-batch) — this script cannot enforce that.
(function () {
  var done = false;
  var ports = [];
  var tries = 0;
  var timer = null;
  // about:blank is where a Tor tab starts, so it gets the full retry window.
  // A normal page gets a short retry in case the extension installed late.
  var maxTries = location.href === "about:blank" ? 32 : 3;

  function stop() {
    if (timer !== null) { clearInterval(timer); timer = null; }
    ports.forEach(function (p) { try { p.disconnect(); } catch (e) {} });
    ports = [];
  }

  function ask() {
    if (done) return;
    var native;
    try {
      native = browser.runtime.connectNative("oxide_tor_session");
    } catch (e) {
      return;
    }
    ports.push(native);
    native.onMessage.addListener(function (msg) {
      if (done || !msg || msg.tor !== true || typeof msg.token !== "string") return;
      done = true;
      try {
        var tab = browser.runtime.connect({ name: "oxide-tor-tab" });
        tab.postMessage({ token: msg.token });
        try { tab.disconnect(); } catch (e) {}
      } catch (e) {}
      stop();
    });
    if (native.onDisconnect && native.onDisconnect.addListener) {
      native.onDisconnect.addListener(function () {
        ports = ports.filter(function (p) { return p !== native; });
      });
    }
  }

  function start() {
    ask();
    if (timer !== null) clearInterval(timer);
    timer = setInterval(function () {
      tries++;
      if (done || tries > maxTries) { stop(); return; }
      ask();
    }, 300);
  }

  // the background page lost its registrations (restart/port loss)
  // and asks every tab to re-check. A Tor tab gets its token re-issued by
  // the app and re-registers; other tabs get no reply and stay silent.
  if (browser.runtime.onMessage && browser.runtime.onMessage.addListener) {
    browser.runtime.onMessage.addListener(function (msg) {
      if (!msg || msg.type !== "oxide-tor-reregister") return;
      done = false;
      tries = 0;
      maxTries = 32;
      start();
    });
  }

  start();
})();
