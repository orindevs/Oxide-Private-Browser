// Oxide Library encrypted-store wiring: encrypt-on-write for
// readingList/pageWatches/rssFeeds/bookmarkTags/lastWebTab.
// Run: node --test tests/library-encrypted-wiring.test.js
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const root = path.join(__dirname, "..");
const Store = require("../library/oxide-encrypted-store.js");
const LibStore = require("../library/oxide-library-store.js");

function fakeStorage(seed = {}) {
  const data = { ...seed };
  return { data,
    get: async (k) => k === null ? { ...data } : { [k]: data[k] },
    set: async (obj) => { Object.assign(data, obj); },
    remove: async (k) => { delete data[k]; } };
}
// Minimal IndexedDB: one object store, get/add with ConstraintError.
function fakeIndexedDB() {
  const map = new Map(), stores = new Set();
  const request = (fn) => {
    const req = {};
    queueMicrotask(() => {
      try { req.result = fn(); req.onsuccess && req.onsuccess(); }
      catch (e) { req.error = e; req.onerror && req.onerror(); }
    });
    return req;
  };
  return { map,
    open() {
      const req = {};
      const db = {
        objectStoreNames: { contains: (n) => stores.has(n) },
        createObjectStore: (n) => stores.add(n),
        transaction: () => ({ objectStore: () => ({
          get: (k) => request(() => map.get(k)),
          add: (v, k) => request(() => {
            if (map.has(k)) {
              const e = new Error("key exists"); e.name = "ConstraintError";
              throw e;
            }
            map.set(k, v); return k;
          }),
        }) }),
        close() {},
      };
      queueMicrotask(() => {
        req.result = db;
        if (req.onupgradeneeded) req.onupgradeneeded();
        req.onsuccess && req.onsuccess();
      });
      return req;
    } };
}
const make = (storage, indexedDB) => LibStore.createLibraryStore(
  { storage, indexedDB, Store, locks: null });
const URL1 = "https://secret-example.test/private-article?token=abc123";

test("save: no plaintext URL/title in backend, envelope under oxideEnc:", async () => {
  const storage = fakeStorage(), idb = fakeIndexedDB();
  const lib = make(storage, idb);
  const reading = [{ id: "1", title: "Secret Article Title", url: URL1,
    addedAt: 1, read: false }];
  await lib.set("readingList", reading);
  await lib.set("lastWebTab", { title: "Secret Article Title", url: URL1,
    favIconUrl: "" });
  const raw = JSON.stringify(storage.data);
  assert.ok(!raw.includes(URL1), "no plaintext URL in storage.local");
  assert.ok(!raw.includes("secret-example.test"), "no plaintext host");
  assert.ok(!raw.includes("Secret Article Title"), "no plaintext title");
  assert.equal(storage.data.readingList, undefined, "no bare plaintext key");
  assert.equal(storage.data.lastWebTab, undefined);
  const env = storage.data["oxideEnc:readingList"];
  assert.deepEqual(Object.keys(env).sort(), ["ct", "iv", "v"]);
  assert.ok(Store.isEnvelope(env));
  assert.deepEqual(await lib.get("readingList", []), reading);
  assert.equal((await lib.get("lastWebTab")).url, URL1);
  assert.deepEqual(await lib.get("rssFeeds", []), [], "fallback preserved");
  // A second context (background vs page) with the same IDB + storage
  // reuses the persisted device key and decrypts.
  const lib2 = make(storage, idb);
  assert.deepEqual(await lib2.get("readingList", []), reading);
  // Device key persisted as a non-extractable HKDF CryptoKey, not bytes.
  const persisted = idb.map.get("deviceKey");
  assert.ok(persisted instanceof CryptoKey, "CryptoKey object in IndexedDB");
  assert.equal(persisted.extractable, false);
  assert.equal(persisted.algorithm.name, "HKDF");
  assert.ok(!raw.includes("deviceKey"), "no key material in storage.local");
});

test("migration: plaintext encrypt-verify-delete for all five keys", async () => {
  const seed = {
    readingList: [{ id: "1", title: "T", url: URL1, addedAt: 1, read: true }],
    pageWatches: [{ id: "2", url: URL1, title: "T", intervalMin: 60 }],
    rssFeeds: [{ id: "3", url: "https://secret-example.test/feed.xml",
      title: "F", items: [{ title: "P", link: URL1, date: null }] }],
    bookmarkTags: { bm1: ["secret-tag"] },
    lastWebTab: { title: "T", url: URL1, favIconUrl: "" },
    unrelated: "leave me",
  };
  const storage = fakeStorage(seed), idb = fakeIndexedDB();
  const lib = make(storage, idb);
  await lib.ready();
  for (const k of LibStore.KEYS) {
    assert.equal(storage.data[k], undefined, k + " plaintext deleted");
    assert.ok(Store.isEnvelope(storage.data["oxideEnc:" + k]),
      k + " stored as envelope");
    assert.deepEqual(await lib.get(k), seed[k], k + " roundtrips");
  }
  assert.deepEqual(lib.migration.migrated.sort(), [...LibStore.KEYS].sort());
  assert.deepEqual(lib.migration.failed, []);
  const raw = JSON.stringify(storage.data);
  assert.ok(!raw.includes(URL1) && !raw.includes("secret-tag"),
    "no migrated plaintext left in backend");
  assert.equal(storage.data.unrelated, "leave me");
});

test("stale plaintext beside newer encrypted copy is deleted, encrypted wins", async () => {
  const storage = fakeStorage(), idb = fakeIndexedDB();
  const lib = make(storage, idb);
  await lib.set("readingList", [{ id: "new", url: URL1, title: "New" }]);
  storage.data.readingList = [{ id: "old", url: "https://old.test/", title: "Old" }];
  const lib2 = make(storage, idb);
  await lib2.ready();
  assert.equal(storage.data.readingList, undefined, "stale plaintext removed");
  assert.equal((await lib2.get("readingList", []))[0].id, "new");
});

test("fallback is fail-closed: no IndexedDB, no plaintext write", async () => {
  const storage = fakeStorage({ readingList: [{ id: "1", url: URL1 }] });
  const lib = make(storage, null);
  await assert.rejects(
    () => lib.set("readingList", [{ id: "2", url: "https://x.test/" }]),
    /IndexedDB is not available/);
  assert.deepEqual(storage.data.readingList, [{ id: "1", url: URL1 }],
    "legacy plaintext untouched, nothing new written in the clear");
  assert.equal(storage.data["oxideEnc:readingList"], undefined);
  // Reads still surface not-yet-migrated legacy plaintext.
  assert.deepEqual(await lib.get("readingList", []),
    [{ id: "1", url: URL1 }]);
});

test("wiring: copied module, manifest + html order, no direct plaintext access", () => {
  const shared = fs.readFileSync(path.join(root,
    "shared/oxide-encrypted-store.js"), "utf8");
  const copied = fs.readFileSync(path.join(root,
    "library/oxide-encrypted-store.js"), "utf8");
  assert.equal(copied, shared, "library copy is verbatim shared module");
  const manifest = JSON.parse(fs.readFileSync(path.join(root,
    "library/manifest.json"), "utf8"));
  assert.deepEqual(manifest.background.scripts.slice(0, 2),
    ["oxide-encrypted-store.js", "oxide-library-store.js"]);
  const html = fs.readFileSync(path.join(root, "library/library.html"), "utf8");
  assert.ok(html.indexOf("oxide-encrypted-store.js") <
    html.indexOf("oxide-library-store.js") &&
    html.indexOf("oxide-library-store.js") < html.indexOf("library.js"),
    "library.html loads store before library.js");
  for (const f of ["library/background.js", "library/library.js"]) {
    const src = fs.readFileSync(path.join(root, f), "utf8");
    // Only direct access allowed: oxideReadingQueue, the transient
    // merge queue into the canonical native oxide.readingList pref
    // (CRIT-08 single store; native cannot decrypt the slice store,
    // and the pref it merges into is the existing canonical copy).
    const direct = src.match(/storage\.local\.(?:get|set)\([^)]*\)/g) || [];
    assert.ok(direct.every((d) => d.includes("oxideReadingQueue")),
      f + " direct storage.local only for oxideReadingQueue: " + direct);
  }
  const both = ["library/background.js", "library/library.js"]
    .map((f) => fs.readFileSync(path.join(root, f), "utf8")).join("\n");
  for (const k of LibStore.KEYS)
    assert.ok(both.includes('libStore.get("' + k + '"') ||
      both.includes('libStore.set("' + k + '"'),
      k + " goes through the encrypted store");
  const libJs = fs.readFileSync(path.join(root, "library/library.js"), "utf8");
  assert.ok(libJs.includes('"oxideEnc:readingList"'),
    "onChanged listens for encrypted keys");
  const glue = fs.readFileSync(path.join(root,
    "library/oxide-library-store.js"), "utf8");
  assert.match(glue, /"oxideEnc:"/);
  assert.match(glue, /importKey\(\s*"raw", bytes, "HKDF", false/);
  assert.match(glue, /migratePlaintext/);
});
