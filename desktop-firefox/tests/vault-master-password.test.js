// Desktop Vault = master password only (Qasim, 2026-12-26).
// No fingerprint / Windows Hello required, Hello/DPAPI stub never
// blocks unlock. Run: node --test tests/vault-master-password.test.js
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const Core = require("../vault/vault-core.js");
const read = (f) => fs.readFileSync(path.join(__dirname, "..", f), "utf8");
const item = () => Core.normalizeItem({ title: "GitHub",
  url: "https://github.com", username: "qasim", password: "s3cret!" });

test("create -> lock-state record -> unlock with master password only", async () => {
  const { record } = await Core.createVault("master-password-1", [item()]);
  assert.ok(!JSON.stringify(record).includes("s3cret!"),
    "only ciphertext stored");
  const opened = await Core.unlockVault(record, "master-password-1");
  assert.equal(opened.items[0].password, "s3cret!");
});

test("wrong master password fails with a plain error", async () => {
  const { record } = await Core.createVault("master-password-1", []);
  await assert.rejects(() => Core.unlockVault(record, "wrong-password"),
    /^Error: Wrong master password\.$/);
  await assert.rejects(() => Core.createVault("short", []),
    /at least 8 characters/);
});

test("change master password: old stops working, new unlocks, items kept", async () => {
  const { record, rawKey } = await Core.createVault("master-password-1",
    [item()]);
  const changed = await Core.changePassword(record, [item()],
    "new-password-2", rawKey);
  await assert.rejects(
    () => Core.unlockVault(changed.record, "master-password-1"),
    /Wrong master password/);
  const opened = await Core.unlockVault(changed.record, "new-password-2");
  assert.equal(opened.items.length, 1);
  await assert.rejects(
    () => Core.changePassword(record, [], "short", rawKey),
    /at least 8 characters/);
});

test("no recovery path: forgotten password cannot open the record", async () => {
  const { record } = await Core.createVault("master-password-1", [item()]);
  for (const guess of ["", "password", "master-password-2"])
    await assert.rejects(() => Core.unlockVault(record, guess),
      /Wrong master password|at least/);
  const html = read("vault/vault.html");
  assert.match(html, /cannot recover the vault/);
  assert.match(html, /master password only/);
});

test("unlock UI has no fingerprint/Hello/Windows unlock entry point", () => {
  const html = read("vault/vault.html");
  const js = read("vault/vault.js");
  for (const src of [html, js]) {
    assert.ok(!src.includes("windowsUnlockBtn"));
    assert.ok(!src.includes("Unlock with Windows"));
    assert.ok(!src.includes("vault:unlockWithWindows"));
    assert.ok(!src.includes("vault:enableWindowsUnlock"));
  }
  assert.match(html, /no fingerprint or Windows Hello/);
  assert.match(html, /masterPwConfirm/, "create asks twice (no recovery)");
  assert.match(js, /do not match/, "mismatch is a plain error");
});

test("background never probes the Hello/DPAPI helper on unlock path", () => {
  const bg = read("vault/background.js");
  assert.ok(!bg.includes("keychainProbe"), "no helper probe in status");
  assert.ok(!bg.includes("browserClient"), "helper never called");
  assert.match(bg, /Desktop unlocks with your master password only/);
  assert.match(bg, /case "vault:unlockWithWindows":\s*\n\s*throw new Error/,
    "legacy Windows unlock refused plainly");
  assert.match(bg, /storage\.local\.remove\(WINDOWS_KEY\)/,
    "legacy Windows key copy deleted locally");
});

test("vault page in a tab is not refused as a web page", () => {
  const bg = read("vault/background.js");
  assert.match(bg, /startsWith\("moz-extension:\/\/"\)/,
    "extension-page senders may use vault: messages");
});

test("lock wipes key/items; auto-lock honours the minutes setting", () => {
  const bg = read("vault/background.js");
  assert.match(bg, /liveRawKey\.fill\(0\)/, "raw key wiped on lock");
  assert.match(bg, /liveKey = null; liveRawKey = null; liveItems = null/);
  assert.match(bg, /autoLockMinutes: 15/, "15-minute default");
  assert.match(bg, /mins > 0 && Date\.now\(\) - lastActivity > mins \* 60000\) lock\(true\)/,
    "auto-lock after inactivity; 0 = never");
  assert.match(read("vault/vault.html"), /id="autoLock"/);
});
