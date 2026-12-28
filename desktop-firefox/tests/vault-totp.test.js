// TOTP vault tests: RFC 6238 vectors, secret never in public view,
// sealed immediately, sync payload allowlist (ciphertext in transit).
"use strict";
const assert = require("assert");
const Core = require("../vault/vault-core.js");
const Sync = require("../sync/sync-core.js");

(async () => {
  let n = 0;
  const ok = (c, m) => { assert(c, m); n++; };

  // RFC 6238 Appendix B: SHA-1 seed "12345678901234567890"
  const seed1 = Core.base32Encode(new TextEncoder().encode("12345678901234567890"));
  const t1 = Core.parseTotp(seed1);
  // 8-digit vectors: t=59 -> 94287082, t=1111111109 -> 07081804
  const v1 = await Core.totpCode({ ...t1, digits: 8 }, 59000);
  ok(v1.code === "94287082", "RFC6238 SHA1 t=59: " + v1.code);
  const v2 = await Core.totpCode({ ...t1, digits: 8 }, 1111111109000);
  ok(v2.code === "07081804", "RFC6238 SHA1 t=1111111109: " + v2.code);
  // SHA-256 seed 32 bytes, t=59 -> 46119246; SHA-512 seed 64, t=59 -> 90693936
  const seed256 = Core.base32Encode(new TextEncoder().encode("12345678901234567890123456789012"));
  const v3 = await Core.totpCode(
    { secret: seed256, digits: 8, period: 30, algorithm: "SHA-256" }, 59000);
  ok(v3.code === "46119246", "RFC6238 SHA256: " + v3.code);
  const seed512 = Core.base32Encode(new TextEncoder().encode(
    "1234567890123456789012345678901234567890123456789012345678901234"));
  const v4 = await Core.totpCode(
    { secret: seed512, digits: 8, period: 30, algorithm: "SHA-512" }, 59000);
  ok(v4.code === "90693936", "RFC6238 SHA512: " + v4.code);

  // otpauth parse
  const parsed = Core.parseTotp(
    "otpauth://totp/GitHub:qasim?secret=" + seed1 + "&issuer=GitHub&digits=6&period=30");
  ok(parsed.issuer === "GitHub" && parsed.digits === 6, "otpauth parse");
  assert.throws(() => Core.parseTotp("not a key!!")); n++;
  assert.throws(() => Core.parseTotp("otpauth://hotp/x?secret=" + seed1)); n++;

  // Item: secret sealed in record, never in public view or record text
  const item = Core.normalizeItem({ title: "GitHub", url: "https://github.com",
    username: "qasim", password: "pw123456", totpInput: seed1 });
  ok(item.totp && item.totp.secret === seed1, "totp stored on item");
  const pub = Core.publicItem(item);
  ok(pub.hasTotp === true && !JSON.stringify(pub).includes(seed1),
    "public view hasTotp only, no secret");
  const { record } = await Core.createVault("master-password-1", [item]);
  ok(!JSON.stringify(record).includes(seed1), "record ciphertext only");
  const opened = await Core.unlockVault(record, "master-password-1");
  ok(opened.items[0].totp.secret === seed1, "secret survives seal/open");
  // Edit blank keeps, removeTotp deletes
  const kept = Core.normalizeItem({ ...item, password: "" }, item);
  ok(kept.totp.secret === seed1, "edit blank keeps totp");
  const removed = Core.normalizeItem({ ...item, removeTotp: true }, item);
  ok(removed.totp === null, "removeTotp deletes");

  // Sync sanitize: totpItems allowlisted, passwords cannot ride along
  const payload = Sync.sanitizePayload({ v: 1, bookmarks: [], history: [],
    tabs: [], totpItems: [{ host: "github.com", username: "qasim",
      title: "GitHub", password: "SHOULD-DROP",
      totp: { secret: seed1, digits: 6, period: 30, algorithm: "SHA-1" } },
      { host: "bad host!", totp: { secret: seed1 } }] });
  ok(payload.totpItems.length === 1, "sync totp allowlist");
  ok(!JSON.stringify(payload).includes("SHOULD-DROP"),
    "password dropped from sync payload");

  console.log("vault-totp " + n + "/" + n + " pass");
})().catch((e) => { console.error(e); process.exit(1); });
