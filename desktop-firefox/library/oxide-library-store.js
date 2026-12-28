"use strict";
/* Oxide Library encrypted storage glue (Library slice only).
 *
 * readingList, pageWatches, rssFeeds, bookmarkTags and lastWebTab are
 * stored encrypt-on-write via oxide-encrypted-store.js (AES-256-GCM,
 * HKDF-SHA256) in storage.local under the "oxideEnc:" prefix, so only
 * {v,iv,ct} envelopes ever reach storage.local. Plaintext values under
 * the old bare keys are migrated on first run: encrypt, read back and
 * verify, only then delete the plaintext (the store module's
 * migratePlaintext). If an encrypted record already exists, it is the
 * newer copy: it is verified decryptable and the stale plaintext
 * duplicate is deleted. A key whose migration fails keeps its
 * plaintext and reads fall back to it; the next successful set()
 * supersedes and removes it.
 *
 * Device key: 32 random bytes are generated in memory, imported as a
 * NON-EXTRACTABLE HKDF CryptoKey, the bytes are zeroed, and only the
 * CryptoKey object is persisted in IndexedDB (structured clone keeps
 * extractable=false). Raw key bytes are never written to storage.local
 * or IndexedDB. Background page and Library page share the extension
 * origin, so they share this IndexedDB and key. Creation is guarded
 * by IDB add() (first writer wins, losers re-read the winner) and,
 * where available, a Web Lock around key+meta+migration init so the
 * two contexts cannot race the store meta record.
 *
 * Fallback (documented, fail-closed): if IndexedDB is unavailable or
 * refuses to persist a CryptoKey, there is NO raw-byte or plaintext
 * fallback for writes — set() rejects and nothing is written in the
 * clear. Reads still return any not-yet-migrated legacy plaintext so
 * existing data stays visible. Likewise, if the IndexedDB key is
 * lost (e.g. site data cleared without clearing storage.local) the
 * ciphertext is unrecoverable by design; Burn/clear paths must clear
 * both stores together.
 *
 * Loaded as a plain script after oxide-encrypted-store.js in the
 * background page and library.html; require()-able in Node tests with
 * injected fakes.
 */
const OxideLibraryStore = (() => {
  const KEYS = ["readingList", "pageWatches", "rssFeeds",
    "bookmarkTags", "lastWebTab"];
  const PREFIX = "oxideEnc:";
  const DB_NAME = "oxide-library-encrypted-store";
  const DB_STORE = "keys";
  const DB_KEY_ID = "deviceKey";
  const LOCK_NAME = "oxide-library-encrypted-store-init";

  function idbRequest(req) {
    return new Promise((resolve, reject) => {
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error || new Error("IndexedDB failed."));
    });
  }
  function openDb(indexedDB) {
    return new Promise((resolve, reject) => {
      let req;
      try { req = indexedDB.open(DB_NAME, 1); }
      catch (e) { reject(e); return; }
      req.onupgradeneeded = () => {
        if (!req.result.objectStoreNames.contains(DB_STORE))
          req.result.createObjectStore(DB_STORE);
      };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error ||
        new Error("IndexedDB is not available."));
      req.onblocked = () => reject(new Error("IndexedDB is blocked."));
    });
  }
  async function idbGet(indexedDB) {
    const db = await openDb(indexedDB);
    try {
      return await idbRequest(
        db.transaction(DB_STORE, "readonly").objectStore(DB_STORE)
          .get(DB_KEY_ID));
    } finally { db.close(); }
  }
  // add(), not put(): if another context created the key first this
  // rejects with ConstraintError and the caller re-reads the winner,
  // so records are never encrypted under a key that got overwritten.
  async function idbAdd(indexedDB, key) {
    const db = await openDb(indexedDB);
    try {
      await idbRequest(
        db.transaction(DB_STORE, "readwrite").objectStore(DB_STORE)
          .add(key, DB_KEY_ID));
    } finally { db.close(); }
  }

  async function loadOrCreateDeviceKey(indexedDB, cryptoObj) {
    if (!indexedDB)
      throw new Error("IndexedDB is not available; Library data " +
        "cannot be encrypted on this device.");
    const existing = await idbGet(indexedDB);
    if (existing) return existing;
    const bytes = cryptoObj.getRandomValues(new Uint8Array(32));
    let key;
    try {
      key = await cryptoObj.subtle.importKey(
        "raw", bytes, "HKDF", false, ["deriveKey"]);
    } finally { bytes.fill(0); }
    try {
      await idbAdd(indexedDB, key);
      return key;
    } catch (e) {
      if (e && e.name === "ConstraintError") {
        const winner = await idbGet(indexedDB);
        if (winner) return winner;
      }
      throw e; // fail closed: never fall back to raw bytes in storage
    }
  }

  function createLibraryStore(deps = {}) {
    const storage = deps.storage;
    if (!storage || !storage.get || !storage.set || !storage.remove)
      throw new Error("createLibraryStore needs storage.local.");
    const Store = deps.Store ||
      (typeof OxideEncryptedStore !== "undefined" ? OxideEncryptedStore : null);
    if (!Store) throw new Error("oxide-encrypted-store.js is not loaded.");
    const indexedDB = deps.indexedDB !== undefined ? deps.indexedDB
      : (typeof globalThis !== "undefined" ? globalThis.indexedDB : null);
    const cryptoObj = deps.crypto || globalThis.crypto;
    const locks = deps.locks !== undefined ? deps.locks
      : (typeof navigator !== "undefined" ? navigator.locks : null);

    let store = null, readyPromise = null, migration = null;

    async function migrate() {
      const result = { migrated: [], skipped: [], failed: [] };
      const source = {
        get: async (k) => (await storage.get(k))[k],
        delete: (k) => storage.remove(k),
      };
      for (const key of KEYS) {
        const plain = (await storage.get(key))[key];
        if (plain === undefined) { result.skipped.push(key); continue; }
        try {
          if (await store.has(key)) {
            await store.get(key); // verify the encrypted copy decrypts
            await storage.remove(key); // stale plaintext duplicate
            result.migrated.push(key);
          } else {
            // Encrypt -> read back & verify -> delete plaintext.
            const r = await store.migratePlaintext(source, { keys: [key] });
            result.migrated.push(...r.migrated);
            result.skipped.push(...r.skipped);
            result.failed.push(...r.failed);
          }
        } catch (e) {
          result.failed.push({ key,
            error: String((e && e.message) || e) });
        }
      }
      return result;
    }

    async function init() {
      const deviceKey = await loadOrCreateDeviceKey(indexedDB, cryptoObj);
      store = Store.createStore({
        backend: Store.storageLocalBackend(storage, PREFIX),
        deviceKey,
      });
      await store.init(); // creates/verifies meta under the init lock
      migration = await migrate();
    }
    function ready() {
      if (!readyPromise) {
        readyPromise = (locks && locks.request
          ? locks.request(LOCK_NAME, init)
          : init()
        ).catch((e) => { readyPromise = null; store = null; throw e; });
      }
      return readyPromise;
    }
    function checkKey(key) {
      if (!KEYS.includes(key))
        throw new Error("Not an encrypted Library key: " + key);
    }
    async function plaintext(key) {
      return (await storage.get(key))[key];
    }
    async function get(key, fallback) {
      checkKey(key);
      try {
        await ready();
        const value = await store.get(key);
        if (value !== undefined) return value;
      } catch (e) {
        const plain = await plaintext(key).catch(() => undefined);
        if (plain !== undefined) return plain; // legacy, not yet migrated
        throw e;
      }
      const plain = await plaintext(key); // migration failed for this key
      return plain !== undefined ? plain : fallback;
    }
    async function set(key, value) {
      checkKey(key);
      await ready(); // fail closed: no plaintext write if key unavailable
      await store.set(key, value); // encrypt-on-write, envelope only
      // Supersede any legacy plaintext copy left by a failed migration.
      await storage.remove(key).catch(() => {});
    }
    return { KEYS, PREFIX, ready, get, set,
      get migration() { return migration; } };
  }

  // Convenience for the background page / library.html.
  function forApi(api) {
    return createLibraryStore({ storage: api.storage.local });
  }

  return { KEYS, PREFIX, DB_NAME, createLibraryStore, forApi,
    loadOrCreateDeviceKey };
})();
if (typeof module !== "undefined" && module.exports)
  module.exports = OxideLibraryStore;
