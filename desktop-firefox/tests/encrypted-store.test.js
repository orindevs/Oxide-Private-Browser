// Oxide encrypted store: encrypt-on-write, ciphertext-only backend.
// Run: node --test tests/encrypted-store.test.js
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const Store = require("../shared/oxide-encrypted-store.js");

const deviceKey = () => crypto.getRandomValues(new Uint8Array(32));
const devStore = (backend = Store.memoryBackend(), key = deviceKey()) =>
  ({ backend, key, store: Store.createStore({ backend, deviceKey: key }) });

test("device-key (HKDF) roundtrip: backend holds only {v,iv,ct}", async () => {
  const { backend, store } = devStore();
  const value = { theme: "dark", secretNote: "pineapple-secret", n: 3,
    list: [1, "two", null, true] };
  const envelope = await store.set("settings", value);
  assert.deepEqual(Object.keys(envelope).sort(), ["ct", "iv", "v"]);
  assert.equal(envelope.v, 1);
  assert.deepEqual(backend.map.get("settings"), envelope);
  const raw = JSON.stringify([...backend.map.values()]);
  assert.ok(!raw.includes("pineapple-secret"), "no plaintext in backend");
  assert.ok(!raw.includes("dark"), "no plaintext values in backend");
  assert.deepEqual(await store.get("settings"), value);
  assert.equal(await store.get("missing"), undefined);
  assert.equal(await store.get("missing", "fallback"), "fallback");
  assert.equal(await store.has("settings"), true);
  assert.deepEqual(await store.keys(), ["settings"], "meta is not a user key");
  // Fresh IV per write: same value re-sealed differs, still decrypts.
  const again = await store.set("settings", value);
  assert.notEqual(again.iv, envelope.iv);
  assert.notEqual(again.ct, envelope.ct);
  assert.deepEqual(await store.get("settings"), value);
  await store.delete("settings");
  assert.equal(await store.get("settings"), undefined);
});

test("password (PBKDF2 600k) reopens; wrong password / wrong mode refused", async () => {
  const backend = Store.memoryBackend();
  const a = Store.createStore({ backend, password: "correct horse battery" });
  await a.set("note", "hello oxide");
  const meta = backend.map.get(Store.META_KEY);
  assert.equal(meta.kdf.name, "PBKDF2");
  assert.equal(meta.kdf.hash, "SHA-256");
  assert.equal(meta.kdf.iterations, 600000);
  assert.equal(Store.PBKDF2_ITERATIONS, 600000);
  assert.ok(meta.kdf.salt && meta.verifier.ct);
  assert.ok(!JSON.stringify([...backend.map.values()]).includes("hello oxide"));
  const b = Store.createStore({ backend, password: "correct horse battery" });
  assert.equal(await b.get("note"), "hello oxide");
  const wrong = Store.createStore({ backend, password: "wrong password!" });
  await assert.rejects(() => wrong.get("note"), /Wrong password/);
  const wrongMode = Store.createStore({ backend, deviceKey: deviceKey() });
  await assert.rejects(() => wrongMode.get("note"), /created with a password/);
  assert.throws(
    () => Store.createStore({ backend, password: "x", deviceKey: deviceKey() }),
    /exactly one/);
  const short = Store.createStore({ backend: Store.memoryBackend(),
    password: "short" });
  await assert.rejects(() => short.set("k", 1), /at least 8 characters/);
});

test("tampered or swapped envelopes do not decrypt (GCM + key-bound AAD)", async () => {
  const { backend, store } = devStore();
  await store.set("a", "value-a");
  await store.set("b", "value-b");
  const envA = backend.map.get("a"), envB = backend.map.get("b");
  backend.map.set("a", envB); // swap: AAD binds ct to its key name
  await assert.rejects(() => store.get("a"), /could not be decrypted/);
  backend.map.set("a", envA);
  const flipped = { ...envA,
    ct: (envA.ct[0] === "A" ? "B" : "A") + envA.ct.slice(1) };
  backend.map.set("a", flipped);
  await assert.rejects(() => store.get("a"), /could not be decrypted/);
  backend.map.set("a", { v: 1, iv: envA.iv }); // malformed envelope
  await assert.rejects(() => store.get("a"), /damaged or not encrypted/);
  assert.equal(await store.get("b"), "value-b");
});

test("migration: encrypt, verify, then delete plaintext; failures keep it", async () => {
  const { backend, store } = devStore();
  const plain = { keep: { token: "plain-token" }, count: 7,
    bad: 10n, already: null };
  // `already` is pre-encrypted in the source: skipped, left untouched.
  const other = devStore();
  plain.already = await other.store.set("already", "sealed elsewhere");
  const result = await store.migratePlaintext(plain);
  assert.deepEqual(result.migrated.sort(), ["count", "keep"]);
  assert.deepEqual(result.skipped, ["already"]);
  assert.deepEqual(result.failed.map((f) => f.key), ["bad"]);
  assert.equal(plain.keep, undefined, "plaintext deleted after verify");
  assert.equal(plain.count, undefined);
  assert.equal(plain.bad, 10n, "failed key keeps its plaintext");
  assert.ok(plain.already, "skipped key untouched");
  assert.deepEqual(await store.get("keep"), { token: "plain-token" });
  assert.equal(await store.get("count"), 7);
  assert.ok(!JSON.stringify([...backend.map.values()]).includes("plain-token"));
  // Map source + explicit key list.
  const map = new Map([["x", 1], ["y", 2]]);
  const r2 = await store.migratePlaintext(map, { keys: ["x"] });
  assert.deepEqual(r2.migrated, ["x"]);
  assert.equal(map.has("x"), false);
  assert.equal(map.get("y"), 2);
});

test("migrateInPlace overwrites plaintext in the same backend", async () => {
  const backend = Store.memoryBackend();
  backend.map.set("legacy", { old: "plaintext-value" });
  const { store } = devStore(backend);
  await store.set("fresh", 1);
  const result = await store.migrateInPlace();
  assert.deepEqual(result.migrated, ["legacy"]);
  assert.deepEqual(result.skipped, ["fresh"], "envelopes are skipped");
  assert.ok(Store.isEnvelope(backend.map.get("legacy")));
  assert.deepEqual(await store.get("legacy"), { old: "plaintext-value" });
  assert.ok(!JSON.stringify([...backend.map.values()])
    .includes("plaintext-value"));
});

test(".oxide export/import: portable blob, no plaintext, conflict guard", async () => {
  const { store } = devStore();
  await store.set("settings", { lang: "ur" });
  await store.set("secret", "export-secret-value");
  const blob = await store.exportOxide("backup-password-1");
  assert.match(Store.suggestedExportName(new Date("2026-12-26T00:00:00Z")),
    /^oxide-backup-2026-12-26\.oxide$/);
  const doc = JSON.parse(blob);
  assert.equal(doc.magic, "OXIDE");
  assert.equal(doc.kdf.iterations, 600000);
  assert.deepEqual(Object.keys(doc.payload).sort(), ["ct", "iv", "v"]);
  assert.ok(!blob.includes("export-secret-value"), "export is ciphertext only");
  // Import into a store with a different device key: re-encrypted locally.
  const target = devStore();
  const wrongPw = devStore();
  await assert.rejects(
    () => wrongPw.store.importOxide(blob, "not-the-password"),
    /Wrong backup password/);
  assert.deepEqual(await wrongPw.store.keys(), [], "failed import wrote nothing");
  const { imported } = await target.store.importOxide(
    new TextEncoder().encode(blob), "backup-password-1");
  assert.deepEqual(imported.sort(), ["secret", "settings"]);
  assert.equal(await target.store.get("secret"), "export-secret-value");
  assert.deepEqual(await target.store.get("settings"), { lang: "ur" });
  await assert.rejects(
    () => target.store.importOxide(blob, "backup-password-1"),
    /would overwrite/);
  await target.store.importOxide(blob, "backup-password-1",
    { overwrite: true });
  await assert.rejects(() => store.exportOxide("short"), /at least 8/);
  await assert.rejects(
    () => target.store.importOxide("{\"hello\":1}", "backup-password-1"),
    /not an Oxide/);
  await assert.rejects(
    () => target.store.importOxide("not json", "backup-password-1"),
    /not an Oxide/);
});

test("wipe erases records + meta and locks the store; backend is reusable", async () => {
  const { backend, store } = devStore();
  await store.set("a", 1);
  await store.set("b", 2);
  await store.wipe();
  assert.equal(backend.map.size, 0, "meta gone too");
  await assert.rejects(() => store.get("a"), /wiped or locked/);
  await assert.rejects(() => store.set("a", 1), /wiped or locked/);
  const fresh = Store.createStore({ backend, deviceKey: deviceKey() });
  await fresh.set("a", "new life");
  assert.equal(await fresh.get("a"), "new life");
  fresh.lock();
  await assert.rejects(() => fresh.get("a"), /wiped or locked/);
});

test("storageLocalBackend adapter + Map backend", async () => {
  const data = { unrelated: "leave me" };
  const fakeStorage = {
    get: async (k) => k === null ? { ...data } : { [k]: data[k] },
    set: async (obj) => { Object.assign(data, obj); },
    remove: async (k) => { delete data[k]; } };
  const backend = Store.storageLocalBackend(fakeStorage, "oxideEnc:");
  const key = deviceKey();
  const store = Store.createStore({ backend, deviceKey: key });
  await store.set("k", "v1");
  assert.ok(data["oxideEnc:k"].ct, "stored prefixed, as envelope");
  assert.deepEqual(await store.keys(), ["k"], "unrelated keys not listed");
  await store.wipe();
  assert.equal(data.unrelated, "leave me", "wipe only touches its prefix");
  assert.deepEqual(Object.keys(data), ["unrelated"]);
  const mapStore = Store.createStore({ backend: new Map(), deviceKey: key });
  await mapStore.set("m", [1, 2]);
  assert.deepEqual(await mapStore.get("m"), [1, 2]);
});

test("validation: keys and JSON-only values", async () => {
  const { store } = devStore();
  await assert.rejects(() => store.set("", 1), /non-empty string/);
  await assert.rejects(() => store.set("__oxide_x", 1), /reserved/);
  await assert.rejects(() => store.set("k", undefined), /JSON values/);
  await assert.rejects(() => store.set("k", () => 1), /JSON values/);
  await assert.rejects(() => store.set("k", new Uint8Array(3)), /JSON values/);
  await assert.rejects(() => store.set("k", { n: NaN }), /finite/);
  const circular = {}; circular.self = circular;
  await assert.rejects(() => store.set("k", circular), /Circular/);
  assert.equal(await store.get("k"), undefined, "nothing half-written");
  const weak = Store.createStore({ backend: Store.memoryBackend(),
    deviceKey: new Uint8Array(16) });
  await assert.rejects(() => weak.set("k", 1), /at least 32 bytes/);
});

test("module hygiene: WebCrypto only, no filesystem / temp-file path", () => {
  const src = fs.readFileSync(path.join(__dirname, "..", "shared",
    "oxide-encrypted-store.js"), "utf8");
  assert.match(src, /AES-GCM/);
  assert.match(src, /PBKDF2/);
  assert.match(src, /HKDF/);
  assert.match(src, /globalThis\.crypto/);
  for (const banned of ['require("', "require('", "node:fs", "writeFile",
    "createWriteStream",
    "localStorage", "indexedDB", "/tmp"])
    assert.ok(!src.includes(banned), "must not contain " + banned);
});
