// Sync transport tests — two peers over a fake data channel.
// Run: node --test sync/sync-transport.test.js
// No network, no WebRTC: the fake channel delivers strings like an
// RTCDataChannel, optionally dropping/tampering frames.
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const Core = require("./sync-core.js");
const Transport = require("./sync-transport.js");

const SDP_A = "v=0\r\na=fingerprint:sha-256 AA:BB:CC:DD\r\n";
const SDP_B = "v=0\r\na=fingerprint:sha-256 11:22:33:44\r\n";
const tick = () => new Promise((r) => setImmediate(r));
async function until(fn, what) {
  for (let i = 0; i < 500; i++) { if (fn()) return; await tick(); }
  throw new Error("timed out waiting for " + what);
}

// Pair of fake channels. hooks: onFrame(from, obj) -> obj|null (drop)
function channelPair(hooks = {}) {
  const mk = (name) => ({
    name, readyState: "open", onmessage: null, onclose: null, peer: null,
    sent: [],
    send(raw) {
      this.sent.push(raw);
      let obj = JSON.parse(raw);
      if (hooks.onFrame) obj = hooks.onFrame(name, obj);
      if (obj === null) return; // dropped frame
      const peer = this.peer;
      queueMicrotask(() => peer.onmessage &&
        peer.onmessage({ data: JSON.stringify(obj) }));
    },
    close() {
      this.readyState = "closed";
      const peer = this.peer;
      queueMicrotask(() => peer.onclose && peer.onclose());
    },
  });
  const a = mk("a"), b = mk("b");
  a.peer = b; b.peer = a;
  return [a, b];
}

function payloadFor(name, n = 3) {
  return { v: 1, exportedAt: "2026-12-26T00:00:00Z", deviceName: name,
    bookmarks: Array.from({ length: n }, (_, i) => ({
      title: name + " bm " + i, url: "https://" + name + i + ".example/",
      folder: "" })),
    history: [{ title: "H", url: "https://hist.example/",
      lastVisitTime: 123 }],
    tabs: [{ title: "T", url: "https://tab.example/" },
      { title: "secret", url: "https://private.example/", incognito: true }],
    settings: { toggles: { bookmarks: true, history: false } },
    passwords: [{ url: "https://bank.example/", password: "never-sync" }] };
}

async function pair(hooks, opts = {}) {
  const [cha, chb] = channelPair(hooks);
  const applied = { a: [], b: [] };
  const mk = (channel, localSdp, remoteSdp, name, side) =>
    Transport.createSession({
      core: Core, channel, localSdp, remoteSdp, deviceName: name,
      ackTimeoutMs: opts.ackTimeoutMs || 2000,
      collect: async () => payloadFor(name, opts.bookmarks || 3),
      apply: async (p) => {
        applied[side].push(p);
        return { bookmarksAdded: p.bookmarks.length, bookmarksSkipped: 0,
          historyAdded: p.history.length, tabsOpened: 0 };
      },
    });
  const a = mk(cha, SDP_A, SDP_B, "alpha", "a");
  const b = mk(chb, SDP_B, SDP_A, "beta", "b");
  await a.start(); await b.start();
  await until(() => a.session.peerName && b.session.peerName, "hello");
  return { a, b, cha, chb, applied };
}

test("sync transport: SAS-gated encrypted round-trip both ways", async () => {
  const { a, b, cha, applied } = await pair();
  assert.equal(a.session.sas, b.session.sas, "same SAS both sides");
  assert.match(a.session.sas, /^\d{6}$/);
  // No payload before both confirm:
  await assert.rejects(() => a.sendPayload(), /6-digit code/);
  a.confirmSas(true);
  await assert.rejects(() => a.sendPayload(), /6-digit code/,
    "one-sided confirm is not enough");
  b.confirmSas(true);
  await until(() => a.isReady() && b.isReady(), "ready");
  await a.syncBothWays();
  await until(() => applied.a.length === 1 && applied.b.length === 1,
    "both payloads applied");
  assert.equal(applied.b[0].bookmarks.length, 3);
  assert.equal(applied.a[0].deviceName, "beta");
  // Private tab + passwords never crossed:
  for (const p of [...applied.a, ...applied.b]) {
    assert.ok(!JSON.stringify(p).includes("private.example"));
    assert.ok(!JSON.stringify(p).includes("never-sync"));
    assert.equal(p.tabs.length, 1);
  }
  // Wire carried ciphertext only:
  const wire = cha.sent.join("\n");
  assert.ok(!wire.includes("alpha0.example"), "no plaintext URL on wire");
  await until(() => a.session.lastReport && a.session.lastReport.sent,
    "applied report back");
});

test("sync transport: SAS mismatch aborts before any payload", async () => {
  const { a, b, cha, chb, applied } = await pair();
  b.confirmSas(true);
  a.confirmSas(false); // user says codes differ
  await until(() => b.session.state === "aborted", "peer sees abort");
  const frames = [...cha.sent, ...chb.sent].map((s) => JSON.parse(s).t);
  assert.ok(!frames.includes("chunk"), "no payload chunk was ever sent");
  assert.equal(applied.a.length + applied.b.length, 0);
  assert.match(a.session.lastError, /did not match/);
});

test("sync transport: payload frame before SAS confirm is refused", async () => {
  const { a, cha, applied } = await pair();
  // Neither side confirmed. A chunk arriving anyway must be refused.
  cha.onmessage({ data: JSON.stringify(
    { t: "chunk", id: "evil", i: 0, total: 1, data: "AAAA" }) });
  await until(() => /refused/.test(a.session.lastError || ""), "refusal");
  assert.equal(applied.a.length, 0);
  assert.equal(a._pending().incoming, 0, "partial transfer not kept");
});

test("sync transport: tampered ciphertext fails, nothing applied", async () => {
  let tampered = false;
  const hooks = { onFrame(from, obj) {
    if (!tampered && obj.t === "chunk" && obj.i === 0) {
      tampered = true;
      const d = obj.data.split("");
      d[40] = d[40] === "A" ? "B" : "A"; // flip inside the sealed blob
      return { ...obj, data: d.join("") };
    }
    return obj;
  } };
  const { a, b, applied } = await pair(hooks);
  a.confirmSas(true); b.confirmSas(true);
  await until(() => a.isReady() && b.isReady(), "ready");
  await a.sendPayload(); // chunks acked; decrypt must fail at b
  await until(() => /could not be verified/.test(b.session.lastError || ""),
    "tamper error");
  assert.equal(applied.b.length, 0, "nothing applied");
});

test("sync transport: dropped chunks resume via retransmit", async () => {
  let dropped = 0;
  const hooks = { onFrame(from, obj) {
    // Drop the first two chunk frames a->b; acks for the rest flow,
    // sender times out, asks what b has, resends only the missing.
    if (from === "a" && obj.t === "chunk" && dropped < 2 &&
        obj.i < 2) { dropped++; return null; }
    return obj;
  } };
  // Big payload => several chunks (window 8, so >8 to force paging too)
  const { a, b, applied } = await pair(hooks,
    { bookmarks: 4000, ackTimeoutMs: 150 });
  a.confirmSas(true); b.confirmSas(true);
  await until(() => a.isReady() && b.isReady(), "ready");
  await a.sendPayload();
  await until(() => applied.b.length === 1, "payload applied after resume");
  assert.equal(applied.b[0].bookmarks.length, 4000);
  assert.equal(dropped, 2);
});

test("sync core: sanitize caps, strips secrets, merge dedupes", () => {
  const clean = Core.sanitizePayload(payloadFor("x"));
  assert.ok(!("passwords" in clean));
  assert.equal(clean.tabs.length, 1);
  const cred = Core.sanitizePayload({ v: 1, bookmarks: [
    { title: "c", url: "https://user:pass@site.example/" },
    { title: "j", url: "javascript:alert(1)" },
    { title: "d", url: "https://site.example/" }] });
  assert.equal(cred.bookmarks.length, 1, "credential + js URLs handled");
  assert.ok(!cred.bookmarks[0].url.includes("pass"));
  const merged = Core.mergePayloads(payloadFor("a"), payloadFor("a"));
  assert.equal(merged.bookmarks.length, 3, "dedupe by URL");
  assert.equal(merged.history.length, 1);
  const many = Core.sanitizePayload({ v: 1,
    tabs: Array.from({ length: 500 }, (_, i) =>
      ({ url: "https://t" + i + ".example/" })) });
  assert.equal(many.tabs.length, Core.CAPS.tabs);
});

test("sync manual code: encrypted clipboard fallback round-trips", async () => {
  const code = await Core.exportManualCode(payloadFor("gamma"),
    "manual-pass-1");
  assert.ok(code.startsWith("OXIDE-SYNC-DATA-1."));
  assert.ok(!code.includes("gamma0.example"), "ciphertext only");
  const back = await Core.importManualCode(code, "manual-pass-1");
  assert.equal(back.bookmarks.length, 3);
  assert.ok(!JSON.stringify(back).includes("never-sync"));
  await assert.rejects(() => Core.importManualCode(code, "wrong-pass-1"),
    /Wrong passphrase/);
  await assert.rejects(() => Core.importManualCode("hello", "manual-pass-1"),
    /sync code/);
});
