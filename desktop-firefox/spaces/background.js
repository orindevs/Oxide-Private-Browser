"use strict";
/* Oxide Spaces background: auto-sleep must run even when the Spaces
   popup/sidebar is closed (the page interval only ran while open).
   Reads the same sleepAfter/keepPinned/keepAudio prefs spaces.js writes.
   Active, pinned (if kept) and audible (if kept) tabs are never slept. */
if (typeof browser !== "undefined" && browser.alarms) {
  browser.alarms.create("oxide-spaces-sleep", { periodInMinutes: 1 });
  browser.alarms.onAlarm.addListener(async (alarm) => {
    if (alarm.name !== "oxide-spaces-sleep") return;
    const prefs = await browser.storage.local
      .get(["sleepAfter", "keepPinned", "keepAudio"]).catch(() => ({}));
    const after = prefs.sleepAfter ?? 0; // native Settings choice; off until synced
    if (!after) return;
    const cutoff = Date.now() - after * 60000;
    let torStore = null;
    try {
      const ids = browser.contextualIdentities
        ? await browser.contextualIdentities.query({}) : [];
      const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
      if (tor) torStore = tor.cookieStoreId;
    } catch { /* onion check below still applies */ }
    const tabs = await browser.tabs.query({}).catch(() => []);
    for (const t of tabs) {
      if (t.active || t.discarded || t.incognito) continue;
      if (torStore && t.cookieStoreId === torStore) continue;
      if (/\.onion([/?#]|$)/i.test(t.url || "")) continue;
      if (prefs.keepPinned !== false && t.pinned) continue;
      if (prefs.keepAudio !== false && t.audible) continue;
      if ((t.lastAccessed || 0) > cutoff) continue;
      await browser.tabs.discard(t.id).catch(() => {});
    }
  });
}
