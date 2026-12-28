"use strict";
/* Oxide Profiles background: optional auto-open of assigned sites in their
   container. Off by default; never touches Private windows. */

let assignments = {};
let autoOpen = false;
const reopening = new Set();

async function loadState() {
  const r = await browser.storage.local.get(["siteContainers", "autoOpenAssigned"]);
  assignments = r.siteContainers || {};
  autoOpen = !!r.autoOpenAssigned;
}
loadState();
browser.storage.onChanged.addListener((changes) => {
  if (changes.siteContainers) assignments = changes.siteContainers.newValue || {};
  if (changes.autoOpenAssigned) autoOpen = !!changes.autoOpenAssigned.newValue;
});

const PUBLIC_SUFFIXES = new Set(["com","net","org","io","co","uk",
  "co.uk","org.uk","ac.uk","gov.uk","com.au","net.au","org.au","co.nz",
  "com.br","com.cn","com.tw","com.hk","com.sg","co.jp","co.kr","co.in",
  "github.io","gitlab.io","pages.dev","workers.dev","vercel.app",
  "netlify.app","herokuapp.com","appspot.com","firebaseapp.com",
  "web.app","blogspot.com","wordpress.com"]);
browser.tabs.onUpdated.addListener(async (tabId, change, tab) => {
  if (!autoOpen || !change.url || tab.incognito || reopening.has(tabId)) return;
  let host;
  try {
    const u = new URL(change.url);
    if (!/^https?:$/.test(u.protocol)) return;
    host = u.hostname.replace(/^www\./, "");
  } catch { return; }
  if (host.endsWith(".onion")) return;
  // Never move a tab out of the Tor container (that would reload
  // it over the normal connection), and never into it implicitly.
  let torStoreId = null;
  try {
    const ids = await browser.contextualIdentities.query({});
    const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
    if (tor) torStoreId = tor.cookieStoreId;
  } catch { /* */ }
  if (torStoreId && tab.cookieStoreId === torStoreId) return;
  const labels = host.split(".");
  const last2 = labels.slice(-2).join(".");
  const parent = PUBLIC_SUFFIXES.has(last2) && labels.length >= 3
    ? labels.slice(-3).join(".") : last2;
  const cookieStoreId = assignments[host] ||
    (!PUBLIC_SUFFIXES.has(parent) ? assignments[parent] : null);
  if (!cookieStoreId || tab.cookieStoreId === cookieStoreId ||
      cookieStoreId === torStoreId) return;
  try {
    await browser.contextualIdentities.get(cookieStoreId);
  } catch { return; } // assigned container is gone
  reopening.add(tabId);
  try {
    const clean = new URL(change.url);
    clean.username = ""; clean.password = "";
    await browser.tabs.create({ url: clean.href, cookieStoreId,
      windowId: tab.windowId, index: tab.index, active: tab.active });
    await browser.tabs.remove(tabId);
  } catch { /* container was deleted; leave the tab where it is */ }
  finally { reopening.delete(tabId); }
});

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
browser.browserAction.onClicked.addListener(tab =>
  openSettingsPanel(tab, "tabs/profiles", "profiles.html"));
