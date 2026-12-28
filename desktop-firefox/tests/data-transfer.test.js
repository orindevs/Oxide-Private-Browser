"use strict";
/* Data & Transfer (.oxide): encrypted export/restore, preview,
   history/vault opt-in, snapshot/rollback, never Tor/secrets.
   Run: node tests/data-transfer.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
const Core = require(path.join(root, "sync/sync-core.js"));
require(path.join(root, "build/autoconfig/oxide-native.js"));
const OxideCore = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };

const vaultRecord = { v: 2,
  kdf: { name: "PBKDF2", hash: "SHA-256", iterations: 600000 },
  salt: "AAAAAAAAAAAAAAAAAAAAAA==",
  wrappedKey: { iv: "AAAAAAAAAAAAAAAA", ct: "AAAA" },
  verifier: { iv: "AAAAAAAAAAAAAAAA", ct: "AAAA" },
  data: { iv: "AAAAAAAAAAAAAAAA", ct: "AAAA" } };

(async () => {
  /* sync-core hygiene */
  const dirty = { v: 1, kind: "transfer", deviceName: "PC",
    exportedAt: "2026-12-26T00:00:00Z",
    bookmarks: [{ title: "A", url: "https://a.example/", folder: "F" }],
    history: [{ title: "H", url: "https://h.example/", lastVisitTime: 5 }],
    tabs: [{ title: "T", url: "https://t.example/", tor: true }],
    settings: { toggles: { bookmarks: true, evil: true } },
    torBridges: ["1.2.3.4:443 secret"], syncKeys: "nope",
    vaultRecord: { ...vaultRecord, items: [{ password: "plain" }] } };
  const clean = Core.sanitizePayload(dirty);
  check("Tor bridges/secrets/plaintext vault stripped",
    !JSON.stringify(clean).includes("1.2.3.4") &&
    !JSON.stringify(clean).includes("plain") && !clean.vaultRecord &&
    clean.tabs.length === 0 && !("evil" in clean.settings.toggles));
  check("clean encrypted vault record kept",
    !!Core.cleanVaultRecord(vaultRecord) &&
    Core.sanitizePayload({ ...dirty, vaultRecord }).vaultRecord.data.ct === "AAAA");
  const sel = Core.applySelection(
    { ...dirty, vaultRecord }, { bookmarks: true });
  check("history+vault opt-in default off in selection",
    sel.history.length === 0 && !sel.vaultRecord);
  const pv = Core.previewPayload({ ...dirty, vaultRecord },
    { bookmarkUrls: ["https://a.example/"] });
  check("preview counts/duplicates/never-included",
    pv.bookmarks === 1 && pv.duplicateBookmarks === 1 && pv.vault &&
    pv.neverIncluded.some((x) => x.includes("Tor bridges")));
  const text = await Core.exportEncrypted(
    Core.sanitizePayload({ ...dirty, vaultRecord }), "passphrase-1");
  check(".oxide envelope marked + PBKDF2 600k AES-GCM",
    JSON.parse(text).oxideTransfer === 1 &&
    JSON.parse(text).kdf.iterations === 600000);
  check("roundtrip + wrong passphrase refused",
    (await Core.importEncrypted(text, "passphrase-1")).bookmarks.length === 1 &&
    await Core.importEncrypted(text, "wrong-pass-1")
      .then(() => false, () => true));

  /* background transfer flow with mocked WebExtension APIs */
  const store = {};
  let bookmarks = [{ id: "root", title: "", children: [
    { id: "b0", title: "Existing", url: "https://a.example/" }] }];
  let history = [{ url: "https://old.example/", title: "Old",
    lastVisitTime: 1 }];
  let handler = null;
  globalThis.OxideSyncCore = Core;
  globalThis.OxideSyncTransport = { createSession: () => ({}) };
  globalThis.browser = {
    storage: { local: {
      get: async (k) => Array.isArray(k)
        ? Object.fromEntries(k.filter((x) => x in store)
            .map((x) => [x, store[x]]))
        : { [k]: store[k] },
      set: async (o) => Object.assign(store, o),
      remove: async (k) => { delete store[k]; } },
      onChanged: { addListener: () => {} } },
    bookmarks: {
      getTree: async () => bookmarks,
      create: async (o) => { const n = { id: "n" + Math.random(), ...o,
        children: o.url ? undefined : [] };
        if (o.parentId) { const f = bookmarks[0].children
          .find((x) => x.id === o.parentId); (f.children ||= []).push(n); }
        else bookmarks[0].children.push(n);
        return n; },
      search: async ({ url }) => { const out = [];
        const walk = (ns) => (ns || []).forEach((n) => {
          if (n.url === url) out.push(n); walk(n.children); });
        walk(bookmarks); return out; },
      remove: async (id) => { const walk = (ns) => {
          const i = (ns || []).findIndex((n) => n.id === id);
          if (i >= 0) ns.splice(i, 1);
          (ns || []).forEach((n) => walk(n.children)); };
        walk(bookmarks[0].children); } },
    history: {
      search: async () => history,
      addUrl: async ({ url, title }) =>
        history.push({ url, title, lastVisitTime: Date.now() }),
      deleteUrl: async ({ url }) =>
        { history = history.filter((h) => h.url !== url); } },
    tabs: { query: async () => [{ url: "https://tab.example/",
        title: "Tab", incognito: false },
      { url: "https://priv.example/", title: "P", incognito: true }],
      create: async () => ({}) },
    runtime: { onMessage: { addListener: (fn) => { handler = fn; } },
      getURL: (p) => p },
  };
  require(path.join(root, "sync/background.js"));
  const send = (msg) => new Promise((resolve, reject) =>
    handler(msg, {}, (r) => r.ok ? resolve(r.result)
      : reject(new Error(r.error))));

  const exPv = await send({ type: "sync:transferPreviewExport",
    include: { bookmarks: true, tabs: true, settings: true } });
  check("export preview: history off by default, private tab out",
    exPv.history === 0 && exPv.tabs === 1 && exPv.bookmarks === 1);
  const exp = await send({ type: "sync:transferExport",
    include: { bookmarks: true, history: true, tabs: true,
      settings: true, vault: true }, vaultRecord,
    passphrase: "passphrase-1" });
  check("export filename .oxide + vault opt-in included",
    /\.oxide$/.test(exp.filename) && exp.preview.vault &&
    exp.preview.history === 1);
  const imPv = await send({ type: "sync:transferPreviewImport",
    text: exp.text, passphrase: "passphrase-1" });
  check("import preview shows duplicates before restore",
    imPv.duplicateBookmarks === 1 && imPv.duplicateHistory === 1);
  // Import a file with NEW bookmark/history to prove merge+rollback
  const other = await Core.exportEncrypted(Core.sanitizePayload({
    v: 1, kind: "transfer", deviceName: "Other PC",
    exportedAt: new Date().toISOString(),
    bookmarks: [{ title: "New", url: "https://new.example/" },
      { title: "Dup", url: "https://a.example/" }],
    history: [{ title: "NH", url: "https://nh.example/",
      lastVisitTime: 9 }],
    tabs: [], settings: { toggles: { history: true } },
    vaultRecord }), "passphrase-1");
  const imp = await send({ type: "sync:transferImport", text: other,
    passphrase: "passphrase-1",
    include: { bookmarks: true, history: false, settings: true,
      vault: false } });
  check("restore merges, history stays out when off, vault withheld",
    imp.report.bookmarksAdded === 1 &&
    imp.report.bookmarksSkipped === 1 &&
    imp.report.historyAdded === 0 && !imp.vaultRecord &&
    history.length === 1);
  const snapSt = await send({ type: "sync:transferSnapshotStatus" });
  check("snapshot taken before restore, encrypted at rest",
    snapSt.exists && store.oxideTransferSnapshot.text &&
    !store.oxideTransferSnapshot.text.includes("new.example"));
  const rb = await send({ type: "sync:transferRollback",
    passphrase: "passphrase-1" });
  const flat = JSON.stringify(bookmarks);
  check("rollback removes added bookmark + restores settings",
    rb.report.bookmarksRemoved === 1 &&
    !flat.includes("new.example") && flat.includes("a.example") &&
    rb.report.settingsRestored &&
    store["oxideSync-history"] === false);
  check("snapshot cleared after rollback",
    !(await send({ type: "sync:transferSnapshotStatus" })).exists);

  /* native UI wiring */
  check("Settings category Data & Transfer",
    OxideCore.SETTINGS_CATEGORIES.some(
      (c) => c && c[0] === "data-transfer" && c[2] === "Data & Transfer"));
  check("native preview/restore/rollback/browser-import controls",
    ["oxide-transfer-preview-export", "oxide-transfer-download",
     "oxide-transfer-preview-import", "oxide-transfer-restore",
     "oxide-transfer-rollback", "oxide-transfer-browser-preview-btn",
     "oxide-transfer-browser-import", "dataTransferSection(win, body, head, note)",
     "History", "Off by default"].every((x) => native.includes(x)));
  check("browser settings parsers (homepage/bar/search preview)",
    OxideCore.parseChromiumPreferences(JSON.stringify({
      homepage: "https://example.com/",
      bookmark_bar: { show_on_all_tabs: true },
      default_search_provider_data: { template_url_data:
        { short_name: "DuckDuckGo" } } })).searchEngine === "DuckDuckGo" &&
    OxideCore.parseFirefoxPrefs(
      'user_pref("browser.startup.homepage", "https://example.org/");')
      .homepage === "https://example.org/" &&
    OxideCore.chromeEpochMs(13350000000000000) === 1705526400000);

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
