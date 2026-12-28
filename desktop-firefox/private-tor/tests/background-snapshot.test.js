"use strict";
/* Regression (Qasim PC 0.1.2 defect 25): bootstrap % and helper
   errors must reach the oxideTorStatus snapshot WHILE a connect
   is still in flight -- the native Tor landing sees only that
   snapshot. Before the fix it was published only after
   helperCommand("start") settled, so the landing showed
   "not connected", no %, no error, for the whole attempt.
   Fake browser + fake native port; no Tor, no network.
   Run: node --test private-tor/tests/background-snapshot.test.js */
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const root = path.join(__dirname, "..");
const coreSrc = fs.readFileSync(path.join(root, "tor-core.js"), "utf8");
const bgSrc = fs.readFileSync(path.join(root, "background.js"), "utf8");

function harness() {
  const store = {};
  const published = [];
  const listeners = { message: null, disconnect: null, storage: null,
    runtimeMessage: null };
  const port = {
    posted: [],
    onMessage: { addListener: (fn) => { listeners.message = fn; } },
    onDisconnect: { addListener: (fn) => { listeners.disconnect = fn; } },
    postMessage: (m) => { port.posted.push(m); },
  };
  const browser = {
    runtime: {
      lastError: null,
      connectNative: () => port,
      getURL: (p) => "moz-extension://x/" + p,
      onMessage: { addListener: (fn) => { listeners.runtimeMessage = fn; } },
    },
    storage: {
      local: {
        get: async (k) => (typeof k === "string"
          ? { [k]: store[k] } : { ...store }),
        set: async (obj) => {
          Object.assign(store, obj);
          if (obj.oxideTorStatus)
            published.push(JSON.parse(JSON.stringify(obj.oxideTorStatus)));
        },
      },
      onChanged: { addListener: (fn) => { listeners.storage = fn; } },
    },
    tabs: {
      query: async () => [],
      onCreated: { addListener: () => {} },
      onUpdated: { addListener: () => {} },
      onRemoved: { addListener: () => {} },
    },
    contextualIdentities: {
      get: async () => { throw new Error("none"); },
      query: async () => [{ name: "Tor", cookieStoreId: "firefox-container-9" }],
      create: async () => ({ name: "Tor", cookieStoreId: "firefox-container-9" }),
    },
    proxy: { onRequest: { addListener: () => {} } },
    webRequest: { onBeforeRequest: { addListener: () => {} } },
    privacy: { network: {} },
    browserAction: { onClicked: { addListener: () => {} } },
  };
  const ctx = vm.createContext({ browser, console, setTimeout,
    clearTimeout, Date, JSON, Promise, Map, Set });
  vm.runInContext(coreSrc + "\nthis.OxideTorCore = OxideTorCore;", ctx);
  vm.runInContext(bgSrc, ctx);
  const tick = () => new Promise((r) => setTimeout(r, 20));
  return { store, published, listeners, port, browser, tick };
}
const status = (state, bootstrap, message) => ({ type: "status", state,
  bootstrap, circuitEstablished: bootstrap === 100,
  socksHost: "127.0.0.1", socksPort: 9050, message });

test("bootstrap % publishes during connect, before it settles", async () => {
  const h = harness();
  await h.tick();
  // Native landing Connect: storage command bridge, fire-and-forget.
  const done = h.listeners.storage(
    { oxideTorCommand: { newValue: { cmd: "connect", ts: 1 } } }, "local");
  await h.tick();
  assert.ok(h.port.posted.some((m) => m.cmd === "start"), "start posted");
  let snap = h.published.at(-1);
  assert.equal(snap.helper.state, "starting");
  assert.equal(snap.helper.bootstrap, 0);
  assert.equal(snap.torActive, false, "fail-closed while starting");
  // Helper streams progress; landing must see it without any
  // further command/status call.
  h.listeners.message(status("starting", 45, "Connecting to Tor… 45%"));
  await h.tick();
  snap = h.published.at(-1);
  assert.equal(snap.helper.bootstrap, 45);
  assert.equal(snap.torActive, false);
  h.listeners.message(status("running", 100, "Tor connected."));
  await h.tick();
  snap = h.published.at(-1);
  assert.equal(snap.torActive, true);
  assert.equal(snap.torVerified, true);
  await done;
});

test("helper error mid-connect publishes plain detail + stays blocked", async () => {
  const h = harness();
  await h.tick();
  const done = h.listeners.storage(
    { oxideTorCommand: { newValue: { cmd: "connect", ts: 1 } } }, "local");
  await h.tick();
  h.listeners.message(status("starting", 10, "Connecting to Tor… 10%"));
  await h.tick();
  h.listeners.message(status("error", null,
    "Tor could not connect in time. Your network may be blocking Tor."));
  await h.tick();
  const snap = h.published.at(-1);
  assert.equal(snap.helper.state, "error");
  assert.match(snap.helper.message, /blocking Tor/);
  assert.equal(snap.torActive, false);
  await done;
});

test("unregistered helper disconnect gives reinstall detail, no raw path", async () => {
  const h = harness();
  await h.tick();
  const done = h.listeners.storage(
    { oxideTorCommand: { newValue: { cmd: "connect", ts: 1 } } }, "local");
  await h.tick();
  h.browser.runtime.lastError =
    { message: "No such native application oxide_tor" };
  h.listeners.disconnect();
  await h.tick();
  const snap = h.published.at(-1);
  assert.equal(snap.helper.state, "unavailable");
  assert.match(snap.helper.message, /not registered/);
  assert.match(snap.helper.message, /Reinstalling Oxide/);
  assert.equal(snap.torActive, false);
  await done;
});

test("retry resets bootstrap to 0, not the stale %", async () => {
  const h = harness();
  await h.tick();
  let done = h.listeners.storage(
    { oxideTorCommand: { newValue: { cmd: "connect", ts: 1 } } }, "local");
  await h.tick();
  h.listeners.message(status("starting", 80, "Connecting to Tor… 80%"));
  await h.tick();
  h.listeners.message(status("error", null, "Tor could not connect in time."));
  await h.tick();
  await done;
  done = h.listeners.storage(
    { oxideTorCommand: { newValue: { cmd: "connect", ts: 2 } } }, "local");
  await h.tick();
  const snap = h.published.at(-1);
  assert.equal(snap.helper.state, "starting");
  assert.equal(snap.helper.bootstrap, 0);
  h.listeners.message(status("running", 100, "Tor connected."));
  await done;
});
