// Item 19: distinct plain provider errors + wiring audit (vault only).
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const Bitwarden = require("./bitwarden.js");
const Core = require("./vault-core.js");
const read = (f) => fs.readFileSync(path.join(__dirname, f), "utf8");

test("bitwarden: unreachable server is plain and distinct", async () => {
  const r = await Bitwarden.checkServer("https://vault.example.com",
    async () => { throw new TypeError("NetworkError when attempting to fetch resource."); });
  assert.equal(r.reachable, false);
  assert.match(r.message, /Could not reach your Bitwarden server/);
  assert.doesNotMatch(r.message, /NetworkError|fetch resource/);
});

test("bitwarden: wrong sign-in does not echo raw server text", async () => {
  const fetchFn = async (url) => url.includes("prelogin")
    ? new Response(JSON.stringify({ kdf: 0, kdfIterations: 100000 }),
        { status: 200, headers: { "content-type": "application/json" } })
    : new Response(JSON.stringify({
        error_description: "invalid_grant: bad credentials xyzzy" }),
        { status: 400, headers: { "content-type": "application/json" } });
  await assert.rejects(
    Bitwarden.fetchMatching({ server: "https://vault.example.com",
      email: "a@example.com", password: "wrong-password",
      pageUrl: "https://example.com/login", fetchFn }),
    (e) => /sign-in failed\. Check the account email/.test(e.message) &&
      !/xyzzy|invalid_grant/.test(e.message));
});

test("vault page: external panel, banner, TOTP wiring exist", () => {
  const html = read("vault.html"), js = read("vault.js");
  for (const id of ["externalPanel", "providerBanner", "providerRetry",
      "bwIdleRow", "bwTfaProvider", "fTotp", "removeTotp", "importPw"])
    assert.ok(html.includes(`id="${id}"`), id + " in vault.html");
  assert.match(html, /Oxide stores nothing, fills nothing/);
  assert.match(js, /vault:totpCode/);
  assert.match(js, /totpInput/);
  assert.doesNotMatch(js, /"Vault unavailable\."/);
  // Default provider in markup matches the stored default (oxide),
  // so a fresh profile does not flash Bitwarden then fail hidden.
  assert.match(html, /provider selected" data-provider="oxide"/);
  assert.match(html, /id="bitwardenPanel" hidden/);
});

test("totp: code from sealed item shape, secret never in public view", async () => {
  const item = Core.normalizeItem({ title: "Example",
    url: "https://example.com", username: "u", password: "p",
    totpInput: "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP" });
  assert.equal(item.totp.secret, "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP");
  const pub = Core.publicItem(item);
  assert.equal(pub.hasTotp, true);
  assert.ok(!JSON.stringify(pub).includes("JBSWY3DP"));
  const { code, secondsRemaining } = await Core.totpCode(item.totp);
  assert.match(code, /^\d{6}$/);
  assert.ok(secondsRemaining >= 1 && secondsRemaining <= 30);
  // Blank edit keeps TOTP; explicit remove clears it.
  assert.ok(Core.normalizeItem({ ...item, password: "p2" }, item).totp);
  assert.equal(Core.normalizeItem(
    { ...item, removeTotp: true }, item).totp, null);
});
