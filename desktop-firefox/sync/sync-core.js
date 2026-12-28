// Oxide Sync core — encrypted export/import + pairing-code helpers.
// PBKDF2-SHA256 (600k) -> AES-GCM-256, same family as the Vault.
// No server, no account: a file you move, or a direct Wi-Fi channel.
"use strict";
const OxideSyncCore = (() => {
  const subtle = globalThis.crypto.subtle;
  const enc = new TextEncoder(), dec = new TextDecoder();
  const ITERATIONS = 600000;
  const b64 = (buf) => { const b = new Uint8Array(buf); let s = "";
    for (let i = 0; i < b.length; i += 0x8000)
      s += String.fromCharCode.apply(null, b.subarray(i, i + 0x8000));
    return btoa(s); };
  const unb64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
  const b64url = (text) => b64(enc.encode(text))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  const unb64url = (s) => dec.decode(unb64(
    s.replace(/-/g, "+").replace(/_/g, "/") +
    "=".repeat((4 - s.length % 4) % 4)));

  async function deriveKey(passphrase, salt, iterations) {
    const base = await subtle.importKey("raw", enc.encode(passphrase),
      "PBKDF2", false, ["deriveKey"]);
    return subtle.deriveKey({ name: "PBKDF2", hash: "SHA-256", salt, iterations },
      base, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
  }
  async function exportEncrypted(payload, passphrase) {
    if (!passphrase || passphrase.length < 8)
      throw new Error("Use an export passphrase of at least 8 characters.");
    const salt = crypto.getRandomValues(new Uint8Array(16));
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const key = await deriveKey(passphrase, salt, ITERATIONS);
    const ct = await subtle.encrypt({ name: "AES-GCM", iv }, key,
      enc.encode(JSON.stringify(payload)));
    return JSON.stringify({ oxideSync: 1,
      ...(payload.kind === "transfer" ? { oxideTransfer: 1 } : {}),
      exportedAt: payload.exportedAt,
      deviceName: payload.deviceName,
      kdf: { name: "PBKDF2", hash: "SHA-256", iterations: ITERATIONS },
      salt: b64(salt), iv: b64(iv), data: b64(ct) }, null, 2);
  }
  async function importEncrypted(text, passphrase) {
    if (typeof text !== "string" || text.length > 16 * 1024 * 1024)
      throw new Error("That sync file is too large.");
    let file; try { file = JSON.parse(text); }
    catch { throw new Error("That file is not an Oxide sync export."); }
    if ((file.oxideSync !== 1 && file.oxideTransfer !== 1) || !file.data)
      throw new Error("That file is not an Oxide export.");
    const iters = file.kdf && file.kdf.iterations;
    if (!Number.isInteger(iters) || iters < 100000 || iters > 2000000)
      throw new Error("That export uses unsupported encryption settings.");
    const b64ok = (v, max) => typeof v === "string" &&
      v.length <= max && /^[A-Za-z0-9+/]+={0,2}$/.test(v);
    if (!b64ok(file.salt, 128) || !b64ok(file.iv, 64) ||
        !b64ok(file.data, 12 * 1024 * 1024))
      throw new Error("That file is not an Oxide sync export.");
    let saltBytes, ivBytes;
    try { saltBytes = unb64(file.salt); ivBytes = unb64(file.iv); }
    catch { throw new Error("That file is not an Oxide sync export."); }
    if (saltBytes.length < 16 || saltBytes.length > 64 ||
        ivBytes.length !== 12)
      throw new Error("That export uses unsupported encryption settings.");
    const key = await deriveKey(passphrase, saltBytes, iters);
    let plain;
    try {
      plain = await subtle.decrypt({ name: "AES-GCM", iv: ivBytes },
        key, unb64(file.data));
    } catch { throw new Error("Wrong passphrase, or the file is damaged."); }
    const payload = JSON.parse(dec.decode(plain));
    validatePayload(payload);
    return payload;
  }
  function validatePayload(p) {
    if (!p || p.v !== 1) throw new Error("Unsupported sync payload.");
    for (const k of ["bookmarks", "history", "tabs"])
      if (p[k] !== undefined && !Array.isArray(p[k]))
        throw new Error("Damaged sync payload (" + k + ").");
    if ((p.bookmarks || []).length > 10000 ||
        (p.history || []).length > 5000 || (p.tabs || []).length > 200)
      throw new Error("That sync payload is too large to move safely.");
    return p;
  }
  const counts = (p) => ({ bookmarks: (p.bookmarks || []).length,
    history: (p.history || []).length, tabs: (p.tabs || []).length,
    settings: !!(p.settings && (p.settings.toggles || p.settings.native)),
    shortcuts: (p.shortcuts || []).length,
    readingList: (p.readingList || []).length,
    shieldExceptions: (p.shieldExceptions || []).length,
    sendToDevice: (p.sendToDevice || []).length,
    totp: (p.totpItems || []).length,
    vault: !!p.vaultRecord,
    deviceName: p.deviceName || "Another device", exportedAt: p.exportedAt });

  // Pairing codes: the WebRTC offer/answer itself, base64url-wrapped.
  // Nothing is invented — the code is the real session description.
  const encodeCode = (obj) => "OXIDE-SYNC-1." + b64url(JSON.stringify(obj));
  function decodeCode(text) {
    const clean = String(text || "").trim().replace(/\s+/g, "");
    if (clean.length > 1024 * 1024)
      throw new Error("That pairing code is too large.");
    if (!clean.startsWith("OXIDE-SYNC-1."))
      throw new Error("That does not look like an Oxide pairing code.");
    let obj; try { obj = JSON.parse(unb64url(clean.slice(13))); }
    catch { throw new Error("That pairing code is damaged — copy it again in full."); }
    if (!obj || typeof obj.sdp !== "string" || obj.sdp.length > 262144 ||
        !["offer", "answer"].includes(obj.kind))
      throw new Error("That pairing code is not usable.");
    return obj;
  }
  const fingerprintOf = (sdp) => {
    const m = String(sdp || "").match(/a=fingerprint:\S+\s+([0-9A-Fa-f:]+)/);
    return m ? m[1].toUpperCase() : "";
  };
  // Short authentication string both devices show: derived from both
  // DTLS fingerprints, so a swapped code shows a different number.
  async function sasCode(localSdp, remoteSdp) {
    const pair = [fingerprintOf(localSdp), fingerprintOf(remoteSdp)].sort().join("|");
    const hash = new Uint8Array(await subtle.digest("SHA-256", enc.encode(pair)));
    const n = ((hash[0] << 24) | (hash[1] << 16) | (hash[2] << 8) | hash[3]) >>> 0;
    return String(n % 1000000).padStart(6, "0");
  }
  // Bookmark merge plan: skip URLs already present anywhere.
  function planBookmarks(incoming, existingUrls) {
    const seen = new Set(existingUrls);
    const add = []; let skipped = 0;
    for (const b of incoming || []) {
      if (!b.url || seen.has(b.url)) { skipped++; continue; }
      seen.add(b.url); add.push(b);
    }
    return { add, skipped };
  }

  /* ---- payload hygiene: caps, allowlists, never-sync rules ----
     Applied on BOTH collect (before anything leaves) and apply (never
     trust the peer). Passwords/vault data, private/Tor tabs and
     non-http(s) URLs are dropped, not negotiated. */
  const CAPS = { bookmarks: 10000, history: 5000, tabs: 200,
    shortcuts: 16, readingList: 200, shieldExceptions: 500,
    sendToDevice: 50, containers: 50,
    title: 500, url: 4096, folder: 200, deviceName: 40,
    payloadBytes: 8 * 1024 * 1024 };
  // Plain-language caps/flattening disclosure shown in previews.
  const CAPS_NOTE = "Limits: up to 10,000 bookmarks, 5,000 " +
    "history entries and 200 open tabs move at once. Bookmark " +
    "folders come across as one folder name per bookmark, so " +
    "deeply nested folders are flattened. Private and Tor tabs " +
    "never move.";
  const TOGGLE_KEYS = ["bookmarks", "openTabs", "settings", "shortcuts",
    "readingList", "sendToDevice", "shieldExceptions", "history", "totp"];
  const cleanUrl = (raw) => {
    try {
      const u = new URL(String(raw || ""));
      if (u.protocol !== "http:" && u.protocol !== "https:") return null;
      if (/\.onion$/i.test(u.hostname)) return null; // Tor never syncs
      u.username = ""; u.password = ""; // never carry embedded credentials
      const s = u.href;
      return s.length <= CAPS.url ? s : null;
    } catch { return null; }
  };
  const cleanText = (v, max) => String(v ?? "").slice(0, max);
  // Hosts a peer must never make this browser auto-open: loopback,
  // LAN, link-local, CGNAT, multicast/reserved and .local names.
  // (Bookmarks/history are inert data and may keep them.)
  function isPrivateHost(host) {
    const h = String(host || "").toLowerCase().replace(/\.$/, "");
    if (!h || h === "localhost" || h.endsWith(".localhost") ||
        h.endsWith(".local") || h.endsWith(".internal") ||
        h.endsWith(".home.arpa")) return true;
    if (h.includes(":")) { // IPv6 literal (brackets already stripped)
      const x = h.replace(/^\[|\]$/g, "");
      if (x === "::1" || x === "::" || x.startsWith("fe8") ||
          x.startsWith("fe9") || x.startsWith("fea") ||
          x.startsWith("feb") || x.startsWith("fc") ||
          x.startsWith("fd") || x.startsWith("ff")) return true;
      const mapped = x.match(/::ffff:(\d+\.\d+\.\d+\.\d+)$/);
      return mapped ? isPrivateHost(mapped[1]) : false;
    }
    const m = h.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
    if (!m) return false;
    const [a, b] = [Number(m[1]), Number(m[2])];
    return a === 0 || a === 10 || a === 127 || a >= 224 ||
      (a === 100 && b >= 64 && b <= 127) ||
      (a === 169 && b === 254) ||
      (a === 172 && b >= 16 && b <= 31) ||
      (a === 192 && (b === 168 || b === 0)) ||
      (a === 198 && (b === 18 || b === 19 || b === 51)) ||
      (a === 203 && b === 0);
  }
  const isAutoOpenable = (url) => {
    try { return !isPrivateHost(new URL(url).hostname); }
    catch { return false; }
  };
  // Allowlist for real native settings: Shield, appearance, Home
  // choices and Space (container) names/colours/icons. Anything
  // else a peer sends is dropped, never applied blindly.
  const NATIVE_SETTING_KEYS = [
    "oxide.shield.adblock", "oxide.identity.preset",
    "oxide.security.level", "oxide.letterboxing",
    "oxide.doh.enabled", "oxide.doh.strict", "oxide.doh.provider",
    "oxide.webrtc.policy", "oxide.appearance.theme",
    "oxide.accent", "oxide.appearance.corners",
    "oxide.appearance.glass", "oxide.appearance.animations",
    "oxide.appearance.iconSize", "oxide.home.showGreeting",
    "oxide.home.clockFormat", "oxide.home.layout",
    "oxide.home.wallpaper", "oxide.home.wallpaperDim",
    "oxide.home.wallpaperBlur", "oxide.home.showShield",
    "oxide.home.showNowPlaying", "oxide.home.showWeather",
    "oxide.home.shortcutRows",
    "oxide.home.shortcutSize", "oxide.search.default",
    "oxide.search.private", "oxide.translate.engine",
    "oxide.translate.google", "oxide.translate.target",
    "oxide.media.nowplaying", "oxide.share.qr",
    "oxide.screenshot.enabled", "oxide.tabs.vertical",
    "oxide.sleep.minutes",
  ];
  const BOOL_SETTINGS = new Set(["oxide.shield.adblock",
    "oxide.letterboxing", "oxide.doh.enabled", "oxide.doh.strict",
    "oxide.appearance.glass", "oxide.appearance.animations",
    "oxide.home.showGreeting", "oxide.home.showShield",
    "oxide.home.showNowPlaying", "oxide.home.showWeather",
    "oxide.translate.google",
    "oxide.media.nowplaying", "oxide.share.qr",
    "oxide.screenshot.enabled", "oxide.tabs.vertical"]);
  const ENUM_SETTINGS = {
    "oxide.identity.preset": ["balanced", "maximum", "custom"],
    "oxide.security.level": ["standard", "safer", "safest"],
    "oxide.doh.provider": ["cloudflare", "quad9", "mullvad",
      "mullvadAdblock", "adguard", "adguardUnfiltered", "controlD",
      "controlDAds", "nextDns", "google", "openDns", "wikimedia",
      "custom"],
    "oxide.webrtc.policy": ["protected", "proxy", "off"],
    "oxide.appearance.theme": ["system", "dark", "light", "obsidian"],
    "oxide.appearance.corners": ["rounded", "square"],
    "oxide.appearance.iconSize": ["small", "medium", "large"],
    "oxide.home.clockFormat": ["12", "24"],
    "oxide.home.layout": ["center", "left"],
    "oxide.home.wallpaper": ["ember", "photo", "custom", "image",
      "none", "gradient"],
    "oxide.home.shortcutSize": ["small", "medium", "large"],
    "oxide.translate.engine": ["google", "bergamot"],
  };
  const INT_SETTINGS = { "oxide.home.wallpaperDim": [0, 100],
    "oxide.home.wallpaperBlur": [0, 100],
    "oxide.home.shortcutRows": [1, 6],
    "oxide.sleep.minutes": [0, 1440] };
  function cleanNativeSetting(k, v) {
    // Canonical security levels are standard/safer/safest; map the
    // retired strict/maximum spellings instead of storing a level
    // the native applier does not recognise.
    if (k === "oxide.security.level")
      v = { strict: "safer", maximum: "safest" }[v] || v;
    if (BOOL_SETTINGS.has(k)) return typeof v === "boolean" ? v : undefined;
    if (ENUM_SETTINGS[k])
      return ENUM_SETTINGS[k].includes(v) ? v : undefined;
    if (INT_SETTINGS[k]) {
      const n = Number(v);
      return Number.isFinite(n)
        ? Math.min(INT_SETTINGS[k][1],
            Math.max(INT_SETTINGS[k][0], Math.round(n))) : undefined;
    }
    if (k === "oxide.accent")
      return /^#[0-9a-f]{6}$/i.test(String(v || "")) ? v : undefined;
    if (k === "oxide.search.default" || k === "oxide.search.private")
      return /^[a-z][a-z0-9-]{0,40}$/.test(String(v || "")) ? v : undefined;
    if (k === "oxide.translate.target")
      return /^[a-z]{2,3}(-[A-Za-z]{2,4})?$/.test(String(v || ""))
        ? v : undefined;
    return undefined;
  }
  const PUBLIC_SUFFIXES = new Set(["com","net","org","io","co","uk",
    "co.uk","org.uk","ac.uk","gov.uk","com.au","net.au","org.au",
    "co.nz","com.br","com.cn","com.tw","com.hk","com.sg","co.jp",
    "co.kr","co.in","github.io","gitlab.io","pages.dev","workers.dev",
    "vercel.app","netlify.app","herokuapp.com","appspot.com",
    "firebaseapp.com","web.app","blogspot.com","wordpress.com"]);
  const validHost = (h) => /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/.test(h) &&
    !PUBLIC_SUFFIXES.has(h) && !h.endsWith(".onion");
  function cleanNativeSettings(n) {
    if (!n || typeof n !== "object") return null;
    const out = { prefs: {}, containers: [] };
    const src = (n.prefs && typeof n.prefs === "object") ? n.prefs : {};
    for (const k of NATIVE_SETTING_KEYS) {
      const v = cleanNativeSetting(k, src[k]);
      if (v !== undefined) out.prefs[k] = v;
    }
    for (const c of Array.isArray(n.containers) ? n.containers : []) {
      const name = cleanText(c && c.name, 60).trim();
      if (!name || /^tor$/i.test(name)) continue;
      out.containers.push({ name,
        color: /^[a-z]+$/i.test(String(c.color || ""))
          ? String(c.color).toLowerCase() : "orange",
        icon: /^[a-z]+$/i.test(String(c.icon || ""))
          ? String(c.icon).toLowerCase() : "circle" });
      if (out.containers.length >= CAPS.containers) break;
    }
    return (Object.keys(out.prefs).length || out.containers.length)
      ? out : null;
  }
  function sanitizePayload(p) {
    if (!p || typeof p !== "object") throw new Error("Damaged sync payload.");
    const out = { v: 1,
      ...(p.kind === "transfer" ? { kind: "transfer" } : {}),
      exportedAt: typeof p.exportedAt === "string" ? p.exportedAt.slice(0, 40) : null,
      deviceName: cleanText(p.deviceName || "Another device", CAPS.deviceName),
      bookmarks: [], history: [], tabs: [], settings: null };
    const seenB = new Set();
    for (const b of Array.isArray(p.bookmarks) ? p.bookmarks : []) {
      const url = b && cleanUrl(b.url);
      if (!url || seenB.has(url)) continue;
      seenB.add(url);
      out.bookmarks.push({ title: cleanText(b.title || url, CAPS.title), url,
        folder: cleanText(b.folder || "", CAPS.folder) });
      if (out.bookmarks.length >= CAPS.bookmarks) break;
    }
    const seenH = new Map();
    for (const h of Array.isArray(p.history) ? p.history : []) {
      const url = h && cleanUrl(h.url);
      if (!url) continue;
      const when = Number.isFinite(h.lastVisitTime)
        ? Math.max(946684800000, Math.min(h.lastVisitTime, Date.now()))
        : null;
      const prev = seenH.get(url);
      if (!prev || (when || 0) > (prev.lastVisitTime || 0))
        seenH.set(url, { title: cleanText(h.title || "", CAPS.title), url,
          lastVisitTime: when });
    }
    out.history = [...seenH.values()]
      .sort((a, b) => (b.lastVisitTime || 0) - (a.lastVisitTime || 0))
      .slice(0, CAPS.history);
    const seenT = new Set();
    for (const t of Array.isArray(p.tabs) ? p.tabs : []) {
      // Private/Tor/incognito tabs never sync, whichever side flags them.
      if (!t || t.incognito || t.private || t.tor ||
          t.cookieStoreId === "firefox-private" ||
          /tor/i.test(String(t.cookieStoreId || "")) ||
          t.userContextId === "tor") continue;
      const url = cleanUrl(t.url);
      // Received tabs auto-open here: never let a peer/backup make
      // the browser GET a LAN/router/localhost address.
      if (!url || seenT.has(url) || !isAutoOpenable(url)) continue;
      seenT.add(url);
      out.tabs.push({ title: cleanText(t.title || "", CAPS.title), url });
      if (out.tabs.length >= CAPS.tabs) break;
    }
    // Home shortcuts (Speed Dial), reading list, Shield
    // exceptions and Send-to-Device queue: real fields, capped.
    out.shortcuts = [];
    for (const sc of Array.isArray(p.shortcuts) ? p.shortcuts : []) {
      const url = sc && cleanUrl(sc.url || sc[1]);
      if (!url) continue;
      out.shortcuts.push({ title: cleanText(sc.title || sc[0] || url, 120), url });
      if (out.shortcuts.length >= CAPS.shortcuts) break;
    }
    out.readingList = [];
    const seenR = new Set();
    for (const r of Array.isArray(p.readingList) ? p.readingList : []) {
      const url = r && cleanUrl(r.url);
      if (!url || seenR.has(url)) continue;
      seenR.add(url);
      out.readingList.push({ title: cleanText(r.title || url, CAPS.title),
        url, ts: Number.isFinite(r.ts)
          ? Math.max(946684800000, Math.min(r.ts, Date.now())) : null,
        read: !!r.read });
      if (out.readingList.length >= CAPS.readingList) break;
    }
    out.shieldExceptions = [];
    for (const h of Array.isArray(p.shieldExceptions)
        ? p.shieldExceptions : []) {
      const host = cleanText(h, 253).toLowerCase();
      if (validHost(host) && !out.shieldExceptions.includes(host))
        out.shieldExceptions.push(host);
      if (out.shieldExceptions.length >= CAPS.shieldExceptions) break;
    }
    out.sendToDevice = [];
    for (const t of Array.isArray(p.sendToDevice) ? p.sendToDevice : []) {
      if (!t || t.incognito || t.private || t.tor) continue;
      const url = cleanUrl(t.url);
      if (!url || !isAutoOpenable(url)) continue;
      out.sendToDevice.push({ title: cleanText(t.title || "", CAPS.title),
        url, ts: Number.isFinite(t.ts)
          ? Math.min(t.ts, Date.now()) : null });
      if (out.sendToDevice.length >= CAPS.sendToDevice) break;
    }
    if (p.settings && typeof p.settings === "object") {
      const toggles = {};
      if (p.settings.toggles && typeof p.settings.toggles === "object")
        for (const k of TOGGLE_KEYS)
          if (typeof p.settings.toggles[k] === "boolean")
            toggles[k] = p.settings.toggles[k];
      out.settings = { toggles };
      // Real native settings (Shield/appearance/Home/containers),
      // allowlisted key-by-key in cleanNativeSettings.
      const native = cleanNativeSettings(p.settings.native);
      if (native) out.settings.native = native;
    }
    const vr = cleanVaultRecord(p.vaultRecord);
    if (vr) out.vaultRecord = vr;
    // TOTP exception (Qasim 2026-12-26): passwords never sync, but
    // TOTP secrets sync as encrypted vault items. They ride only
    // inside the AES-256-GCM encrypted payload (export passphrase /
    // ECDH session key), so on the wire/file they are ciphertext.
    // Allowlist shape only; anything else is dropped.
    out.totpItems = [];
    const seenTotp = new Set();
    for (const t of Array.isArray(p.totpItems) ? p.totpItems : []) {
      if (!t || !t.totp || typeof t.totp.secret !== "string") continue;
      const secret = t.totp.secret.toUpperCase().replace(/[\s-]/g, "");
      if (!/^[A-Z2-7]{16,128}$/.test(secret)) continue;
      const host = cleanText(t.host || "", 253).toLowerCase();
      if (!validHost(host)) continue;
      const totpKey = host + "\n" + cleanText(t.username || "", 320);
      if (seenTotp.has(totpKey)) continue;
      seenTotp.add(totpKey);
      out.totpItems.push({ host,
        username: cleanText(t.username || "", 320),
        title: cleanText(t.title || host, CAPS.title),
        totp: { secret,
          digits: [6,7,8].includes(t.totp.digits) ? t.totp.digits : 6,
          period: t.totp.period >= 15 && t.totp.period <= 120 ? t.totp.period : 30,
          algorithm: ["SHA-1","SHA-256","SHA-512"].includes(t.totp.algorithm)
            ? t.totp.algorithm : "SHA-1",
          issuer: cleanText(t.totp.issuer || "", 120) } });
      if (out.totpItems.length >= 1000) break;
    }
    if (enc.encode(JSON.stringify(out)).length > CAPS.payloadBytes)
      throw new Error("That sync payload is too large to move safely.");
    return out;
  }
  /* Vault in a transfer file: ONLY the vault's own encrypted record
     (ciphertext + KDF params), never plaintext items/passwords. Any
     record carrying extra/plaintext fields is dropped whole. Tor
     bridges, sync keys and other secrets have no field here at all:
     sanitizePayload builds an allowlist, so they cannot ride along. */
  const B64 = /^[A-Za-z0-9+/]+={0,2}$/;
  function cleanVaultRecord(r) {
    if (!r || typeof r !== "object" || Array.isArray(r)) return null;
    const allowed = ["v", "kdf", "salt", "keyId", "wrappedKey",
      "verifier", "data", "createdAt"];
    if (Object.keys(r).some((k) => !allowed.includes(k))) return null;
    if (r.v !== 1 && r.v !== 2) return null;
    if (!r.kdf || r.kdf.name !== "PBKDF2" || r.kdf.hash !== "SHA-256" ||
        !Number.isInteger(r.kdf.iterations) ||
        r.kdf.iterations < 100000 || r.kdf.iterations > 2000000)
      return null;
    const blob = (b) => b && typeof b.iv === "string" &&
      typeof b.ct === "string" && B64.test(b.iv) && B64.test(b.ct) &&
      b.iv.length <= 64 && b.ct.length <= 4 * 1024 * 1024 &&
      Object.keys(b).every((k) => k === "iv" || k === "ct");
    if (typeof r.salt !== "string" || !B64.test(r.salt) ||
        r.salt.length > 64 || !blob(r.verifier) || !blob(r.data))
      return null;
    if (r.v === 2 && !blob(r.wrappedKey)) return null;
    const out = { v: r.v, kdf: { name: "PBKDF2", hash: "SHA-256",
        iterations: r.kdf.iterations }, salt: r.salt,
      verifier: { iv: r.verifier.iv, ct: r.verifier.ct },
      data: { iv: r.data.iv, ct: r.data.ct } };
    if (r.v === 2) out.wrappedKey =
      { iv: r.wrappedKey.iv, ct: r.wrappedKey.ct };
    if (typeof r.keyId === "string" && /^[0-9a-f]{32}$/.test(r.keyId))
      out.keyId = r.keyId;
    if (Number.isFinite(r.createdAt)) out.createdAt = r.createdAt;
    return out;
  }
  // Preview shown BEFORE export/import: counts, a few bookmark
  // titles, history span, what is included/excluded. No URLs beyond
  // bookmark titles the user already sees in their own preview.
  function previewPayload(p, existing) {
    const s = sanitizePayload(p);
    const ex = existing || {};
    const times = s.history.map((h) => h.lastVisitTime).filter(Boolean);
    return { ...counts(s), kind: s.kind || "sync",
      sampleBookmarks: s.bookmarks.slice(0, 5).map((b) => b.title),
      folders: [...new Set(s.bookmarks.map((b) => b.folder)
        .filter(Boolean))].slice(0, 8),
      historyFrom: times.length ? Math.min(...times) : null,
      historyTo: times.length ? Math.max(...times) : null,
      settingsKeys: s.settings
        ? [...Object.keys(s.settings.toggles || {}),
           ...(s.settings.native
             ? Object.keys(s.settings.native.prefs || {}) : [])] : [],
      capsNote: CAPS_NOTE,
      duplicateBookmarks: ex.bookmarkUrls
        ? planBookmarks(s.bookmarks, ex.bookmarkUrls).skipped : null,
      duplicateHistory: ex.historyUrls
        ? planHistory(s.history, ex.historyUrls).skipped : null,
      neverIncluded: ["Tor bridges and Tor settings",
        "sync pairing keys", "vault plaintext / passwords"] };
  }
  // User selection for a transfer. History and vault are opt-in:
  // anything not explicitly true is left out.
  function applySelection(p, include) {
    const s = sanitizePayload(p), inc = include || {};
    return sanitizePayload({ ...s,
      bookmarks: inc.bookmarks === false ? [] : s.bookmarks,
      history: inc.history === true ? s.history : [],
      tabs: inc.tabs === false ? [] : s.tabs,
      settings: inc.settings === false ? null : s.settings,
      shortcuts: inc.shortcuts === false ? [] : s.shortcuts,
      readingList: inc.readingList === false ? [] : s.readingList,
      shieldExceptions: inc.shieldExceptions === false
        ? [] : s.shieldExceptions,
      sendToDevice: inc.sendToDevice === false ? [] : s.sendToDevice,
      vaultRecord: inc.vault === true ? s.vaultRecord : null,
      totpItems: inc.totp === true ? s.totpItems : [] });
  }
  // Pure merge (used by tests + as the dedupe rule for apply): union by
  // URL, newest history visit wins, incoming settings toggles win.
  function mergePayloads(local, incoming) {
    const a = sanitizePayload(local), b = sanitizePayload(incoming);
    return sanitizePayload({ ...a, exportedAt: b.exportedAt || a.exportedAt,
      deviceName: a.deviceName,
      bookmarks: [...a.bookmarks, ...b.bookmarks],
      history: [...a.history, ...b.history],
      tabs: [...a.tabs, ...b.tabs],
      settings: mergeSettings(a.settings, b.settings),
      shortcuts: [...(a.shortcuts||[]), ...(b.shortcuts||[])],
      readingList: [...(a.readingList||[]), ...(b.readingList||[])],
      shieldExceptions: [...(a.shieldExceptions||[]),
        ...(b.shieldExceptions||[])],
      sendToDevice: [...(a.sendToDevice||[]), ...(b.sendToDevice||[])],
      totpItems: [...(a.totpItems||[]), ...(b.totpItems||[])] });
  }
  // Incoming toggles may turn a category OFF, never ON: a peer or
  // backup must not enable history/TOTP/etc. the user left off here.
  // A peer/backup may strengthen security settings, never weaken
  // them relative to what this device already has. Appearance/Home
  // choices still follow the peer.
  function nonWeakeningNative(localPrefs, incomingPrefs) {
    const local = localPrefs || {}, out = { ...(incomingPrefs || {}) };
    const keepIf = (k, weaken) => {
      if (k in out && k in local && weaken(local[k], out[k]))
        out[k] = local[k];
    };
    for (const k of ["oxide.shield.adblock", "oxide.doh.enabled",
        "oxide.doh.strict", "oxide.letterboxing"])
      keepIf(k, (l, i) => l === true && i === false);
    for (const k of ["oxide.translate.google",
        "oxide.screenshot.enabled"])
      keepIf(k, (l, i) => l === false && i === true);
    const order = (list) => (l, i) =>
      list.indexOf(i) < list.indexOf(l);
    keepIf("oxide.security.level",
      order(["standard", "safer", "safest"]));
    keepIf("oxide.identity.preset",
      order(["balanced", "custom", "maximum"]));
    keepIf("oxide.webrtc.policy", order(["off", "proxy", "protected"]));
    keepIf("oxide.translate.engine", order(["google", "bergamot"]));
    const weakDoh = ["google", "nextDns", "openDns", "custom"];
    keepIf("oxide.doh.provider",
      (l, i) => !weakDoh.includes(l) && weakDoh.includes(i));
    keepIf("oxide.sleep.minutes",
      (l, i) => l > 0 && (i === 0 || i > l));
    const weakSearch = ["google", "bing", "yahoo", "baidu", "yandex"];
    for (const k of ["oxide.search.default", "oxide.search.private"])
      keepIf(k, (l, i) => !weakSearch.includes(l) &&
        weakSearch.includes(i));
    return out;
  }
  function mergeSettings(local, incoming) {
    if (!incoming) return local || null;
    if (!local) return { ...incoming,
      toggles: Object.fromEntries(Object.entries(incoming.toggles || {})
        .map(([k, v]) => [k, v === true &&
          ["history", "totp", "shieldExceptions"].includes(k)
          ? false : v])) };
    const toggles = { ...(local.toggles || {}) };
    for (const [k, v] of Object.entries(incoming.toggles || {}))
      toggles[k] = v === true ? toggles[k] === true : v;
    const merged = { ...incoming, toggles };
    if (incoming.native && local.native)
      merged.native = { ...incoming.native,
        prefs: nonWeakeningNative(local.native.prefs,
          incoming.native.prefs) };
    return merged;
  }
  function planHistory(incoming, existingUrls) {
    const seen = new Set(existingUrls);
    const add = []; let skipped = 0;
    for (const h of incoming || []) {
      if (!h.url || seen.has(h.url)) { skipped++; continue; }
      seen.add(h.url); add.push(h);
    }
    return { add, skipped };
  }

  /* ---- manual code fallback (no WebRTC): the same encrypted envelope
     as the export file, as one paste-able code for clipboard/USB/etc.
     A full payload is usually far too big for a scannable QR code, so
     Oxide does not pretend otherwise: file or clipboard it is. ---- */
  async function exportManualCode(payload, passphrase) {
    const text = await exportEncrypted(sanitizePayload(payload), passphrase);
    return "OXIDE-SYNC-DATA-1." + b64url(text);
  }
  async function importManualCode(code, passphrase) {
    const clean = String(code || "").trim().replace(/\s+/g, "");
    if (clean.length > 16 * 1024 * 1024)
      throw new Error("That sync code is too large.");
    if (!clean.startsWith("OXIDE-SYNC-DATA-1."))
      throw new Error("That does not look like an Oxide sync code.");
    let text;
    try { text = unb64url(clean.slice(18)); }
    catch { throw new Error("That sync code is damaged — copy it again in full."); }
    return sanitizePayload(await importEncrypted(text, passphrase));
  }

  /* ---- pairing session key: ephemeral ECDH P-256, bound to both DTLS
     fingerprints. The public keys travel over the DTLS channel; a
     man-in-the-middle who terminates DTLS changes the fingerprints, so
     the 6-digit SAS (checked by the user before any payload) changes.
     The payload is then AES-GCM encrypted under this key on top of
     DTLS, so it stays sealed even if the channel layer is mishandled. */
  async function newPairingKeypair() {
    const pair = await subtle.generateKey(
      { name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
    const pub = await subtle.exportKey("raw", pair.publicKey);
    return { privateKey: pair.privateKey, publicKeyB64: b64(pub) };
  }
  async function deriveSessionKey(privateKey, peerPublicKeyB64,
      localSdp, remoteSdp) {
    let peerPub;
    try {
      peerPub = await subtle.importKey("raw", unb64(peerPublicKeyB64),
        { name: "ECDH", namedCurve: "P-256" }, false, []);
    } catch { throw new Error("The other device sent an unusable pairing key."); }
    const secret = await subtle.deriveBits(
      { name: "ECDH", public: peerPub }, privateKey, 256);
    const transcript = [fingerprintOf(localSdp), fingerprintOf(remoteSdp)]
      .sort().join("|");
    if (!transcript.replace("|", ""))
      throw new Error("Pairing fingerprints are missing — start pairing again.");
    const salt = await subtle.digest("SHA-256", enc.encode(transcript));
    const hkdf = await subtle.importKey("raw", secret, "HKDF", false,
      ["deriveKey"]);
    return subtle.deriveKey(
      { name: "HKDF", hash: "SHA-256", salt,
        info: enc.encode("oxide-sync-session-v2") },
      hkdf, { name: "AES-GCM", length: 256 }, false,
      ["encrypt", "decrypt"]);
  }
  async function sealWithSessionKey(key, obj, aad) {
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ct = await subtle.encrypt(
      { name: "AES-GCM", iv, additionalData: enc.encode(aad) }, key,
      enc.encode(JSON.stringify(obj)));
    return { iv: b64(iv), data: b64(ct) };
  }
  async function openWithSessionKey(key, sealed, aad) {
    try {
      const pt = await subtle.decrypt(
        { name: "AES-GCM", iv: unb64(sealed.iv),
          additionalData: enc.encode(aad) }, key, unb64(sealed.data));
      return JSON.parse(dec.decode(pt));
    } catch {
      throw new Error("Sync data from the other device could not be " +
        "verified — it may be damaged or from a different pairing. " +
        "Nothing was applied.");
    }
  }
  return { ITERATIONS, CAPS, CAPS_NOTE, TOGGLE_KEYS,
    NATIVE_SETTING_KEYS, cleanNativeSettings, exportEncrypted, importEncrypted,
    validatePayload, counts, encodeCode, decodeCode, fingerprintOf, sasCode,
    planBookmarks, planHistory, sanitizePayload, mergePayloads,
    cleanVaultRecord, previewPayload, applySelection, mergeSettings,
    cleanNativeSetting, validHost, isPrivateHost,
    isAutoOpenable, nonWeakeningNative,
    exportManualCode, importManualCode, newPairingKeypair,
    deriveSessionKey, sealWithSessionKey, openWithSessionKey, b64, unb64 };
})();
if (typeof module !== "undefined" && module.exports)
  module.exports = OxideSyncCore;
