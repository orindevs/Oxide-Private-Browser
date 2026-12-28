"use strict";
/* Oxide Vault background — owns the unlocked vault in memory only.
   Ciphertext in storage.local; key + items dropped on lock/auto-lock.
   Settings panel talks here via runtime.sendMessage (external, allowlist);
   content scripts are bound to their tab's real origin. */
/* global OxideVaultCore, OxideBitwarden, OxideVaultKeychain */

const Core = OxideVaultCore;
const RECORD_KEY = "oxideVaultV1";
const WINDOWS_KEY = "oxideVaultWindowsUnlock"; // legacy DPAPI blob key; deleted on sight, never used
const UI_KEY = "oxideVaultUi";
let liveKey = null;
let liveRawKey = null; // v2 data key, memory only, wiped on lock
let liveItems = null;
let lastActivity = Date.now();
let pendingSave = null;
// Fill request handed from a login page to the Vault page. The
// master password is ONLY ever typed on the extension page: a
// closed shadow root on a web page does not stop the page keylogging
// retargeted keydown events, so content scripts never collect it.
let pendingFill = null;      // {tabId,url,host,purpose,expires}
let fetchedBitwarden = null; // {tabId,url,items,expires} memory only
let unlockFailures = 0, unlockBlockedUntil = 0;
async function unlockThrottled(record, password) {
  const wait = unlockBlockedUntil - Date.now();
  if (wait > 0)
    throw new Error("Too many wrong attempts. Wait " +
      Math.ceil(wait / 1000) + "s and try again.");
  try {
    const out = await Core.unlockVault(record, password);
    unlockFailures = 0; unlockBlockedUntil = 0;
    return out;
  } catch (e) {
    unlockFailures++;
    if (unlockFailures >= 3)
      unlockBlockedUntil = Date.now() +
        Math.min(300000, 5000 * 2 ** (unlockFailures - 3));
    throw e;
  }
}
const fillRequestPublic = () => pendingFill &&
  pendingFill.expires > Date.now()
  ? { host: pendingFill.host, purpose: pendingFill.purpose,
      expires: pendingFill.expires } : null;
const DEFAULT_UI = { provider: "oxide", server: "https://vault.bitwarden.com",
  email: "", saveMode: "Ask", autoSignin: false, neverSites: [],
  autoLockMinutes: 15 };

async function getUi() {
  const r = await browser.storage.local.get(UI_KEY);
  return { ...DEFAULT_UI, ...(r[UI_KEY] || {}) };
}
async function setUi(patch) {
  const before = await getUi();
  const ALLOWED = ["provider", "server", "email", "saveMode",
    "autoSignin", "neverSites", "autoLockMinutes"];
  const clean = {};
  for (const k of ALLOWED) if (k in patch) clean[k] = patch[k];
  if (clean.autoSignin !== undefined)
    clean.autoSignin = clean.autoSignin === true;
  if (clean.autoLockMinutes !== undefined &&
      ![0, 5, 15, 30, 60].includes(Number(clean.autoLockMinutes)))
    throw new Error("Choose an auto-lock time from the list.");
  if (clean.server !== undefined)
    clean.server = String(clean.server || "").trim().slice(0, 500);
  if (clean.email !== undefined)
    clean.email = String(clean.email || "").trim().slice(0, 320);
  if (clean.provider !== undefined &&
      !["oxide", "bitwarden", "external"].includes(clean.provider))
    throw new Error("Choose Oxide vault, Bitwarden, or an external app.");
  if (clean.saveMode !== undefined &&
      !["Ask", "Always", "Never"].includes(clean.saveMode))
    throw new Error("Save mode must be Ask, Always, or Never.");
  if (clean.server !== undefined && clean.server) {
    // Validate now, not at fetch time on a login page.
    OxideBitwarden.endpoints(clean.server);
  }
  if (clean.email !== undefined && clean.email &&
      !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(String(clean.email).trim()))
    throw new Error("That account email doesn't look right.");
  if (clean.neverSites !== undefined) {
    if (!Array.isArray(clean.neverSites))
      throw new Error("Never-save list must be a list of sites.");
    clean.neverSites = [...new Set(clean.neverSites
      .map((s) => Core.hostOf(String(s))).filter(Boolean))].slice(0, 200);
  }
  const ui = { ...before, ...clean };
  await browser.storage.local.set({ [UI_KEY]: ui });
  // Switching provider locks the Oxide vault: the old provider's
  // unlocked items must not stay live behind the new choice.
  if (clean.provider && clean.provider !== before.provider) {
    lock(); // also drops any pending save for the old provider
  }
  return ui;
}
async function getRecord() {
  const r = await browser.storage.local.get(RECORD_KEY);
  return r[RECORD_KEY] || null;
}
async function persistItems() {
  const record = await getRecord();
  const next = await Core.reseal(record, liveKey, liveItems);
  await browser.storage.local.set({ [RECORD_KEY]: next });
}
const touch = () => { lastActivity = Date.now(); };
function lock(keepPending) {
  fetchedBitwarden = null;
  if (liveRawKey) liveRawKey.fill(0);
  liveKey = null; liveRawKey = null; liveItems = null;
  if (!keepPending) pendingSave = null;
}
async function getWindowsUnlock() {
  const r = await browser.storage.local.get(WINDOWS_KEY);
  const w = r[WINDOWS_KEY];
  return w && w.v === 1 && w.keyId && w.wrapped ? w : null;
}
// Desktop vault unlock is master-password only (Qasim, 2026-12-26):
// no fingerprint / Windows Hello, and the DPAPI/Hello helper is never
// probed on the status/unlock path, so a missing or hung helper can
// never block unlocking. Any previously stored Windows-wrapped key
// copy is deleted locally (no helper call) the first time status runs.
async function windowsStatus() {
  const stored = await getWindowsUnlock();
  if (stored) await browser.storage.local.remove(WINDOWS_KEY);
  return { enabled: false, available: false, helloAvailable: false,
    reason: "Desktop unlocks with your master password only." };
}
async function clearWindowsUnlock() {
  await browser.storage.local.remove(WINDOWS_KEY);
}
setInterval(async () => {
  if (!liveKey) return;
  // Read-only check: this tick must not count as activity (touch),
  // must not extend or clear a pending save, and must not write
  // storage. It only locks when the idle time is really up.
  const ui = await getUi();
  const mins = Number(ui.autoLockMinutes) || 0;
  if (mins > 0 && Date.now() - lastActivity > mins * 60000) lock(true);
}, 30000);

function requireUnlocked() {
  if (!liveKey || !liveItems) throw new Error("Vault is locked. Unlock it first.");
  touch();
}
async function status() {
  const record = await getRecord();
  const ui = await getUi();
  return { exists: !!record, locked: !liveKey, provider: ui.provider,
    count: liveItems ? liveItems.length : null, ui,
    windowsUnlock: await windowsStatus(),
    fillRequest: fillRequestPublic(),
    // Never the pending password here: the save bubble shows it
    // masked and only fetches it on an explicit eye tap while
    // unlocked (vault:pendingReveal). Saved usernames for the same
    // host feed the bubble's username dropdown — unlocked only.
    pendingSave: pendingSave && pendingSave.expires > Date.now()
      ? { title: pendingSave.item.title, username: pendingSave.item.username,
          url: pendingSave.item.url, host: Core.hostOf(pendingSave.item.url),
          update: !!pendingSave.updateId,
          usernames: liveItems ? [...new Set(liveItems
            .filter(i => Core.hostOf(i.url) ===
              Core.hostOf(pendingSave.item.url) && i.username)
            .map(i => i.username))].slice(0, 20) : [] } : null };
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
    openSettingsPanel(tab, "passwords/vault", "vault.html"));
}
if (browser.notifications) {
  browser.notifications.onClicked.addListener(async (id) => {
    if (id === "oxide-vault-save") {
      browser.notifications.clear(id);
      const [active] = await browser.tabs.query({ active: true, currentWindow: true });
      openSettingsPanel(active, "passwords/vault", "vault.html");
    }
  });
}
// Tor tabs never get password/TOTP fill or save prompts: a Tor
// identity must not be linked to saved logins. Tor tab = .onion
// page, or the dedicated Tor container (private-tor slice).
async function isTorTab(tab) {
  if (!tab) return false;
  try {
    if (/\.onion$/i.test(new URL(tab.url || "").hostname)) return true;
  } catch { /* no url */ }
  if (tab.cookieStoreId && tab.cookieStoreId !== "firefox-default" &&
      tab.cookieStoreId !== "firefox-private" &&
      typeof browser !== "undefined" && browser.contextualIdentities) {
    try {
      const c = await browser.contextualIdentities.get(tab.cookieStoreId);
      if (c && c.name === "Tor") return true;
    } catch { /* container gone */ }
  }
  return false;
}
async function notify(id, title, message) {
  try { await browser.notifications.create(id,
    { type: "basic", iconUrl: browser.runtime.getURL("icon.svg"), title, message }); }
  catch { /* notifications unavailable */ }
}

async function handle(msg, sender) {
  const type = msg && msg.type;
  switch (type) {
    case "vault:status": return status();
    case "vault:getUi": return getUi();
    case "vault:setUi": return setUi(msg.patch || {});
    case "vault:create": {
      if (await getRecord()) throw new Error("A vault already exists on this device.");
      const { record, key, rawKey } = await Core.createVault(msg.password, []);
      await browser.storage.local.set({ [RECORD_KEY]: record });
      await clearWindowsUnlock(); // new vault = new data key
      liveKey = key; liveRawKey = rawKey; liveItems = []; touch();
      return status();
    }
    case "vault:unlock": {
      const { key, items, rawKey } =
        await unlockThrottled(await getRecord(), msg.password);
      liveKey = key; liveRawKey = rawKey; liveItems = items; touch();
      // A save that was waiting while locked gets a fresh window
      // to review now that the user can actually see it.
      if (pendingSave) pendingSave.expires = Date.now() + 5 * 60000;
      return status();
    }
    case "vault:windowsStatus": return windowsStatus();
    case "vault:enableWindowsUnlock":
    case "vault:unlockWithWindows":
      throw new Error("Desktop unlocks with your master password only. " +
        "Enter it above to unlock the vault.");
    case "vault:disableWindowsUnlock": {
      await clearWindowsUnlock();
      return status();
    }
    case "vault:lock": lock(); return status();
    case "vault:changePassword": {
      requireUnlocked();
      const { record, key, rawKey } = await Core.changePassword(
        await getRecord(), liveItems, msg.password, liveRawKey);
      await browser.storage.local.set({ [RECORD_KEY]: record });
      // Master-password only: any legacy Windows key copy is deleted.
      await clearWindowsUnlock();
      liveKey = key; liveRawKey = rawKey; touch(); return status();
    }
    case "vault:list":
      requireUnlocked();
      return { items: Core.searchItems(liveItems, msg.query).map(Core.publicItem) };
    case "vault:reveal": {
      requireUnlocked();
      const item = liveItems.find(i => i.id === msg.id);
      if (!item) throw new Error("That login is gone.");
      return { password: item.password };
    }
    case "vault:add": {
      requireUnlocked();
      if (liveItems.length >= Core.MAX_ITEMS)
        throw new Error("This vault is full.");
      const item = Core.normalizeItem(msg.item || {});
      liveItems.push(item); await persistItems();
      return { item: Core.publicItem(item) };
    }
    case "vault:update": {
      requireUnlocked();
      const idx = liveItems.findIndex(i => i.id === msg.id);
      if (idx < 0) throw new Error("That login is gone.");
      liveItems[idx] = Core.normalizeItem(msg.item || {}, liveItems[idx]);
      await persistItems();
      return { item: Core.publicItem(liveItems[idx]) };
    }
    case "vault:totpCode": {
      requireUnlocked();
      const item = liveItems.find(i => i.id === msg.id);
      if (!item || !item.totp) throw new Error("No TOTP saved for this login.");
      // Only the code leaves the background — never the secret.
      return Core.totpCode(item.totp);
    }
    case "vault:setTotp": {
      requireUnlocked();
      const idx = liveItems.findIndex(i => i.id === msg.id);
      if (idx < 0) throw new Error("That login is gone.");
      liveItems[idx] = Core.normalizeItem(
        { ...liveItems[idx], totpInput: msg.totpInput }, liveItems[idx]);
      await persistItems(); // sealed AES-256-GCM immediately
      return { item: Core.publicItem(liveItems[idx]) };
    }
    case "vault:removeTotp": {
      requireUnlocked();
      const idx = liveItems.findIndex(i => i.id === msg.id);
      if (idx < 0) throw new Error("That login is gone.");
      liveItems[idx] = Core.normalizeItem(
        { ...liveItems[idx], removeTotp: true }, liveItems[idx]);
      await persistItems();
      return { item: Core.publicItem(liveItems[idx]) };
    }
    case "vault:exportTotpForSync": {
      // TOTP sync exception: only TOTP entries leave, only into the
      // AES-256-GCM encrypted sync payload. Passwords never sync.
      requireUnlocked();
      return { totpItems: liveItems.filter(i => i.totp).map(i => ({
        host: Core.hostOf(i.url), username: i.username, title: i.title,
        totp: i.totp })) };
    }
    case "vault:importTotpSync": {
      requireUnlocked();
      let added = 0, updated = 0, skipped = 0;
      const incomingTotp = Array.isArray(msg.totpItems)
        ? msg.totpItems.slice(0, Core.MAX_ITEMS) : [];
      for (const t of incomingTotp) {
        const idx = liveItems.findIndex(i =>
          Core.hostOf(i.url) === t.host && i.username === (t.username || ""));
        if (idx < 0) { skipped++; continue; } // no login here yet
        const had = !!liveItems[idx].totp;
        // A paired device may add a missing TOTP, but silently
        // replacing a different existing secret is refused: the
        // local secret wins until the user changes it here.
        if (had && liveItems[idx].totp.secret !==
            (t.totp && t.totp.secret)) { skipped++; continue; }
        if (had) { skipped++; continue; }
        liveItems[idx] = Core.normalizeItem(
          { ...liveItems[idx], totp: t.totp }, liveItems[idx]);
        added++;
      }
      if (added || updated) await persistItems(); // sealed immediately
      return { added, updated, skipped };
    }
    case "vault:delete": {
      requireUnlocked();
      liveItems = liveItems.filter(i => i.id !== msg.id);
      await persistItems(); return status();
    }
    case "vault:generate":
      return { password: Core.generatePassword(msg.options || {}) };
    case "content:generate":
      if (await isTorTab(sender.tab))
        throw new Error("Password fill is off in Tor tabs.");
      return { password: Core.generatePassword(msg.options || {}) };
    case "vault:export": {
      requireUnlocked(); // exporting needs an unlocked vault
      const record = await getRecord();
      if (!record) throw new Error("No vault to export yet.");
      return { filename: "oxide-vault-backup.json",
        text: JSON.stringify({ oxideVaultBackup: 1, exportedAt: new Date().toISOString(), record }, null, 2) };
    }
    case "vault:importRecord": {
      if (await getRecord() && msg.confirmReplace !== true)
        throw new Error("This replaces the vault already on this " +
          "device. Confirm the replacement first.");
      if (typeof msg.text !== "string" ||
          msg.text.length > 24 * 1024 * 1024)
        throw new Error("That vault backup is too large.");
      let parsed; try { parsed = JSON.parse(msg.text); }
      catch { throw new Error("That file is not an Oxide vault backup."); }
      const record = parsed.record || parsed;
      const { key, items, rawKey } =
        await unlockThrottled(record, msg.password);
      await browser.storage.local.set({ [RECORD_KEY]: record });
      await clearWindowsUnlock(); // restored vault may have another key
      liveKey = key; liveRawKey = rawKey; liveItems = items; touch();
      return status();
    }
    case "vault:importCsv": {
      requireUnlocked();
      const incoming = Core.parseCsv(msg.text || "");
      if (liveItems.length + incoming.length > Core.MAX_ITEMS)
        throw new Error("That import would make the vault too large.");
      let added = 0, skipped = 0;
      for (const item of incoming) {
        const dup = liveItems.some(i => i.username === item.username &&
          Core.hostOf(i.url) === Core.hostOf(item.url) && i.password === item.password);
        if (dup) skipped++; else { liveItems.push(item); added++; }
      }
      await persistItems();
      return { added, skipped };
    }
    case "vault:safetyCheck": {
      // Counts only — no password, title or site leaves the vault.
      const record = await getRecord();
      const ui = await getUi();
      if (ui.provider !== "oxide")
        return { provider: ui.provider, checked: false };
      if (!record) return { provider: "oxide", checked: false,
        exists: false };
      if (!liveItems) return { provider: "oxide", checked: false,
        exists: true, locked: true };
      const seen = new Map(); let weak = 0, reused = 0;
      for (const i of liveItems) {
        const pw = i.password || "";
        if (pw.length < 8) weak++;
        if (pw) { if (seen.has(pw)) reused++; seen.set(pw, 1); }
      }
      return { provider: "oxide", checked: true, exists: true,
        locked: false, count: liveItems.length, weak, reused };
    }
    case "vault:pendingSave": return (await status()).pendingSave;
    case "vault:pendingReveal": {
      // Eye tap in the save bubble. Extension page only (vault:
      // messages are refused from web pages), unlocked only, and
      // the password is returned for display — never stored/logged.
      requireUnlocked();
      if (!pendingSave || pendingSave.expires < Date.now())
        throw new Error("That save prompt expired. Sign in again to save it.");
      return { password: pendingSave.item.password };
    }
    case "vault:confirmSave": {
      requireUnlocked();
      if (!pendingSave || pendingSave.expires < Date.now())
        throw new Error("That save prompt expired. Sign in again to save it.");
      // The bubble's username field is editable / pickable from the
      // dropdown; retarget to an existing same-host login with that
      // username instead of creating a duplicate.
      if (typeof msg.username === "string")
        pendingSave.item.username = msg.username.trim().slice(0, 500);
      const host = Core.hostOf(pendingSave.item.url);
      const same = liveItems.find(i => Core.hostOf(i.url) === host &&
        i.username === pendingSave.item.username);
      if (same) {
        liveItems[liveItems.indexOf(same)] =
          Core.normalizeItem(pendingSave.item, same);
      } else if (pendingSave.updateId &&
          liveItems.some(i => i.id === pendingSave.updateId)) {
        const idx = liveItems.findIndex(i => i.id === pendingSave.updateId);
        liveItems[idx] = Core.normalizeItem(pendingSave.item, liveItems[idx]);
      } else {
        if (liveItems.length >= Core.MAX_ITEMS)
          throw new Error("This vault is full.");
        liveItems.push(Core.normalizeItem(pendingSave.item));
      }
      pendingSave = null; await persistItems();
      return status();
    }
    case "vault:neverSave": {
      // Bubble "Never": first-class choice, feeds the Never Saved
      // list so this site is never offered again. A preference, so
      // it works while locked; the pending password is dropped.
      if (!pendingSave || pendingSave.expires < Date.now())
        throw new Error("That save prompt expired. Sign in again to save it.");
      const host = Core.hostOf(pendingSave.item.url);
      const ui = await getUi();
      pendingSave = null;
      if (host && !(ui.neverSites || []).includes(host))
        await setUi({ neverSites: [...(ui.neverSites || []), host] });
      const st = await status();
      return { ...st, neverHost: host };
    }
    case "vault:dismissSave": pendingSave = null; return status();
    case "vault:bitwardenOrigins": {
      const ui = await getUi();
      return { origins: OxideBitwarden.origins(msg.server || ui.server) };
    }
    case "vault:bitwardenCheck": {
      const ui = await getUi();
      return OxideBitwarden.checkServer(msg.server || ui.server);
    }
    case "vault:fillRequest": return fillRequestPublic();
    case "vault:bitwardenFetch": {
      // Extension page only (the content-script exception is gone):
      // the master password is typed on vault.html, never in a web
      // page where the page could keylog it.
      if (!pendingFill || pendingFill.purpose !== "bitwarden" ||
          pendingFill.expires < Date.now())
        throw new Error("Open the login page and tap Oxide fill first, " +
          "so Oxide knows which site to fetch for.");
      const ui = await getUi();
      if (!ui.email)
        throw new Error("Add your Bitwarden account email in " +
          "Passwords first, then tap Oxide fill on the login page again.");
      if (!msg.password)
        throw new Error("Type your Bitwarden master password here, " +
          "on the Oxide Vault page.");
      if (msg.twoFactorToken &&
          ![0, 1, 3].includes(Number(msg.twoFactorProvider ?? 0)))
        throw new Error("That two-factor type cannot be typed here. " +
          "Use an authenticator app, email, or YubiKey code.");
      const pageUrl = pendingFill.url;
      const res = await OxideBitwarden.fetchMatching({
        server: ui.server, email: ui.email, pageUrl,
        password: msg.password,
        twoFactorToken: msg.twoFactorToken,
        twoFactorProvider: msg.twoFactorProvider });
      if (res.need2fa) return { need2fa: res.need2fa };
      // Bitwarden TOTP: turn the fetched secret into the current
      // code here; only the code reaches the page, never the secret.
      if (res.items) for (const item of res.items) {
        if (item.totpSecret) {
          try {
            const parsed = Core.parseTotp(item.totpSecret);
            const { code, secondsRemaining } =
              await Core.totpCode(parsed);
            item.totpCode = code;
            item.totpSecondsRemaining = secondsRemaining;
          } catch { /* unusable secret: no code, said by absence */ }
          delete item.totpSecret;
        }
      }
      fetchedBitwarden = { tabId: pendingFill.tabId, url: pageUrl,
        items: (res.items || []).slice(0, 50),
        expires: Date.now() + 5 * 60000 };
      return { fetched: fetchedBitwarden.items.length,
        skippedOrg: res.skippedOrg || 0,
        host: pendingFill.host };
    }
    case "content:bitwardenFill": {
      if (sender.tab && sender.tab.incognito)
        throw new Error("Password fill is off in private windows.");
      if (await isTorTab(sender.tab))
        throw new Error("Password fill is off in Tor tabs.");
      if (!fetchedBitwarden || fetchedBitwarden.expires < Date.now() ||
          !sender.tab || fetchedBitwarden.tabId !== sender.tab.id)
        throw new Error("Fetch the login again from the Oxide Vault page.");
      const item = fetchedBitwarden.items[Number(msg.index)];
      if (!item || !OxideBitwarden.uriMatches(item.url, sender.tab.url))
        throw new Error("That login does not belong to this site.");
      const out = { username: item.username, password: item.password,
        totpCode: item.totpCode || null };
      fetchedBitwarden = null; // one fill, then wiped
      return out;
    }
    case "content:openVault": {
      const tab = sender.tab || {};
      if (await isTorTab(tab))
        throw new Error("Password fill is off in Tor tabs.");
      const purpose = ["unlock", "bitwarden", "totp"]
        .includes(msg.purpose) ? msg.purpose : "unlock";
      // A stale pill from before a provider switch must not open
      // the wrong flow (or any flow under External).
      const ui = await getUi();
      if (ui.provider === "external")
        throw new Error("An external password manager fills logins " +
          "here. Oxide stores and fills nothing.");
      if (purpose === "bitwarden" && ui.provider !== "bitwarden")
        throw new Error("Bitwarden is not the chosen password " +
          "provider. Choose it in Passwords first.");
      if (purpose !== "bitwarden" && ui.provider !== "oxide")
        throw new Error("The Oxide vault is not the chosen " +
          "password provider. Choose it in Passwords first.");
      if (purpose === "bitwarden" && tab.incognito)
        throw new Error("Bitwarden fetch is off in private windows.");
      let u; try { u = new URL(tab.url || ""); } catch {
        throw new Error("Open the login page first."); }
      const local = ["localhost", "127.0.0.1"].includes(u.hostname);
      if (u.protocol !== "https:" && !local)
        throw new Error("Password fill only works on https sites.");
      pendingFill = { tabId: tab.id, url: tab.url,
        host: u.hostname.toLowerCase(), purpose,
        expires: Date.now() + 5 * 60000 };
      await browser.tabs.create({
        url: browser.runtime.getURL("vault.html#fill"),
        windowId: tab.windowId, active: true });
      return { opened: true, host: pendingFill.host };
    }
    case "content:matches": {
      const ui = await getUi();
      const tab = sender.tab || {};
      if (await isTorTab(tab)) return { provider: "tor", items: [] };
      if (ui.provider === "external") return { provider: "external", items: [] };
      if (ui.provider === "bitwarden") {
        const ready = fetchedBitwarden &&
          fetchedBitwarden.expires > Date.now() &&
          fetchedBitwarden.tabId === tab.id && !tab.incognito
          ? fetchedBitwarden.items.map((i, n) => ({ index: n,
              title: i.title, username: i.username,
              hasTotp: !!i.totpCode })) : [];
        return { provider: "bitwarden", items: ready, email: ui.email };
      }
      const record = await getRecord();
      const items = liveItems
        ? liveItems.filter(i => Core.matchesOrigin(i, tab.url))
          .map((i) => Core.publicItem(i, true))
        : [];
      return { provider: "oxide", exists: !!record, locked: !liveKey,
        items, autoSignin: !!ui.autoSignin && !tab.incognito };
    }
    case "content:fill": {
      if (await isTorTab(sender.tab))
        throw new Error("Password fill is off in Tor tabs.");
      requireUnlocked();
      const item = liveItems.find(i => i.id === msg.id);
      if (!item || !Core.matchesOrigin(item, sender.tab && sender.tab.url))
        throw new Error("That login does not belong to this site.");
      return { username: item.username, password: item.password };
    }
    case "content:totpMatches": {
      // Site is asking for a 2FA code. Report only whether a matching
      // login with TOTP exists — no code, no secret, until user taps.
      const ui = await getUi();
      const tab = sender.tab || {};
      if (ui.provider !== "oxide" || tab.incognito ||
          await isTorTab(tab))
        return { provider: ui.provider, items: [] };
      const record = await getRecord();
      const items = liveItems
        ? liveItems.filter(i => i.totp && Core.matchesOrigin(i, tab.url))
            .map((i) => Core.publicItem(i, true))
        : [];
      return { provider: "oxide", exists: !!record, locked: !liveKey, items };
    }
    case "content:totpFill": {
      // User tapped Fill code. Vault must be unlocked and the login
      // must belong to this tab's real origin. Only the current code
      // (and its countdown) leaves the background — never the secret.
      requireUnlocked();
      if (sender.tab && sender.tab.incognito)
        throw new Error("TOTP fill is off in private windows.");
      if (await isTorTab(sender.tab))
        throw new Error("TOTP fill is off in Tor tabs.");
      const item = liveItems.find(i => i.id === msg.id);
      if (!item || !item.totp ||
          !Core.matchesOrigin(item, sender.tab && sender.tab.url))
        throw new Error("That code does not belong to this site.");
      const { code, secondsRemaining } = await Core.totpCode(item.totp);
      return { code, secondsRemaining, period: item.totp.period || 30 };
    }
    case "content:saveCandidate": {
      const ui = await getUi();
      const tab = sender.tab || {};
      if (ui.provider !== "oxide" || ui.saveMode === "Never" ||
          tab.incognito || await isTorTab(tab))
        return { saved: false };
      const host = Core.hostOf(tab.url);
      let page; try { page = new URL(tab.url || ""); } catch { page = null; }
      const local = page && ["localhost", "127.0.0.1"].includes(page.hostname);
      if (!host || !page || (page.protocol !== "https:" && !local) ||
          (ui.neverSites || []).some(s => Core.hostOf(s) === host))
        return { saved: false };
      const candidate = { title: host,
        url: page.protocol + "//" + page.host,
        username: String(msg.username || "").slice(0, 500),
        password: String(msg.password || "").slice(0, 4096) };
      if (!candidate.password) return { saved: false };
      if (liveItems) {
        const same = liveItems.find(i => Core.hostOf(i.url) === host &&
          i.username === candidate.username);
        if (same && same.password === candidate.password) return { saved: false };
        if (ui.saveMode === "Always") {
          if (same) liveItems[liveItems.indexOf(same)] =
            Core.normalizeItem(candidate, same);
          else if (liveItems.length < Core.MAX_ITEMS)
            liveItems.push(Core.normalizeItem(candidate));
          else return { saved: false };
          await persistItems();
          notify("oxide-vault-saved", "Login saved",
            "Saved " + (candidate.username || host) + " to your Oxide vault.");
          return { saved: true };
        }
        pendingSave = { item: candidate, updateId: same ? same.id : null,
          expires: Date.now() + 5 * 60000 };
      } else {
        pendingSave = { item: candidate, updateId: null,
          expires: Date.now() + 5 * 60000 };
      }
      notify("oxide-vault-save", "Save this login?",
        "Oxide can save " + (candidate.username || host) +
        " to your encrypted vault. Tap to review — nothing is saved yet.");
      return { saved: false, pending: true };
    }
    default: throw new Error("Unknown vault request.");
  }
}

const wrap = (fn) => (msg, sender, sendResponse) => {
  fn(msg, sender).then(
    (result) => sendResponse({ ok: true, result }),
    (err) => sendResponse({ ok: false, error: String(err && err.message || err) }));
  return true;
};
browser.runtime.onMessage.addListener(wrap(async (msg, sender) => {
  // Extension pages opened in a tab also carry sender.tab; only a
  // sender whose URL is a web page is a content script. Without this
  // the vault unlock page itself was refused as "a web page".
  const isContent = !!sender.tab &&
    !String(sender.url || "").startsWith("moz-extension://");
  if (isContent && !String(msg.type || "").startsWith("content:"))
    throw new Error("Not allowed from a web page.");
  return handle(msg, sender);
}));
if (browser.runtime.onMessageExternal) {
  browser.runtime.onMessageExternal.addListener(wrap(async (msg, sender) => {
    if (sender.id !== "settings@oxide.orin") throw new Error("Not allowed.");
    if (String(msg.type || "").startsWith("content:")) throw new Error("Not allowed.");
    return handle(msg, sender);
  }));
}

// ---- Native Passwords bridge (oxide://passwords) ----
// Privileged Oxide chrome cannot message extension pages directly
// (frame scripts/actors/postMessage do not reach them), so native
// and background exchange ECDH+AES-GCM encrypted request/response
// blobs through storage.local. Master passwords and revealed
// passwords never sit in storage in plaintext; keys are ephemeral
// per background session / per request. Only vault: messages, never
// content: (web-page) messages, are accepted here.
const BRIDGE_PUB = "oxideVaultBridgePub";
const BRIDGE_REQ = "oxideVaultBridgeReq";
const BRIDGE_RES = "oxideVaultBridgeRes";
let bridgeKeys = null;
let bridgeInitPromise = null;
// Chunked: spreading a large ciphertext into fromCharCode throws
// RangeError (vault list/export responses), which used to leave the
// native side waiting for a response that never came.
const b64 = (buf) => { const u = new Uint8Array(buf); let t = "";
  for (let i = 0; i < u.length; i += 0x8000)
    t += String.fromCharCode.apply(null, u.subarray(i, i + 0x8000));
  return btoa(t); };
const unb64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
function bridgeInit() {
  // Memoized promise: two racing inits generated two keypairs and
  // the second overwrote the published pub, so requests encrypted
  // to the first could never be decrypted ("did not answer").
  if (bridgeInitPromise) return bridgeInitPromise;
  bridgeInitPromise = (async () => {
    bridgeKeys = await crypto.subtle.generateKey(
      { name: "ECDH", namedCurve: "P-256" }, true, ["deriveKey"]);
    await bridgePublish();
    return bridgeKeys;
  })().catch((e) => { bridgeInitPromise = null; throw e; });
  return bridgeInitPromise;
}
async function bridgePublish() {
  if (!bridgeKeys) return;
  const pub = await crypto.subtle.exportKey("jwk", bridgeKeys.publicKey);
  await browser.storage.local.set({ [BRIDGE_PUB]: pub });
}
const bridgeUnwrap = (v) => {
  try { return v && v.__json__ ? JSON.parse(v.value) : v; }
  catch { return null; }
};
const bridgeSeen = new Set();
async function bridgeClearReq(id) {
  // Remove only our own request: a newer request may already sit
  // in the single slot and must not be deleted under its sender.
  try {
    const r = await browser.storage.local.get(BRIDGE_REQ);
    const cur = bridgeUnwrap(r[BRIDGE_REQ]);
    if (cur && cur.id === id)
      await browser.storage.local.remove(BRIDGE_REQ);
    return !cur || cur.id === id;
  } catch { return false; }
}
async function bridgeHandle(rawReq) {
  const req = bridgeUnwrap(rawReq);
  if (!req || typeof req.id !== "string" || req.id.length > 128 ||
      typeof req.iv !== "string" || req.iv.length > 64 ||
      typeof req.ct !== "string" || req.ct.length > 4 * 1024 * 1024 ||
      !req.pub || typeof req.pub !== "object" ||
      bridgeSeen.has(req.id)) return;
  bridgeSeen.add(req.id);
  if (bridgeSeen.size > 200)
    bridgeSeen.delete(bridgeSeen.values().next().value);
  let aes = null;
  try {
    const keys = await bridgeInit();
    const peer = await crypto.subtle.importKey("jwk", req.pub,
      { name: "ECDH", namedCurve: "P-256" }, false, []);
    aes = await crypto.subtle.deriveKey(
      { name: "ECDH", public: peer }, keys.privateKey,
      { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
    let msg;
    try {
      const plain = await crypto.subtle.decrypt(
        { name: "AES-GCM", iv: unb64(req.iv) }, aes, unb64(req.ct));
      msg = JSON.parse(new TextDecoder().decode(plain));
    } catch {
      // Encrypted to a stale pub from a previous background session
      // (native read it before this session published its own).
      // The request is unrecoverable, but we CAN answer: republish
      // the current pub and send an encrypted error at once, so
      // native fails fast and a retry uses the fresh key instead
      // of timing out with "did not answer". Un-poison the id and
      // clear the slot so the poll does not loop on it forever.
      bridgeSeen.delete(req.id);
      await bridgePublish().catch(() => {});
      const iv = crypto.getRandomValues(new Uint8Array(12));
      const ct = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, aes,
        new TextEncoder().encode(JSON.stringify({ ok: false,
          error: "Vault was still starting \u2014 try again. " +
            "Nothing was changed." })));
      if (await bridgeClearReq(req.id))
        await browser.storage.local.set({ [BRIDGE_RES]:
          { id: req.id, iv: b64(iv), ct: b64(ct) } });
      return;
    }
    let payload;
    try {
      if (!String(msg.type || "").startsWith("vault:"))
        throw new Error("Not allowed.");
      payload = { ok: true, result: await handle(msg, {}) };
    } catch (e) {
      payload = { ok: false, error: String(e && e.message || e) };
    }
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ct = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, aes,
      new TextEncoder().encode(JSON.stringify(payload)));
    // Do not clobber a newer request's response slot.
    if (await bridgeClearReq(req.id))
      await browser.storage.local.set({ [BRIDGE_RES]:
        { id: req.id, iv: b64(iv), ct: b64(ct) } });
  } catch (e) {
    // Unanswerable request (bad peer key, storage write failed):
    // still republish our current pub and clear the slot, so the
    // native side's retry encrypts to a live key instead of every
    // provider timing out as the same "Vault unavailable".
    bridgeSeen.delete(req.id);
    await bridgePublish().catch(() => {});
    await bridgeClearReq(req.id).catch(() => {});
    throw e;
  }
}
if (browser.storage && browser.storage.onChanged) {
  browser.storage.onChanged.addListener((changes, area) => {
    if (area !== "local" || !changes[BRIDGE_REQ]) return;
    const req = bridgeUnwrap(changes[BRIDGE_REQ].newValue);
    if (req && req.id && req.ct)
      bridgeHandle(req).catch((e) =>
        browser.storage.local.set({ oxideVaultBridgeErr: String(e) }));
  });
}
bridgeInit().catch(() => {});
// Poll fallback: storage.onChanged may not fire for parent-process
// IDB writes even with notifyListeners. Also re-asserts the pub if
// it went missing (storage cleared / leave-sync), so native never
// waits on a pub that will never appear.
let bridgeBusy = false;
setInterval(async () => {
  if (bridgeBusy) return;
  bridgeBusy = true;
  try {
    const r = await browser.storage.local.get([BRIDGE_REQ, BRIDGE_PUB]);
    if (!bridgeUnwrap(r[BRIDGE_PUB]))
      await bridgeInit().then(bridgePublish).catch(() => {});
    const req = bridgeUnwrap(r[BRIDGE_REQ]);
    if (req && req.id && req.ct) await bridgeHandle(req);
  } catch (e) {
    browser.storage.local.set({ oxideVaultBridgeErr: String(e) })
      .catch(() => {});
  } finally { bridgeBusy = false; }
}, 700);
