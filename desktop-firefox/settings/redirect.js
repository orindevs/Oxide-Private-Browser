"use strict";
/* Retired shadow Settings page: this stub only tells native
   chrome which Settings surface/category was asked for (by hash)
   and native opens the real one. There are deliberately NO
   toggles here -- the old duplicate page diverged from native
   prefs (Downloads ask-where / photo-location). */
(function () {
  const send = () => {
    const hash = (location.hash || "").replace(/^#/, "");
    try {
      if (typeof browser !== "undefined" && browser.storage)
        browser.storage.local.set({ oxideSettingsRedirect:
          { hash, ts: Date.now() } }).catch(() => {});
    } catch (e) { /* native location intercept is the other path */ }
  };
  send();
  window.addEventListener("hashchange", send);
  /* Error state: if native chrome has not taken over shortly,
     say so instead of spinning on "Opening…" forever. The page
     stays usable if native intercepts late. */
  setTimeout(() => {
    const p = document.getElementById("opening");
    if (!p) return;
    p.removeAttribute("aria-busy");
    p.textContent = "Settings didn't open here. Use the main menu " +
      "and choose Settings, or close this tab and try again.";
    if (window.OxideState)
      OxideState.announce(p.textContent, true);
  }, 6000);
})();
