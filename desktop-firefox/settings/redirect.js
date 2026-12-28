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
})();
