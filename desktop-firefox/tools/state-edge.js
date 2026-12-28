"use strict";
/* Oxide state/edge helper (audit batch3 slice C, finding 10).
   Canonical copy in shared/; each owned slice carries an identical
   state-edge.js because XPIs cannot reference files outside their
   slice. Keep copies byte-identical.
   API: OxideState.init()            offline banner + live region
        OxideState.busy(el, promise, label)  aria-busy + spinner
        OxideState.announce(msg, isError)    live region; errors
                                             also show a banner
        OxideState.isOffline()       navigator.onLine === false
   Honest limits: navigator.onLine only reports a network link,
   not reachability; copy says "appear to be offline". Nothing
   here sends data anywhere. */
(function () {
  let stack = null, live = null, offlineBanner = null, started = false;

  function ensure() {
    if (stack) return;
    stack = document.createElement("div");
    stack.className = "oxide-state-stack";
    document.body.appendChild(stack);
    live = document.createElement("div");
    live.className = "oxide-visually-hidden";
    live.setAttribute("role", "status");
    live.setAttribute("aria-live", "polite");
    document.body.appendChild(live);
  }
  function banner(kind, title, text, dismissible) {
    ensure();
    const el = document.createElement("div");
    el.className = "oxide-state-banner oxide-state-" + kind;
    el.setAttribute("role", kind === "error" ? "alert" : "status");
    const b = document.createElement("b");
    b.textContent = title;
    const span = document.createElement("span");
    span.className = "oxide-state-text";
    span.textContent = text;
    el.append(b, span);
    if (dismissible) {
      const x = document.createElement("button");
      x.type = "button";
      x.className = "oxide-state-dismiss";
      x.setAttribute("aria-label", "Dismiss message");
      x.textContent = "×";
      x.addEventListener("click", () => el.remove());
      el.appendChild(x);
    }
    stack.appendChild(el);
    return el;
  }
  function syncOffline() {
    if (navigator.onLine === false) {
      if (!offlineBanner)
        offlineBanner = banner("offline", "Offline",
          "You appear to be offline. Things saved on this device " +
          "still work; anything that needs the network will wait " +
          "until the connection is back.", true);
    } else if (offlineBanner) {
      offlineBanner.remove();
      offlineBanner = null;
      announce("Back online.");
    }
  }
  function init() {
    if (started) return;
    started = true;
    const start = () => { ensure(); syncOffline(); };
    if (document.body) start();
    else document.addEventListener("DOMContentLoaded", start);
    window.addEventListener("offline", syncOffline);
    window.addEventListener("online", syncOffline);
  }
  function announce(msg, isError) {
    ensure();
    if (isError) banner("error", "Something went wrong", msg, true);
    /* Clear first so a repeated message is re-announced. */
    live.textContent = "";
    requestAnimationFrame(() => { live.textContent = msg; });
  }
  /* Mark el busy while promise runs. Buttons get an inline spinner;
     larger regions get aria-busy only (no layout shift). The prior
     aria-busy value is restored, so nested calls stay honest. */
  function busy(el, promise, label) {
    if (!el || !promise || typeof promise.then !== "function")
      return promise;
    const prior = el.getAttribute("aria-busy");
    el.setAttribute("aria-busy", "true");
    let spinner = null;
    if (el.tagName === "BUTTON") {
      spinner = document.createElement("span");
      spinner.className = "oxide-spinner";
      spinner.setAttribute("aria-hidden", "true");
      el.prepend(spinner);
    }
    if (label) announce(label);
    const done = () => {
      if (prior === null) el.removeAttribute("aria-busy");
      else el.setAttribute("aria-busy", prior);
      if (spinner) spinner.remove();
    };
    promise.then(done, done);
    return promise;
  }
  window.OxideState = {
    init, busy, announce,
    isOffline: () => navigator.onLine === false,
  };
  init();
})();
