// Argon2id WASM (vault/argon2.c -> vault/argon2.js) validated
// against libargon2 reference vectors, plus Bitwarden Argon2id
// fetchMatching plumbing with a master key computed by libargon2
// (independent of the WASM under test).
"use strict";
const assert = require("assert");
const crypto = require("crypto");
global.OxideArgon2 = require("../vault/argon2.js");
const BW = require("../vault/bitwarden.js");

(async () => {
  const enc = (s) => new TextEncoder().encode(s);
  const hex = (b) => Buffer.from(b).toString("hex");
  // libargon2 vectors
  assert.strictEqual(hex(await OxideArgon2.derive(
    new Uint8Array(32).fill(1), new Uint8Array(16).fill(2),
    3, 32, 4, 32)),
    "03aab965c12001c9d7d0d2de33192c0494b684bb148196d73c1df1acaf6d0c2e");
  assert.strictEqual(hex(await OxideArgon2.derive(
    enc("hello"), enc("0123456789abcdef"), 1, 1024, 1, 32)),
    "851cedcda6abae267ee94c7f86e34f057eac89c0cffa31dce9acc933f659812a");
  // Bitwarden default parameters
  assert.strictEqual(hex(await OxideArgon2.derive(
    enc("password"), enc("somesalt"), 3, 65536, 4, 32)),
    "661fefbd6f29bcbc8f4646abc32a9d7a4645bb5c059537f8a5587f31adbecccd");

  // fetchMatching with Argon2id prelogin. Master key from
  // libargon2: argon2id("bw-master-1", sha256("qasim@example.com"),
  // t=3, m=65536 KiB, p=4).
  const masterKey = Buffer.from(
    "36f7f92f535d62ca29955dd098c496f9a87cb075f2681280bf36a505cad75164",
    "hex");
  const hmac = (key, data) =>
    crypto.createHmac("sha256", key).update(data).digest();
  const stretched = {
    encKey: hmac(masterKey, Buffer.concat([enc("enc"), Buffer.from([1])])),
    macKey: hmac(masterKey, Buffer.concat([enc("mac"), Buffer.from([1])])),
  };
  const userEnc = crypto.randomBytes(32), userMac = crypto.randomBytes(32);
  const encString = (plain, keys) => {
    const iv = crypto.randomBytes(16);
    const cipher = crypto.createCipheriv("aes-256-cbc", keys.encKey, iv);
    const ct = Buffer.concat([cipher.update(plain), cipher.final()]);
    const mac = hmac(keys.macKey, Buffer.concat([iv, ct]));
    return "2." + [iv, ct, mac].map((b) => b.toString("base64")).join("|");
  };
  const userKeys = { encKey: userEnc, macKey: userMac };
  const profileKey = encString(
    Buffer.concat([userEnc, userMac]), stretched);
  const cipher = {
    type: 1, organizationId: null,
    name: encString(Buffer.from("Local One"), userKeys),
    login: {
      username: encString(Buffer.from("bwuser1"), userKeys),
      password: encString(Buffer.from("bw-pass-1"), userKeys),
      totp: null,
      uris: [{ uri: encString(
        Buffer.from("http://127.0.0.1:8766/"), userKeys) }],
    },
  };
  const fetchFn = async (url) => {
    const json = (obj, ok = true, status = 200) => ({
      ok, status, headers: { get: () => null },
      json: async () => obj,
    });
    if (url.endsWith("/accounts/prelogin"))
      return json({ kdf: 1, kdfIterations: 3, kdfMemory: 64,
        kdfParallelism: 4 });
    if (url.endsWith("/connect/token"))
      return json({ access_token: "tok" });
    if (url.includes("/sync"))
      return json({ profile: { key: profileKey }, ciphers: [cipher] });
    throw new Error("unexpected " + url);
  };
  const res = await BW.fetchMatching({
    server: "http://127.0.0.1:8767", email: "qasim@example.com",
    password: "bw-master-1", pageUrl: "http://127.0.0.1:8766/login.html",
    fetchFn,
  });
  assert.strictEqual(res.items.length, 1);
  assert.strictEqual(res.items[0].username, "bwuser1");
  assert.strictEqual(res.items[0].password, "bw-pass-1");

  // Hostile KDF parameters refused.
  const badFetch = async () => ({
    ok: true, status: 200, headers: { get: () => null },
    json: async () => ({ kdf: 1, kdfIterations: 3, kdfMemory: 99999,
      kdfParallelism: 4 }),
  });
  await assert.rejects(BW.fetchMatching({
    server: "http://127.0.0.1:8767", email: "qasim@example.com",
    password: "bw-master-1", pageUrl: "http://127.0.0.1:8766/",
    fetchFn: badFetch,
  }), /invalid key settings/);

  console.log("argon2-wasm: all pass");
})().catch((e) => { console.error(e); process.exit(1); });
