// Vault v2 + Windows keychain client tests (helper faked in Node).
// Run: node --test vault/vault-keychain.test.js
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const Core = require("./vault-core.js");
const Keychain = require("./keychain.js");

const item = () => Core.normalizeItem({ title: "GitHub",
  url: "https://github.com", username: "qasim", password: "s3cret!" });

test("vault v2: create/unlock, raw-key unlock, wrong key fails closed", async () => {
  const { record, rawKey } = await Core.createVault("master-password-1",
    [item()]);
  assert.equal(record.v, 2);
  assert.ok(record.wrappedKey && record.keyId);
  assert.ok(!JSON.stringify(record).includes("s3cret!"));
  assert.ok(!JSON.stringify(record).includes(Core.b64(rawKey)),
    "raw key never stored");
  const byPassword = await Core.unlockVault(record, "master-password-1");
  assert.equal(byPassword.items[0].password, "s3cret!");
  const byWindows = await Core.unlockWithRawKey(record, rawKey);
  assert.equal(byWindows.items.length, 1);
  const wrong = new Uint8Array(32).fill(7);
  await assert.rejects(() => Core.unlockWithRawKey(record, wrong),
    /different vault|Windows could not/);
  await assert.rejects(() => Core.unlockVault(record, "wrong-password"),
    /Wrong master password/);
});

test("vault v1 record still unlocks and migrates to v2", async () => {
  // Build a v1 record exactly as the old code did.
  const salt = Core.rand(16);
  const key = await Core.deriveKey("master-password-1", salt, Core.ITERATIONS);
  const v1 = { v: 1,
    kdf: { name: "PBKDF2", hash: "SHA-256", iterations: Core.ITERATIONS },
    salt: Core.b64(salt),
    verifier: await Core.seal(key, "oxide-vault-v1"),
    data: await Core.seal(key, JSON.stringify({ items: [item()] })),
    createdAt: 123 };
  const opened = await Core.unlockVault(v1, "master-password-1");
  assert.equal(opened.items.length, 1);
  assert.equal(opened.rawKey, null, "v1 has no data key to wrap");
  await assert.rejects(
    () => Core.unlockWithRawKey(v1, new Uint8Array(32)),
    /master password once first/);
  const migrated = await Core.migrateRecord(v1, "master-password-1");
  assert.equal(migrated.record.v, 2);
  assert.equal(migrated.record.createdAt, 123);
  assert.equal((await Core.unlockWithRawKey(migrated.record,
    migrated.rawKey)).items.length, 1);
});

test("vault: password change keeps data key (Windows copy stays valid)", async () => {
  const { record, rawKey, key } = await Core.createVault(
    "master-password-1", [item()]);
  const changed = await Core.changePassword(record, [item()],
    "new-password-2", rawKey);
  assert.equal(changed.record.keyId, record.keyId, "same data key");
  assert.equal((await Core.unlockWithRawKey(changed.record, rawKey))
    .items.length, 1);
  await assert.rejects(() => Core.unlockVault(changed.record,
    "master-password-1"), /Wrong master password/);
  assert.ok(key);
  const resealed = await Core.reseal(changed.record, changed.key, []);
  assert.equal((await Core.unlockVault(resealed, "new-password-2"))
    .items.length, 0);
});

// Fake native host with the same contract as the Python helper: the
// "DPAPI" here is a reversible test double — it proves protocol and
// client behaviour only, never real Windows protection.
function fakeHost({ available = true } = {}) {
  const store = new Map();
  return async (host, msg) => {
    assert.equal(host, "oxide_vault_keychain");
    if (msg.op === "status")
      return { ok: true, available, platform: available ? "win32" : "linux",
        dpapi: available, credentialManager: available,
        helloAvailable: false,
        reason: available ? null : "Only available on Windows." };
    if (!available) return { ok: false, error: "Only available on Windows." };
    if (msg.op === "wrap") {
      const wrapped = Buffer.from("dpapi:" + msg.keyId + ":" + msg.key)
        .toString("base64");
      store.set(msg.keyId, wrapped);
      return { ok: true, wrapped, credentialManager: true };
    }
    if (msg.op === "unwrap") {
      const plain = Buffer.from(msg.wrapped, "base64").toString();
      const [, keyId, key] = plain.split(":");
      if (keyId !== msg.keyId)
        return { ok: false, error: "Windows could not unlock this vault." };
      return { ok: true, key };
    }
    if (msg.op === "forget") { store.delete(msg.keyId); return { ok: true }; }
    return { ok: false, error: "unknown op" };
  };
}

test("keychain client: wrap/unwrap round-trip unlocks the vault", async () => {
  const { record, rawKey } = await Core.createVault("master-password-1",
    [item()]);
  const client = Keychain.createClient(fakeHost());
  const status = await client.status();
  assert.equal(status.available, true);
  assert.equal(status.helloAvailable, false, "Hello never claimed");
  const wrapped = await client.wrap(record.keyId, Core.b64(rawKey));
  assert.ok(!wrapped.includes(Core.b64(rawKey)), "stored blob is wrapped");
  const backB64 = await client.unwrap(record.keyId, wrapped);
  const opened = await Core.unlockWithRawKey(record, Core.unb64(backB64));
  assert.equal(opened.items[0].password, "s3cret!");
  assert.equal(await client.forget(record.keyId), true);
});

test("keychain client: unavailable helper + missing host are plain errors", async () => {
  const linux = Keychain.createClient(fakeHost({ available: false }));
  const status = await linux.status();
  assert.equal(status.available, false);
  assert.match(status.reason, /Windows/);
  await assert.rejects(() => linux.wrap("a".repeat(32), "AAAA"),
    /Windows/);
  const missing = Keychain.createClient(async () => {
    throw new Error("No such native application oxide_vault_keychain");
  });
  assert.equal((await missing.status()).available, false);
  await assert.rejects(() => missing.unwrap("a".repeat(32), "AAAA"),
    /not set up on this computer/);
  const garbage = Keychain.createClient(async () => ({ ok: true }));
  await assert.rejects(() => garbage.wrap("a".repeat(32), "AAAA"),
    /unusable reply/);
});
