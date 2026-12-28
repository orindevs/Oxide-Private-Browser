// Oxide Bitwarden / Vaultwarden fetch-on-tap client (mirrors Android).
// Master password + tokens live only for one call, are never stored, and
// only logins matching the current site are decrypted and returned.
// PBKDF2 and Argon2id accounts (argon2.js WASM, RFC 9106).
"use strict";
const OxideBitwarden = (() => {
  const subtle = globalThis.crypto.subtle;
  const enc = new TextEncoder(), dec = new TextDecoder();
  const b64 = (buf) => { const b = new Uint8Array(buf); let s = "";
    for (let i = 0; i < b.length; i += 0x8000)
      s += String.fromCharCode.apply(null, b.subarray(i, i + 0x8000));
    return btoa(s); };
  const unb64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
  const wipe = (a) => { try { a && a.fill && a.fill(0); } catch { /* */ } };

  function endpoints(server) {
    const base = String(server || "").trim().replace(/\/+$/, "");
    let u; try { u = new URL(base); } catch { throw new Error("That server address doesn't look right."); }
    if (u.username || u.password || u.search || u.hash)
      throw new Error("That server address doesn't look right.");
    if (u.protocol !== "https:" && u.hostname !== "localhost" && u.hostname !== "127.0.0.1")
      throw new Error("Use an https:// server address so your login stays encrypted in transit.");
    if (u.hostname === "vault.bitwarden.com")
      return { identity: "https://identity.bitwarden.com", api: "https://api.bitwarden.com" };
    if (u.hostname === "vault.bitwarden.eu")
      return { identity: "https://identity.bitwarden.eu", api: "https://api.bitwarden.eu" };
    return { identity: base + "/identity", api: base + "/api" };
  }

  async function pbkdf2(passwordBytes, saltBytes, iterations, bits = 256) {
    const base = await subtle.importKey("raw", passwordBytes, "PBKDF2", false, ["deriveBits"]);
    return new Uint8Array(await subtle.deriveBits(
      { name: "PBKDF2", hash: "SHA-256", salt: saltBytes, iterations }, base, bits));
  }
  async function hmac(keyBytes, data) {
    const key = await subtle.importKey("raw", keyBytes,
      { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
    return new Uint8Array(await subtle.sign("HMAC", key, data));
  }
  // Bitwarden "stretch": HKDF-Expand(PRK=masterKey, info) single block.
  async function stretch(masterKey) {
    const block = async (info) => hmac(masterKey,
      new Uint8Array([...enc.encode(info), 1]));
    return { encKey: await block("enc"), macKey: await block("mac") };
  }
  const eq = (a, b) => a.length === b.length &&
    a.reduce((acc, v, i) => acc | (v ^ b[i]), 0) === 0;

  // EncString: "2.<iv>|<ct>|<mac>" (AES-256-CBC+HMAC) or "0.<iv>|<ct>".
  async function decryptEncString(value, keys) {
    if (!value) return "";
    const dot = value.indexOf(".");
    if (dot < 0) return value; // plain (some fields)
    const type = value.slice(0, dot);
    const parts = value.slice(dot + 1).split("|").map(unb64);
    if (type !== "0" && type !== "2")
      throw new Error("Unsupported encryption type from server (" + type + ").");
    const [iv, ct, mac] = parts;
    if (type === "2") {
      if (!keys.macKey) throw new Error("Server item needs a MAC key this account does not have.");
      const expect = await hmac(keys.macKey, new Uint8Array([...iv, ...ct]));
      if (!mac || !eq(expect, mac)) throw new Error("Server data failed its integrity check.");
    }
    const key = await subtle.importKey("raw", keys.encKey, "AES-CBC", false, ["decrypt"]);
    return dec.decode(await subtle.decrypt({ name: "AES-CBC", iv }, key, ct));
  }
  async function decryptKeyBytes(value, keys) {
    if (!value) throw new Error("Server did not return your vault key.");
    const dot = value.indexOf(".");
    const type = value.slice(0, dot);
    const parts = value.slice(dot + 1).split("|").map(unb64);
    const [iv, ct, mac] = parts;
    if (type === "2") {
      const expect = await hmac(keys.macKey, new Uint8Array([...iv, ...ct]));
      if (!mac || !eq(expect, mac)) throw new Error("Wrong master password, or server data is corrupt.");
    } else if (type !== "0") throw new Error("Unsupported key encryption type (" + type + ").");
    const key = await subtle.importKey("raw", keys.encKey, "AES-CBC", false, ["decrypt"]);
    let raw;
    try { raw = new Uint8Array(await subtle.decrypt({ name: "AES-CBC", iv }, key, ct)); }
    catch { throw new Error("Wrong master password."); }
    if (raw.length === 64) return { encKey: raw.slice(0, 32), macKey: raw.slice(32) };
    if (raw.length === 32) return { encKey: raw, macKey: null };
    throw new Error("Unexpected vault key from server.");
  }

  const hostOf = (url) => { try {
    return new URL(/^[a-z][a-z0-9+.-]*:/i.test(url) ? url : "https://" + url)
      .hostname.toLowerCase().replace(/^www\./, ""); } catch { return ""; } };
  const PUBLIC_SUFFIXES = new Set(["com","net","org","io","co","uk","de",
    "co.uk","org.uk","ac.uk","gov.uk","com.au","net.au","org.au","co.nz",
    "com.br","com.cn","com.tw","com.hk","com.sg","co.jp","co.kr","co.in",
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
  function uriMatches(uri, pageUrl) {
    const saved = hostOf(uri); if (!saved) return false;
    if ((!saved.includes(".") || PUBLIC_SUFFIXES.has(saved)) &&
        !["localhost", "127.0.0.1"].includes(saved)) return false;
    let u; try { u = new URL(pageUrl); } catch { return false; }
    const local = ["localhost", "127.0.0.1"].includes(u.hostname);
    if (u.protocol !== "https:" && !local) return false;
    let savedPort = "";
    try { savedPort = new URL(/^[a-z][a-z0-9+.-]*:/i.test(uri)
      ? uri : "https://" + uri).port; } catch { return false; }
    const eff = (port, proto) => port || (proto === "http:" ? "80" : "443");
    if (eff(savedPort, "https:") !== eff(u.port, u.protocol)) return false;
    const host = u.hostname.toLowerCase().replace(/^www\./, "");
    return host === saved || host.endsWith("." + saved);
  }
  // Server responses are untrusted: no redirects (a redirect could
  // carry the bearer token / master hash to another origin), a
  // timeout, and a size cap before JSON parsing.
  function guardedFetch(fetchFn) {
    return async (url, opts = {}) => {
      let res;
      try {
        res = await fetchFn(url, { ...opts, redirect: "error",
        credentials: "omit", referrerPolicy: "no-referrer",
        ...(typeof AbortSignal !== "undefined" && AbortSignal.timeout
          ? { signal: AbortSignal.timeout(30000) } : {}) });
      } catch (e) {
        // Network failure, timeout, redirect, or the host
        // permission was not granted: one plain, distinct message
        // instead of the browser's raw fetch error.
        const raw = String((e && e.message) || e || "");
        throw new Error(/abort|timeout/i.test(raw)
          ? "Your Bitwarden server did not answer in time. Check " +
            "the address and your connection, then try again."
          : "Could not reach your Bitwarden server. Check the " +
            "server address and your connection, and allow Oxide " +
            "to reach that server when it asks.");
      }
      const len = Number(res.headers?.get?.("content-length") || 0);
      if (len > 32 * 1024 * 1024)
        throw new Error("Server response was too large.");
      // Chunked bodies carry no content-length: stream with a hard
      // cap so .json() can never buffer an unbounded response.
      if (res.body && typeof res.body.getReader === "function" &&
          typeof Response !== "undefined") {
        const reader = res.body.getReader();
        const chunks = []; let total = 0;
        for (;;) {
          const { done, value } = await reader.read();
          if (done) break;
          total += value.byteLength;
          if (total > 32 * 1024 * 1024) {
            try { await reader.cancel(); } catch { /* */ }
            throw new Error("Server response was too large.");
          }
          chunks.push(value);
        }
        return new Response(new Blob(chunks),
          { status: res.status, statusText: res.statusText,
            headers: res.headers });
      }
      return res;
    };
  }

  async function fetchMatching(opts) {
    const fetchFn = guardedFetch(opts.fetchFn ||
      globalThis.fetch.bind(globalThis));
    const { identity, api } = endpoints(opts.server);
    const email = String(opts.email || "").trim().toLowerCase();
    if (!email) throw new Error("Add your account email first.");
    if (!opts.password) throw new Error("Enter your master password.");
    let token = null, masterKey = null, stretched = null, userKeys = null;
    try {
      const pre = await fetchFn(identity + "/accounts/prelogin", {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email }) });
      if (!pre.ok) throw new Error(pre.status === 404
        ? "That address does not look like a Bitwarden or " +
          "Vaultwarden server. Check the server address."
        : "Your Bitwarden server answered with an error (" +
          pre.status + ") before sign-in. Try again in a moment.");
      const preBody = await pre.json();
      const kdf = preBody.kdf ?? preBody.Kdf ?? 0;
      const iterations = preBody.kdfIterations ?? preBody.KdfIterations;
      if (kdf === 1) {
        // Argon2id: salt is SHA-256(email), memory in MiB.
        // Bounds stop a hostile server asking for absurd work.
        const memoryMiB = preBody.kdfMemory ?? preBody.KdfMemory;
        const parallelism = preBody.kdfParallelism ??
          preBody.KdfParallelism;
        if (!Number.isInteger(iterations) || iterations < 2 ||
            iterations > 10 || !Number.isInteger(memoryMiB) ||
            memoryMiB < 16 || memoryMiB > 256 ||
            !Number.isInteger(parallelism) || parallelism < 1 ||
            parallelism > 16)
          throw new Error("Server reported invalid key settings.");
        const salt = new Uint8Array(await subtle.digest("SHA-256",
          enc.encode(email)));
        try {
          masterKey = await OxideArgon2.derive(
            enc.encode(opts.password), salt, iterations,
            memoryMiB * 1024, parallelism, 32);
        } finally { wipe(salt); }
      } else if (kdf === 0) {
        if (!Number.isInteger(iterations) || iterations < 100000 ||
            iterations > 2000000)
          throw new Error("Server reported invalid key settings.");
        masterKey = await pbkdf2(enc.encode(opts.password),
          enc.encode(email), iterations);
      } else {
        throw new Error("This account uses a key type Oxide does " +
          "not support yet (kdf " + kdf + ").");
      }
      const hash = await pbkdf2(enc.encode(opts.password), masterKey, 1);
      const form = new URLSearchParams({
        grant_type: "password", username: email, password: b64(hash),
        scope: "api offline_access", client_id: "web",
        deviceType: "10", deviceName: "Oxide",
        deviceIdentifier: b64(crypto.getRandomValues(new Uint8Array(16))),
      });
      wipe(hash);
      if (opts.twoFactorToken) {
        form.set("twoFactorToken", opts.twoFactorToken);
        form.set("twoFactorProvider", String(opts.twoFactorProvider ?? 0));
        form.set("twoFactorRemember", "0");
      }
      const tokRes = await fetchFn(identity + "/connect/token", {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: form.toString() });
      const tokBody = await tokRes.json().catch(() => ({}));
      if (!tokRes.ok) {
        const providers = tokBody.TwoFactorProviders || tokBody.twoFactorProviders ||
          (tokBody.TwoFactorProviders2 ? Object.keys(tokBody.TwoFactorProviders2) : null) ||
          (tokBody.twoFactorProviders2 ? Object.keys(tokBody.twoFactorProviders2) : null);
        if (providers && providers.length)
          return { need2fa: providers.map(Number) };
        // Never echo raw server text; map to plain distinct causes.
        const serverMsg = String(tokBody.error_description ||
          tokBody.ErrorModel?.Message || "");
        if (/captcha/i.test(serverMsg))
          throw new Error("Bitwarden asked for a captcha, which " +
            "Oxide cannot do here. Sign in once in the Bitwarden " +
            "web vault, then fetch again.");
        if (/two.?factor|2fa|verification code/i.test(serverMsg))
          throw new Error("Bitwarden needs a two-factor code. " +
            "Type the code and tap Fetch again.");
        if (/invalid|incorrect|password|username|grant/i.test(serverMsg) ||
            tokRes.status === 400 || tokRes.status === 401)
          throw new Error("Bitwarden sign-in failed. Check the " +
            "account email and master password — nothing was fetched.");
        throw new Error("Bitwarden sign-in failed (" + tokRes.status +
          "). Try again in a moment.");
      }
      token = tokBody.access_token;
      if (!token) throw new Error("Server did not return a sign-in token.");

      const syncRes = await fetchFn(api + "/sync?excludeDomains=true",
        { headers: { Authorization: "Bearer " + token } });
      if (!syncRes.ok) throw new Error("Could not fetch your vault (" + syncRes.status + ").");
      const sync = await syncRes.json();
      const profile = sync.profile || sync.Profile || {};
      stretched = await stretch(masterKey);
      userKeys = await decryptKeyBytes(profile.key || profile.Key, stretched);

      const ciphers = sync.ciphers || sync.Ciphers || [];
      if (!Array.isArray(ciphers) || ciphers.length > 20000)
        throw new Error("Server vault was too large.");
      const items = []; let skippedOrg = 0, totalLogins = 0;
      for (const c of ciphers) {
        const type = c.type ?? c.Type;
        const org = c.organizationId || c.OrganizationId;
        const login = c.login || c.Login;
        if (type !== 1 || !login || c.deletedDate || c.DeletedDate) continue;
        totalLogins++;
        const uris = (login.uris || login.Uris || [])
          .map((u) => u.uri || u.Uri).filter(Boolean);
        // URI is encrypted too; decrypt URI first, only decrypt the
        // password for logins that match this site.
        let matchedUri = null;
        if (org) { skippedOrg++; continue; }
        for (const encUri of uris) {
          const uri = await decryptEncString(encUri, userKeys).catch(() => "");
          if (uri && uriMatches(uri, opts.pageUrl)) { matchedUri = uri; break; }
        }
        if (!matchedUri) continue;
        if (items.length >= 50) continue; // cap what leaves here
        items.push({
          title: String(await decryptEncString(c.name || c.Name, userKeys).catch(() => hostOf(matchedUri))).slice(0, 500),
          username: String(await decryptEncString(login.username || login.Username, userKeys)).slice(0, 500),
          password: String(await decryptEncString(login.password || login.Password, userKeys)).slice(0, 4096),
          totpSecret: String(await decryptEncString(login.totp || login.Totp, userKeys).catch(() => "")).slice(0, 2048),
          url: matchedUri,
        });
      }
      return { items, skippedOrg, totalLogins };
    } finally {
      token = null;
      wipe(masterKey);
      if (stretched) { wipe(stretched.encKey); wipe(stretched.macKey); }
      if (userKeys) { wipe(userKeys.encKey); wipe(userKeys.macKey); }
    }
  }

  // Reachability probe for "Check server": prelogin-shaped, no credentials.
  async function checkServer(server, fetchFn) {
    const { identity } = endpoints(server);
    const f = guardedFetch(fetchFn || globalThis.fetch.bind(globalThis));
    let res;
    try {
      res = await f(identity + "/accounts/prelogin", {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email: "check@oxide.invalid" }) });
    } catch (e) {
      return { status: 0, reachable: false,
        message: String((e && e.message) || e ||
          "Could not reach that server. Check the address and your connection.") };
    }
    // A real Bitwarden/Vaultwarden answers prelogin (200, or 400 for
    // the probe address). 404/5xx means this is not a vault server
    // at that address — never claim it checked out.
    const reachable = res.status === 200 || res.status === 400;
    return { status: res.status, reachable,
      message: reachable
        ? "Server answered \u2014 this looks like a Bitwarden server."
        : "That address answered " + res.status +
          ", which is not a Bitwarden server. Check the address." };
  }

  // Every origin fetchMatching/checkServer will contact, as match
  // patterns for the optional host permission. Cloud Bitwarden
  // fetches identity./api. subdomains, not the vault. origin the
  // user typed — granting only the typed origin left cloud fetch
  // blocked. (This export was missing: vault:bitwardenOrigins
  // threw and the fallback granted the wrong origin.)
  function origins(server) {
    const { identity, api } = endpoints(server);
    // No port in the pattern: match patterns cannot carry one, and
    // a granted "http://127.0.0.1:8767/*" did not stop CORS
    // preflight on fetch (verified live). Host pattern = any port.
    return [...new Set([identity, api].map((u) => {
      const x = new URL(u);
      return x.protocol + "//" + x.hostname + "/*";
    }))];
  }

  return { endpoints, origins, pbkdf2, stretch, decryptEncString, decryptKeyBytes,
    uriMatches, fetchMatching, checkServer, b64, unb64 };
})();
if (typeof module !== "undefined" && module.exports)
  module.exports = OxideBitwarden;
