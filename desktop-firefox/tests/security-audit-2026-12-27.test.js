"use strict";
/* Security audit 2026-12-27 regression pins: public-suffix fill,
   Bitwarden https-only, KDF/import caps, sync toggle non-weakening,
   native-setting validation, Tor SOCKS loopback, Shield exception
   hosts, bookmark import credential stripping, updater asset names. */
const test = require("node:test");
const assert = require("node:assert");
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const Vault = require(path.join(root, "vault/vault-core.js"));
const Bitwarden = require(path.join(root, "vault/bitwarden.js"));
const Sync = require(path.join(root, "sync/sync-core.js"));
const Tor = require(path.join(root, "private-tor/tor-core.js"));
const Shield = require(path.join(root, "shield/background.js"));
const Import = require(path.join(root, "library/import-parse.js"));

test("vault never fills for public-suffix saved hosts", () => {
  assert.equal(Vault.matchesOrigin({ url: "https://com" },
    "https://evil.com"), false);
  assert.equal(Vault.matchesOrigin({ url: "https://co.uk" },
    "https://evil.co.uk"), false);
  assert.equal(Vault.matchesOrigin({ url: "https://example.com" },
    "https://login.example.com"), true);
  assert.equal(Vault.matchesOrigin({ url: "https://example.com" },
    "http://example.com"), false);
});

test("bitwarden fill is https-only and suffix-safe", () => {
  assert.equal(Bitwarden.uriMatches("https://example.com",
    "http://example.com"), false);
  assert.equal(Bitwarden.uriMatches("https://github.io",
    "https://evil.github.io"), false);
  assert.equal(Bitwarden.uriMatches("https://example.com",
    "https://example.com"), true);
  assert.throws(() => Bitwarden.endpoints(
    "https://user:pass@vault.example.com"));
});

test("vault record KDF bounds and generator clamp", async () => {
  await assert.rejects(Vault.unlockVault(
    { v: 2, kdf: { iterations: 999999999 }, salt: "AAAA" }, "password123"));
  await assert.rejects(Vault.unlockVault(
    { v: 2, kdf: { iterations: 10 }, salt: "AAAA" }, "password123"));
  assert.equal(Vault.generatePassword({ length: 1e9 }).length, 128);
  assert.throws(() => Vault.parseCsv("x".repeat(9 * 1024 * 1024)));
});

test("sync toggles cannot be enabled by a peer", () => {
  const merged = Sync.mergePayloads(
    { v: 1, settings: { toggles: { history: false, totp: false,
      bookmarks: true } } },
    { v: 1, settings: { toggles: { history: true, totp: true,
      bookmarks: false } } });
  assert.equal(merged.settings.toggles.history, false);
  assert.equal(merged.settings.toggles.totp, false);
  assert.equal(merged.settings.toggles.bookmarks, false);
});

test("sync native settings are enum/range validated", () => {
  const clean = Sync.cleanNativeSettings({ prefs: {
    "oxide.doh.provider": "evil.example",
    "oxide.sleep.minutes": 99999,
    "oxide.accent": "red; } body { display:none",
    "oxide.appearance.theme": "dark",
    "oxide.shield.adblock": "yes",
  } });
  assert.equal(clean.prefs["oxide.doh.provider"], undefined);
  assert.equal(clean.prefs["oxide.sleep.minutes"], 1440);
  assert.equal(clean.prefs["oxide.accent"], undefined);
  assert.equal(clean.prefs["oxide.appearance.theme"], "dark");
  assert.equal(clean.prefs["oxide.shield.adblock"], undefined);
  const payload = Sync.sanitizePayload({ v: 1,
    shieldExceptions: ["com", "co.uk", "example.com"] });
  assert.deepEqual(payload.shieldExceptions, ["example.com"]);
});

test("sync import size cap fires before parsing", async () => {
  await assert.rejects(
    Sync.importEncrypted("x".repeat(17 * 1024 * 1024), "password123"),
    /too large/);
});

test("tor SOCKS endpoint is loopback-only", () => {
  assert.deepEqual(Tor.validSocks("evil.example", 9050),
    { host: "127.0.0.1", port: 9050 });
  assert.deepEqual(Tor.validSocks("127.0.0.1", 99999),
    { host: "127.0.0.1", port: 9050 });
  const d = Tor.proxyDecision({ url: "https://example.com",
    cookieStoreId: "tor", torStoreId: "tor", manualTor: true,
    socksHost: "evil.example", socksPort: 9050 });
  assert.equal(d.host, "127.0.0.1");
});

test("shield exception hosts must be registrable", () => {
  assert.equal(Shield.validExceptionHost("com"), "");
  assert.equal(Shield.validExceptionHost("co.uk"), "");
  assert.equal(Shield.validExceptionHost("example.com"), "example.com");
  assert.equal(Shield.registrable("a.github.io"), "a.github.io");
  assert.equal(Shield.registrable("b.github.io"), "b.github.io");
});

test("bookmark import strips credentials and caps depth", () => {
  const tree = Import.parseBookmarkFile(JSON.stringify(
    [{ title: "x", url: "https://user:pass@example.com/" }]), "x.json");
  assert.equal(tree[0].url, "https://example.com/");
  let deep = { title: "leaf", url: "https://example.com/" };
  for (let i = 0; i < 200; i++) deep = { title: "f", children: [deep] };
  assert.throws(() =>
    Import.parseBookmarkFile(JSON.stringify(deep), "x.json"),
    /No bookmarks found/);
});

test("native updater asset names and oxide scheme fallback", () => {
  const native = fs.readFileSync(path.join(root,
    "build/autoconfig/oxide-native.js"), "utf8");
  assert.ok(native.includes('name !== ".."'));
  const cfg = fs.readFileSync(path.join(root,
    "build/autoconfig/oxide.cfg"), "utf8");
  assert.ok(!cfg.includes("reuse the origin of an already-open"));
});
