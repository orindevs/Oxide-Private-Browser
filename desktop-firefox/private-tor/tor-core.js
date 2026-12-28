// Oxide Tor routing decisions — pure logic, unit-tested in Node
// (private-tor/tests/tor-core.test.js). No browser APIs here.
//
// Fail-closed rules, in order:
//  1. Tor-container traffic routes via SOCKS *only* when Tor is ready
//     (helper running AND bootstrap === 100, or manual mode the user
//     explicitly turned on). Otherwise it is BLOCKED — never direct,
//     never "try the SOCKS port and hope".
//  2. .onion outside the Tor container is blocked/redirected, never
//     resolved on the clearnet.
//  3. Everything else is direct (normal tabs are unaffected).
"use strict";
const OxideTorCore = (() => {
  const isOnion = (url) => {
    try { return new URL(url).hostname.toLowerCase().endsWith(".onion"); }
    catch { return false; }
  };
  const isWebUrl = (url) => /^https?:\/\//i.test(String(url || ""));
  // Network schemes that must never leave a Tor tab direct. ws/wss
  // are page traffic exactly like http/https (a WebSocket to the
  // clearnet from a Tor tab is a full IP leak); ftp and friends are
  // blocked outright in Tor rather than proxied.
  const isNetworkUrl = (url) =>
    /^(https?|wss?):\/\//i.test(String(url || ""));
  const isBlockedSchemeUrl = (url) =>
    /^(ftp|gopher|file|view-source|chrome|resource|javascript):/i
      .test(String(url || ""));
  // SOCKS endpoint is pinned to 127.0.0.1: "localhost" can resolve
  // off-loopback on a hostile hosts file / search-domain setup, and
  // a stored/helper-supplied remote host would send Tor-container
  // traffic to a third party directly.
  const validSocks = (host, port) => ({
    host: "127.0.0.1",
    port: Number.isInteger(port) && port >= 1 && port <= 65535
      ? port : 9050 });

  // Ready means proven ready. "running" with bootstrap < 100 (or a
  // missing bootstrap value) is NOT ready. Manual mode is the user's
  // own assertion that their Tor is up — ready, but unverified, and
  // the UI labels it that way.
  function torReady({ helper, manualTor } = {}) {
    if (manualTor) return { ready: true, verified: false, via: "manual" };
    if (helper && helper.state === "running" && helper.bootstrap === 100 &&
        helper.circuitEstablished !== false)
      return { ready: true, verified: true, via: "helper" };
    return { ready: false, verified: false, via: null };
  }

  // {action:"socks",host,port} | {action:"block",reason} |
  // {action:"direct"} for one request.
  function proxyDecision({ url, cookieStoreId, torStoreId, helper,
    manualTor, socksHost = "127.0.0.1", socksPort = 9050 }) {
    const inTor = !!torStoreId && cookieStoreId === torStoreId;
    if (inTor) {
      if (isBlockedSchemeUrl(url))
        return { action: "block", reason: "scheme-in-tor" };
      if (!isNetworkUrl(url)) return { action: "direct" }; // about:, blob:, ext pages
      if (torReady({ helper, manualTor }).ready) {
        const ep = validSocks(socksHost, socksPort);
        return { action: "socks", host: ep.host, port: ep.port };
      }
      return { action: "block", reason: "tor-not-ready" };
    }
    if (isOnion(url)) return { action: "block", reason: "onion-outside-tor" };
    return { action: "direct" };
  }

  // browser.proxy ProxyInfo. NOTE: no failoverTimeout — with one set,
  // Firefox may fall back to a direct connection when the proxy is
  // slow/dead, which is exactly the leak Tor mode must never have.
  // "block" has no ProxyInfo type, so it maps to a dead loopback
  // discard port as a belt behind the webRequest guard that shows
  // the blocked page; either way nothing leaves direct.
  function proxyInfo(decision) {
    if (decision.action === "socks")
      return { type: "socks", host: decision.host, port: decision.port,
        proxyDNS: true };
    if (decision.action === "block")
      return { type: "socks", host: "127.0.0.1", port: 9,
        proxyDNS: true };
    return { type: "direct" };
  }

  // webRequest guard for the same decision: main-frame navigations
  // get the honest blocked page, subresources are cancelled.
  // Returns "allow" | "blocked-page" | "cancel".
  function requestGuard({ url, type, cookieStoreId, torStoreId, helper,
    manualTor }) {
    const decision = proxyDecision({ url, cookieStoreId, torStoreId,
      helper, manualTor });
    if (decision.action !== "block") return "allow";
    return type === "main_frame" ? "blocked-page" : "cancel";
  }

  // Parse tor bootstrap progress from its log line, e.g.
  // "... Bootstrapped 85% (circuit_create): Establishing a Tor circuit"
  function parseBootstrap(line) {
    const m = String(line || "").match(/Bootstrapped (\d+)%/);
    return m ? Number(m[1]) : null;
  }

  const HELPER_STATES = ["unavailable", "stopped", "starting", "running", "error"];
  function normalizeHelperStatus(msg) {
    if (!msg || msg.type !== "status" || !HELPER_STATES.includes(msg.state))
      return null;
    const bootstrap = typeof msg.bootstrap === "number"
      ? Math.max(0, Math.min(100, Math.round(msg.bootstrap))) : null;
    return { state: msg.state, bootstrap,
      circuitEstablished: typeof msg.circuitEstablished === "boolean"
        ? msg.circuitEstablished : null,
      ...(() => { const ep = validSocks(msg.socksHost, msg.socksPort);
        return { socksHost: ep.host, socksPort: ep.port }; })(),
      message: String(msg.message || "").slice(0, 300) };
  }

  // Leak guards the fork/profile must hold for Tor tabs. Extensions
  // cannot set most prefs, so background.js applies what the
  // privacy API allows and build/patches/tor-live.md owns the rest.
  // Kept here so tests pin the list and nothing silently drops off.
  const LEAK_GUARD_PREFS = Object.freeze({
    "network.proxy.socks_remote_dns": true,   // DNS through Tor
    "network.trr.mode": 0,                    // no DoH bypass in Tor
    "media.peerconnection.enabled": false,    // WebRTC off (fork pref)
    "media.peerconnection.ice.no_host": true,
    "media.peerconnection.ice.default_address_only": true,
    "network.dns.disablePrefetch": true,
    "network.prefetch-next": false,
    "network.predictor.enabled": false,
    "geo.enabled": false,
    "dom.battery.enabled": false,
  });

  return { isOnion, isWebUrl, isNetworkUrl, validSocks, torReady, proxyDecision,
    proxyInfo,
    requestGuard, parseBootstrap, normalizeHelperStatus,
    LEAK_GUARD_PREFS, HELPER_STATES };
})();
if (typeof module !== "undefined" && module.exports)
  module.exports = OxideTorCore;
