// 22 Dec 2026: checks the AMO brand content script without a browser (no jsdom in this sandbox).
// Run: node tools/amo_brand_check.js   Exit 0 when every check passes.
// Fake nodes implement only what amo_brand.js reads: nodeType, nodeValue, childNodes, getAttribute, setAttribute.
// NOTE: this check loads only trusted in-repo scripts (it also require()s
// amo_brand.js directly); the vm contexts below isolate state, they are not
// a security boundary against the script under test. Never point this at a
// script from a shared/predictable path — see youtube_prune_check.js for
// the in-context-mock pattern used for that case.
"use strict";

const fs = require("fs");
const path = require("path");
const assert = require("assert");

const src = fs.readFileSync(path.join(__dirname, "..", "android/app/src/main/assets/oxide_amo_brand/amo_brand.js"), "utf8");

// The script must never write HTML or strip attributes.
const code = src.replace(/\/\*[\s\S]*?\*\//g, "").replace(/\/\/.*$/gm, "");
assert.ok(!/innerHTML|outerHTML|insertAdjacentHTML|removeAttribute/.test(code), "forbidden DOM write in amo_brand.js code");

const setAttrNames = [];
let innerHtmlWrites = 0;

function text(value) {
  return { nodeType: 3, nodeValue: value, childNodes: [] };
}

function element(tag, attrs, kids) {
  const map = Object.assign({}, attrs || {});
  const node = {
    nodeType: 1,
    tagName: tag,
    childNodes: kids || [],
    getAttribute(name) { return Object.prototype.hasOwnProperty.call(map, name) ? map[name] : null; },
    setAttribute(name, value) { setAttrNames.push(name); map[name] = String(value); },
    get innerHTML() { return ""; },
    set innerHTML(_v) { innerHtmlWrites++; },
    get textContent() {
      return (this.childNodes || []).map((k) =>
        k.nodeType === 3 ? k.nodeValue : k.textContent).join("");
    },
  };
  return node;
}

const brand = require(path.join(__dirname, "..", "android/app/src/main/assets/oxide_amo_brand/amo_brand.js"));
const {
  brandText, brandLabel, brandElement, scan, PHRASES,
  slugFromPath, stateLabel, isInstallButton,
  applyStateToElement, handleStateClick,
} = brand;

let passed = 0;
let chain = Promise.resolve();
function check(name, fn) {
  chain = chain.then(fn).then(() => {
    passed++;
    console.log("ok - " + name);
  });
}

check("exact phrases map to Oxide wording", () => {
  assert.strictEqual(brandText("Add to Firefox"), "Add to Oxide");
  assert.strictEqual(brandText("Remove from Firefox"), "Remove from Oxide");
  assert.strictEqual(brandText("Only with Firefox"), "Works in Oxide");
  assert.strictEqual(brandText("  Add to Firefox \n"), "  Add to Oxide \n", "whitespace kept");
  assert.ok(PHRASES.length > 3, "non-English AMO locales covered");
  assert.strictEqual(brandText("Zu Firefox hinzufügen"), "Zu Oxide hinzufügen");
});

check("sentences that only contain a phrase are not changed", () => {
  assert.strictEqual(brandText("Reviews say Add to Firefox was easy."), null);
  assert.strictEqual(brandText("Download Firefox"), null, "Download Firefox is left as Mozilla wrote it");
  assert.strictEqual(brandText("Add to Firefox later"), null);
});

check("a button with a text child is branded and keeps its identity", () => {
  const label = text("Add to Firefox");
  const span = element("span", {}, [label]);
  const button = element("button", { class: "AMInstallButton-button" }, [span]);
  const changed = brandElement(button);
  assert.strictEqual(changed, 1);
  assert.strictEqual(label.nodeValue, "Add to Oxide");
  assert.strictEqual(button.childNodes[0], span, "React-owned child node kept");
});

check("the install link keeps its href and xpi target", () => {
  const link = element("a", { href: "https://addons.mozilla.org/firefox/downloads/file/1/ublock.xpi", class: "InstallButtonWrapper" }, [text("Add to Firefox")]);
  brandElement(link);
  assert.strictEqual(link.getAttribute("href"), "https://addons.mozilla.org/firefox/downloads/file/1/ublock.xpi");
  assert.strictEqual(link.childNodes[0].nodeValue, "Add to Oxide");
});

check("aria-label and title are updated only when they mention Firefox", () => {
  const b = element("button", { "aria-label": "Add to Firefox", title: "Remove from Firefox", "data-x": "Firefox" }, [text("Add to Firefox")]);
  brandElement(b);
  assert.strictEqual(b.getAttribute("aria-label"), "Add to Oxide");
  assert.strictEqual(b.getAttribute("title"), "Remove from Oxide");
  assert.strictEqual(b.getAttribute("data-x"), "Firefox", "other attributes untouched");
});

check("scan only visits candidate elements, so a description is never changed", () => {
  const desc = text("Add to Firefox");
  const descPara = element("p", {}, [desc]);
  const cta = element("a", { class: "InstallButtonWrapper" }, [text("Add to Firefox")]);
  const body = { querySelectorAll: () => [cta] };
  body.childNodes = [descPara, cta];
  const changed = scan(body);
  assert.strictEqual(changed, 1);
  assert.strictEqual(desc.nodeValue, "Add to Firefox", "paragraph outside the candidates untouched");
});

check("a second pass changes nothing (the observer cannot loop)", () => {
  const cta = element("button", {}, [text("Remove from Firefox")]);
  const body = { querySelectorAll: () => [cta] };
  assert.strictEqual(scan(body), 1);
  assert.strictEqual(scan(body), 0);
});

check("only label/state attributes were written, and no HTML was set", () => {
  const allowed = ["aria-label", "title", "aria-disabled", "data-oxide-amo-state"];
  assert.ok(setAttrNames.every((n) => allowed.includes(n)), "attributes written: " + setAttrNames.join(","));
  assert.strictEqual(innerHtmlWrites, 0);
});


check("label phrases are only rewritten at the start of a label", () => {
  assert.strictEqual(brandLabel("Add to Firefox: uBlock Origin"), "Add to Oxide: uBlock Origin");
  assert.strictEqual(brandLabel("Read reviews: Add to Firefox was easy"), "Read reviews: Add to Firefox was easy");
});

check("button text split across spans is branded", () => {
  const a = text("Add to ");
  const b = text("Firefox");
  const button = element("button", { class: "InstallButton" }, [element("span", {}, [a]), element("span", {}, [b])]);
  Object.defineProperty(button, "textContent", { get: () => a.nodeValue + b.nodeValue });
  brandElement(button);
  assert.strictEqual(a.nodeValue + b.nodeValue, "Add to Oxide");
});

check("slug comes from the store page address only", () => {
  assert.strictEqual(slugFromPath("/firefox/addon/clearurls/"), "clearurls");
  assert.strictEqual(slugFromPath("/en-US/firefox/addon/ublock-origin/"), "ublock-origin");
  assert.strictEqual(slugFromPath("/en-GB/firefox/addon/darkreader/reviews/"), "darkreader");
  // AMO's Android storefront (v41b: this path yielded no slug, so no
  // installed-state request was ever made and the button stayed "Add").
  assert.strictEqual(slugFromPath("/en-US/android/addon/ublock-origin/"), "ublock-origin");
  assert.strictEqual(slugFromPath("/android/addon/clearurls/"), "clearurls");
  assert.strictEqual(slugFromPath("/en-US/android/"), null);
  assert.strictEqual(slugFromPath("/firefox/"), null);
  assert.strictEqual(slugFromPath("/firefox/downloads/file/1/x.xpi"), null);
  assert.strictEqual(slugFromPath(""), null);
});

check("background resolves slug to guid via AMO API, then relays state", async () => {
  const vm = require("vm");
  const bgSrc = fs.readFileSync(path.join(__dirname, "..",
    "android/app/src/main/assets/oxide_amo_brand/background.js"), "utf8");
  let onConnect = null;
  const nativeSent = [];
  const fetched = [];
  const nativePort = {
    postMessage: (m) => nativeSent.push(m),
    onMessage: { addListener: () => {} },
    onDisconnect: { addListener: () => {} },
  };
  const browser = {
    runtime: {
      id: "oxide-amo-brand@oxide.browser",
      getManifest: () => ({ version: "1.3.0" }),
      connectNative: () => nativePort,
      onConnect: { addListener: (fn) => { onConnect = fn; } },
    },
  };
  const fetchStub = (url) => {
    fetched.push(url);
    return Promise.resolve({
      ok: true,
      json: () => Promise.resolve({ guid: "uBlock0@raymondhill.net" }),
    });
  };
  vm.runInNewContext(bgSrc, { browser, URL, Map, setTimeout, clearTimeout, fetch: fetchStub },
    { timeout: 5000, codeGeneration: { strings: false, wasm: false } });
  const tab = {
    name: "oxide-amo-brand-tab",
    sender: {
      id: "oxide-amo-brand@oxide.browser",
      url: "https://addons.mozilla.org/en-US/android/addon/ublock-origin/",
      tab: { incognito: false },
    },
    received: [],
    postMessage(m) { this.received.push(m); },
    disconnect() { this.disconnected = true; },
    onMessage: { addListener(fn) { tab.listener = fn; } },
    onDisconnect: { addListener: () => {} },
  };
  onConnect(tab);
  assert.ok(!tab.disconnected,
    "sender without tab.id but with an AMO document URL is accepted");
  tab.listener({ type: "amoState", slug: "ublock-origin", requestId: 5 });
  await new Promise((r) => setImmediate(r));
  await new Promise((r) => setImmediate(r));
  assert.deepStrictEqual(fetched,
    ["https://addons.mozilla.org/api/v5/addons/addon/ublock-origin/"],
    "guid fetch runs in the background, not the content script");
  const state = nativeSent.find((m) => m.type === "amoState");
  assert.ok(state, "state request reached the app after guid resolution");
  assert.strictEqual(state.id, "uBlock0@raymondhill.net");
  assert.ok(nativeSent.some((m) => m.type === "amoDiag" && m.stage === "guid-ok"),
    "guid-ok stage reported to the app");
  // Malformed slug never reaches the API or the app.
  tab.listener({ type: "amoState", slug: "../evil", requestId: 6 });
  await new Promise((r) => setImmediate(r));
  assert.strictEqual(fetched.length, 1);
});

check("installed state labels: Remove, Installed, Removing, or none", () => {
  assert.strictEqual(stateLabel(null), null);
  assert.strictEqual(stateLabel({ installed: false }), null);
  assert.strictEqual(stateLabel({ installed: true, removable: true }), "Remove from Oxide");
  assert.strictEqual(stateLabel({ installed: true, removable: false }), "Installed in Oxide");
  assert.strictEqual(stateLabel({ installed: true, removable: true, removing: true }), "Removing…");
});

check("installed add-on button reads Remove from Oxide, then Add again after removal", () => {
  const label = text("Add to Oxide");
  const button = element("a", {
    href: "https://addons.mozilla.org/firefox/downloads/file/1/clearurls.xpi",
    class: "InstallButtonWrapper Button--action",
  }, [label]);
  assert.strictEqual(isInstallButton(button), true);
  assert.strictEqual(
    applyStateToElement(button, { installed: true, removable: true, name: "ClearURLs" }),
    true);
  assert.strictEqual(label.nodeValue, "Remove from Oxide");
  assert.strictEqual(button.getAttribute("aria-label"), "Remove from Oxide");
  assert.strictEqual(button.getAttribute("data-oxide-amo-state"), "remove");
  assert.strictEqual(button.getAttribute("aria-disabled"), "false");
  // The install link itself is never rewritten.
  assert.strictEqual(button.getAttribute("href"),
    "https://addons.mozilla.org/firefox/downloads/file/1/clearurls.xpi");
  // Removed: back to Add, state marks cleared.
  assert.strictEqual(applyStateToElement(button, { installed: false }), false);
  assert.strictEqual(label.nodeValue, "Add to Oxide");
  assert.strictEqual(button.getAttribute("data-oxide-amo-state"), "");
});

check("non-removable installed add-on reads Installed in Oxide and is inert", () => {
  const label = text("Add to Oxide");
  const button = element("a", {
    href: "https://addons.mozilla.org/firefox/downloads/file/1/ublock.xpi",
    class: "InstallButtonWrapper",
  }, [label]);
  applyStateToElement(button, { installed: true, removable: false, name: "uBlock Origin" });
  assert.strictEqual(label.nodeValue, "Installed in Oxide");
  assert.strictEqual(button.getAttribute("aria-disabled"), "true");
  assert.strictEqual(button.getAttribute("data-oxide-amo-state"), "installed");
});

check("compatibility notices never carry installed state", () => {
  const label = text("Works in Oxide");
  const notice = element("div", { class: "CompatButton" }, [label]);
  assert.strictEqual(isInstallButton(notice), false);
  assert.strictEqual(
    applyStateToElement(notice, { installed: true, removable: true }), false);
  assert.strictEqual(label.nodeValue, "Works in Oxide");
});

check("click decision: install passes, remove confirms, locked/cancelled do nothing", () => {
  const evt = () => {
    const e = { prevented: 0, stopped: 0 };
    e.preventDefault = () => { e.prevented++; };
    e.stopPropagation = () => { e.stopped++; };
    e.stopImmediatePropagation = () => { e.stopped++; };
    return e;
  };
  let removed = 0;
  const remove = () => { removed++; };

  let e = evt();
  assert.strictEqual(handleStateClick(e, { installed: false }, () => true, remove), "install");
  assert.strictEqual(e.prevented, 0, "install click is not blocked");

  e = evt();
  assert.strictEqual(
    handleStateClick(e, { installed: true, removable: true, name: "ClearURLs" },
      (msg) => msg === "Remove ClearURLs from Oxide?", remove),
    "remove");
  assert.strictEqual(e.prevented, 1, "install link never followed when installed");
  assert.strictEqual(removed, 1);

  e = evt();
  assert.strictEqual(
    handleStateClick(e, { installed: true, removable: true, name: "ClearURLs" },
      () => false, remove),
    "cancelled");
  assert.strictEqual(removed, 1, "cancelled confirmation removes nothing");

  e = evt();
  assert.strictEqual(
    handleStateClick(e, { installed: true, removable: false, name: "uBlock Origin" },
      () => true, remove),
    "inert");
  assert.strictEqual(e.prevented, 1);
  assert.strictEqual(removed, 1);
});


check("version-history download links are not install buttons", () => {
  const dl = element("a", {
    href: "https://addons.mozilla.org/firefox/downloads/file/1/old.xpi",
    class: "Button--action",
  }, [text("Download file")]);
  assert.strictEqual(isInstallButton(dl), false,
    "older-version download keeps installing, never carries Remove state");
  assert.strictEqual(
    applyStateToElement(dl, { installed: true, removable: true }), false);
  const theme = element("button", { class: "InstallButton" }, [text("Install Theme")]);
  assert.strictEqual(isInstallButton(theme), true);
});

check("known not-installed forces Add over a stale Remove label", () => {
  const label = text("Remove from Oxide");
  const button = element("a", {
    href: "https://addons.mozilla.org/firefox/downloads/file/1/x.xpi",
    class: "InstallButtonWrapper",
  }, [label]);
  // Unknown state leaves the label; known not-installed resets it.
  applyStateToElement(button, null);
  assert.strictEqual(label.nodeValue, "Remove from Oxide");
  applyStateToElement(button, { installed: false });
  assert.strictEqual(label.nodeValue, "Add to Oxide");
  assert.strictEqual(button.getAttribute("aria-disabled"), "false");
});

check("background relay: tabs cannot collide or cross replies, private refused", () => {
  const vm = require("vm");
  const bgSrc = fs.readFileSync(path.join(__dirname, "..",
    "android/app/src/main/assets/oxide_amo_brand/background.js"), "utf8");
  let onConnect = null;
  const nativeSent = [];
  let nativeListener = null;
  const nativePort = {
    postMessage: (m) => nativeSent.push(m),
    onMessage: { addListener: (fn) => { nativeListener = fn; } },
    onDisconnect: { addListener: () => {} },
  };
  const browser = {
    runtime: {
      id: "oxide-amo-brand@oxide.browser",
      connectNative: () => nativePort,
      onConnect: { addListener: (fn) => { onConnect = fn; } },
    },
  };
  vm.runInNewContext(bgSrc, { browser, URL, Map, setTimeout, clearTimeout },
    { timeout: 5000, codeGeneration: { strings: false, wasm: false } });
  assert.ok(onConnect, "background registered its content-port listener");

  const mkPort = (sender) => {
    const port = { name: "oxide-amo-brand-tab", sender, received: [], disconnected: false };
    port.postMessage = (m) => port.received.push(m);
    port.disconnect = () => { port.disconnected = true; };
    port.onMessage = { addListener: (fn) => { port.listener = fn; } };
    port.onDisconnect = { addListener: () => {} };
    return port;
  };
  const amo = (incognito) => ({
    id: "oxide-amo-brand@oxide.browser",
    url: "https://addons.mozilla.org/en-US/firefox/addon/clearurls/",
    tab: { id: 1, incognito },
  });
  const tabA = mkPort(amo(false));
  const tabB = mkPort(amo(false));
  onConnect(tabA);
  onConnect(tabB);
  // Both tabs number requests from 1; the relay must keep them apart.
  tabA.listener({ type: "amoState", id: "a@example.com", requestId: 1 });
  tabB.listener({ type: "amoRemove", id: "b@example.com", requestId: 1 });
  const sent = nativeSent.filter((m) => m.type === "amoState" || m.type === "amoRemove");
  assert.strictEqual(sent.length, 2);
  assert.notStrictEqual(sent[0].requestId, sent[1].requestId,
    "native request ids are minted by the relay, not taken from tabs");
  nativeListener({ type: "amoRemoved", requestId: sent[1].requestId, id: "b@example.com", ok: true, installed: false });
  assert.strictEqual(tabA.received.length, 0, "remove reply never lands in the other tab");
  assert.strictEqual(tabB.received.length, 1);
  assert.strictEqual(tabB.received[0].requestId, 1, "reply carries the tab's own request id");
  // Private/Tor and non-AMO senders are refused outright.
  const priv = mkPort(amo(true));
  onConnect(priv);
  assert.strictEqual(priv.disconnected, true, "private/Tor tab gets no route");
  const evil = mkPort({ id: "oxide-amo-brand@oxide.browser",
    url: "https://example.com/", tab: { id: 2, incognito: false } });
  onConnect(evil);
  assert.strictEqual(evil.disconnected, true, "non-AMO sender refused");
  // Malformed requests never reach the app.
  const before = nativeSent.length;
  tabA.listener({ type: "amoState", id: "has space", requestId: 2 });
  tabA.listener({ type: "listAll", id: "a@example.com", requestId: 3 });
  assert.strictEqual(nativeSent.length, before);
});

check("manifest carries geckoViewAddons + nativeMessaging (v41 root cause)", () => {
  // Without geckoViewAddons, Gecko routes the background's connectNative to
  // the desktop native-manifest path, which throws on Android: the port
  // reconnects forever and no state request ever reaches the app.
  const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, "..",
    "android/app/src/main/assets/oxide_amo_brand/manifest.json"), "utf8"));
  for (const perm of ["geckoViewAddons", "nativeMessaging",
    "https://addons.mozilla.org/*"]) {
    assert.ok(manifest.permissions.includes(perm),
      "manifest permission missing: " + perm);
  }
  assert.deepStrictEqual(manifest.background.scripts, ["background.js"]);
  assert.strictEqual(manifest.incognito, "not_allowed");
  // Every other Oxide built-in with a native port carries the same pair;
  // pin the pattern so a future manifest edit cannot drop it silently.
  const assets = path.join(__dirname, "..", "android/app/src/main/assets");
  for (const dir of fs.readdirSync(assets)) {
    const p = path.join(assets, dir, "manifest.json");
    if (!fs.existsSync(p)) continue;
    const m = JSON.parse(fs.readFileSync(p, "utf8"));
    if ((m.permissions || []).includes("nativeMessaging")) {
      assert.ok(m.permissions.includes("geckoViewAddons"),
        dir + " has nativeMessaging without geckoViewAddons");
    }
  }
});

check("diag stages match across content script and background whitelist", () => {
  const bgSrc = fs.readFileSync(path.join(__dirname, "..",
    "android/app/src/main/assets/oxide_amo_brand/background.js"), "utf8");
  for (const stage of brand.DIAG_STAGES) {
    assert.ok(bgSrc.includes('"' + stage + '": true'),
      "background DIAG_STAGES missing " + stage);
  }
});

check("background queues while native port is down, flushes on reconnect", () => {
  const vm = require("vm");
  const bgSrc = fs.readFileSync(path.join(__dirname, "..",
    "android/app/src/main/assets/oxide_amo_brand/background.js"), "utf8");
  // Fake timers: capture callbacks, fire them by hand.
  let timers = [];
  const fakeSetTimeout = (fn, ms) => { const t = { fn, ms, dead: false }; timers.push(t); return t; };
  const fakeClearTimeout = (t) => { if (t) t.dead = true; };
  const fireTimers = () => { const t = timers; timers = []; t.forEach((x) => { if (!x.dead) x.fn(); }); };

  let onConnect = null;
  const nativePorts = [];
  const browser = {
    runtime: {
      id: "oxide-amo-brand@oxide.browser",
      connectNative: () => {
        const p = { sent: [], disconnectFn: null };
        p.postMessage = (m) => p.sent.push(m);
        p.onMessage = { addListener: () => {} };
        p.onDisconnect = { addListener: (fn) => { p.disconnectFn = fn; } };
        nativePorts.push(p);
        return p;
      },
      onConnect: { addListener: (fn) => { onConnect = fn; } },
    },
  };
  vm.runInNewContext(bgSrc, {
    browser, URL, Map, setTimeout: fakeSetTimeout, clearTimeout: fakeClearTimeout,
  }, { timeout: 5000, codeGeneration: { strings: false, wasm: false } });
  assert.strictEqual(nativePorts.length, 1, "native connect attempted at startup");
  assert.strictEqual(nativePorts[0].sent[0].type, "hello");
  assert.strictEqual(nativePorts[0].sent[0].diag.connectNative, true);
  assert.strictEqual(nativePorts[0].sent[0].diag.disconnects, 0);

  const tab = {
    name: "oxide-amo-brand-tab",
    sender: {
      id: "oxide-amo-brand@oxide.browser",
      url: "https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/",
      tab: { id: 7, incognito: false },
    },
    received: [],
    postMessage(m) { this.received.push(m); },
    disconnect() {},
    onMessage: { addListener(fn) { tab.listener = fn; } },
    onDisconnect: { addListener: () => {} },
  };
  onConnect(tab);

  // Native port drops; a state request made during the outage is queued,
  // not failed, and flushed to the reconnected port.
  nativePorts[0].disconnectFn({ error: { message: "Native manifests are not supported on android" } });
  tab.listener({ type: "amoState", id: "uBlock0@raymondhill.net", requestId: 1 });
  assert.strictEqual(tab.received.length, 0, "queued request not failed at once");
  fireTimers(); // reconnect backoff (and the queue timer must not fire first)
  assert.strictEqual(nativePorts.length, 2, "background reconnected");
  const hello2 = nativePorts[1].sent.find((m) => m.type === "hello");
  assert.strictEqual(hello2.diag.disconnects, 1, "hello reports the drop");
  assert.ok(hello2.diag.lastError.includes("Native manifests"),
    "hello carries the bounded disconnect reason");
  const flushed = nativePorts[1].sent.find((m) => m.type === "amoState");
  assert.ok(flushed, "queued state request flushed after reconnect");
  assert.strictEqual(flushed.id, "uBlock0@raymondhill.net");

  // Diag: whitelisted stage forwarded bare; unknown stage and any attached
  // ID are dropped.
  tab.listener({ type: "amoDiag", stage: "state-ok-installed", id: "x@y.z" });
  tab.listener({ type: "amoDiag", stage: "list-everything" });
  const diags = nativePorts[1].sent.filter(
    (m) => m.type === "amoDiag" && m.stage === "state-ok-installed");
  assert.strictEqual(diags.length, 1);
  assert.deepStrictEqual(Object.keys(diags[0]).sort(), ["stage", "type"],
    "diag carries the stage name only, no ID");
});

check("background relay registers even without connectNative (no silent death)", () => {
  const vm = require("vm");
  const bgSrc = fs.readFileSync(path.join(__dirname, "..",
    "android/app/src/main/assets/oxide_amo_brand/background.js"), "utf8");
  let onConnect = null;
  const browser = {
    runtime: {
      id: "oxide-amo-brand@oxide.browser",
      // connectNative absent, as when the permission is missing.
      onConnect: { addListener: (fn) => { onConnect = fn; } },
    },
  };
  let timers = [];
  vm.runInNewContext(bgSrc, {
    browser, URL, Map,
    setTimeout: (fn, ms) => { const t = { fn, ms, dead: false }; timers.push(t); return t; },
    clearTimeout: (t) => { if (t) t.dead = true; },
  }, { timeout: 5000, codeGeneration: { strings: false, wasm: false } });
  assert.ok(onConnect, "content-port listener registered without connectNative");
  const tab = {
    name: "oxide-amo-brand-tab",
    sender: {
      id: "oxide-amo-brand@oxide.browser",
      url: "https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/",
      tab: { id: 3, incognito: false },
    },
    received: [],
    postMessage(m) { this.received.push(m); },
    disconnect() {},
    onMessage: { addListener(fn) { tab.listener = fn; } },
    onDisconnect: { addListener: () => {} },
  };
  onConnect(tab);
  tab.listener({ type: "amoState", id: "uBlock0@raymondhill.net", requestId: 9 });
  // Queue expiry (8s) eventually answers ok:false; nothing hangs forever.
  for (let i = 0; i < 40 && tab.received.length === 0; i++) {
    const t = timers; timers = []; t.forEach((x) => { if (!x.dead) x.fn(); });
  }
  assert.strictEqual(tab.received.length, 1);
  assert.strictEqual(tab.received[0].ok, false);
  assert.strictEqual(tab.received[0].requestId, 9);
});

chain.then(() => {
  console.log("AMO_BRAND_CHECK: " + passed + " passed, 0 failed");
}).catch((e) => {
  console.error(e);
  process.exit(1);
});
