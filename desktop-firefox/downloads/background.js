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
    openSettingsPanel(tab, "downloads/list", "downloads.html"));
}

// Settings/native -> Downloads Privacy & speed choices. Native
// chrome enforces Tor-tab blocking, JPEG EXIF strip and the
// VirusTotal hash lookup (only native code can see the Tor tab /
// the finished file); this slice stores the same choices so its
// page and Retry agree, and enforces what an extension can: a
// download whose URL is a .onion address is cancelled when Tor
// download blocking is on. The VirusTotal API key itself is never
// accepted or stored here -- only whether one is set natively.
const DL_PREF_DEFAULTS = { askWhere: false, torFailClosed: true,
  segments: 6, stripExif: false, virusTotal: false, hasVtKey: false };
async function dlPrefs() {
  const r = await browser.storage.local.get(
    ["oxideDownloadsPrefs", "oxideAskWhere"]);
  return { ...DL_PREF_DEFAULTS, ...(r.oxideDownloadsPrefs || {}),
    ...(typeof r.oxideAskWhere === "boolean"
      ? { askWhere: r.oxideAskWhere } : {}) };
}
async function applyDownloadValues(values) {
  if (!values || typeof values !== "object") return dlPrefs();
  const cur = await dlPrefs();
  const next = { ...cur };
  const bool = (keys, key) => {
    for (const k of keys)
      if (typeof values[k] === "boolean") next[key] = values[k];
  };
  bool(["askWhere"], "askWhere");
  bool(["torFailClosed", "blockTorDownloads", "torDownloadsBlocked"],
    "torFailClosed");
  bool(["stripExif", "removePhotoLocation", "exifStrip"], "stripExif");
  bool(["virusTotal", "virusTotalCheck"], "virusTotal");
  bool(["hasVtKey", "vtKeySet"], "hasVtKey");
  const seg = parseInt(values.segments ?? values.parts ??
    values.connections, 10);
  if (seg >= 1 && seg <= 32) next.segments = seg;
  // Deliberately ignored: vtKey / virusTotalKey (secret, native only).
  await browser.storage.local.set({ oxideDownloadsPrefs: next,
    oxideAskWhere: next.askWhere });
  return next;
}
if (typeof browser !== "undefined" && browser.runtime?.onMessageExternal) {
  browser.runtime.onMessageExternal.addListener(async (msg, sender) => {
    if (sender?.id !== "settings@oxide.orin") return;
    if (msg?.type !== "oxide-apply" || msg.scope !== "downloads") return;
    return applyDownloadValues(msg.values);
  });
}
if (typeof browser !== "undefined" && browser.runtime?.onMessage) {
  browser.runtime.onMessage.addListener((msg) => {
    if (msg?.type === "oxide-downloads-prefs") return dlPrefs();
    if (msg?.type === "oxide-downloads-apply")
      return applyDownloadValues(msg.values);
  });
}
if (typeof browser !== "undefined" && browser.downloads?.onCreated) {
  browser.downloads.onCreated.addListener(async (item) => {
    try {
      const host = new URL(item.url || "").hostname;
      if (!/\.onion$/i.test(host)) return;
      const prefs = await dlPrefs();
      if (prefs.torFailClosed)
        await browser.downloads.cancel(item.id);
    } catch { /* not a URL we can judge; native guard decides */ }
  });
}
if (typeof module !== "undefined" && module.exports)
  module.exports = { DL_PREF_DEFAULTS, applyDownloadValues, dlPrefs };
