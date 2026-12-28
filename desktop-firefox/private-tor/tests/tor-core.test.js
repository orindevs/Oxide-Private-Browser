// Tor routing decisions — node --test private-tor/tests/tor-core.test.js
// No network, no Tor: pure decision logic only.
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const Core = require("../tor-core.js");

const TOR = "firefox-container-9";
const ready = { state: "running", bootstrap: 100 };
const starting = { state: "starting", bootstrap: 45 };
const base = { torStoreId: TOR, socksPort: 9050 };

test("ready only at running + bootstrap 100 (or manual, unverified)", () => {
  assert.deepEqual(Core.torReady({ helper: ready }),
    { ready: true, verified: true, via: "helper" });
  assert.equal(Core.torReady({ helper: starting }).ready, false);
  assert.equal(Core.torReady(
    { helper: { state: "running", bootstrap: 99 } }).ready, false);
  assert.equal(Core.torReady(
    { helper: { state: "running", bootstrap: null } }).ready, false);
  assert.equal(Core.torReady({ helper: null }).ready, false);
  assert.deepEqual(Core.torReady({ helper: null, manualTor: true }),
    { ready: true, verified: false, via: "manual" });
});

test("tor container routes via SOCKS+proxyDNS only when ready", () => {
  const d = Core.proxyDecision({ ...base, url: "https://example.com",
    cookieStoreId: TOR, helper: ready });
  assert.equal(d.action, "socks");
  const info = Core.proxyInfo(d);
  assert.equal(info.type, "socks");
  assert.equal(info.proxyDNS, true);
  // No failover: Firefox must never fall back to direct.
  assert.ok(!("failoverTimeout" in info));
});

test("tor container blocked (never direct) before bootstrap 100", () => {
  for (const helper of [starting, { state: "stopped", bootstrap: null },
    { state: "unavailable", bootstrap: null },
    { state: "error", bootstrap: null }, null]) {
    const d = Core.proxyDecision({ ...base, url: "https://example.com",
      cookieStoreId: TOR, helper });
    assert.equal(d.action, "block", JSON.stringify(helper));
    assert.notEqual(Core.proxyInfo(d).type, "direct");
  }
});

test("manual mode routes, and only manual mode", () => {
  const d = Core.proxyDecision({ ...base, url: "http://abc.onion/",
    cookieStoreId: TOR, helper: null, manualTor: true });
  assert.equal(d.action, "socks");
});

test("onion outside tor container always blocked; clearnet direct", () => {
  assert.equal(Core.proxyDecision({ ...base, url: "http://abc.onion/",
    cookieStoreId: "firefox-default", helper: ready }).action, "block");
  assert.equal(Core.proxyDecision({ ...base, url: "https://example.com",
    cookieStoreId: "firefox-default", helper: null }).action, "direct");
  assert.ok(Core.isOnion("http://x.onion/path"));
  assert.ok(!Core.isOnion("https://onion.example.com"));
  assert.ok(!Core.isOnion("not a url"));
});

test("request guard: blocked page for navigations, cancel the rest", () => {
  const args = { ...base, cookieStoreId: TOR, helper: starting };
  assert.equal(Core.requestGuard(
    { ...args, url: "https://example.com", type: "main_frame" }),
    "blocked-page");
  assert.equal(Core.requestGuard(
    { ...args, url: "https://example.com/x.js", type: "script" }),
    "cancel");
  assert.equal(Core.requestGuard(
    { ...args, helper: ready, url: "https://example.com",
      type: "main_frame" }), "allow");
  // Extension/about pages inside the container are not web traffic.
  assert.equal(Core.requestGuard(
    { ...args, url: "about:blank", type: "main_frame" }), "allow");
});

test("helper status normalization clamps and rejects junk", () => {
  assert.equal(Core.normalizeHelperStatus(
    { type: "status", state: "bogus" }), null);
  assert.equal(Core.normalizeHelperStatus(null), null);
  const s = Core.normalizeHelperStatus({ type: "status",
    state: "running", bootstrap: 140, circuitEstablished: true,
    socksPort: 9050, message: "Tor connected." });
  assert.equal(s.bootstrap, 100);
  assert.equal(s.circuitEstablished, true);
  assert.equal(Core.parseBootstrap("Bootstrapped 85% (circuit_create)"), 85);
  assert.equal(Core.parseBootstrap("nothing"), null);
});

test("leak-guard pref list pins DNS/WebRTC/prefetch guards", () => {
  const p = Core.LEAK_GUARD_PREFS;
  assert.equal(p["network.proxy.socks_remote_dns"], true);
  assert.equal(p["network.trr.mode"], 0);
  assert.equal(p["media.peerconnection.enabled"], false);
  assert.equal(p["network.dns.disablePrefetch"], true);
  assert.ok(Object.isFrozen(p));
});
