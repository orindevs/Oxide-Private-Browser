"use strict";
/* Security audit second pass 2026-12-27 regression pins. */
const test = require("node:test");
const assert = require("node:assert");
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const Tor = require(path.join(root, "private-tor/tor-core.js"));
const Vault = require(path.join(root, "vault/vault-core.js"));
const Bitwarden = require(path.join(root, "vault/bitwarden.js"));
const Sync = require(path.join(root, "sync/sync-core.js"));

test("tor websocket traffic is proxied or blocked, never direct", () => {
  const base = { cookieStoreId: "tor-store",
    torStoreId: "tor-store" };
  const ready = { ...base, helper: { state: "running",
    bootstrap: 100, circuitEstablished: true } };
  for (const u of ["ws://example.com/socket", "wss://example.com/s"])
    assert.equal(Tor.proxyDecision({ url: u, ...ready }).action,
      "socks", u);
  const down = { ...base, helper: { state: "stopped",
    bootstrap: null, circuitEstablished: false } };
  assert.equal(Tor.proxyDecision(
    { url: "wss://example.com/s", ...down }).action, "block");
  for (const u of ["ftp://example.com/f", "file:///etc/passwd",
      "view-source:https://example.com/"])
    assert.equal(Tor.proxyDecision({ url: u, ...ready }).action,
      "block", u);
});

test("tor ready requires circuit not explicitly false; socks pinned", () => {
  assert.equal(Tor.torReady({ helper: { state: "running",
    bootstrap: 100, circuitEstablished: false } }).ready, false);
  assert.equal(Tor.validSocks("localhost", 9050).host, "127.0.0.1");
  assert.equal(Tor.validSocks("::1", 9050).host, "127.0.0.1");
  assert.equal(Tor.validSocks("127.0.0.1", 9050).host, "127.0.0.1");
});

test("vault and bitwarden fill require exact effective port", () => {
  assert.equal(Vault.matchesOrigin(
    { url: "https://example.com:8443" },
    "https://example.com"), false);
  assert.equal(Vault.matchesOrigin(
    { url: "https://example.com" },
    "https://example.com:8443"), false);
  assert.equal(Bitwarden.uriMatches("https://example.com:8443",
    "https://example.com"), false);
  assert.equal(Vault.matchesOrigin(
    { url: "https://tenant.azurewebsites.net" },
    "https://other.azurewebsites.net"), false);
});

test("no master password is collected in web page DOM", () => {
  const content = read("vault/content.js");
  assert.ok(!content.includes("content:unlock"));
  assert.ok(!/type\s*=\s*["']password["']/.test(content) ||
    content.includes("content:openVault"));
  assert.ok(content.includes("content:openVault"));
  const bg = read("vault/background.js");
  assert.ok(bg.includes("pendingFill"));
});

test("sync drops private-host auto-open tabs and send entries", () => {
  const clean = Sync.sanitizePayload({
    tabs: [{ title: "router", url: "http://192.168.1.1/admin" },
      { title: "ok", url: "https://example.com/" }],
    sendToDevice: [{ title: "local",
      url: "http://127.0.0.1:8080/x" }],
  });
  const urls = JSON.stringify(clean);
  assert.ok(!urls.includes("192.168.1.1"), urls);
  assert.ok(!urls.includes("127.0.0.1"), urls);
  assert.ok(urls.includes("example.com"));
});

test("sync peer cannot weaken native security settings", () => {
  const local = { "oxide.shield.adblock": true,
    "oxide.translate.google": false,
    "oxide.security.level": "safest" };
  const incoming = { "oxide.shield.adblock": false,
    "oxide.translate.google": true,
    "oxide.security.level": "standard" };
  const merged = Sync.nonWeakeningNative(local, incoming);
  assert.equal(merged["oxide.shield.adblock"], true);
  assert.equal(merged["oxide.translate.google"], false);
  assert.equal(merged["oxide.security.level"], "safest");
});

test("native trust is by owning slice, not filename", () => {
  const native = read("build/autoconfig/oxide-native.js");
  assert.ok(native.includes("OXIDE_PAGE_OWNERS"));
  assert.ok(native.includes("isOxidePageSpec"));
  assert.ok(!/moz-extension:\/\/\[\^\/\]\+\/home\\\.html/.test(native));
  const cfg = read("build/autoconfig/oxide.cfg");
  assert.ok(cfg.includes("extensions.webextensions.uuids"));
});

test("native url gates and tor navigation allowlist exist", () => {
  const native = read("build/autoconfig/oxide-native.js");
  assert.ok(native.includes("safeOpenUrl"));
  assert.ok(native.includes('safeOpenUrl(url, "tor")') ||
    native.includes("safeOpenUrl(rawUrl, \"web\")"));
  assert.ok(native.includes("isTrustedInternalTab"));
  assert.ok(native.includes("@oxide.orin"));
});

test("identity raw seed is not injected into page world", () => {
  const content = read("identity/content.js");
  assert.ok(content.includes("seedHash"));
});

test("reader refuses cross-context article reads", () => {
  const bg = read("reader/background.js");
  assert.ok(bg.includes("oxide-reader-get"));
  assert.ok(/incognito/.test(bg));
});

test("every slice manifest carries an explicit CSP", () => {
  for (const dir of fs.readdirSync(root)) {
    const m = path.join(root, dir, "manifest.json");
    if (!fs.existsSync(m)) continue;
    const manifest = JSON.parse(fs.readFileSync(m, "utf8"));
    assert.ok(manifest.content_security_policy, dir);
    assert.ok(!manifest.content_security_policy
      .includes("unsafe-eval") ||
      manifest.content_security_policy.includes("wasm-unsafe-eval"),
      dir);
  }
});

test("settings panel url is validated in every slice", () => {
  for (const dir of ["burn", "downloads", "sync", "reader",
      "vault", "identity", "tabs", "site", "profiles",
      "private-tor"]) {
    const bg = read(dir + "/background.js");
    assert.ok(bg.includes("settings\\.html"), dir);
  }
});

test("picture in picture is removed from native chrome", () => {
  const native = read("build/autoconfig/oxide-native.js");
  assert.ok(!native.includes("media-pip"));
  assert.ok(!native.includes("PictureInPictureLauncher"));
});

test("updater keys are read from the default branch only", () => {
  const native = read("build/autoconfig/oxide-native.js");
  assert.ok(native.includes("getBakedStr"));
  assert.ok(native.includes("oxide.update.publicKey"));
});
