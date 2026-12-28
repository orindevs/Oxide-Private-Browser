"use strict";
// Opens the subpanel INSIDE the Oxide Settings window
// (settings.html#<hash>) in the SAME tab -- not a separate page
// (Qasim: everything opening inside the Settings panel). Falls
// back to this extension's own page if Settings is missing.
async function openSettingsPanel(tab, hash, fallbackPage) {
  let url = browser.runtime.getURL(fallbackPage);
  try {
    const all = await browser.management.getAll();
    const settings = all.find(e =>
      e.id === "settings@oxide.orin" && e.enabled !== false && e.optionsUrl);
    if (settings && /^moz-extension:\/\/[^/]+\/settings\.html$/i
        .test(settings.optionsUrl.split("#")[0]))
      url = settings.optionsUrl.split("#")[0] + "#" + hash;
  } catch (e) { /* no management access / no Settings: own page */ }
  if (tab && tab.id != null) return browser.tabs.update(tab.id, { url });
  const [active] = await browser.tabs.query({ active: true, currentWindow: true });
  if (active) return browser.tabs.update(active.id, { url });
  return browser.tabs.create({ url }); // no tab exists at all: only fallback
}
if (typeof browser !== "undefined" && browser.browserAction) {
  browser.browserAction.onClicked.addListener(tab =>
    openSettingsPanel(tab, "privacy/burn", "burn.html"));
}

/* Cross-extension wiring: Settings Burn panel range -> this slice's
   stored range (everything = all), so both surfaces agree. */
if (typeof browser !== "undefined" && browser.runtime?.onMessageExternal) {
  browser.runtime.onMessageExternal.addListener(async (msg, sender) => {
    if (sender?.id !== "settings@oxide.orin") return;
    if (msg?.type !== "oxide-apply" || msg.scope !== "burn") return;
    const range = { everything: "all", "1h": "1h", "24h": "24h",
      "7d": "7d", "14d": "14d", "21d": "21d", "4w": "4w",
      "all": "all" }[msg.values?.range];
    if (range) await browser.storage.local.set({ oxideBurn: { range } });
    return true;
  });
}
