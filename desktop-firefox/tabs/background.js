"use strict";
/* Oxide Tabs background: toolbar button opens the Tabs page; a 5-minute
   alarm puts inactive tabs to sleep (tabs.discard) when the user has
   enabled auto-sleep on the Sleeping page. Active, pinned (optional)
   and audible (optional) tabs are never discarded. Settings live in
   storage.local under "sleepSettings". */
const api = typeof browser !== "undefined" ? browser : null;
if (api) {
  // Opens the subpanel INSIDE the Oxide Settings window
  // (settings.html#<hash>) in the SAME tab -- not a separate page
  // (Qasim: everything opening inside the Settings panel). Falls
  // back to this extension's own page if Settings is missing.
  async function openSettingsPanel(tab, hash, fallbackPage) {
    let url = api.runtime.getURL(fallbackPage);
    try {
      const all = await api.management.getAll();
      const settings = all.find(e =>
        e.id === "settings@oxide.orin" && e.enabled !== false && e.optionsUrl);
      if (settings && /^moz-extension:\/\/[^/]+\/settings\.html$/i
        .test(settings.optionsUrl.split("#")[0]))
      url = settings.optionsUrl.split("#")[0] + "#" + hash;
    } catch (e) { /* no management access / no Settings: own page */ }
    if (tab && tab.id != null) return api.tabs.update(tab.id, { url });
    const [active] = await api.tabs.query({ active: true, currentWindow: true });
    if (active) return api.tabs.update(active.id, { url });
    return api.tabs.create({ url }); // no tab exists at all: only fallback
  }
  api.browserAction.onClicked.addListener(tab =>
    openSettingsPanel(tab, "tabs/groups", "tabs.html"));

  api.alarms.create("oxide-auto-sleep", { periodInMinutes: 5 });
  api.alarms.onAlarm.addListener(async alarm => {
    if (alarm.name !== "oxide-auto-sleep") return;
    const { sleepSettings } = await api.storage.local.get("sleepSettings");
    const s = sleepSettings || {};
    const after = Number(s.afterMinutes);
    if (!Number.isFinite(after) || after < 1 || after > 1440) return;
    const cutoff = Date.now() - after * 60000;
    let torStoreId = null;
    try {
      const ids = api.contextualIdentities
        ? await api.contextualIdentities.query({}) : [];
      const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
      if (tor) torStoreId = tor.cookieStoreId;
    } catch { /* */ }
    const tabs = await api.tabs.query({}).catch(() => []);
    for (const tab of tabs) {
      if (tab.active || tab.discarded || tab.incognito) continue;
      if (torStoreId && tab.cookieStoreId === torStoreId) continue;
      if (/\.onion([/?#]|$)/i.test(tab.url || "")) continue;
      if (s.keepPinned !== false && tab.pinned) continue;
      if (s.keepAudible !== false && tab.audible) continue;
      if ((tab.lastAccessed || 0) > cutoff) continue;
      await api.tabs.discard(tab.id).catch(() => {});
    }
  });
}

  /* Cross-extension wiring: Settings Tab-groups panel toggles.
     Sleeping on = auto-sleep after 30 min (keeps the user's own
     afterMinutes if already set); off = no auto-sleep. Groups off =
     ungroup every grouped tab now (native groups cannot be disabled
     by an extension; this is the real effect available). */
  api?.runtime?.onMessageExternal.addListener(async (msg, sender) => {
    if (sender?.id !== "settings@oxide.orin") return;
    if (msg?.type !== "oxide-apply" || msg.scope !== "tabs") return;
    const v = msg.values || {};
    // Sleep timing is set in Settings > Performance and synced
    // here by native Oxide; this part never sets its own clock.
    if (v.groups === false && api.tabs.ungroup) {
      const tabs = await api.tabs.query({}).catch(() => []);
      const grouped = tabs.filter(t => t.groupId != null && t.groupId !== -1)
        .map(t => t.id);
      if (grouped.length) await api.tabs.ungroup(grouped).catch(() => {});
    }
    return true;
  });
