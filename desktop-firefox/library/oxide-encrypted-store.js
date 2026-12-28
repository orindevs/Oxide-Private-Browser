// Oxide encrypted store — standalone, encrypt-on-write key/value store.
// AES-256-GCM via WebCrypto (globalThis.crypto), no dependencies, no I/O:
// this module never touches the filesystem, so plaintext is never written
// to a temp file (or anywhere). Callers supply a backend; only ciphertext
// envelopes ever reach it.
//
// Key derivation, pick one at createStore():
//   password  -> PBKDF2-HMAC-SHA256, 600,000 iterations, 16-byte salt
//   deviceKey -> HKDF-SHA256 from >=32 bytes of device key material
//                (Uint8Array/ArrayBuffer, base64 string, or HKDF CryptoKey)
// The salt + KDF params + an encrypted verifier live in one reserved meta
// record in the backend (salt is not secret). Every user value is stored
// as exactly { v, iv, ct } (base64 iv/ct) — nothing else. The record key
// name is bound as GCM additional data, so envelopes cannot be swapped
// between keys. Values must be JSON values (binary: base64 it yourself).
//
//   const store = OxideEncryptedStore.createStore({ backend, password });
//   await store.set("settings", { theme: "dark" }); // encrypts, then writes
//   await store.get("settings");                    // decrypts on read
//
// Backends: canonical { get, set, delete, keys } (sync or async), a Map,
// memoryBackend(), or storageLocalBackend(browser.storage.local, prefix).
// Give the store a dedicated backend/prefix: wipe() erases everything in it.
// Loaded as a plain script in Firefox; also require()-able in Node tests.
"use strict";
const OxideEncryptedStore = (() => {
  const subtle = globalThis.crypto && globalThis.crypto.subtle;
  if (!subtle) throw new Error("WebCrypto is not available here.");
  const enc = new TextEncoder(), dec = new TextDecoder();
  const VERSION = 1;
  const PBKDF2_ITERATIONS = 600000;
  const META_KEY = "__oxide_encrypted_store_meta__";
  const RESERVED_PREFIX = "__oxide_";
  const VERIFIER = "oxide-encrypted-store-v1";
  const HKDF_INFO = "oxide-encrypted-store-v1";
  const EXPORT_MAGIC = "OXIDE";
  const EXPORT_FORMAT = "oxide-encrypted-store";

  const b64 = (buf) => {
    const bytes = new Uint8Array(buf); let s = "";
    for (let i = 0; i < bytes.length; i += 0x8000)
      s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(s);
  };
  const unb64 = (s) => {
    if (typeof s !== "string") throw new Error("That data is damaged.");
    try { return Uint8Array.from(atob(s), (c) => c.charCodeAt(0)); }
    catch { throw new Error("That data is damaged."); }
  };
  const rand = (n) => globalThis.crypto.getRandomValues(new Uint8Array(n));
  const clone = (v) => v === undefined ? undefined
    : JSON.parse(JSON.stringify(v));
  const aad = (key) => enc.encode(VERIFIER + "\0" + key);

  function checkKey(key) {
    if (typeof key !== "string" || !key || key.length > 256)
      throw new Error("A store key must be a non-empty string.");
    if (key.startsWith(RESERVED_PREFIX))
      throw new Error("That store key is reserved for Oxide.");
    return key;
  }
  // Strict JSON-value check: JSON.stringify would silently drop undefined /
  // functions and mangle typed arrays, so refuse them instead of losing data.
  function checkValue(value, seen = new Set(), depth = 0, budget) {
    if (depth > 64) throw new Error("That value is nested too deeply.");
    if (!budget) budget = { n: 1000000, bytes: 16 * 1024 * 1024 };
    if (--budget.n < 0)
      throw new Error("That value is too large.");
    if (typeof value === "string") {
      budget.bytes -= value.length;
      if (budget.bytes < 0) throw new Error("That value is too large.");
      return;
    }
    if (value === null || typeof value === "boolean") return;
    if (typeof value === "number") {
      if (!Number.isFinite(value))
        throw new Error("Only finite numbers can be stored.");
      return;
    }
    if (Array.isArray(value) ||
        (typeof value === "object" &&
         Object.getPrototypeOf(value) === Object.prototype)) {
      if (seen.has(value)) throw new Error("Circular values cannot be stored.");
      seen.add(value);
      for (const v of Object.values(value))
        checkValue(v, seen, depth + 1, budget);
      seen.delete(value);
      return;
    }
    throw new Error("Only JSON values can be stored " +
      "(base64-encode binary data first).");
  }
  const stable = (v) => Array.isArray(v)
    ? "[" + v.map(stable).join(",") + "]"
    : v && typeof v === "object"
      ? "{" + Object.keys(v).sort()
          .map((k) => JSON.stringify(k) + ":" + stable(v[k])).join(",") + "}"
      : JSON.stringify(v);

  async function deriveFromPassword(password, salt, iterations) {
    if (typeof password !== "string" || password.length < 8)
      throw new Error("Use a password of at least 8 characters.");
    const bytes = enc.encode(password);
    try {
      const base = await subtle.importKey("raw", bytes, "PBKDF2", false,
        ["deriveKey"]);
      return await subtle.deriveKey(
        { name: "PBKDF2", hash: "SHA-256", salt, iterations },
        base, { name: "AES-GCM", length: 256 }, false,
        ["encrypt", "decrypt"]);
    } finally { bytes.fill(0); }
  }
  async function deriveFromDeviceKey(deviceKey, salt) {
    let base = deviceKey;
    if (typeof deviceKey === "string") deviceKey = unb64(deviceKey);
    if (deviceKey instanceof ArrayBuffer) deviceKey = new Uint8Array(deviceKey);
    if (deviceKey instanceof Uint8Array) {
      if (deviceKey.length < 32)
        throw new Error("A device key must be at least 32 bytes.");
      const copy = new Uint8Array(deviceKey); // zero our copy, not caller's
      try {
        base = await subtle.importKey("raw", copy, "HKDF", false, ["deriveKey"]);
      } finally { copy.fill(0); }
    }
    if (!base || typeof base !== "object" || base.type !== "secret")
      throw new Error("Pass a device key as bytes, base64, or an HKDF CryptoKey.");
    return subtle.deriveKey(
      { name: "HKDF", hash: "SHA-256", salt, info: enc.encode(HKDF_INFO) },
      base, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
  }
  async function seal(key, recordKey, plaintext) {
    const iv = rand(12); // fresh random IV per write, never reused
    const ct = await subtle.encrypt(
      { name: "AES-GCM", iv, additionalData: aad(recordKey) },
      key, enc.encode(plaintext));
    return { v: VERSION, iv: b64(iv), ct: b64(ct) };
  }
  async function open(key, recordKey, envelope) {
    if (!envelope || envelope.v !== VERSION ||
        typeof envelope.iv !== "string" || typeof envelope.ct !== "string" ||
        envelope.iv.length > 64 || envelope.ct.length > 24 * 1024 * 1024)
      throw new Error("That stored data is damaged or not encrypted.");
    let ivBytes;
    try { ivBytes = unb64(envelope.iv); } catch {
      throw new Error("That stored data is damaged or not encrypted.");
    }
    if (ivBytes.length !== 12)
      throw new Error("That stored data is damaged or not encrypted.");
    try {
      const pt = await subtle.decrypt(
        { name: "AES-GCM", iv: ivBytes,
          additionalData: aad(recordKey) },
        key, unb64(envelope.ct));
      return dec.decode(pt);
    } catch {
      throw new Error("That stored data could not be decrypted " +
        "(wrong password/device key, or it was changed).");
    }
  }
  const isEnvelope = (v) => !!v && typeof v === "object" &&
    v.v === VERSION && typeof v.iv === "string" &&
    typeof v.ct === "string" && Object.keys(v).length === 3;

  /* ---------------- backends ---------------- */
  function memoryBackend() {
    const map = new Map();
    return { map, // ciphertext only; exposed for inspection/tests
      get: (k) => clone(map.get(k)),
      set: (k, v) => { map.set(k, clone(v)); },
      delete: (k) => { map.delete(k); },
      keys: () => [...map.keys()] };
  }
  // Adapt browser.storage.local (or any {get,set,remove} like it).
  function storageLocalBackend(storage, prefix = "oxideEnc:") {
    if (!storage || !storage.get || !storage.set || !storage.remove)
      throw new Error("storageLocalBackend needs a storage.local-like object.");
    return {
      async get(k) { const r = await storage.get(prefix + k);
        return clone(r && r[prefix + k]); },
      async set(k, v) { await storage.set({ [prefix + k]: clone(v) }); },
      async delete(k) { await storage.remove(prefix + k); },
      async keys() { const all = await storage.get(null);
        return Object.keys(all || {})
          .filter((k) => k.startsWith(prefix))
          .map((k) => k.slice(prefix.length)); } };
  }
  function normalizeBackend(backend) {
    if (backend instanceof Map) {
      const map = backend;
      return { get: (k) => clone(map.get(k)),
        set: (k, v) => { map.set(k, clone(v)); },
        delete: (k) => { map.delete(k); },
        keys: () => [...map.keys()] };
    }
    if (backend && backend.get && backend.set &&
        (backend.delete || backend.remove)) {
      const del = backend.delete ? backend.delete.bind(backend)
        : backend.remove.bind(backend);
      if (!backend.keys)
        throw new Error("A backend needs keys() as well as get/set/delete " +
          "(or use storageLocalBackend).");
      return { get: async (k) => clone(await backend.get(k)),
        set: async (k, v) => backend.set(k, clone(v)),
        delete: async (k) => del(k),
        keys: async () => [...(await backend.keys())] };
    }
    throw new Error("Pass a backend: {get,set,delete,keys}, a Map, " +
      "memoryBackend(), or storageLocalBackend(...).");
  }
  // Read/delete/key-listing for a plaintext migration source: canonical
  // backend, Map, or plain object. Values are NOT cloned through JSON here
  // beyond what the source itself does — plaintext stays in memory only.
  function normalizeSource(source) {
    if (source instanceof Map)
      return { get: (k) => source.get(k),
        delete: (k) => { source.delete(k); },
        keys: () => [...source.keys()] };
    if (source && typeof source === "object" && source.get &&
        (source.delete || source.remove))
      return { get: (k) => source.get(k),
        delete: (k) => (source.delete || source.remove).call(source, k),
        keys: async () => source.keys ? [...(await source.keys())] : null };
    if (source && typeof source === "object")
      return { get: (k) => source[k],
        delete: (k) => { delete source[k]; },
        keys: () => Object.keys(source) };
    throw new Error("Pass a plaintext source: object, Map, or {get,delete,keys}.");
  }

  /* ---------------- store ---------------- */
  function createStore(options = {}) {
    const { password, deviceKey } = options;
    if ((password == null) === (deviceKey == null))
      throw new Error("Pass exactly one of password or deviceKey.");
    const backend = normalizeBackend(options.backend);
    const mode = password != null ? "PBKDF2" : "HKDF";
    let key = null, initPromise = null, dead = false; // dead: wiped/locked

    async function init() {
      if (dead) throw new Error("This encrypted store was wiped or locked. " +
        "Create a new store to use it again.");
      if (key) return;
      if (!initPromise) initPromise = (async () => {
        let meta = await backend.get(META_KEY);
        if (meta == null) {
          const salt = rand(16);
          key = mode === "PBKDF2"
            ? await deriveFromPassword(password, salt, PBKDF2_ITERATIONS)
            : await deriveFromDeviceKey(deviceKey, salt);
          meta = { v: VERSION, kind: "oxide-encrypted-store-meta",
            kdf: mode === "PBKDF2"
              ? { name: "PBKDF2", hash: "SHA-256",
                  iterations: PBKDF2_ITERATIONS, salt: b64(salt) }
              : { name: "HKDF", hash: "SHA-256", info: HKDF_INFO,
                  salt: b64(salt) },
            verifier: await seal(key, META_KEY, VERIFIER) };
          await backend.set(META_KEY, meta);
          return;
        }
        if (!meta.kdf || meta.kdf.name !== mode)
          throw new Error("This store was created with a " +
            (meta.kdf && meta.kdf.name === "PBKDF2" ? "password" : "device key") +
            "; open it the same way.");
        const salt = unb64(meta.kdf.salt);
        if (salt.length < 16 || salt.length > 64)
          throw new Error("This store's encryption settings are damaged.");
        const metaIters = meta.kdf.iterations || PBKDF2_ITERATIONS;
        if (mode === "PBKDF2" && (!Number.isInteger(metaIters) ||
            metaIters < 100000 || metaIters > 2000000))
          throw new Error("This store's encryption settings are damaged.");
        const derived = mode === "PBKDF2"
          ? await deriveFromPassword(password, salt, metaIters)
          : await deriveFromDeviceKey(deviceKey, salt);
        let check;
        try { check = await open(derived, META_KEY, meta.verifier); }
        catch { throw new Error(mode === "PBKDF2"
          ? "Wrong password." : "Wrong device key for this store."); }
        if (check !== VERIFIER)
          throw new Error(mode === "PBKDF2"
            ? "Wrong password." : "Wrong device key for this store.");
        key = derived;
      })().catch((e) => { initPromise = null; key = null; throw e; });
      return initPromise;
    }

    async function set(recordKey, value) {
      checkKey(recordKey); checkValue(value);
      await init();
      const envelope = await seal(key, recordKey, JSON.stringify(value));
      await backend.set(recordKey, envelope); // only {v,iv,ct} is stored
      return clone(envelope);
    }
    async function get(recordKey, fallback) {
      checkKey(recordKey);
      await init();
      const envelope = await backend.get(recordKey);
      if (envelope == null) return fallback;
      return JSON.parse(await open(key, recordKey, envelope));
    }
    async function has(recordKey) {
      checkKey(recordKey); await init();
      return (await backend.get(recordKey)) != null;
    }
    async function remove(recordKey) {
      checkKey(recordKey); await init();
      await backend.delete(recordKey);
    }
    async function keys() {
      await init();
      return (await backend.keys()).filter((k) => k !== META_KEY);
    }

    /* Migration: encrypt -> read back & verify -> only then delete the
       plaintext. A key that fails any step keeps its plaintext and is
       reported in `failed`; the rest still migrate. */
    async function migratePlaintext(source, opts = {}) {
      await init();
      const src = normalizeSource(source);
      let list = opts.keys;
      if (!list) list = await src.keys();
      if (!list) throw new Error("Pass {keys:[...]} — this source cannot list keys.");
      const migrated = [], skipped = [], failed = [];
      for (const recordKey of list) {
        try {
          checkKey(recordKey);
          const plaintext = await src.get(recordKey);
          if (plaintext === undefined) { skipped.push(recordKey); continue; }
          if (isEnvelope(plaintext)) { skipped.push(recordKey); continue; }
          await set(recordKey, plaintext);
          const back = await get(recordKey);
          if (stable(back) !== stable(plaintext))
            throw new Error("Verification failed after encrypting.");
          await src.delete(recordKey); // plaintext deleted last, on purpose
          migrated.push(recordKey);
        } catch (e) {
          failed.push({ key: recordKey,
            error: String(e && e.message || e) });
        }
      }
      return { migrated, skipped, failed };
    }
    /* Same-backend variant: plaintext already sits in this store's backend
       under the final key names. set() overwrites it with the envelope,
       then we verify; there is no separate plaintext copy to delete. */
    async function migrateInPlace(list) {
      await init();
      if (!Array.isArray(list))
        list = (await backend.keys()).filter((k) => k !== META_KEY);
      const migrated = [], skipped = [], failed = [];
      for (const recordKey of list) {
        try {
          checkKey(recordKey);
          const plaintext = await backend.get(recordKey);
          if (plaintext === undefined || isEnvelope(plaintext)) {
            skipped.push(recordKey); continue;
          }
          await set(recordKey, plaintext);
          if (stable(await get(recordKey)) !== stable(plaintext))
            throw new Error("Verification failed after encrypting.");
          migrated.push(recordKey);
        } catch (e) {
          failed.push({ key: recordKey,
            error: String(e && e.message || e) });
        }
      }
      return { migrated, skipped, failed };
    }

    /* .oxide export: one encrypted blob (JSON text) sealed under an export
       password, so it can move to another device/store. Returned in memory
       only — the caller saves this ciphertext as e.g. backup.oxide.
       Plaintext entries exist only in memory during export/import. */
    async function exportOxide(exportPassword) {
      await init();
      const entries = {};
      for (const recordKey of await keys())
        entries[recordKey] = await get(recordKey);
      const salt = rand(16);
      const exportKey = await deriveFromPassword(exportPassword, salt,
        PBKDF2_ITERATIONS);
      const payload = await seal(exportKey, EXPORT_FORMAT,
        JSON.stringify({ exportedAt: new Date().toISOString(), entries }));
      return JSON.stringify({ magic: EXPORT_MAGIC, format: EXPORT_FORMAT,
        v: VERSION,
        kdf: { name: "PBKDF2", hash: "SHA-256",
          iterations: PBKDF2_ITERATIONS, salt: b64(salt) },
        payload }, null, 2);
    }
    async function importOxide(blob, importPassword, opts = {}) {
      await init();
      let text = blob;
      if (blob instanceof ArrayBuffer) text = dec.decode(blob);
      else if (blob instanceof Uint8Array) text = dec.decode(blob);
      if (typeof text !== "string" || text.length > 32 * 1024 * 1024)
        throw new Error("That backup file is too large.");
      let doc;
      try { doc = JSON.parse(text); }
      catch { throw new Error("That is not an Oxide (.oxide) backup file."); }
      if (!doc || doc.magic !== EXPORT_MAGIC ||
          doc.format !== EXPORT_FORMAT || doc.v !== VERSION ||
          !doc.kdf || doc.kdf.name !== "PBKDF2" || !doc.payload)
        throw new Error("That is not an Oxide (.oxide) backup file.");
      const iterations = doc.kdf.iterations;
      if (!Number.isInteger(iterations) ||
          iterations < PBKDF2_ITERATIONS || iterations > 2000000)
        throw new Error("That backup file has unsupported encryption settings.");
      let saltBytes;
      try { saltBytes = unb64(doc.kdf.salt); } catch {
        throw new Error("That backup file has unsupported encryption settings.");
      }
      if (saltBytes.length < 16 || saltBytes.length > 64)
        throw new Error("That backup file has unsupported encryption settings.");
      const importKey = await deriveFromPassword(importPassword,
        saltBytes, iterations);
      let parsed;
      try {
        parsed = JSON.parse(await open(importKey, EXPORT_FORMAT, doc.payload));
      } catch { throw new Error("Wrong backup password, or that file is damaged."); }
      const entries = parsed && parsed.entries;
      if (!entries || typeof entries !== "object" || Array.isArray(entries))
        throw new Error("That backup file is damaged.");
      const list = Object.keys(entries);
      if (list.length > 1000)
        throw new Error("That backup file has too many entries.");
      const budget = { n: 1000000 };
      for (const k of list) {
        checkKey(k); checkValue(entries[k], new Set(), 0, budget);
      }
      if (!opts.overwrite) {
        const existing = new Set(await keys());
        const clash = list.filter((k) => existing.has(k));
        if (clash.length)
          throw new Error("Import would overwrite existing data (" +
            clash.join(", ") + "). Pass {overwrite:true} to replace it.");
      }
      // Snapshot prior envelopes so a mid-import backend failure rolls back
      // instead of leaving a half-imported store.
      const prior = new Map();
      for (const k of list) prior.set(k, await backend.get(k));
      try {
        for (const k of list) await set(k, entries[k]); // re-encrypt locally
      } catch (e) {
        for (const k of list) {
          const old = prior.get(k);
          try {
            if (old == null) await backend.delete(k);
            else await backend.set(k, old);
          } catch { /* best effort */ }
        }
        throw e;
      }
      return { imported: list };
    }

    // Drop the in-memory key; data stays. Reopen by creating a new store.
    function lock() { key = null; initPromise = null; dead = true; }
    // Erase every record + meta, then drop the key. Irreversible.
    async function wipe() {
      let list = [];
      try { list = await backend.keys(); } catch { /* still lock below */ }
      for (const k of list) await backend.delete(k);
      await backend.delete(META_KEY);
      lock();
    }

    return { init, set, get, has, delete: remove, keys,
      migratePlaintext, migrateInPlace, exportOxide, importOxide,
      lock, wipe };
  }

  const suggestedExportName = (date = new Date()) =>
    "oxide-backup-" + date.toISOString().slice(0, 10) + ".oxide";

  return { createStore, memoryBackend, storageLocalBackend, isEnvelope,
    suggestedExportName, VERSION, PBKDF2_ITERATIONS, META_KEY };
})();
if (typeof module !== "undefined" && module.exports)
  module.exports = OxideEncryptedStore;
