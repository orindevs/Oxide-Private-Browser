"use strict";
/* Oxide Sync background — encrypted export/import + direct Wi-Fi pairing.
   Pairing is a real WebRTC data channel with manual code exchange and
   NO STUN/TURN server (host candidates only: same network). The channel
   is DTLS-encrypted by WebRTC; both sides compare a 6-digit code
   derived from the DTLS fingerprints before syncing.
   Passwords never sync. Private/Tor tabs never sync. */
/* global OxideSyncCore, OxideSyncTransport */
const Core = OxideSyncCore;
const TYPES = ["bookmarks", "openTabs", "settings", "shortcuts",
  "readingList", "sendToDevice", "shieldExceptions", "history", "totp"];
const DEFAULTS = { bookmarks: true, openTabs: true, settings: true,
  shortcuts: true, readingList: true, sendToDevice: true,
  shieldExceptions: false, history: false, totp: false,
  deviceName: "Oxide on this computer" };
// Sync on/off lives here too (native mirrors its pref in): when
// off, nothing leaves this device and nothing incoming is applied.
let pendingTotpItems = null;
let transferPreviewCache = null; // exact previewed export payload   // in-memory only, never stored
let pendingTotpImport = null;  // claimed by native into the vault
async function syncEnabled() {
  const r = await browser.storage.local.get("oxideSyncEnabled");
  return r.oxideSyncEnabled === true;
}
async function requireSyncEnabled() {
  if (!(await syncEnabled()))
    throw new Error("Sync is off on this device. Turn on " +
      "\u201cSync on this device\u201d first — nothing was sent.");
}
async function nativeData() {
  const r = await browser.storage.local.get("oxideSyncNativeData");
  return r.oxideSyncNativeData || {};
}

async function getSettings() {
  const keys = TYPES.map((k) => "oxideSync-" + k).concat("oxideSync-deviceName");
  const r = await browser.storage.local.get(keys);
  const out = { ...DEFAULTS };
  for (const k of TYPES)
    if (typeof r["oxideSync-" + k] === "boolean") out[k] = r["oxideSync-" + k];
  if (r["oxideSync-deviceName"]) out.deviceName = r["oxideSync-deviceName"];
  return out;
}
async function setSettings(patch) {
  const bag = {};
  for (const k of TYPES)
    if (k in patch) bag["oxideSync-" + k] = !!patch[k];
  if (patch.deviceName) bag["oxideSync-deviceName"] = String(patch.deviceName).slice(0, 40);
  await browser.storage.local.set(bag);
  return getSettings();
}
async function getPeers() {
  const r = await browser.storage.local.get("oxideSyncPeers");
  return Array.isArray(r.oxideSyncPeers) ? r.oxideSyncPeers : [];
}
async function recordPeer(name) {
  const peers = await getPeers();
  const now = Date.now();
  const idx = peers.findIndex((p) => p.name === name);
  if (idx >= 0) peers[idx].lastSynced = now;
  else peers.push({ name, lastSynced: now });
  await browser.storage.local.set({ oxideSyncPeers: peers });
  return peers;
}

async function collect(opts = {}) {
  // Transfer export passes an explicit selection (history/vault
  // opt-in, default off); sync keeps using the What-syncs toggles.
  const inc = opts.include || null;
  const s = await getSettings();
  const want = (k, syncKey) => inc
    ? (inc[k] === true ||
       (["shortcuts","readingList","shieldExceptions","sendToDevice"]
         .includes(k) && inc.settings === true && inc[k] !== false))
    : s[syncKey];
  const payload = { v: 1, exportedAt: new Date().toISOString(),
    deviceName: s.deviceName, bookmarks: [], history: [], tabs: [],
    settings: null };
  if (want("bookmarks", "bookmarks") && browser.bookmarks) {
    const tree = await browser.bookmarks.getTree();
    const walk = (nodes, folder) => (nodes || []).forEach((n) => {
      if (n.url && /^https?:/i.test(n.url))
        payload.bookmarks.push({ title: n.title || n.url, url: n.url, folder });
      if (n.children) walk(n.children, n.title || folder);
    });
    walk(tree, "");
  }
  if (want("history", "history") && browser.history) {
    const items = await browser.history.search(
      { text: "", maxResults: 5000, startTime: 0 });
    payload.history = items.filter((i) => /^https?:/i.test(i.url))
      .map((i) => ({ title: i.title || "", url: i.url,
        lastVisitTime: i.lastVisitTime || null }));
  }
  if (want("tabs", "openTabs") && browser.tabs) {
    // Tor tabs never collect: exclude the Tor container store,
    // private windows and .onion addresses, whichever flag shows.
    let torStore = null;
    try {
      const ids = browser.contextualIdentities
        ? await browser.contextualIdentities.query({}) : [];
      const tor = ids.find((i) => /^tor$/i.test(i.name || ""));
      if (tor) torStore = tor.cookieStoreId;
    } catch { /* name check below still applies */ }
    const tabs = await browser.tabs.query({});
    payload.tabs = tabs.filter((t) => !t.incognito &&
      t.cookieStoreId !== "firefox-private" &&
      (!torStore || t.cookieStoreId !== torStore) &&
      !/tor/i.test(String(t.cookieStoreId || "")) &&
      /^https?:/i.test(t.url || "") &&
      !/\.onion([/?#]|$)/i.test(t.url || ""))
      .map((t) => ({ title: t.title || "", url: t.url }));
  }
  const nd = opts.nativeData || await nativeData();
  if (want("settings", "settings")) {
    const { deviceName, ...toggles } = s;
    payload.settings = { toggles };
    if (nd.settingsNative) payload.settings.native = nd.settingsNative;
  }
  if (want("shortcuts", "shortcuts") && Array.isArray(nd.shortcuts))
    payload.shortcuts = nd.shortcuts;
  if (want("readingList", "readingList") && Array.isArray(nd.readingList))
    payload.readingList = nd.readingList;
  if (want("shieldExceptions", "shieldExceptions") &&
      Array.isArray(nd.shieldExceptions))
    payload.shieldExceptions = nd.shieldExceptions;
  if (want("sendToDevice", "sendToDevice") &&
      Array.isArray(nd.sendToDevice))
    payload.sendToDevice = nd.sendToDevice;
  if (opts.kind === "transfer") payload.kind = "transfer";
  // Vault: only its encrypted record, only on explicit opt-in. The
  // native layer fetches it from the vault; sanitize re-validates.
  if (inc && inc.vault === true && opts.vaultRecord)
    payload.vaultRecord = opts.vaultRecord;
  // TOTP sync exception: encrypted-payload-only vault items, fetched
  // by the native layer from the unlocked vault. Passwords never sync.
  const totpSrc = Array.isArray(opts.totpItems) ? opts.totpItems
    : pendingTotpItems;
  if (want("totp", "totp") && Array.isArray(totpSrc))
    payload.totpItems = totpSrc;
  // Strip anything that must never leave (private/Tor flags, embedded
  // URL credentials, oversize) before any transport sees it.
  return Core.sanitizePayload(payload);
}

async function applyPayload(rawPayload, opts = {}) {
  Core.validatePayload(rawPayload);
  const payload = opts.include
    ? Core.applySelection(rawPayload, opts.include)
    : Core.sanitizePayload(rawPayload);
  const s = await getSettings();
  const report = { bookmarksAdded: 0, bookmarksSkipped: 0,
    historyAdded: 0, tabsOpened: 0, settingsApplied: false,
    addedBookmarkUrls: [], addedHistoryUrls: [], openedTabUrls: [],
    shortcutsApplied: 0, readingListApplied: 0,
    shieldExceptionsApplied: 0, sendToDeviceReceived: 0,
    settingsBefore: null };
  const may = (k, syncKey) => opts.include ? true : s[syncKey];
  if (may("bookmarks", "bookmarks") && payload.bookmarks?.length && browser.bookmarks) {
    const tree = await browser.bookmarks.getTree();
    const existing = [];
    const walk = (nodes) => (nodes || []).forEach((n) => {
      if (n.url) existing.push(n.url);
      if (n.children) walk(n.children);
    });
    walk(tree);
    const plan = Core.planBookmarks(payload.bookmarks, existing);
    report.bookmarksSkipped = plan.skipped;
    if (plan.add.length) {
      const folder = await browser.bookmarks.create({
        title: (opts.folderTitle || "Oxide Sync — " +
          (payload.deviceName || "other device")) +
          " " + new Date().toISOString().slice(0, 10) });
      for (const b of plan.add) {
        await browser.bookmarks.create(
          { parentId: folder.id, title: b.title, url: b.url });
        report.bookmarksAdded++;
        report.addedBookmarkUrls.push(b.url);
      }
    }
  }
  report.historySkipped = 0; report.tabsReceived = payload.tabs.length;
  if (may("history", "history") && payload.history?.length && browser.history) {
    const existing = await browser.history.search(
      { text: "", maxResults: 5000, startTime: 0 });
    const plan = Core.planHistory(payload.history,
      existing.map((i) => i.url));
    report.historySkipped = plan.skipped;
    for (const h of plan.add) {
      try { await browser.history.addUrl({ url: h.url, title: h.title,
          ...(h.lastVisitTime ? { visitTime: h.lastVisitTime } : {}) });
        report.historyAdded++; report.addedHistoryUrls.push(h.url);
      } catch { /* skip bad url */ }
    }
  }
  if (opts.openTabs && payload.tabs?.length && browser.tabs) {
    const open = new Set((await browser.tabs.query({}))
      .map((t) => t.url));
    for (const t of payload.tabs.slice(0, 50)) {
      if (open.has(t.url)) continue; // already open here: dedupe
      await browser.tabs.create({ url: t.url, active: false });
      report.tabsOpened++; report.openedTabUrls.push(t.url);
    }
  }
  if (may("settings", "settings") && payload.settings?.toggles) {
    const { deviceName, ...before } = s;
    report.settingsBefore = before;
    // A peer/backup may turn sync categories off, never on: only
    // this device's own user enables history/TOTP/etc. here.
    const safeToggles = {};
    for (const [k, v] of Object.entries(payload.settings.toggles))
      safeToggles[k] = v === true ? before[k] === true : v;
    await setSettings(safeToggles);
    report.settingsApplied = true;
  }
  // Real native settings + pref-only types: stored as pending
  // for the native layer to claim and apply (prefs/containers/
  // Home/reading list/Shield exceptions live in native chrome).
  const pending = {};
  if (may("settings", "settings") && payload.settings?.native)
    pending.settingsNative = payload.settings.native;
  if (may("shortcuts", "shortcuts") && payload.shortcuts?.length) {
    pending.shortcuts = payload.shortcuts;
    report.shortcutsApplied = payload.shortcuts.length;
  }
  if (may("readingList", "readingList") && payload.readingList?.length) {
    pending.readingList = payload.readingList;
    report.readingListApplied = payload.readingList.length;
  }
  if (may("shieldExceptions", "shieldExceptions") &&
      payload.shieldExceptions?.length) {
    pending.shieldExceptions = payload.shieldExceptions;
    report.shieldExceptionsApplied = payload.shieldExceptions.length;
  }
  if (may("sendToDevice", "sendToDevice") &&
      payload.sendToDevice?.length) {
    pending.sendToDevice = payload.sendToDevice;
    report.sendToDeviceReceived = payload.sendToDevice.length;
    // Delivered at sync: open sent tabs in the background.
    if (browser.tabs) {
      const open = new Set((await browser.tabs.query({}))
        .map((t) => t.url));
      for (const t of payload.sendToDevice.slice(0, 50)) {
        if (open.has(t.url)) continue;
        await browser.tabs.create({ url: t.url, active: false });
        report.tabsOpened++; report.openedTabUrls.push(t.url);
      }
    }
  }
  if (Object.keys(pending).length) {
    pending.at = Date.now();
    await browser.storage.local.set(
      { oxideSyncPendingNative: pending });
    report.nativePending = true;
  }
  // TOTP: in-memory claim for native -> unlocked vault. Never in
  // the report (which the UI shows) and never stored by sync.
  if (may("totp", "totp") && payload.totpItems?.length) {
    pendingTotpImport = payload.totpItems;
    report.totpReceived = payload.totpItems.length;
  }
  return report;
}

/* ---------------- WebRTC pairing (same Wi-Fi, no server) ----------------
   The channel itself is DTLS; on top of it sync-transport.js runs the
   SAS-gated, ECDH-encrypted, chunked/acked protocol. No payload frame
   is sent or accepted until BOTH users confirm the 6-digit code. */
let pc = null, channel = null, transport = null;
let pairState = "idle", localSdp = null, remoteSdp = null;
let openReceivedTabs = false;

function pairStatus() {
  const t = transport ? transport.session : null;
  return { state: t && pairState === "connected" ? t.state : pairState,
    peerName: t ? t.peerName : null,
    sas: t ? t.sas : null,
    sasConfirmed: !!(t && t.localConfirmed && t.remoteConfirmed),
    localConfirmed: !!(t && t.localConfirmed),
    remoteConfirmed: !!(t && t.remoteConfirmed),
    progress: t ? t.progress : null,
    lastError: t ? t.lastError : null,
    lastReport: t ? t.lastReport : null };
}
function resetPairing() {
  if (transport) { try { transport.abort("Pairing closed.", false); } catch { /* */ } }
  try { channel && channel.close(); } catch { /* */ }
  try { pc && pc.close(); } catch { /* */ }
  pc = null; channel = null; transport = null;
  localSdp = null; remoteSdp = null; pairState = "idle";
}
async function startTransport() {
  const s = await getSettings();
  transport = OxideSyncTransport.createSession({
    core: Core, channel, deviceName: s.deviceName,
    localSdp, remoteSdp,
    collect: async () => { await requireSyncEnabled(); return collect(); },
    apply: async (payload) => { await requireSyncEnabled();
      return applyPayload(payload, { openTabs: openReceivedTabs }); },
    onApplied: async (report, peerName) => {
      if (peerName) await recordPeer(peerName);
    },
    onEvent: (t) => {
      if (t.state === "aborted") pairState = "aborted";
      else if (t.state === "closed" && pairState === "connected")
        pairState = "closed";
    },
  });
  await transport.start();
}
function wireChannel(ch) {
  channel = ch;
  ch.onopen = async () => {
    pairState = "connected";
    try { await startTransport(); }
    catch (e) { pairState = "aborted"; }
  };
  ch.onclose = () => { if (pairState === "connected") pairState = "closed"; };
}
function waitIceComplete(conn) {
  return new Promise((resolve) => {
    if (conn.iceGatheringState === "complete") return resolve();
    const done = () => { cleanup(); resolve(); };
    const cleanup = () => {
      conn.removeEventListener("icegatheringstatechange", check);
      clearTimeout(timer);
    };
    const check = () => {
      if (conn.iceGatheringState === "complete") done();
    };
    const timer = setTimeout(done, 3000); // host candidates are fast on LAN
    conn.addEventListener("icegatheringstatechange", check);
  });
}
function assertPairingCandidates(sdp) {
  // Same-Wi-Fi pairing has no STUN/TURN server by design, so it
  // needs host candidates. A privacy pref that hides them
  // (media.peerconnection.ice.no_host) otherwise yields a pairing
  // code that looks fine and can never connect.
  if (!/^a=candidate:/m.test(String(sdp || ""))) {
    resetPairing();
    throw new Error("Pairing could not start: this build is hiding " +
      "local network addresses from WebRTC, so no same-Wi-Fi " +
      "connection can be made. Nothing was sent.");
  }
}
async function pairCreate() {
  resetPairing();
  pc = new RTCPeerConnection({ iceServers: [] }); // same Wi-Fi only
  wireChannel(pc.createDataChannel("oxide-sync"));
  const offer = await pc.createOffer();
  await pc.setLocalDescription(offer);
  await waitIceComplete(pc);
  localSdp = pc.localDescription.sdp;
  assertPairingCandidates(localSdp);
  pairState = "waiting-answer";
  const s = await getSettings();
  return { code: Core.encodeCode({ kind: "offer",
      sdp: localSdp, deviceName: s.deviceName }),
    status: pairStatus() };
}
async function pairAcceptAnswer(codeText) {
  if (!pc || pairState !== "waiting-answer")
    throw new Error("Start pairing on this device first.");
  const code = Core.decodeCode(codeText);
  if (code.kind !== "answer") throw new Error("That is an offer code — paste the answer code from the other device.");
  remoteSdp = code.sdp;
  await pc.setRemoteDescription({ type: "answer", sdp: code.sdp });
  pairState = "connecting";
  return pairStatus();
}
async function pairJoin(codeText) {
  const code = Core.decodeCode(codeText);
  if (code.kind !== "offer") throw new Error("That is an answer code — paste the offer code from the other device.");
  resetPairing();
  pc = new RTCPeerConnection({ iceServers: [] });
  pc.ondatachannel = (e) => wireChannel(e.channel);
  remoteSdp = code.sdp;
  await pc.setRemoteDescription({ type: "offer", sdp: code.sdp });
  const answer = await pc.createAnswer();
  await pc.setLocalDescription(answer);
  await waitIceComplete(pc);
  localSdp = pc.localDescription.sdp;
  assertPairingCandidates(localSdp);
  pairState = "connecting";
  const s = await getSettings();
  return { code: Core.encodeCode({ kind: "answer",
      sdp: localSdp, deviceName: s.deviceName }),
    status: pairStatus() };
}

async function rollbackAdded(meta) {
  const report = { bookmarksRemoved: 0, historyRemoved: 0,
    tabsClosed: 0, settingsRestored: false };
  if (browser.tabs && (meta.openedTabUrls || []).length) {
    const urls = new Set(meta.openedTabUrls);
    for (const t of await browser.tabs.query({}))
      if (urls.has(t.url) && !t.active) {
        try { await browser.tabs.remove(t.id); report.tabsClosed++; }
        catch { /* already closed */ }
      }
  }
  if (browser.bookmarks)
    for (const url of meta.addedBookmarkUrls || []) {
      try {
        const hits = await browser.bookmarks.search({ url });
        for (const h of hits)
          if (h.url === url) {
            await browser.bookmarks.remove(h.id);
            report.bookmarksRemoved++;
          }
      } catch { /* already gone */ }
    }
  if (browser.history)
    for (const url of meta.addedHistoryUrls || []) {
      try { await browser.history.deleteUrl({ url });
        report.historyRemoved++; } catch { /* already gone */ }
    }
  if (meta.settingsBefore) {
    await setSettings(meta.settingsBefore);
    report.settingsRestored = true;
  }
  return report;
}

/* ---------------- messages ---------------- */
async function handle(msg) {
  switch (msg && msg.type) {
    case "sync:status":
      return { settings: await getSettings(), peers: await getPeers(),
        enabled: await syncEnabled(), pair: pairStatus() };
    case "sync:setEnabled": {
      await browser.storage.local.set(
        { oxideSyncEnabled: !!msg.enabled });
      if (!msg.enabled) { resetPairing(); pendingTotpItems = null; }
      return { enabled: !!msg.enabled };
    }
    case "sync:setNativeData": {
      await browser.storage.local.set(
        { oxideSyncNativeData: msg.data || {} });
      return { ok: true };
    }
    case "sync:claimNative": {
      const r = await browser.storage.local.get(
        "oxideSyncPendingNative");
      await browser.storage.local.remove("oxideSyncPendingNative");
      return r.oxideSyncPendingNative || null;
    }
    case "sync:claimTotpImport": {
      const items = pendingTotpImport; pendingTotpImport = null;
      return { totpItems: items || [] };
    }
    case "sync:setSettings": return setSettings(msg.patch || {});
    case "sync:counts":
      await requireSyncEnabled();
      return Core.counts(await collect(
        { nativeData: msg.nativeData }));
    case "sync:export": {
      await requireSyncEnabled();
      const payload = await collect(
        { nativeData: msg.nativeData, totpItems: msg.totpItems });
      return { filename: "oxide-sync-" +
          new Date().toISOString().slice(0, 10) + ".oxide-sync.json",
        text: await Core.exportEncrypted(payload, msg.passphrase),
        counts: Core.counts(payload) };
    }
    case "sync:preview": {
      await requireSyncEnabled();
      const payload = await Core.importEncrypted(msg.text, msg.passphrase);
      return Core.counts(payload);
    }
    case "sync:import": {
      await requireSyncEnabled();
      const payload = await Core.importEncrypted(msg.text, msg.passphrase);
      const report = await applyPayload(payload,
        { openTabs: !!msg.openTabs });
      await recordPeer(payload.deviceName || "Imported device");
      return { report, counts: Core.counts(payload) };
    }
    /* ---- Data & Transfer (.oxide file, Android-style) ----
       Preview first, history/vault opt-in (default off), snapshot
       before restore, rollback removes exactly what was added.
       Snapshot is encrypted with the import passphrase and holds
       the added-URL list + previous settings (+ previous vault
       encrypted record if native supplied one); no plaintext
       history/bookmarks sit in storage. */
    case "sync:transferPreviewExport": {
      const payload = await collect({ kind: "transfer",
        include: msg.include || {}, vaultRecord: msg.vaultRecord,
        nativeData: msg.nativeData });
      transferPreviewCache = { payload, at: Date.now() };
      return Core.previewPayload(payload);
    }
    case "sync:transferExport": {
      let payload;
      if (msg.usePreview && transferPreviewCache &&
          Date.now() - transferPreviewCache.at < 10 * 60 * 1000) {
        payload = transferPreviewCache.payload;
        transferPreviewCache = null;
      } else if (msg.usePreview)
        throw new Error("That preview expired — preview the " +
          "export again so the file matches what you saw.");
      else payload = await collect({ kind: "transfer",
        include: msg.include || {}, vaultRecord: msg.vaultRecord,
        nativeData: msg.nativeData });
      return { filename: "oxide-transfer-" +
          new Date().toISOString().slice(0, 10) + ".oxide",
        text: await Core.exportEncrypted(payload, msg.passphrase),
        preview: Core.previewPayload(payload) };
    }
    case "sync:transferPreviewImport": {
      const payload = Core.sanitizePayload(
        await Core.importEncrypted(msg.text, msg.passphrase));
      const existing = { bookmarkUrls: [], historyUrls: [] };
      if (browser.bookmarks) {
        const walk = (n) => (n || []).forEach((x) => {
          if (x.url) existing.bookmarkUrls.push(x.url);
          if (x.children) walk(x.children); });
        walk(await browser.bookmarks.getTree());
      }
      if (browser.history)
        existing.historyUrls = (await browser.history.search(
          { text: "", maxResults: 5000, startTime: 0 }))
          .map((i) => i.url);
      return Core.previewPayload(payload, existing);
    }
    case "sync:transferImport": {
      const payload = Core.sanitizePayload(
        await Core.importEncrypted(msg.text, msg.passphrase));
      const include = msg.include || {};
      const selected = Core.applySelection(payload, include);
      // Snapshot BEFORE touching anything (encrypted, see above).
      const snap = { v: 1, kind: "transfer",
        exportedAt: new Date().toISOString(),
        deviceName: "snapshot-before-restore",
        bookmarks: [], history: [], tabs: [], settings: null,
        snapshotOf: payload.deviceName || "import",
        addedBookmarkUrls: [], addedHistoryUrls: [],
        openedTabUrls: [], settingsBefore: null,
        prevVaultRecord: Core.cleanVaultRecord(msg.prevVaultRecord) };
      const storeSnap = async () => browser.storage.local.set({
        oxideTransferSnapshot: {
          createdAt: Date.now(), source: snap.snapshotOf,
          text: await Core.exportEncrypted(
            { ...snap, vaultRecord: snap.prevVaultRecord || undefined },
            msg.passphrase) } });
      await storeSnap();
      let report;
      try {
        report = await applyPayload(selected, { include,
          openTabs: !!msg.openTabs,
          folderTitle: "Oxide Transfer — " +
            (payload.deviceName || "other device") });
      } catch (e) {
        // Partial apply: roll back what landed, then rethrow.
        if (e && e.report) await rollbackAdded(e.report).catch(() => {});
        throw e;
      }
      snap.addedBookmarkUrls = report.addedBookmarkUrls;
      snap.addedHistoryUrls = report.addedHistoryUrls;
      snap.openedTabUrls = report.openedTabUrls || [];
      snap.settingsBefore = report.settingsBefore;
      await storeSnap();
      await recordPeer(payload.deviceName || "Imported device");
      return { report, preview: Core.previewPayload(selected),
        vaultRecord: selected.vaultRecord || null,
        snapshot: { createdAt: Date.now(), source: snap.snapshotOf } };
    }
    case "sync:transferSnapshotStatus": {
      const r = await browser.storage.local.get("oxideTransferSnapshot");
      const snap = r.oxideTransferSnapshot;
      return snap ? { exists: true, createdAt: snap.createdAt,
        source: snap.source } : { exists: false };
    }
    case "sync:transferRollback": {
      const r = await browser.storage.local.get("oxideTransferSnapshot");
      const snap = r.oxideTransferSnapshot;
      if (!snap) throw new Error("No restore snapshot to roll back to.");
      const meta = await Core.importEncrypted(snap.text, msg.passphrase);
      const report = await rollbackAdded(meta);
      await browser.storage.local.remove("oxideTransferSnapshot");
      return { report, prevVaultRecord: meta.vaultRecord || null,
        source: snap.source };
    }
    case "sync:transferDiscardSnapshot":
      await browser.storage.local.remove("oxideTransferSnapshot");
      return { exists: false };
    case "sync:pairCreate": await requireSyncEnabled(); return pairCreate();
    case "sync:pairAcceptAnswer": await requireSyncEnabled(); return pairAcceptAnswer(msg.code);
    case "sync:pairJoin": await requireSyncEnabled(); return pairJoin(msg.code);
    case "sync:pairStatus": return pairStatus();
    case "sync:pairConfirmSas": {
      await requireSyncEnabled();
      if (!transport)
        throw new Error("Pairing is not connected yet — finish the code exchange first.");
      transport.confirmSas(!!msg.matches);
      return pairStatus();
    }
    case "sync:pairSync": {
      await requireSyncEnabled();
      if (Array.isArray(msg.totpItems))
        pendingTotpItems = msg.totpItems;
      if (!transport || pairState !== "connected")
        throw new Error("Pairing is not connected yet — finish the code exchange first.");
      openReceivedTabs = !!msg.openTabs;
      await transport.syncBothWays(); // throws until SAS confirmed both sides
      return pairStatus();
    }
    case "sync:manualExport": {
      await requireSyncEnabled();
      const payload = await collect(
        { nativeData: msg.nativeData, totpItems: msg.totpItems });
      return { code: await Core.exportManualCode(payload, msg.passphrase),
        counts: Core.counts(payload) };
    }
    case "sync:manualImport": {
      await requireSyncEnabled();
      const payload = await Core.importManualCode(msg.code, msg.passphrase);
      const report = await applyPayload(payload,
        { openTabs: !!msg.openTabs });
      await recordPeer(payload.deviceName || "Imported device");
      return { report, counts: Core.counts(payload) };
    }
    case "sync:pairClose": resetPairing(); return pairStatus();
    case "sync:leave": {
      // Leave sync chain (Android): disconnect, wipe the local
      // device list and session keys. Synced data stays.
      resetPairing();
      pendingTotpItems = null; pendingTotpImport = null;
      await browser.storage.local.set(
        { oxideSyncPeers: [], oxideSyncEnabled: false });
      await browser.storage.local.remove(
        ["oxideSyncBridgePub", "oxideSyncBridgeReq",
         "oxideSyncBridgeRes"]);
      syncBridgeKeys = null; syncBridgeInitPromise = null;
      syncBridgeSeen.clear();
      syncBridgeInit().catch(() => {});
      return { peers: [], pair: pairStatus() };
    }
    case "sync:unpair": {
      const peers = (await getPeers()).filter((p) => p.name !== msg.name);
      await browser.storage.local.set({ oxideSyncPeers: peers });
      return peers;
    }
    default: throw new Error("Unknown sync request.");
  }
}
const wrap = (fn) => (msg, sender, sendResponse) => {
  fn(msg, sender).then(
    (result) => sendResponse({ ok: true, result }),
    (err) => sendResponse({ ok: false, error: String(err && err.message || err) }));
  return true;
};
browser.runtime.onMessage.addListener(wrap((msg) => handle(msg)));
if (browser.runtime.onMessageExternal) {
  browser.runtime.onMessageExternal.addListener(wrap(async (msg, sender) => {
    if (sender.id !== "settings@oxide.orin") throw new Error("Not allowed.");
    return handle(msg);
  }));
}

async function openSettingsPanel(tab, hash, fallbackPage) {
  let url = browser.runtime.getURL(fallbackPage);
  try {
    const all = await browser.management.getAll();
    const settings = all.find(e =>
      e.id === "settings@oxide.orin" && e.enabled !== false && e.optionsUrl);
    if (settings && /^moz-extension:\/\/[^/]+\/settings\.html$/i
        .test(settings.optionsUrl.split("#")[0]))
      url = settings.optionsUrl.split("#")[0] + "#" + hash;
  } catch (e) { /* own page */ }
  if (tab && tab.id != null) return browser.tabs.update(tab.id, { url });
  const [active] = await browser.tabs.query({ active: true, currentWindow: true });
  if (active) return browser.tabs.update(active.id, { url });
  return browser.tabs.create({ url });
}
if (browser.browserAction) {
  browser.browserAction.onClicked.addListener(tab =>
    openSettingsPanel(tab, "sync/sync", "sync.html"));
}

/* ---- Native Sync bridge (oxide://sync) ----
   Privileged Oxide chrome cannot message extension pages directly,
   so native and background exchange ECDH+AES-GCM encrypted
   request/response blobs through storage.local (same route as the
   vault bridge). Pairing codes and export passphrases never sit in
   storage in plaintext; only sync: messages are accepted. */
const SYNC_BRIDGE_PUB = "oxideSyncBridgePub";
const SYNC_BRIDGE_REQ = "oxideSyncBridgeReq";
const SYNC_BRIDGE_RES = "oxideSyncBridgeRes";
let syncBridgeKeys = null;
let syncBridgeInitPromise = null;
const syncB64 = (buf) => { const u = new Uint8Array(buf); let t = "";
  for (let i = 0; i < u.length; i += 0x8000)
    t += String.fromCharCode.apply(null, u.subarray(i, i + 0x8000));
  return btoa(t); };
const syncUnb64 = (t) => Uint8Array.from(atob(t), (c) => c.charCodeAt(0));
function syncBridgeInit() {
  // Memoized promise: racing inits generated two keypairs and the
  // second overwrote the published pub, so requests encrypted to
  // the first could never be decrypted (toggle/pairing "dead").
  if (syncBridgeInitPromise) return syncBridgeInitPromise;
  syncBridgeInitPromise = (async () => {
    syncBridgeKeys = await crypto.subtle.generateKey(
      { name: "ECDH", namedCurve: "P-256" }, true, ["deriveKey"]);
    await syncBridgePublish();
    return syncBridgeKeys;
  })().catch((e) => { syncBridgeInitPromise = null; throw e; });
  return syncBridgeInitPromise;
}
async function syncBridgePublish() {
  if (!syncBridgeKeys) return;
  const pub = await crypto.subtle.exportKey("jwk",
    syncBridgeKeys.publicKey);
  await browser.storage.local.set({ [SYNC_BRIDGE_PUB]: pub });
}
const syncBridgeUnwrap = (v) =>
  (v && v.__json__ ? JSON.parse(v.value) : v);
const syncBridgeSeen = new Set();
async function syncBridgeClearReq(id) {
  try {
    const r = await browser.storage.local.get(SYNC_BRIDGE_REQ);
    const cur = syncBridgeUnwrap(r[SYNC_BRIDGE_REQ]);
    if (cur && cur.id === id)
      await browser.storage.local.remove(SYNC_BRIDGE_REQ);
    return !cur || cur.id === id;
  } catch { return false; }
}
async function syncBridgeHandle(rawReq) {
  const req = syncBridgeUnwrap(rawReq);
  if (!req || !req.id || syncBridgeSeen.has(req.id)) return;
  syncBridgeSeen.add(req.id);
  if (syncBridgeSeen.size > 200)
    syncBridgeSeen.delete(syncBridgeSeen.values().next().value);
  try {
    const keys = await syncBridgeInit();
    const peer = await crypto.subtle.importKey("jwk", req.pub,
      { name: "ECDH", namedCurve: "P-256" }, false, []);
    const aes = await crypto.subtle.deriveKey(
      { name: "ECDH", public: peer }, keys.privateKey,
      { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
    let msg;
    try {
      const plain = await crypto.subtle.decrypt(
        { name: "AES-GCM", iv: syncUnb64(req.iv) }, aes, syncUnb64(req.ct));
      msg = JSON.parse(new TextDecoder().decode(plain));
    } catch {
      // Encrypted to a stale pub from a previous background session.
      // Answer at once with an encrypted error + republished pub so
      // native fails fast and a retry works, instead of the toggle
      // and Start pairing timing out silently. Un-poison the id.
      syncBridgeSeen.delete(req.id);
      await syncBridgePublish().catch(() => {});
      const iv = crypto.getRandomValues(new Uint8Array(12));
      const ct = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, aes,
        new TextEncoder().encode(JSON.stringify({ ok: false,
          error: "Sync was still starting \u2014 try again. " +
            "Nothing was sent." })));
      if (await syncBridgeClearReq(req.id))
        await browser.storage.local.set({ [SYNC_BRIDGE_RES]:
          { id: req.id, iv: syncB64(iv), ct: syncB64(ct) } });
      return;
    }
    let payload;
    try {
      if (!String(msg.type || "").startsWith("sync:"))
        throw new Error("Not allowed.");
      payload = { ok: true, result: await handle(msg) };
    } catch (e) {
      payload = { ok: false, error: String(e && e.message || e) };
    }
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ct = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, aes,
      new TextEncoder().encode(JSON.stringify(payload)));
    if (await syncBridgeClearReq(req.id))
      await browser.storage.local.set({ [SYNC_BRIDGE_RES]:
        { id: req.id, iv: syncB64(iv), ct: syncB64(ct) } });
  } catch (e) {
    syncBridgeSeen.delete(req.id);
    await syncBridgeClearReq(req.id).catch(() => {});
    throw e;
  }
}
if (browser.storage && browser.storage.onChanged) {
  browser.storage.onChanged.addListener((changes, area) => {
    if (area !== "local" || !changes[SYNC_BRIDGE_REQ]) return;
    const req = syncBridgeUnwrap(changes[SYNC_BRIDGE_REQ].newValue);
    if (req && req.id && req.ct)
      syncBridgeHandle(req).catch((e) =>
        browser.storage.local.set({ oxideSyncBridgeErr: String(e) }));
  });
}
syncBridgeInit().catch(() => {});
let syncBridgeBusy = false;
setInterval(async () => {
  if (syncBridgeBusy) return;
  syncBridgeBusy = true;
  try {
    const r = await browser.storage.local.get(
      [SYNC_BRIDGE_REQ, SYNC_BRIDGE_PUB]);
    if (!syncBridgeUnwrap(r[SYNC_BRIDGE_PUB]))
      await syncBridgeInit().then(syncBridgePublish).catch(() => {});
    const req = syncBridgeUnwrap(r[SYNC_BRIDGE_REQ]);
    if (req && req.id && req.ct) await syncBridgeHandle(req);
  } catch (e) {
    browser.storage.local.set({ oxideSyncBridgeErr: String(e) })
      .catch(() => {});
  } finally { syncBridgeBusy = false; }
}, 700);
