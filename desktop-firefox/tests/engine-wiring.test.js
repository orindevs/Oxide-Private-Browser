// Engine-wiring unit tests (vault / bitwarden / sync / tor).
// Run: node --test tests/engine-wiring.test.js
// No network, no Tor connection: Bitwarden is a synthetic fixture,
// the Tor helper is only asked for status with no Tor binary present.
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const crypto = require("node:crypto");
const { spawn } = require("node:child_process");
const path = require("node:path");

const Vault = require("../vault/vault-core.js");
const BW = require("../vault/bitwarden.js");
const Sync = require("../sync/sync-core.js");
const Tor = require("../private-tor/tor-core.js");

/* ---------- Vault ---------- */
test("vault: create, unlock, wrong password, reseal", async () => {
  const items = [Vault.normalizeItem({ title: "GitHub",
    url: "https://github.com", username: "qasim", password: "s3cret!" })];
  const { record, key } = await Vault.createVault("master-password-1", items);
  assert.ok(!JSON.stringify(record).includes("s3cret!"), "ciphertext only");
  const opened = await Vault.unlockVault(record, "master-password-1");
  assert.equal(opened.items[0].password, "s3cret!");
  await assert.rejects(() => Vault.unlockVault(record, "wrong-password"),
    /Wrong master password/);
  const resealed = await Vault.reseal(record, key, []);
  assert.equal((await Vault.unlockVault(resealed, "master-password-1"))
    .items.length, 0);
  const changed = await Vault.changePassword(record, items, "new-password-2");
  assert.equal((await Vault.unlockVault(changed.record, "new-password-2"))
    .items.length, 1);
  await assert.rejects(() => Vault.createVault("short"), /at least 8/);
});

test("vault: origin matching is subdomain-safe and https-only", () => {
  const item = { url: "https://example.com/login" };
  assert.ok(Vault.matchesOrigin(item, "https://example.com/"));
  assert.ok(Vault.matchesOrigin(item, "https://www.example.com/"));
  assert.ok(Vault.matchesOrigin(item, "https://app.example.com/"));
  assert.ok(!Vault.matchesOrigin(item, "https://example.com.evil.com/"));
  assert.ok(!Vault.matchesOrigin(item, "https://notexample.com/"));
  assert.ok(!Vault.matchesOrigin(item, "http://example.com/"));
  const sub = { url: "https://app.example.com" };
  assert.ok(!Vault.matchesOrigin(sub, "https://example.com/"));
  assert.ok(!Vault.matchesOrigin(sub, "https://other.example.com/"));
});

test("vault: password generation + CSV import", () => {
  const pw = Vault.generatePassword({ length: 24 });
  assert.equal(pw.length, 24);
  assert.match(pw, /[a-z]/); assert.match(pw, /[A-Z]/); assert.match(pw, /[0-9]/);
  const csv = 'name,url,username,password,note\n"Git, Hub",https://github.com,q,"p,""w",hi\n' +
    "Mail,https://mail.example.com,q2,pw2,\n";
  const items = Vault.parseCsv(csv);
  assert.equal(items.length, 2);
  assert.equal(items[0].title, "Git, Hub");
  assert.equal(items[0].password, 'p,"w');
  assert.throws(() => Vault.parseCsv("a,b\n1,2"), /no password column/);
});

/* ---------- Bitwarden (synthetic server) ---------- */
function encString(plain, keys) {
  const iv = crypto.randomBytes(16);
  const cipher = crypto.createCipheriv("aes-256-cbc", keys.encKey, iv);
  const ct = Buffer.concat([cipher.update(plain, "utf8"), cipher.final()]);
  const mac = crypto.createHmac("sha256", keys.macKey)
    .update(Buffer.concat([iv, ct])).digest();
  return "2." + [iv, ct, mac].map((b) => b.toString("base64")).join("|");
}
async function bwFixture({ kdf = 0, need2fa = false } = {}) {
  const email = "qasim@example.com", password = "bw-master-1";
  const iterations = 5000;
  const masterKey = await BW.pbkdf2(
    new TextEncoder().encode(password),
    new TextEncoder().encode(email), iterations);
  const stretched = await BW.stretch(masterKey);
  const userKeyRaw = crypto.randomBytes(64);
  const userKeys = { encKey: userKeyRaw.subarray(0, 32),
    macKey: userKeyRaw.subarray(32) };
  const profileKey = (() => {
    const iv = crypto.randomBytes(16);
    const cipher = crypto.createCipheriv("aes-256-cbc",
      Buffer.from(stretched.encKey), iv);
    const ct = Buffer.concat([cipher.update(userKeyRaw), cipher.final()]);
    const mac = crypto.createHmac("sha256", Buffer.from(stretched.macKey))
      .update(Buffer.concat([iv, ct])).digest();
    return "2." + [iv, ct, mac].map((b) => b.toString("base64")).join("|");
  })();
  const cipherFor = (name, uri, user, pass, org) => ({
    type: 1, name: encString(name, userKeys),
    organizationId: org || null,
    login: { username: encString(user, userKeys),
      password: encString(pass, userKeys),
      uris: [{ uri: encString(uri, userKeys) }] } });
  const syncBody = { profile: { key: profileKey }, ciphers: [
    cipherFor("GitHub", "https://github.com/login", "qasim", "gh-pass"),
    cipherFor("Bank", "https://bank.example.com", "q", "bank-pass"),
    cipherFor("Work", "https://github.com", "w", "work-pass", "org-1"),
  ] };
  let tokenCalls = 0;
  const fetchFn = async (url, opts = {}) => {
    const json = (body, status = 200) => ({ ok: status < 300, status,
      json: async () => body });
    if (url.endsWith("/accounts/prelogin"))
      return json({ kdf, kdfIterations: iterations });
    if (url.endsWith("/connect/token")) {
      tokenCalls++;
      const form = new URLSearchParams(opts.body);
      if (need2fa && !form.get("twoFactorToken"))
        return json({ TwoFactorProviders: [0] }, 400);
      return json({ access_token: "fixture-token" });
    }
    if (url.includes("/sync")) return json(syncBody);
    throw new Error("unexpected " + url);
  };
  return { email, password, fetchFn, tokenCalls: () => tokenCalls };
}

test("bitwarden: fetch-on-tap decrypts only matching logins", async () => {
  const f = await bwFixture();
  const res = await BW.fetchMatching({ server: "https://vault.example.com",
    email: f.email, password: f.password,
    pageUrl: "https://github.com/login", fetchFn: f.fetchFn });
  assert.equal(res.items.length, 1);
  assert.equal(res.items[0].username, "qasim");
  assert.equal(res.items[0].password, "gh-pass");
  assert.equal(res.skippedOrg, 1);
  assert.equal(res.totalLogins, 3);
});

test("bitwarden: 2FA challenge, Argon2 honesty, wrong password", async () => {
  const f = await bwFixture({ need2fa: true });
  const first = await BW.fetchMatching({ server: "https://vault.example.com",
    email: f.email, password: f.password,
    pageUrl: "https://github.com", fetchFn: f.fetchFn });
  assert.deepEqual(first.need2fa, [0]);
  const second = await BW.fetchMatching({ server: "https://vault.example.com",
    email: f.email, password: f.password, twoFactorToken: "123456",
    pageUrl: "https://github.com", fetchFn: f.fetchFn });
  assert.equal(second.items.length, 1);

  const argon = await bwFixture({ kdf: 1 });
  await assert.rejects(() => BW.fetchMatching({
    server: "https://vault.example.com", email: argon.email,
    password: argon.password, pageUrl: "https://github.com",
    fetchFn: argon.fetchFn }), /Argon2id/);

  const plain = await bwFixture();
  await assert.rejects(() => BW.fetchMatching({
    server: "https://vault.example.com", email: plain.email,
    password: "wrong-password", pageUrl: "https://github.com",
    fetchFn: plain.fetchFn }), /Wrong master password|integrity/);
  assert.equal(BW.endpoints("https://vault.bitwarden.com").api,
    "https://api.bitwarden.com");
  assert.throws(() => BW.endpoints("http://vault.example.com"), /https/);
});

/* ---------- Sync ---------- */
test("sync: encrypted export/import roundtrip", async () => {
  const payload = { v: 1, exportedAt: "2026-12-26T00:00:00Z",
    deviceName: "Oxide on this computer",
    bookmarks: [{ title: "A", url: "https://a.example" }],
    history: [], tabs: [{ title: "T", url: "https://t.example" }],
    settings: { toggles: { bookmarks: true } } };
  const text = await Sync.exportEncrypted(payload, "export-pass-1");
  assert.ok(!text.includes("a.example"), "ciphertext only");
  assert.deepEqual(await Sync.importEncrypted(text, "export-pass-1"), payload);
  await assert.rejects(() => Sync.importEncrypted(text, "wrong-pass-1"),
    /Wrong passphrase/);
  await assert.rejects(() => Sync.exportEncrypted(payload, "short"),
    /at least 8/);
});

test("sync: pairing codes + SAS + bookmark plan", async () => {
  const code = Sync.encodeCode({ kind: "offer", sdp: "v=0\r\na=fingerprint:sha-256 AA:BB\r\n",
    deviceName: "Phone" });
  assert.equal(Sync.decodeCode(code).deviceName, "Phone");
  assert.throws(() => Sync.decodeCode("hello"), /pairing code/);
  const sdpA = "a=fingerprint:sha-256 AA:BB:CC";
  const sdpB = "a=fingerprint:sha-256 DD:EE:FF";
  const sas1 = await Sync.sasCode(sdpA, sdpB);
  assert.match(sas1, /^\d{6}$/);
  assert.equal(sas1, await Sync.sasCode(sdpB, sdpA), "order-independent");
  assert.notEqual(sas1, await Sync.sasCode(sdpA, "a=fingerprint:sha-256 11:22"));
  const plan = Sync.planBookmarks(
    [{ url: "https://a.example" }, { url: "https://b.example" },
     { url: "https://b.example" }],
    ["https://a.example"]);
  assert.equal(plan.add.length, 1);
  assert.equal(plan.skipped, 2);
});

/* ---------- Tor routing ---------- */
test("tor: fail-closed proxy decisions", () => {
  const base = { torStoreId: "firefox-container-9", socksPort: 9050 };
  // Tor container: SOCKS only at bootstrap=100; before that blocked,
  // never direct (fail-closed, no failover).
  let d = Tor.proxyDecision({ ...base, url: "https://example.com",
    cookieStoreId: "firefox-container-9",
    helper: { state: "running", bootstrap: 100 } });
  assert.equal(d.action, "socks");
  assert.equal(Tor.proxyInfo(d).proxyDNS, true);
  assert.ok(!("failoverTimeout" in Tor.proxyInfo(d)));
  d = Tor.proxyDecision({ ...base, url: "https://example.com",
    cookieStoreId: "firefox-container-9",
    helper: { state: "starting", bootstrap: 45 } });
  assert.equal(d.action, "block");
  // Normal tab clearnet: direct. Normal tab .onion: block.
  d = Tor.proxyDecision({ ...base, url: "https://example.com",
    cookieStoreId: "firefox-default", helper: { state: "running", bootstrap: 100 } });
  assert.equal(d.action, "direct");
  d = Tor.proxyDecision({ ...base, url: "http://abc.onion/",
    cookieStoreId: "firefox-default", helper: { state: "running", bootstrap: 100 } });
  assert.equal(d.action, "block");
  assert.ok(Tor.isOnion("http://x.onion/path"));
  assert.ok(!Tor.isOnion("https://onion.example.com"));
  assert.equal(Tor.parseBootstrap("Bootstrapped 85% (circuit_create)"), 85);
  assert.equal(Tor.parseBootstrap("nothing"), null);
  assert.equal(Tor.normalizeHelperStatus({ type: "status", state: "bogus" }), null);
});

test("tor helper: no Tor binary -> honest unavailable, no connection", async () => {
  const host = path.join(__dirname, "..", "private-tor", "native-host",
    "oxide-tor-host.py");
  const replies = await new Promise((resolve, reject) => {
    const proc = spawn("/usr/bin/python3", [host], {
      env: { ...process.env, PATH: "/nonexistent",
        OXIDE_TOR_BIN: "/nonexistent/tor" } });
    const chunks = [];
    proc.stdout.on("data", (c) => chunks.push(c));
    proc.on("error", reject);
    const frame = (obj) => {
      const data = Buffer.from(JSON.stringify(obj));
      const head = Buffer.alloc(4); head.writeUInt32LE(data.length);
      return Buffer.concat([head, data]);
    };
    proc.stdin.write(frame({ cmd: "status" }));
    proc.stdin.write(frame({ cmd: "start" }));
    setTimeout(() => { proc.stdin.end(); }, 800);
    proc.on("close", () => {
      const buf = Buffer.concat(chunks); const out = [];
      let off = 0;
      while (off + 4 <= buf.length) {
        const len = buf.readUInt32LE(off); off += 4;
        out.push(JSON.parse(buf.subarray(off, off + len).toString()));
        off += len;
      }
      resolve(out);
    });
  });
  assert.ok(replies.some((r) => r.state === "stopped"));
  assert.ok(replies.some((r) => r.state === "unavailable" &&
    /Tor is not included/.test(r.message)));
});
