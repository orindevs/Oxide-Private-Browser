"use strict";
// Toolbar button opens Settings in the SAME tab/window; native
// chrome intercepts settings.html and lands on Oxide Shield.
// The shadow Settings page itself is retired (redirect stub) so
// its duplicate toggles can never diverge from native prefs.
if (typeof browser !== "undefined" && browser.browserAction) {
  browser.browserAction.onClicked.addListener(tab =>
    browser.tabs.update(tab.id, { url: browser.runtime.getURL("settings.html") }));
}
if (typeof browser !== "undefined" && browser.runtime?.onMessageExternal) {
  const SENDERS = new Set(["home@oxide.orin"]);
  browser.runtime.onMessageExternal.addListener(async (msg, sender) => {
    if (!SENDERS.has(sender?.id) || msg?.type !== "oxide-open") return;
    const hash = String(msg.hash || "privacy/shield")
      .replace(/[^a-z0-9/\-]/gi, "");
    const url = browser.runtime.getURL("settings.html") + "#" + hash;
    if (sender.tab && sender.tab.id != null)
      return browser.tabs.update(sender.tab.id, { url });
    const [active] = await browser.tabs.query(
      { active: true, currentWindow: true });
    if (active) return browser.tabs.update(active.id, { url });
  });
}
