// Oxide Vault core — local encrypted vault (WebCrypto only, no deps).
// PBKDF2-SHA256 (600k) -> AES-GCM-256. Only ciphertext is ever stored.
// Loaded by background.js + vault.html; also require()-able in Node tests.
"use strict";
const OxideVaultCore = (() => {
  const subtle = globalThis.crypto.subtle;
  const enc = new TextEncoder(), dec = new TextDecoder();
  const ITERATIONS = 600000;
  const VERIFIER = "oxide-vault-v1";

  const b64 = (buf) => {
    const bytes = new Uint8Array(buf); let s = "";
    for (let i = 0; i < bytes.length; i += 0x8000)
      s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(s);
  };
  const unb64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
  const rand = (n) => crypto.getRandomValues(new Uint8Array(n));
  const newId = () => b64(rand(12)).replace(/[^A-Za-z0-9]/g, "").slice(0, 16);

  async function deriveKey(password, salt, iterations) {
    const base = await subtle.importKey("raw", enc.encode(password),
      "PBKDF2", false, ["deriveKey"]);
    return subtle.deriveKey(
      { name: "PBKDF2", hash: "SHA-256", salt, iterations },
      base, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
  }
  async function seal(key, plaintext) {
    const iv = rand(12);
    const ct = await subtle.encrypt({ name: "AES-GCM", iv }, key,
      enc.encode(plaintext));
    return { iv: b64(iv), ct: b64(ct) };
  }
  async function open(key, blob) {
    const pt = await subtle.decrypt(
      { name: "AES-GCM", iv: unb64(blob.iv) }, key, unb64(blob.ct));
    return dec.decode(pt);
  }

  /* Record v2: items are sealed under a random 256-bit data key; the
     data key itself is sealed ("wrapped") under the password-derived
     key. That indirection is what lets Windows DPAPI hold a second,
     OS-protected wrapped copy of the same data key for opt-in
     "Unlock with Windows" — the master password keeps working, and
     changing it re-wraps the same data key so the Windows copy stays
     valid. v1 records (password key used directly) still unlock and
     migrate to v2 on password change / enabling Windows unlock.
     rawKey is returned to the background only, held in memory while
     unlocked, and wiped on lock. It is never stored in plaintext. */
  async function keyIdOf(rawKey) {
    const hash = new Uint8Array(await subtle.digest("SHA-256", rawKey));
    return [...hash.slice(0, 16)]
      .map((b) => b.toString(16).padStart(2, "0")).join("");
  }
  const importRawKey = (rawKey) => subtle.importKey("raw", rawKey,
    { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
  async function buildRecord(password, items, rawKey, createdAt) {
    const salt = rand(16);
    const kek = await deriveKey(password, salt, ITERATIONS);
    const key = await importRawKey(rawKey);
    const record = {
      v: 2, kdf: { name: "PBKDF2", hash: "SHA-256", iterations: ITERATIONS },
      salt: b64(salt), keyId: await keyIdOf(rawKey),
      wrappedKey: await seal(kek, b64(rawKey)),
      verifier: await seal(key, VERIFIER),
      data: await seal(key, JSON.stringify({ items })),
      createdAt: createdAt || Date.now(),
    };
    return { record, key, rawKey };
  }
  // Create a fresh vault record (ciphertext only) + return the live key.
  async function createVault(password, items = []) {
    if (!password || password.length < 8)
      throw new Error("Use a master password of at least 8 characters.");
    return buildRecord(password, items, rand(32));
  }
  const MAX_ITEMS = 5000;
  const b64Len = (v) => typeof v === "string" && v.length <= 8 * 1024 * 1024
    && /^[A-Za-z0-9+/=]+$/.test(v) ? Math.floor(v.length * 3 / 4) : -1;
  // A crafted/imported record must not hang unlock (huge KDF) or
  // weaken it (tiny KDF), nor carry unbounded blobs.
  function validateRecord(record) {
    if (!record || (record.v !== 1 && record.v !== 2))
      throw new Error("No Oxide vault on this device yet.");
    const it = record.kdf && record.kdf.iterations;
    if (!Number.isInteger(it) || it < 100000 || it > 2000000)
      throw new Error("That vault backup is not valid.");
    const saltLen = b64Len(record.salt);
    if (saltLen < 16 || saltLen > 64)
      throw new Error("That vault backup is not valid.");
    for (const blob of [record.verifier, record.data, record.wrappedKey]) {
      if (blob == null && record.v === 1) continue;
      if (!blob || b64Len(blob.iv) !== 12 || b64Len(blob.ct) < 16)
        throw new Error("That vault backup is not valid.");
    }
    // Verifier/wrapped-key are tiny by construction; a huge blob in
    // either slot is a crafted record, not a vault.
    if (b64Len(record.verifier.ct) > 128 ||
        (record.wrappedKey && b64Len(record.wrappedKey.ct) > 256))
      throw new Error("That vault backup is not valid.");
    if (b64Len(record.data.ct) > 16 * 1024 * 1024)
      throw new Error("That vault backup is too large.");
  }
  async function openWithKey(record, key, rawKey) {
    let check;
    try { check = await open(key, record.verifier); }
    catch { throw new Error("Wrong master password."); }
    if (check !== VERIFIER) throw new Error("Wrong master password.");
    const items = JSON.parse(await open(key, record.data)).items || [];
    if (!Array.isArray(items) || items.length > MAX_ITEMS)
      throw new Error("That vault backup is not valid.");
    return { key, items, rawKey: rawKey || null,
      keyId: record.keyId || (rawKey ? await keyIdOf(rawKey) : null) };
  }
  // Unlock: returns {key, items, rawKey} or throws (GCM auth).
  async function unlockVault(record, password) {
    validateRecord(record);
    let salt; try { salt = unb64(record.salt); }
    catch { throw new Error("That vault backup is not valid."); }
    const derived = await deriveKey(password, salt,
      record.kdf.iterations);
    if (record.v === 1) return openWithKey(record, derived, null);
    let rawKey;
    try { rawKey = unb64(await open(derived, record.wrappedKey)); }
    catch { throw new Error("Wrong master password."); }
    if (rawKey.length !== 32) throw new Error("Wrong master password.");
    return openWithKey(record, await importRawKey(rawKey), rawKey);
  }
  // Unlock from a raw data key unwrapped by the OS keychain (Windows
  // DPAPI). The verifier still has to pass: a wrong/stale key fails
  // closed and the master password remains the fallback.
  async function unlockWithRawKey(record, rawKey) {
    validateRecord(record);
    if (record.v !== 2)
      throw new Error("Unlock with your master password once first, " +
        "then turn on Unlock with Windows.");
    if (!rawKey || rawKey.length !== 32)
      throw new Error("Windows could not unlock this vault. " +
        "Use your master password.");
    if (record.keyId && (await keyIdOf(rawKey)) !== record.keyId)
      throw new Error("That Windows key belongs to a different vault. " +
        "Use your master password, then turn Unlock with Windows on again.");
    try {
      return await openWithKey(record, await importRawKey(rawKey), rawKey);
    } catch {
      throw new Error("Windows could not unlock this vault. " +
        "Use your master password.");
    }
  }
  // v1 -> v2 (or re-wrap): needs the password, keeps the items.
  async function migrateRecord(record, password) {
    const { items, rawKey } = await unlockVault(record, password);
    const built = await buildRecord(password, items,
      rawKey || rand(32), record.createdAt);
    return { ...built, items };
  }
  async function reseal(record, key, items) {
    return { ...record, data: await seal(key, JSON.stringify({ items })) };
  }
  // With rawKey (unlocked v2) the data key is kept, so a DPAPI-wrapped
  // copy stays valid. Without it a fresh data key is made and any
  // Windows copy must be discarded by the caller.
  async function changePassword(record, items, newPassword, rawKey) {
    if (!newPassword || newPassword.length < 8)
      throw new Error("Use a master password of at least 8 characters.");
    return buildRecord(newPassword, items,
      rawKey && rawKey.length === 32 ? rawKey : rand(32),
      record.createdAt);
  }

  // ---- TOTP (RFC 6238) ----
  // The secret lives only inside the AES-256-GCM sealed items blob.
  // It is shown once, in the paste field at save time, and never
  // returned by any public view afterwards — only the 6-digit code.
  function base32Decode(s) {
    const clean = String(s || "").toUpperCase().replace(/[\s-]/g, "")
      .replace(/=+$/, "");
    if (!clean || /[^A-Z2-7]/.test(clean))
      throw new Error("That TOTP key does not look right. Paste the " +
        "setup key or the otpauth:// link from the website.");
    const alpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    let bits = 0, val = 0; const out = [];
    for (const c of clean) {
      val = (val << 5) | alpha.indexOf(c); bits += 5;
      if (bits >= 8) { out.push((val >>> (bits - 8)) & 0xff); bits -= 8; }
    }
    if (out.length > 256)
      throw new Error("That TOTP key is too long.");
    if (out.length < 10)
      throw new Error("That TOTP key is too short. Paste the full setup key.");
    return new Uint8Array(out);
  }
  const base32Encode = (bytes) => {
    const alpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    let bits = 0, val = 0, out = "";
    for (const b of bytes) {
      val = (val << 8) | b; bits += 8;
      while (bits >= 5) { out += alpha[(val >>> (bits - 5)) & 31]; bits -= 5; }
    }
    if (bits > 0) out += alpha[(val << (5 - bits)) & 31];
    return out;
  };
  // Accepts a raw base32 secret or an otpauth://totp/... URI (QR text).
  function parseTotp(input) {
    const text = String(input || "").trim().slice(0, 2048);
    if (!text) throw new Error("Paste the TOTP setup key or otpauth:// link.");
    let secret = text, digits = 6, period = 30, algorithm = "SHA-1",
      issuer = "", label = "";
    if (/^otpauth:\/\//i.test(text)) {
      let u; try { u = new URL(text); } catch {
        throw new Error("That otpauth:// link does not look right."); }
      if (u.hostname.toLowerCase() !== "totp")
        throw new Error("Only time-based (TOTP) codes are supported.");
      secret = u.searchParams.get("secret") || "";
      digits = parseInt(u.searchParams.get("digits") || "6", 10);
      period = parseInt(u.searchParams.get("period") || "30", 10);
      algorithm = (u.searchParams.get("algorithm") || "SHA1")
        .toUpperCase().replace(/^SHA(1|256|512)$/, "SHA-$1");
      issuer = (u.searchParams.get("issuer") || "").slice(0, 200);
      label = decodeURIComponent(u.pathname.replace(/^\//, "")).slice(0, 200);
    }
    const keyBytes = base32Decode(secret);
    if (![6, 7, 8].includes(digits)) digits = 6;
    if (!(period >= 15 && period <= 120)) period = 30;
    if (!["SHA-1", "SHA-256", "SHA-512"].includes(algorithm))
      algorithm = "SHA-1";
    return { secret: base32Encode(keyBytes), digits, period, algorithm,
      issuer, label };
  }
  async function totpCode(totp, atMs = Date.now()) {
    // Stored values are re-clamped: a crafted record must not make
    // period 0/negative or a huge digit count reach the HMAC math.
    const period = [15, 30, 60, 90, 120].includes(totp.period)
      ? totp.period : 30;
    const digits = [6, 7, 8].includes(totp.digits) ? totp.digits : 6;
    const algorithm = ["SHA-1", "SHA-256", "SHA-512"]
      .includes(totp.algorithm) ? totp.algorithm : "SHA-1";
    const counter = Math.floor(atMs / 1000 / period);
    const msg = new Uint8Array(8);
    let c = counter;
    for (let i = 7; i >= 0; i--) { msg[i] = c & 0xff; c = Math.floor(c / 256); }
    const key = await subtle.importKey("raw", base32Decode(totp.secret),
      { name: "HMAC", hash: algorithm }, false, ["sign"]);
    const mac = new Uint8Array(await subtle.sign("HMAC", key, msg));
    const off = mac[mac.length - 1] & 0x0f;
    const bin = ((mac[off] & 0x7f) << 24) | (mac[off + 1] << 16) |
      (mac[off + 2] << 8) | mac[off + 3];
    const code = String(bin % (10 ** digits)).padStart(digits, "0");
    const secondsRemaining = period - (Math.floor(atMs / 1000) % period);
    return { code, secondsRemaining, period, digits };
  }

  // ---- items ----
  function normalizeItem(raw, existing) {
    const now = Date.now();
    const item = {
      id: existing?.id ||
        (/^[A-Za-z0-9._-]{1,128}$/.test(String(raw.id || ""))
          ? String(raw.id) : newId()),
      title: String(raw.title || "").trim().slice(0, 500),
      url: String(raw.url || "").trim().slice(0, 4096),
      username: String(raw.username || "").slice(0, 500),
      // Edit with a blank password keeps the current one.
      password: String(raw.password || "") ||
        (existing ? existing.password : ""),
      notes: raw.notes == null && existing ? existing.notes :
        String(raw.notes || "").slice(0, 10000),
      // TOTP: raw.totpInput (secret or otpauth://) replaces; blank
      // keeps the saved one; raw.removeTotp deletes it. The parsed
      // secret is sealed with the items blob immediately on persist.
      totp: raw.removeTotp ? null
        : raw.totpInput ? parseTotp(raw.totpInput)
        : raw.totp && raw.totp.secret ? parseTotp(
            "otpauth://totp/x?secret=" + encodeURIComponent(raw.totp.secret) +
            "&digits=" + (raw.totp.digits || 6) +
            "&period=" + (raw.totp.period || 30) +
            "&algorithm=" + String(raw.totp.algorithm || "SHA-1").replace("-", ""))
        : existing ? (existing.totp || null) : null,
      createdAt: existing?.createdAt || raw.createdAt || now,
      updatedAt: now,
    };
    if (!item.title && item.url) item.title = hostOf(item.url) || item.url;
    if (!item.title) throw new Error("Give the login a name or a site address.");
    if (item.password.length > 4096)
      throw new Error("That password is too long to save.");
    if (!item.password) throw new Error("Enter the password to save.");
    return item;
  }
  function hostOf(url) {
    try { return new URL(/^[a-z][a-z0-9+.-]*:/i.test(url) ? url : "https://" + url)
      .hostname.toLowerCase().replace(/^www\./, ""); } catch { return ""; }
  }
  // Fill rule: saved host fills itself and its subdomains, never a parent
  // or sibling. https only (localhost excepted for development).
  // Saved hosts that are public suffixes (com, co.uk, github.io)
  // would match huge numbers of sites; never fill for them.
  const PUBLIC_SUFFIXES = new Set(["com","net","org","io","co","uk","de",
    "co.uk","org.uk","ac.uk","gov.uk","com.au","net.au","org.au","co.nz",
    "com.br","com.cn","com.tw","com.hk","com.sg","co.jp","co.kr","co.in",
    "com.mx","com.ar","com.co","com.pe","com.ve","com.tr","com.pl",
    "github.io","gitlab.io","pages.dev","workers.dev","vercel.app",
    "netlify.app","herokuapp.com","appspot.com","firebaseapp.com",
    "appspot.com","firebaseapp.com",
    "web.app","blogspot.com","wordpress.com","s3.amazonaws.com","azurewebsites.net",
    "cloudfront.net","githubusercontent.com","glitch.me","repl.co","replit.app",
    "surge.sh","now.sh","fly.dev","render.com","onrender.com","railway.app",
    "deno.dev","vercel.dev","netlify.dev","pages.dev","webflow.io","framer.website",
    "notion.site","gitbook.io","readthedocs.io","herokuapp.com","pantheonsite.io",
    "wpengine.com","firebaseapp.com","storage.googleapis.com","blob.core.windows.net",
    "cloudfunctions.net","run.app","a.run.app","workers.dev","r2.dev","trycloudflare.com",
    "ngrok.io","ngrok-free.app","loca.lt","serveo.net","github.dev","gitpod.io",
    "stackblitz.io","codesandbox.io","jsfiddle.net","codepen.io","observablehq.com"]);
  const isPublicSuffixHost = (h) => !h || !h.includes(".") ||
    PUBLIC_SUFFIXES.has(h);
  function matchesOrigin(item, pageUrl) {
    let u; try { u = new URL(pageUrl); } catch { return false; }
    const local = ["localhost", "127.0.0.1"].includes(u.hostname);
    if (u.protocol !== "https:" && !local) return false;
    const saved = hostOf(item.url);
    if (!saved || (isPublicSuffixHost(saved) &&
        !["localhost", "127.0.0.1"].includes(saved))) return false;
    // Exact effective-port match: a login saved for :8443 must not
    // fill the service on :443 (or another local service entirely).
    let savedPort = "";
    try { savedPort = new URL(/^[a-z][a-z0-9+.-]*:/i.test(item.url)
      ? item.url : "https://" + item.url).port; } catch { return false; }
    const eff = (port, proto) => port || (proto === "http:" ? "80" : "443");
    if (eff(savedPort, "https:") !== eff(u.port, u.protocol)) return false;
    const host = u.hostname.toLowerCase().replace(/^www\./, "");
    return host === saved || host.endsWith("." + saved);
  }
  const searchItems = (items, q) => {
    const needle = String(q || "").trim().toLowerCase();
    const list = [...items].sort((a, b) => a.title.localeCompare(b.title));
    if (!needle) return list;
    return list.filter((i) => [i.title, i.url, i.username]
      .some((f) => f.toLowerCase().includes(needle)));
  };
  // Public view: never carries the password or the TOTP secret —
  // only that a TOTP exists. The secret is never shown again after save.
  const publicItem = (i, forContent) => ({ id: i.id, title: i.title,
    url: i.url, username: i.username,
    ...(forContent ? {} : { notes: i.notes }),
    updatedAt: i.updatedAt,
    hasTotp: !!i.totp,
    totpIssuer: i.totp ? (i.totp.issuer || "") : "" });

  function generatePassword({ length = 20, symbols = true } = {}) {
    const sets = ["abcdefghijkmnpqrstuvwxyz", "ABCDEFGHJKLMNPQRSTUVWXYZ",
      "23456789", ...(symbols ? ["!@#$%^&*()-_=+[]{}"] : [])];
    const all = sets.join("");
    const pick = (set) => { // rejection sampling, no modulo bias
      const limit = 256 - (256 % set.length); let v;
      do { v = rand(1)[0]; } while (v >= limit);
      return set[v % set.length];
    };
    const chars = sets.map(pick);
    const wanted = Math.min(128, Math.max(8,
      Number.isFinite(length) ? Math.floor(length) : 20));
    while (chars.length < wanted) chars.push(pick(all));
    for (let i = chars.length - 1; i > 0; i--) { // Fisher-Yates
      const j = Math.floor((rand(2)[0] * 256 + rand(1)[0]) / 65536 * (i + 1)) % (i + 1);
      [chars[i], chars[j]] = [chars[j], chars[i]];
    }
    return chars.join("");
  }

  // CSV import (Chrome / Bitwarden export shape). Returns items; caller
  // merges. Quoted fields with commas/newlines handled.
  function parseCsv(text) {
    text = String(text || "");
    if (text.length > 8 * 1024 * 1024)
      throw new Error("That CSV file is too large.");
    const rows = []; let row = [], field = "", quoted = false;
    for (let i = 0; i < text.length; i++) {
      const c = text[i];
      if (quoted) {
        if (c === '"' && text[i + 1] === '"') { field += '"'; i++; }
        else if (c === '"') quoted = false;
        else field += c;
      } else if (c === '"') quoted = true;
      else if (c === ",") { row.push(field); field = ""; }
      else if (c === "\n" || c === "\r") {
        if (c === "\r" && text[i + 1] === "\n") i++;
        row.push(field); field = "";
        if (row.some((f) => f !== "")) rows.push(row);
        row = [];
      } else field += c;
    }
    row.push(field);
    if (row.some((f) => f !== "")) rows.push(row);
    if (!rows.length) return [];
    const head = rows[0].map((h) => h.trim().toLowerCase());
    const col = (...names) => head.findIndex((h) => names.includes(h));
    const ci = { title: col("name", "title"), url: col("url", "login_uri", "website"),
      username: col("username", "login_username", "user"),
      password: col("password", "login_password"), notes: col("note", "notes") };
    if (ci.password < 0) throw new Error("That CSV has no password column.");
    if (rows.length > MAX_ITEMS + 1)
      throw new Error("That CSV has too many logins.");
    return rows.slice(1).filter((r) => r[ci.password])
      .map((r) => normalizeItem({
        title: ci.title >= 0 ? r[ci.title] : "", url: ci.url >= 0 ? r[ci.url] : "",
        username: ci.username >= 0 ? r[ci.username] : "",
        password: r[ci.password], notes: ci.notes >= 0 ? r[ci.notes] : "",
      }));
  }

  return { ITERATIONS, b64, unb64, rand, deriveKey, seal, open, createVault,
    unlockVault, unlockWithRawKey, migrateRecord, keyIdOf,
    reseal, changePassword, normalizeItem, hostOf,
    matchesOrigin, searchItems, publicItem, generatePassword, parseCsv,
    isPublicSuffixHost, validateRecord, MAX_ITEMS,
    parseTotp, totpCode, base32Decode, base32Encode };
})();
if (typeof module !== "undefined" && module.exports)
  module.exports = OxideVaultCore;
