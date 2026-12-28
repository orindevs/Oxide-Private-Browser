"use strict";
/* Oxide Tools page. Every list here is real browser state (tabs, downloads,
   installed extensions, detected media, stored scripts) or an honest
   empty state. No sample data. */
const $ = s => document.querySelector(s);
const main = $("#main");
const hasBrowser = typeof browser !== "undefined" && browser.tabs;
const esc = s => String(s ?? "").replace(/[&<>"']/g, c =>
  ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

const ICON = {
  shield: '<svg viewBox="0 0 24 24"><path d="M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z"/><path d="m9 12 2 2 4-4"/></svg>',
  lock: '<svg viewBox="0 0 24 24"><rect x="3" y="11" width="18" height="11" rx="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/></svg>',
  globe: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="10"/><path d="M12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20"/><path d="M2 12h20"/></svg>',
  languages: '<svg viewBox="0 0 24 24"><path d="m5 8 6 6"/><path d="m4 14 6-6 2-3"/><path d="M2 5h12"/><path d="M7 2h1"/><path d="m22 22-5-10-5 10"/><path d="M14 18h6"/></svg>',
  play: '<svg viewBox="0 0 24 24"><rect x="2" y="4" width="20" height="16" rx="2"/><path d="m10 9 5 3-5 3z"/></svg>',
  music: '<svg viewBox="0 0 24 24"><path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/></svg>',
  radio: '<svg viewBox="0 0 24 24"><path d="M4.9 19.1a10 10 0 0 1 0-14.2"/><path d="M7.8 16.2a6 6 0 0 1 0-8.4"/><circle cx="12" cy="12" r="2"/><path d="M16.2 7.8a6 6 0 0 1 0 8.4"/><path d="M19.1 4.9a10 10 0 0 1 0 14.2"/></svg>',
  download: '<svg viewBox="0 0 24 24"><path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m7 10 5 5 5-5"/><path d="M12 15V3"/></svg>',
  plus: '<svg viewBox="0 0 24 24"><path d="M5 12h14"/><path d="M12 5v14"/></svg>',
  trash: '<svg viewBox="0 0 24 24"><path d="M3 6h18"/><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"/><path d="M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"/></svg>',
  file: '<svg viewBox="0 0 24 24"><path d="M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7z"/><path d="M14 2v4a2 2 0 0 0 2 2h4"/></svg>',
  folder: '<svg viewBox="0 0 24 24"><path d="M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2z"/></svg>',
  search: '<svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/></svg>',
  printer: '<svg viewBox="0 0 24 24"><path d="M6 18H4a2 2 0 0 1-2-2v-5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2h-2"/><path d="M6 9V3h12v6"/><rect x="6" y="14" width="12" height="8" rx="1"/></svg>',
  camera: '<svg viewBox="0 0 24 24"><path d="M14.5 4h-5L7 7H4a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V9a2 2 0 0 0-2-2h-3l-2.5-3z"/><circle cx="12" cy="13" r="3"/></svg>',
  share: '<svg viewBox="0 0 24 24"><circle cx="18" cy="5" r="3"/><circle cx="6" cy="12" r="3"/><circle cx="18" cy="19" r="3"/><path d="m8.59 13.51 6.83 3.98"/><path d="m15.41 6.51-6.82 3.98"/></svg>',
  copy: '<svg viewBox="0 0 24 24"><rect x="9" y="9" width="13" height="13" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>',
  zoomIn: '<svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/><path d="M11 8v6"/><path d="M8 11h6"/></svg>',
  code: '<svg viewBox="0 0 24 24"><path d="m16 18 6-6-6-6"/><path d="m8 6-6 6 6 6"/></svg>',
  puzzle: '<svg viewBox="0 0 24 24"><path d="M14 7V4a2 2 0 0 0-4 0v3H7a2 2 0 0 0-2 2v3H2v2a2 2 0 0 0 2 2h1v3a2 2 0 0 0 2 2h3v3a2 2 0 0 0 4 0v-3h3a2 2 0 0 0 2-2v-3h3a2 2 0 0 0 2-2v-2h-3V9a2 2 0 0 0-2-2z" transform="scale(.92) translate(1 1)"/></svg>',
  check: '<svg viewBox="0 0 24 24"><path d="M20 6 9 17l-5-5"/></svg>',
  x: '<svg viewBox="0 0 24 24"><path d="M18 6 6 18"/><path d="m6 6 12 12"/></svg>',
  refresh: '<svg viewBox="0 0 24 24"><path d="M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8"/><path d="M21 3v5h-5"/><path d="M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16"/><path d="M8 16H3v5"/></svg>',
  list: '<svg viewBox="0 0 24 24"><path d="M8 6h13"/><path d="M8 12h13"/><path d="M8 18h13"/><path d="M3 6h.01"/><path d="M3 12h.01"/><path d="M3 18h.01"/></svg>',
  external: '<svg viewBox="0 0 24 24"><path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/></svg>',
};

let toastTimer;
function toast(msg, err) {
  /* Toast is the visible surface; live region only, no duplicate banner. */
  window.OxideState?.announce(msg);
  const t = $("#toast");
  t.textContent = msg; t.className = "toast" + (err ? " err" : ""); t.hidden = false;
  clearTimeout(toastTimer); toastTimer = setTimeout(() => { t.hidden = true; }, 4200);
}
async function storeGet(defaults) {
  if (!hasBrowser) return defaults;
  return browser.storage.local.get(defaults);
}
async function storeSet(obj) { if (hasBrowser) await browser.storage.local.set(obj); }

let torStoreCache = undefined;
async function isTorTab(tab) {
  if (!tab) return false;
  try {
    if (new URL(tab.url || "").hostname.toLowerCase().endsWith(".onion"))
      return true;
  } catch { /* */ }
  if (!tab.cookieStoreId || !browser.contextualIdentities) return false;
  if (torStoreCache === undefined) {
    try {
      const ids = await browser.contextualIdentities.query({});
      const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
      torStoreCache = tor ? tor.cookieStoreId : null;
    } catch { torStoreCache = null; }
  }
  return !!torStoreCache && tab.cookieStoreId === torStoreCache;
}
const safeFileName = (name) => String(name || "media")
  .replace(/[\\/:*?"<>|\u0000-\u001f]/g, "_")
  .replace(/^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)/i, "_$1$2")
  .replace(/^\.+/, "").slice(0, 180) || "media";
/* The page the user was last looking at (never this Tools page itself). */
async function targetTab() {
  if (!hasBrowser) return null;
  const tabs = await browser.tabs.query({ currentWindow: true });
  const web = tabs.filter(t => /^https?:/.test(t.url || ""));
  web.sort((a, b) => (b.lastAccessed || 0) - (a.lastAccessed || 0));
  return web[0] || null;
}
function targetCard(tab, verb) {
  if (!tab) return `<div class="target"><div class="icon-tile off">${ICON.globe}</div>
    <div class="grow"><div class="t">No web page open</div>
    <div class="d">Open a page in another tab, then come back here to ${verb} it.</div></div></div>`;
  let host = tab.url; try { host = new URL(tab.url).host; } catch (e) {}
  return `<div class="target"><div class="icon-tile">${tab.incognito ? ICON.lock : ICON.globe}</div>
    <div class="grow" style="min-width:0"><div class="t">${esc(tab.title || host)}</div>
    <div class="d">${esc(tab.url)}</div></div>
    ${tab.incognito ? '<span class="pill grey">Private</span>' : ""}</div>`;
}
const fmtBytes = n => !n ? "" : n < 1024 ? n + " B" :
  n < 1048576 ? (n / 1024).toFixed(0) + " KB" : (n / 1048576).toFixed(1) + " MB";
const fmtWhen = ts => new Date(ts).toLocaleString(undefined,
  { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });

/* ================= Translate ================= */
const LANGS = [["en","English"],["ar","Arabic"],["ur","Urdu"],["hi","Hindi"],["es","Spanish"],
  ["fr","French"],["de","German"],["pt","Portuguese"],["it","Italian"],["nl","Dutch"],
  ["ru","Russian"],["tr","Turkish"],["fa","Persian"],["bn","Bengali"],["ja","Japanese"],
  ["ko","Korean"],["zh","Chinese (Simplified)"]];
async function viewTranslate() {
  const s = await storeGet({ translateEngine: "google", googleTranslateOptIn: true,
    translateTarget: "en", pendingSelection: null, oxideToolsPrefs: {} });
  const pendingText = typeof s.pendingSelection === "string"
    ? s.pendingSelection
    : (s.pendingSelection && Date.now() - s.pendingSelection.at < 10 * 60000
        ? s.pendingSelection.text : "");
  if (s.oxideToolsPrefs.translate === false) {
    main.innerHTML = `<h1>Translate</h1><section class="card">
      <p class="note">Translate is turned off in Settings &rarr; Extensions &rarr; Tools.
      Turn it on there to use on-device or Google translation.</p></section>`;
    return;
  }
  const tab = await targetTab();
  // Tor-container and .onion tabs are private for translation too:
  // Google would receive a Tor-visited URL/text over the clearnet.
  const privateTab = !!(tab && (tab.incognito || await isTorTab(tab)));
  main.innerHTML = `
  <h1>Translate</h1>
  <p class="sub">Google Translate is <b>on by default in normal windows</b> and runs
  only when you tap Translate. Offline Bergamot never sends the page anywhere.
  Neither engine runs in Private or Tor windows.</p>

  <section class="card">
    <div class="card-head"><div><h2>Translation engine</h2>
    <p>Your choice is stored on this device only.</p></div>
    <span class="pill ${s.translateEngine === "bergamot" ? "green" : ""}">${s.translateEngine === "bergamot" ? "Offline" : "Google"}</span></div>
    <div class="grid2">
      <button type="button" class="engine ${s.translateEngine === "bergamot" ? "on" : ""}" id="eng-bergamot">
        <span class="icon-tile">${ICON.shield}</span>
        <span><h3>On-device (Bergamot) <span class="tag">RECOMMENDED</span></h3>
        <p>Built-in offline translation. The page never leaves this device.
        Language packs download once, then work offline. Not offered in Private or Tor windows.</p></span>
      </button>
      <button type="button" class="engine ${s.translateEngine === "google" ? "on" : ""}" id="eng-google">
        <span class="icon-tile">${ICON.globe}</span>
        <span><h3>Google Translate <span class="tag warn">SENDS PAGE TO GOOGLE</span></h3>
        <p>More languages, but the page address goes to Google when you tap Translate.
        On by default in normal windows; never used in Private or Tor windows.</p></span>
      </button>
    </div>
    <div class="row" style="margin-top:8px">
      <div class="grow"><div class="t">Allow Google Translate</div>
      <div class="d wrap">Only when you tap Translate yourself. Turning this off
      switches Oxide back to on-device translation immediately.</div></div>
      <label class="toggle"><input type="checkbox" id="google-optin" ${s.googleTranslateOptIn ? "checked" : ""}><i></i></label>
    </div>
  </section>

  <section class="card">
    <div class="card-head"><div><h2>Translate this page</h2>
    <p>The web page you were last looking at.</p></div></div>
    ${targetCard(tab, "translate")}
    <div class="btn-row" style="margin-top:16px">
      <div class="field"><label for="lang">Translate to</label>
        <select id="lang">${LANGS.map(([c, n]) =>
          `<option value="${c}" ${c === s.translateTarget ? "selected" : ""}>${n}</option>`).join("")}</select></div>
      <button type="button" class="btn primary" id="do-translate" style="align-self:flex-end"
        ${tab ? "" : "disabled"}>${ICON.languages} Translate page</button>
    </div>
    <p class="note">${ICON.lock}${privateTab
      ? "This is a Private window, so translation is off here — the page is never sent anywhere from here."
      : "Google is used only when you tap Translate. On-device translation opens the built-in translator for this page."}</p>
  </section>

  <section class="card">
    <div class="card-head"><div><h2>Translate text</h2>
    <p>Paste text, or select text on a page and right-click &rarr; Translate selection.</p></div></div>
    <textarea id="sel-text" rows="3" style="min-height:84px" placeholder="Text to translate">${esc(pendingText || "")}</textarea>
    <div class="btn-row" style="margin-top:12px">
      <button type="button" class="btn" id="do-text">${ICON.languages} Translate text</button>
      <span class="note" style="margin:0">Uses the engine chosen above.</span>
    </div>
  </section>`;

  const rerender = async patch => { await storeSet(patch); viewTranslate(); };
  $("#eng-bergamot").onclick = () => rerender({ translateEngine: "bergamot" });
  $("#eng-google").onclick = () => {
    if (!s.googleTranslateOptIn) return toast("Turn on “Allow Google Translate” first — it sends the page to Google.", true);
    rerender({ translateEngine: "google" });
  };
  $("#google-optin").onchange = e => rerender(e.target.checked
    ? { googleTranslateOptIn: true }
    : { googleTranslateOptIn: false, translateEngine: "bergamot" });
  $("#lang").onchange = e => storeSet({ translateTarget: e.target.value });

  async function translate(kind) {
    const lang = $("#lang").value;
    await storeSet({ translateTarget: lang, pendingSelection: "" });
    if (privateTab)
      return toast("Translation is off in Private and Tor windows.", true);
    const useGoogle = s.translateEngine === "google" && s.googleTranslateOptIn;
    if (useGoogle && window.OxideState?.isOffline())
      return toast("You appear to be offline, so Google Translate was not opened. On-device translation still works.", true);
    if (!hasBrowser) return toast("Translation runs inside Oxide Browser.", true);
    if (useGoogle) {
      const url = kind === "page"
        ? `https://translate.google.com/translate?sl=auto&tl=${lang}&u=${encodeURIComponent(tab.url)}`
        : `https://translate.google.com/?sl=auto&tl=${lang}&text=${encodeURIComponent($("#sel-text").value)}&op=translate`;
      const me = await browser.tabs.getCurrent();
      if (me) await browser.tabs.update(me.id, { url });
      return;
    }
    // Bergamot: Firefox's built-in translator UI (about:translations).
    // Extensions cannot invoke page translation directly; this opens the
    // real built-in surface, prefilled for text when we have it.
    const text = kind === "text" ? $("#sel-text").value.trim() : "";
    if (kind === "text" && !text) return toast("Paste some text first.", true);
    try {
      const me = await browser.tabs.getCurrent();
      if (me) await browser.tabs.update(me.id, { url: "about:translations" });
      if (text) {
        await navigator.clipboard.writeText(text).catch(() => {});
        toast("Built-in translator opened — your text is copied, paste it there.");
      } else {
        toast("Built-in translator opened. For a whole page, use the translate icon in the address bar on that tab.");
      }
    } catch (e) {
      toast("Could not open the built-in translator in this build.", true);
    }
  }
  $("#do-translate").onclick = () => tab && translate("page");
  $("#do-text").onclick = () => translate("text");
}

/* ================= Media ================= */
async function viewMedia() {
  const s = await storeGet({ detectedMedia: [], mediaQueue: [] });
  if (hasBrowser) browser.runtime.sendMessage({ type: "clearMediaBadge" }).catch(() => {});
  const kindIcon = k => k === "audio" ? ICON.music : k === "stream" ? ICON.radio : ICON.play;
  const kindLabel = k => k === "audio" ? "Audio" : k === "stream" ? "Stream" : "Video";
  const item = (m, queued) => `
    <div class="row">
      <div class="icon-tile">${kindIcon(m.kind)}</div>
      <div class="grow"><div class="t">${esc(m.fileName)}</div>
      <div class="d">${kindLabel(m.kind)}${m.contentType ? " · " + esc(m.contentType) : ""} · ${esc(m.host)} · ${fmtWhen(m.detectedAt)}</div>
      <div class="d">From: ${esc(m.pageTitle)}</div></div>
      ${m.kind === "stream"
        ? '<span class="pill grey">Stream — not downloadable</span>'
        : `<button type="button" class="btn small" data-act="download" data-id="${m.id}">${ICON.download} Download</button>
           ${queued ? "" : `<button type="button" class="btn small" data-act="queue" data-id="${m.id}">${ICON.plus} Queue</button>`}`}
      <button type="button" class="btn small danger" data-act="${queued ? "unqueue" : "remove"}" data-id="${m.id}" aria-label="Remove">${ICON.trash}</button>
    </div>`;
  main.innerHTML = `
  <h1>Media</h1>
  <p class="sub">Video and audio files Oxide spots while you browse, ready to save.
  Detection happens <b>on this device</b> — nothing is uploaded or tracked.</p>

  <section class="card">
    <div class="card-head"><div><h2>Detected on pages you visited</h2>
    <p>Direct media files only. Private windows are never scanned.</p></div>
    ${s.detectedMedia.length ? `<button type="button" class="btn small" id="clear-detected">${ICON.trash} Clear list</button>` : ""}</div>
    ${s.detectedMedia.length ? s.detectedMedia.map(m => item(m, false)).join("") : `
    <div class="empty"><div class="icon-tile">${ICON.play}</div>
      <h3>No media detected yet</h3>
      <p>Play a video or audio file on a web page and it will appear here if the
      site serves it as a direct file you can save.</p></div>`}
    <p class="note">${ICON.shield}Streams (HLS/DASH) are labelled, not downloaded, and
    DRM or streaming services such as YouTube and Netflix are never extracted.</p>
  </section>

  <section class="card">
    <div class="card-head"><div><h2>Download queue</h2>
    <p>Queued files download one after another with Oxide's download manager.</p></div>
    ${s.mediaQueue.length ? `<button type="button" class="btn small primary" id="run-queue">${ICON.download} Download all (${s.mediaQueue.length})</button>` : ""}</div>
    ${s.mediaQueue.length ? s.mediaQueue.map(m => item(m, true)).join("") : `
    <div class="empty"><div class="icon-tile">${ICON.list}</div>
      <h3>Queue is empty</h3>
      <p>Add detected media to the queue to save several files in one go.</p></div>`}
  </section>`;

  const find = id => [...s.detectedMedia, ...s.mediaQueue].find(m => m.id === id);
  async function downloadOne(m) {
    if (!hasBrowser) return toast("Downloads run inside Oxide Browser.", true);
    await browser.downloads.download({ url: m.url, filename: safeFileName(m.fileName), saveAs: false });
    toast("Downloading " + m.fileName);
  }
  main.querySelectorAll("[data-act]").forEach(b => b.onclick = async () => {
    const m = find(b.dataset.id); if (!m) return;
    if (b.dataset.act === "download") return downloadOne(m).catch(e => toast("Download failed: " + e.message, true));
    if (b.dataset.act === "queue") {
      if (!s.mediaQueue.some(q => q.url === m.url)) s.mediaQueue.push(m);
      await storeSet({ mediaQueue: s.mediaQueue }); toast("Added to queue.");
    }
    if (b.dataset.act === "remove") await storeSet({ detectedMedia: s.detectedMedia.filter(x => x.id !== m.id) });
    if (b.dataset.act === "unqueue") await storeSet({ mediaQueue: s.mediaQueue.filter(x => x.id !== m.id) });
    viewMedia(); refreshMediaCount();
  });
  if (hasBrowser && browser.storage.onChanged && !viewMedia._listening) {
    viewMedia._listening = true;
    browser.storage.onChanged.addListener((changes, area) => {
      if (area === "local" && changes.detectedMedia && location.hash === "#media") viewMedia();
    });
  }
  const clear = $("#clear-detected");
  if (clear) clear.onclick = async () => { await storeSet({ detectedMedia: [] }); viewMedia(); refreshMediaCount(); };
  const run = $("#run-queue");
  if (run) run.onclick = async () => {
    for (const m of s.mediaQueue) {
      try { await browser.downloads.download({ url: m.url, filename: safeFileName(m.fileName) }); }
      catch (e) { toast("Could not download " + m.fileName, true); }
    }
    await storeSet({ mediaQueue: [] }); toast("Queue sent to Downloads."); viewMedia();
  };
}

/* ================= PDF ================= */
async function viewPdf() {
  const tab = await targetTab();
  let pdfs = [];
  if (hasBrowser && browser.downloads) {
    const all = await browser.downloads.search({ orderBy: ["-startTime"], limit: 100 }).catch(() => []);
    pdfs = all.filter(d => /\.pdf($|\?)/i.test(d.filename || "") || d.mime === "application/pdf");
  }
  const name = d => (d.filename || "").split(/[\\/]/).pop() || "Document.pdf";
  main.innerHTML = `
  <h1>PDF</h1>
  <p class="sub">Open PDFs in Oxide's built-in viewer, save pages as PDF, and find
  PDFs you have downloaded. Files stay <b>on this device</b>.</p>

  <section class="card">
    <div class="card-head"><div><h2>Open a PDF</h2>
    <p>Opens in the built-in viewer with search, zoom and print.</p></div></div>
    <div class="btn-row">
      <label class="btn primary" for="pdf-file">${ICON.folder} Choose PDF file</label>
      <input type="file" id="pdf-file" accept="application/pdf,.pdf" hidden>
      <button type="button" class="btn" id="save-page-pdf" ${tab ? "" : "disabled"}>${ICON.printer} Save current page as PDF</button>
    </div>
    <p class="note">${ICON.file}${tab
      ? `“Save current page as PDF” opens the print dialog for <b>${esc(tab.title || tab.url)}</b> — choose “Save to PDF” there.`
      : "Open a web page in another tab to save it as a PDF."}</p>
  </section>

  <section class="card">
    <div class="card-head"><div><h2>Downloaded PDFs</h2>
    <p>From Oxide's download history on this device.</p></div>
    <span class="pill grey">${pdfs.length}</span></div>
    ${pdfs.length ? pdfs.map(d => `
      <div class="row"><div class="icon-tile">${ICON.file}</div>
        <div class="grow"><div class="t">${esc(name(d))}</div>
        <div class="d">${fmtBytes(d.fileSize || d.totalBytes)}${d.fileSize ? " · " : ""}${d.startTime ? fmtWhen(Date.parse(d.startTime)) : ""}${d.exists === false ? " · file moved or deleted" : ""}</div></div>
        <button type="button" class="btn small" data-open="${d.id}" ${d.exists === false ? "disabled" : ""}>Open</button>
        <button type="button" class="btn small" data-show="${d.id}" ${d.exists === false ? "disabled" : ""}>${ICON.folder} Show in folder</button>
      </div>`).join("") : `
    <div class="empty"><div class="icon-tile">${ICON.file}</div>
      <h3>No downloaded PDFs yet</h3>
      <p>PDFs you download in Oxide will be listed here so you can reopen them quickly.</p></div>`}
    <p class="note">${ICON.shield}Merging, splitting and editing PDFs are not built in yet —
    Oxide will not pretend otherwise. Use the viewer to read, search, zoom and print.</p>
  </section>`;

  $("#pdf-file").onchange = e => {
    const f = e.target.files[0]; if (!f) return;
    const url = URL.createObjectURL(f);
    location.href = url; // same tab/window always
    toast("Opening " + f.name);
  };
  $("#save-page-pdf").onclick = async () => {
    if (!tab || !hasBrowser) return;
    await browser.tabs.update(tab.id, { active: true });
    try { await browser.tabs.print(); }
    catch (e) { toast("Print dialog could not be opened for that page.", true); }
  };
  main.querySelectorAll("[data-open]").forEach(b => b.onclick = () =>
    browser.downloads.open(Number(b.dataset.open)).catch(() => toast("Could not open that file.", true)));
  main.querySelectorAll("[data-show]").forEach(b => b.onclick = () =>
    browser.downloads.show(Number(b.dataset.show)).catch(() => toast("Could not show that file.", true)));
}

/* ================= Extensions ================= */
async function viewExtensions() {
  let exts = [];
  if (hasBrowser && browser.management)
    exts = await browser.management.getAll().catch(() => []);
  const selfId = hasBrowser ? browser.runtime.id : "";
  const shown = exts.filter(e => e.type === "extension" || e.type === "theme")
    .sort((a, b) => (b.enabled - a.enabled) || a.name.localeCompare(b.name));
  const iconFor = e => {
    const icons = (e.icons || []).slice().sort((a, b) => b.size - a.size)
      .filter(i => /^(moz-extension:|data:image\/|chrome:|resource:)/i
        .test(i.url || ""));
    return icons.length ? `<img src="${esc(icons[0].url)}" alt="">` : ICON.puzzle;
  };
  const isOxideSlice = e => /@oxide\.orin$/.test(e.id || "");
  main.innerHTML = `
  <h1>Extensions</h1>
  <p class="sub">Everything installed in Oxide, including Oxide's own tools.
  Turn extensions off here without uninstalling them.</p>
  <section class="card">
    <div class="card-head"><div><h2>Installed</h2>
    <p>${shown.filter(e => e.enabled).length} on · ${shown.filter(e => !e.enabled).length} off</p></div>
    <span class="pill grey">${shown.length}</span></div>
    ${shown.length ? shown.map(e => `
      <div class="row">
        <div class="icon-tile ${e.enabled ? "" : "off"}">${iconFor(e)}</div>
        <div class="grow"><div class="t">${esc(e.name)}${e.id === selfId ? ' <span class="tag">THIS PAGE</span>' : ""}</div>
        <div class="d">${esc(e.description || (e.type === "theme" ? "Theme" : "Extension"))}</div>
        <div class="d mono">${esc(e.id)} · v${esc(e.version)}${e.mayDisable === false ? " · cannot be turned off" : ""}</div></div>
        <label class="toggle"><input type="checkbox" data-toggle="${esc(e.id)}"
          ${e.enabled ? "checked" : ""} ${e.mayDisable === false || e.id === selfId || isOxideSlice(e) ? "disabled" : ""}><i></i></label>
        ${e.mayDisable === false || e.id === selfId || isOxideSlice(e) ? "" :
          `<button type="button" class="btn small danger" data-uninstall="${esc(e.id)}" data-name="${esc(e.name)}">${ICON.trash} Remove</button>`}
      </div>`).join("") : `
    <div class="empty"><div class="icon-tile">${ICON.puzzle}</div>
      <h3>No extensions found</h3>
      <p>Oxide could not read the installed extension list in this build.</p></div>`}
    <p class="note">${ICON.shield}Oxide never installs extensions silently. Review what
    each one can access before turning it on.</p>
  </section>`;

  main.querySelectorAll("[data-toggle]").forEach(t => t.onchange = async () => {
    try { await browser.management.setEnabled(t.dataset.toggle, t.checked); toast(t.checked ? "Extension turned on." : "Extension turned off."); }
    catch (e) { toast("That extension cannot be changed here.", true); }
    viewExtensions();
  });
  main.querySelectorAll("[data-uninstall]").forEach(b => b.onclick = async () => {
    if (!confirm(`Remove “${b.dataset.name}”? This uninstalls it from Oxide.`)) return;
    try { await browser.management.uninstall(b.dataset.uninstall, { showConfirmDialog: false }); toast("Removed."); }
    catch (e) { toast("Could not remove that extension.", true); }
    viewExtensions();
  });
}

/* ================= Userscripts ================= */
async function viewUserscripts(editId) {
  const s = await storeGet({ userscripts: [] });
  const editing = s.userscripts.find(x => x.id === editId) || null;
  main.innerHTML = `
  <h1>Userscripts</h1>
  <p class="sub">Your own small scripts, run on pages you choose. Stored
  <b>on this device only</b>, never in Private windows.</p>

  <section class="card">
    <div class="card-head"><div><h2>Your scripts</h2>
    <p>${s.userscripts.filter(x => x.enabled).length} on · ${s.userscripts.length} total</p></div></div>
    ${s.userscripts.length ? s.userscripts.map(x => `
      <div class="row"><div class="icon-tile ${x.enabled ? "" : "off"}">${ICON.code}</div>
        <div class="grow"><div class="t">${esc(x.name)}</div>
        <div class="d mono">Runs on ${esc(x.match)}</div></div>
        <button type="button" class="btn small" data-run="${x.id}">Run now</button>
        <button type="button" class="btn small" data-edit="${x.id}">Edit</button>
        <label class="toggle"><input type="checkbox" data-toggle="${x.id}" ${x.enabled ? "checked" : ""}><i></i></label>
        <button type="button" class="btn small danger" data-del="${x.id}" aria-label="Delete script">${ICON.trash}</button>
      </div>`).join("") : `
    <div class="empty"><div class="icon-tile">${ICON.code}</div>
      <h3>No userscripts yet</h3>
      <p>Write or paste a script below, choose which sites it runs on, and Oxide
      will run it when those pages finish loading.</p></div>`}
  </section>

  <section class="card">
    <div class="card-head"><div><h2>${editing ? "Edit script" : "New script"}</h2>
    <p>Only run scripts you wrote or fully trust — a script can see and change the pages it runs on.</p></div></div>
    <div class="grid2" style="margin-bottom:14px">
      <div class="field"><label for="us-name">Name</label>
        <input type="text" id="us-name" placeholder="e.g. Hide cookie banners" value="${esc(editing?.name || "")}"></div>
      <div class="field"><label for="us-match">Runs on (address pattern, * is a wildcard)</label>
        <input type="text" id="us-match" class="mono" placeholder="*://*.example.com/*" value="${esc(editing?.match || "")}"></div>
    </div>
    <div class="field"><label for="us-code">Script</label>
      <textarea id="us-code" spellcheck="false" placeholder="// Your JavaScript runs after the page loads.">${esc(editing?.code || "")}</textarea></div>
    <div class="btn-row" style="margin-top:14px">
      <button type="button" class="btn primary" id="us-save">${ICON.check} ${editing ? "Save changes" : "Save script"}</button>
      ${editing ? '<button type="button" class="btn" id="us-cancel">Cancel</button>' : ""}
    </div>
    <p class="note">${ICON.lock}Simple engine: plain JavaScript after page load. No
    Greasemonkey GM_* APIs, no @require downloads, and scripts are skipped in Private
    windows and on browser pages.</p>
  </section>`;

  $("#us-save").onclick = async () => {
    const name = $("#us-name").value.trim().slice(0, 120),
          match = $("#us-match").value.trim().slice(0, 500),
          code = $("#us-code").value;
    if (!name) return toast("Give the script a name.", true);
    if (!match) return toast("Say which sites it runs on — an empty pattern would run everywhere.", true);
    if ((match.match(/\*/g) || []).length > 8)
      return toast("That pattern has too many wildcards.", true);
    if (!code.trim()) return toast("The script is empty.", true);
    if (code.length > 512 * 1024) return toast("That script is too large.", true);
    if (!editing && s.userscripts.length >= 100)
      return toast("You have 100 scripts already — delete one first.", true);
    // No eval-based syntax pre-check: extension CSP forbids it.
    // A broken script simply does nothing when it runs.
    if (editing) Object.assign(editing, { name, match, code });
    else s.userscripts.push({ id: Date.now() + "-" + Math.random().toString(36).slice(2, 8),
      name, match, code, enabled: false });
    await storeSet({ userscripts: s.userscripts });
    toast(editing ? "Script saved." : "Script saved, off by default. Turn it on when you are ready."); viewUserscripts();
  };
  const cancel = $("#us-cancel"); if (cancel) cancel.onclick = () => viewUserscripts();
  main.querySelectorAll("[data-edit]").forEach(b => b.onclick = () => viewUserscripts(b.dataset.edit));
  main.querySelectorAll("[data-del]").forEach(b => b.onclick = async () => {
    await storeSet({ userscripts: s.userscripts.filter(x => x.id !== b.dataset.del) });
    toast("Script deleted."); viewUserscripts();
  });
  main.querySelectorAll("[data-toggle]").forEach(t => t.onchange = async () => {
    const x = s.userscripts.find(y => y.id === t.dataset.toggle);
    if (x) { x.enabled = t.checked; await storeSet({ userscripts: s.userscripts }); }
    viewUserscripts(editId);
  });
  main.querySelectorAll("[data-run]").forEach(b => b.onclick = async () => {
    if (!hasBrowser) return toast("Userscripts run inside Oxide Browser.", true);
    try {
      const where = await browser.runtime.sendMessage({ type: "runUserscriptNow", scriptId: b.dataset.run });
      toast("Ran on: " + where);
    } catch (e) { toast(e.message || "Could not run that script.", true); }
  });
}

/* ================= Command palette + page tools ================= */
async function viewPalette() {
  // Shell first: never a blank main pane while tab queries run.
  main.innerHTML = `<h1>Command palette</h1>
  <p class="sub">Jump to a tab or run a page tool. Press <b>Alt + Shift + K</b> anywhere in Oxide to open this.</p>
  <div class="empty"><p>Loading tabs and commands…</p></div>`;
  const tab = await targetTab();
  let tabs = [], zoom = 1;
  if (hasBrowser) {
    tabs = await browser.tabs.query({ currentWindow: true });
    if (tab) zoom = await browser.tabs.getZoom(tab.id).catch(() => 1);
  }
  const qrSvg = tab && typeof OxideQR !== "undefined"
    ? OxideQR.toSvg(tab.url) : null;
  main.innerHTML = `
  <h1>Command palette</h1>
  <p class="sub">Jump to a tab or run a page tool. Press <b>Alt + Shift + K</b> anywhere in Oxide to open this.</p>
  <div class="searchbar">${ICON.search}
    <input type="search" id="pal-q" placeholder="Search tabs and commands" autocomplete="off">
    <kbd>Esc</kbd></div>
  <div class="palette-grid">
    <section class="card" style="margin:0">
      <div id="pal-list"></div>
    </section>
    <div>
      <section class="card">
        <div class="card-head"><div><h2>Page tools</h2>
        <p>${tab ? esc(tab.title || tab.url) : "Open a web page to use these."}</p></div></div>
        <div class="find-row">
          <input type="text" id="find-q" placeholder="Find in page" ${tab ? "" : "disabled"}>
          <button type="button" class="btn" id="find-go" ${tab ? "" : "disabled"}>${ICON.search} Find</button>
        </div>
        <p class="note" id="find-result" style="margin-top:9px"></p>
        <div class="zoom-row">
          <button type="button" class="btn small" id="zoom-out" ${tab ? "" : "disabled"} aria-label="Zoom out">−</button>
          <span class="val" id="zoom-val">${Math.round(zoom * 100)}%</span>
          <button type="button" class="btn small" id="zoom-in" ${tab ? "" : "disabled"} aria-label="Zoom in">+</button>
          <button type="button" class="btn small" id="zoom-reset" ${tab ? "" : "disabled"}>Reset</button>
        </div>
        <div class="tool-grid" style="margin-top:14px">
          <button type="button" class="tool" id="tool-print" ${tab ? "" : "disabled"}>${ICON.printer}Print<small>Or save as PDF</small></button>
          <button type="button" class="tool" id="tool-shot" ${tab ? "" : "disabled"}>${ICON.camera}Screenshot<small>Visible part of the page</small></button>
          <button type="button" class="tool" id="tool-copy" ${tab ? "" : "disabled"}>${ICON.copy}Copy link<small>Page address</small></button>
          <button type="button" class="tool" id="tool-reader">${ICON.file}Reader<small>Clean reading view</small></button>
        </div>
      </section>
      <section class="card" style="margin:0">
        <div class="card-head"><div><h2>Share</h2>
        <p>QR code is made on this device — the link is never sent to a QR service.</p></div></div>
        ${tab ? `<div class="qr-box">
          <div class="qr">${qrSvg || `<span style="color:#686873;font-size:12px;text-align:center;padding:8px">Link too long for a local QR code</span>`}</div>
          <div style="min-width:0"><p>${esc(tab.url)}</p>
          <button type="button" class="btn small" id="share-copy">${ICON.share} Copy link to share</button></div>
        </div>` : `<div class="empty" style="padding:18px"><p>Open a web page and its QR code will appear here.</p></div>`}
      </section>
    </div>
  </div>`;

  const commands = [
    { label: "New tab", hint: "Ctrl + T", icon: ICON.plus, run: () => browser.tabs.create({}) },
    { label: "Translate this page", hint: "Tools", icon: ICON.languages, run: () => { location.hash = "translate"; } },
    { label: "Media queue", hint: "Tools", icon: ICON.play, run: () => { location.hash = "media"; } },
    { label: "PDF tools", hint: "Tools", icon: ICON.file, run: () => { location.hash = "pdf"; } },
    { label: "Extensions", hint: "Tools", icon: ICON.puzzle, run: () => { location.hash = "extensions"; } },
    { label: "Userscripts", hint: "Tools", icon: ICON.code, run: () => { location.hash = "userscripts"; } },
    ...(tab ? [
      { label: "Reload page", hint: tab.title || "", icon: ICON.refresh, run: () => browser.tabs.reload(tab.id) },
      { label: "Print page", hint: "Ctrl + P", icon: ICON.printer, run: () => printTab(tab) },
      { label: "Screenshot page", hint: "Save PNG", icon: ICON.camera, run: () => screenshotTab(tab) },
      { label: "Close page tab", hint: tab.title || "", icon: ICON.x, run: async () => { await browser.tabs.remove(tab.id); viewPalette(); } },
    ] : []),
  ];
  function renderList(q) {
    q = q.trim().toLowerCase();
    const tabRows = tabs.filter(t => !q || (t.title || "").toLowerCase().includes(q) ||
        (t.url || "").toLowerCase().includes(q));
    const cmdRows = commands.filter(c => !q || c.label.toLowerCase().includes(q));
    $("#pal-list").innerHTML = `
      ${tabRows.length ? `<p class="group-label">Open tabs</p>` + tabRows.map(t => `
        <button type="button" class="cmd" data-tab="${t.id}">
          ${t.favIconUrl ? `<img src="${esc(t.favIconUrl)}" alt="">` : ICON.globe}
          <span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(t.title || t.url)}</span>
          <span class="hint">${esc((() => { try { const u = new URL(t.url); return u.protocol === "moz-extension:" ? "Oxide page" : u.host; } catch (e) { return ""; } })())}</span>
        </button>`).join("") : ""}
      ${cmdRows.length ? `<p class="group-label">Commands</p>` + cmdRows.map((c, i) => `
        <button type="button" class="cmd" data-cmd="${commands.indexOf(c)}">${c.icon}
          <span>${esc(c.label)}</span><span class="hint">${esc(c.hint)}</span></button>`).join("") : ""}
      ${!tabRows.length && !cmdRows.length ? `<div class="empty"><h3>Nothing matches</h3><p>Try a different search.</p></div>` : ""}`;
    main.querySelectorAll("[data-tab]").forEach(b => b.onclick = () =>
      browser.tabs.update(Number(b.dataset.tab), { active: true }));
    main.querySelectorAll("[data-cmd]").forEach(b => b.onclick = () =>
      commands[Number(b.dataset.cmd)].run());
  }
  renderList("");
  const q = $("#pal-q"); q.focus();
  q.oninput = () => renderList(q.value);
  q.onkeydown = e => {
    if (e.key === "Enter") { const first = main.querySelector(".cmd"); if (first) first.click(); }
    if (e.key === "Escape") q.value = "", renderList("");
  };

  async function printTab(t) {
    await browser.tabs.update(t.id, { active: true });
    try { await browser.tabs.print(); } catch (e) { toast("Print dialog could not be opened.", true); }
  }
  async function screenshotTab(t) {
    if (t.incognito || await isTorTab(t))
      return toast("Screenshots are off in Private and Tor tabs.", true);
    const mine = await browser.tabs.getCurrent().catch(() => null);
    try {
      await browser.tabs.update(t.id, { active: true });
      await new Promise(r => setTimeout(r, 450));
      const dataUrl = await browser.tabs.captureVisibleTab(t.windowId, { format: "png" });
      await browser.downloads.download({ url: dataUrl,
        filename: "oxide-screenshot-" + new Date().toISOString().slice(0, 19).replace(/[:T]/g, "-") + ".png" });
      toast("Screenshot saved to Downloads.");
    } catch (e) { toast("Screenshot failed for that page.", true); }
    if (mine) browser.tabs.update(mine.id, { active: true });
  }
  const copyLink = async () => {
    try { await navigator.clipboard.writeText(tab.url); toast("Link copied."); }
    catch (e) { toast("Could not copy the link.", true); }
  };
  if (tab) {
    $("#tool-print").onclick = () => printTab(tab);
    $("#tool-shot").onclick = () => screenshotTab(tab);
    $("#tool-copy").onclick = copyLink;
    const sc = $("#share-copy"); if (sc) sc.onclick = copyLink;
    const setZoom = async z => {
      z = Math.min(3, Math.max(0.3, Math.round(z * 20) / 20));
      await browser.tabs.setZoom(tab.id, z);
      $("#zoom-val").textContent = Math.round(z * 100) + "%"; zoom = z;
    };
    $("#zoom-in").onclick = () => setZoom(zoom + 0.1);
    $("#zoom-out").onclick = () => setZoom(zoom - 0.1);
    $("#zoom-reset").onclick = () => setZoom(1);
    const doFind = async () => {
      const text = $("#find-q").value.trim();
      if (!text) return;
      try {
        const res = await browser.find.find(text, { tabId: tab.id });
        await browser.find.highlightResults({ tabId: tab.id });
        $("#find-result").textContent = res.count
          ? `${res.count} match${res.count === 1 ? "" : "es"} highlighted on the page. Switch to that tab to see them.`
          : "No matches on that page.";
      } catch (e) { $("#find-result").textContent = "Find is not available on that page."; }
    };
    $("#find-go").onclick = doFind;
    $("#find-q").onkeydown = e => { if (e.key === "Enter") doFind(); };
  }
  $("#tool-reader").onclick = async () => {
    if (!tab) return toast("Open a web page first.", true);
    try { await browser.tabs.toggleReaderMode(tab.id); browser.tabs.update(tab.id, { active: true }); }
    catch (e) { toast("Reader view is not available for that page.", true); }
  };
}

/* ================= Routing ================= */
const VIEWS = { translate: viewTranslate, media: viewMedia, pdf: viewPdf,
  extensions: viewExtensions, userscripts: () => viewUserscripts(), palette: viewPalette };
async function refreshMediaCount() {
  const s = await storeGet({ detectedMedia: [] });
  const el = $("#media-count");
  el.hidden = !s.detectedMedia.length;
  el.textContent = s.detectedMedia.length;
}
function route() {
  const view = (location.hash || "#translate").slice(1);
  const fn = VIEWS[view] || viewTranslate;
  document.querySelectorAll("#nav a").forEach(a =>
    a.classList.toggle("on", a.dataset.view === (VIEWS[view] ? view : "translate")));
  main.innerHTML = "";
  OxideState.busy(main, Promise.resolve(fn()).catch(e => {
    main.innerHTML = `<h1>Something went wrong</h1><p class="sub">${esc(e.message || e)}</p>`;
    window.OxideState?.announce("Something went wrong: " + (e.message || e), true);
  }), "Loading");
  if (window.OxideState?.isOffline())
    window.OxideState.announce("You appear to be offline.");
  refreshMediaCount();
}
window.addEventListener("hashchange", route);
route();
