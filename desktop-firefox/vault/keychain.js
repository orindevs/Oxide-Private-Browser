// Oxide Vault — Windows keychain client (native messaging).
//
// Talks to the small local helper in build/windows/vault-keychain/
// (host name "oxide_vault_keychain"), which wraps/unwraps the vault
// data key with Windows DPAPI in the current user's scope. Only the
// DPAPI-wrapped blob is ever stored by Oxide; the plaintext key exists
// in memory only, for the moment of wrapping/unwrapping, and is wiped
// by the caller. The master password always still works.
//
// Honest limits: DPAPI user-scope means any program running as this
// Windows user can ask Windows to unwrap — it protects against a
// copied profile/disk, not against malware in the same account.
// Windows Hello presence (UserConsentVerifier / WebAuthn platform
// authenticator) is NOT available to a stdlib Python helper or a
// WebExtension, so Oxide does not claim it: the helper reports
// helloAvailable:false until the fork ships a compiled helper or
// chrome-level WebAuthn gate. On Linux/macOS there is no helper and
// every call fails plainly with "not available on this system".
"use strict";
const OxideVaultKeychain = (() => {
  const HOST = "oxide_vault_keychain";
  const MAX_BLOB_B64 = 8192;

  function plainError(err) {
    const raw = String((err && err.message) || err || "");
    if (/No such native application|not found|disconnected|exited/i.test(raw))
      return new Error("Unlock with Windows is not set up on this computer. " +
        "The Oxide Windows helper is not installed — use your master password.");
    return new Error("Windows could not do that (" +
      (raw || "unknown error") + "). Use your master password.");
  }
  function checkResponse(resp, op) {
    if (!resp || typeof resp !== "object")
      throw new Error("The Windows helper sent an unusable reply. " +
        "Use your master password.");
    if (resp.ok === false)
      throw new Error(resp.error ||
        "Windows could not do that. Use your master password.");
    if (op === "wrap" &&
        (typeof resp.wrapped !== "string" || !resp.wrapped ||
         resp.wrapped.length > MAX_BLOB_B64))
      throw new Error("The Windows helper sent an unusable reply. " +
        "Use your master password.");
    if (op === "unwrap" &&
        (typeof resp.key !== "string" || !resp.key ||
         resp.key.length > MAX_BLOB_B64))
      throw new Error("Windows could not unlock this vault. " +
        "Use your master password.");
    return resp;
  }
  // sendNative: (host, message) -> Promise<response>. Injected so Node
  // tests can fake the helper; in the browser it is
  // browser.runtime.sendNativeMessage.
  const TIMEOUT_MS = { status: 5000, wrap: 15000,
    unwrap: 15000, forget: 5000 };
  function createClient(sendNative, timeoutMs) {
    const call = async (op, fields = {}) => {
      let resp;
      const limit = timeoutMs || TIMEOUT_MS[op] || 10000;
      try {
        resp = await Promise.race([
          sendNative(HOST, { op, ...fields }),
          new Promise((_, reject) => setTimeout(() => reject(
            new Error("timed out after " +
              Math.round(limit / 1000) + " seconds")), limit)),
        ]);
      } catch (e) {
        if (/timed out/i.test(String(e && e.message || e)))
          throw new Error("The Oxide Windows helper did not " +
            "answer in time. It may not be installed correctly — " +
            "reinstall Oxide or use your master password.");
        throw plainError(e);
      }
      return checkResponse(resp, op);
    };
    return {
      async status() {
        try {
          const r = await call("status");
          return { available: !!r.available, platform: r.platform || null,
            dpapi: !!r.dpapi, credentialManager: !!r.credentialManager,
            helloAvailable: !!r.helloAvailable,
            reason: r.available ? null
              : (r.reason || "Not available on this system.") };
        } catch (e) {
          return { available: false, platform: null, dpapi: false,
            credentialManager: false, helloAvailable: false,
            reason: e.message };
        }
      },
      // rawKeyB64 -> DPAPI-wrapped blob (base64) to store.
      async wrap(keyId, rawKeyB64) {
        const r = await call("wrap", { keyId, key: rawKeyB64 });
        return r.wrapped;
      },
      // stored blob -> raw key base64. Caller wipes after importing.
      async unwrap(keyId, wrappedB64) {
        const r = await call("unwrap", { keyId, wrapped: wrappedB64 });
        return r.key;
      },
      async forget(keyId) {
        try { await call("forget", { keyId }); return true; }
        catch { return false; } // local blob deletion still proceeds
      },
    };
  }
  function browserClient() {
    if (typeof browser === "undefined" || !browser.runtime ||
        !browser.runtime.sendNativeMessage)
      return createClient(async () => {
        throw new Error("No such native application");
      });
    return createClient((host, msg) =>
      browser.runtime.sendNativeMessage(host, msg));
  }
  return { HOST, createClient, browserClient, checkResponse };
})();
if (typeof module !== "undefined" && module.exports)
  module.exports = OxideVaultKeychain;
