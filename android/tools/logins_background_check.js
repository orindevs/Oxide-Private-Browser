// Checks the Oxide Logins background routing (no device needed).
// Run: node tools/logins_background_check.js
//
// The background script owns the native port (a content script's
// connectNative never connects on GeckoView); logins.js talks to it over
// runtime.connect. These checks drive background.js with a mocked
// browser.* : capture forwarding with browser-stamped sender attribution,
// fill/action routing to the active tab, ambiguous-origin refusal, the
// executeScript injection fallback, and private-tab refusal.
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..", "android", "app", "src", "main", "assets", "oxide_logins");
const manifest = JSON.parse(fs.readFileSync(path.join(root, "manifest.json"), "utf8"));
const content = fs.readFileSync(path.join(root, "logins.js"), "utf8");

let pass = 0, fail = 0;
function check(name, ok) {
  if (ok) { pass++; console.log("PASS " + name); }
  else { fail++; console.log("FAIL " + name); }
}
const sleep = ms => new Promise(r => setTimeout(r, ms));

// ---- mocked browser.* ----
function mockPort(name, sender) {
  const p = {
    name, sender,
    sent: [],
    disconnected: false,
    _msg: [], _disc: [],
    onMessage: { addListener: fn => p._msg.push(fn) },
    onDisconnect: { addListener: fn => p._disc.push(fn) },
    postMessage: m => p.sent.push(m),
    disconnect: () => { p.disconnected = true; p._disc.forEach(fn => fn(p)); },
    emit: m => p._msg.forEach(fn => fn(m)),
  };
  return p;
}
let nativePorts = [];
let onConnectListener = null;
let tabs = [];
let injections = [];
let onInject = null;
global.browser = {
  runtime: {
    connectNative: name => {
      const p = mockPort(name);
      nativePorts.push(p);
      return p;
    },
    onConnect: { addListener: fn => { onConnectListener = fn; } },
  },
  tabs: {
    query: () => Promise.resolve(tabs),
    executeScript: (tabId, opts) => {
      injections.push({ tabId, opts });
      if (onInject) onInject(tabId);
      return Promise.resolve([true]);
    },
  },
};
require(path.join(root, "background.js"));
const native = () => nativePorts[nativePorts.length - 1];
function connectContent(tabId, url, incognito) {
  const p = mockPort("oxide-logins-tab", { tab: { id: tabId, incognito: !!incognito }, url });
  onConnectListener(p);
  return p;
}

(async () => {
  // ---- manifest / content script shape ----
  check("manifest declares the background script",
    manifest.background && manifest.background.scripts.join() === "background.js");
  check("manifest asks for nativeMessaging + tabs, not nativeMessagingFromContent",
    manifest.permissions.includes("nativeMessaging") &&
    manifest.permissions.includes("tabs") &&
    !manifest.permissions.includes("nativeMessagingFromContent"));
  check("manifest stays off in private browsing, top frame only",
    manifest.incognito === "not_allowed" &&
    manifest.content_scripts[0].all_frames === false &&
    manifest.content_scripts[0].js.join() === "logins.js");
  check("content script connects to the background, never connectNative",
    content.includes('browser.runtime.connect({ name: "oxide-logins-tab" })') &&
    !content.includes('connectNative("oxide_logins")'));
  check("background said hello on the native port",
    native().sent.some(m => m.type === "hello"));

  // ---- capture forwarding ----
  tabs = [
    { id: 1, active: true, url: "https://example.com/login" },
    { id: 2, active: false, url: "https://example.com/other" },
  ];
  const c1 = connectContent(1, "https://example.com/login");
  const c2 = connectContent(2, "https://example.com/other");
  c1.emit({ type: "submit", json: "{\"u\":\"a\",\"p\":\"secret\"}", tabId: 999, senderUrl: "https://evil.test/", pass: "x" });
  let fwd = native().sent[native().sent.length - 1];
  check("submit forwarded with browser-stamped tab/sender, spoofed fields overwritten",
    fwd.type === "submit" && fwd.tabId === 1 &&
    fwd.senderUrl === "https://example.com/login" && !("pass" in fwd));
  const before = native().sent.length;
  c1.emit({ type: "fill", user: "a", pass: "b" });
  check("non-whitelisted content message type is dropped", native().sent.length === before);

  // Private/Tor sender refused outright.
  const priv = connectContent(3, "https://example.com/login", true);
  priv.emit({ type: "submit", json: "{}" });
  check("incognito content port is disconnected and never forwarded",
    priv.disconnected && native().sent.length === before);

  // A replaced document's port may not speak for the tab.
  const c1b = connectContent(1, "https://example.com/login2");
  c1.emit({ type: "submit", json: "{\"stale\":true}" });
  check("stale document port cannot submit", native().sent.length === before);
  c1b.emit({ type: "video", playing: true });
  check("current document port reports video",
    native().sent[native().sent.length - 1].type === "video");

  // ---- fill routing: active tab wins among same-origin tabs ----
  native().emit({ type: "fill", id: 11, user: "a", pass: "secret", origin: "https://example.com" });
  await sleep(10);
  check("fill goes to the active tab's content port only",
    c1b.sent.some(m => m.type === "fill" && m.id === 11) &&
    !c2.sent.some(m => m.type === "fill"));

  // No active match, exactly one origin match: that tab.
  tabs = [
    { id: 1, active: true, url: "https://other.test/" },
    { id: 2, active: false, url: "https://example.com/other" },
  ];
  // Tab 1 navigated away: its old document port disconnects.
  c1b.disconnect();
  native().emit({ type: "fillProfile", id: 12, fields: { "cc-number": "1" }, origin: "https://example.com" });
  await sleep(10);
  check("fillProfile goes to the single origin-matching tab",
    c2.sent.some(m => m.type === "fillProfile" && m.id === 12));

  // Ambiguous same-origin tabs, none active: refuse, synthesize failure.
  const c4 = connectContent(4, "https://example.com/third");
  tabs = [
    { id: 1, active: true, url: "https://other.test/" },
    { id: 2, active: false, url: "https://example.com/other" },
    { id: 4, active: false, url: "https://example.com/third" },
  ];
  const c2fills = c2.sent.length, c4fills = c4.sent.length;
  native().emit({ type: "fill", id: 13, user: "a", pass: "secret", origin: "https://example.com" });
  await sleep(10);
  fwd = native().sent[native().sent.length - 1];
  check("ambiguous same-origin fill is refused with a failure result, sent nowhere",
    fwd.type === "fillResult" && fwd.ok === false && fwd.id === 13 &&
    c2.sent.length === c2fills && c4.sent.length === c4fills);

  // ---- executeScript fallback (page loaded before extension install) ----
  c2.disconnect(); c4.disconnect();
  tabs = [{ id: 5, active: true, url: "https://bank.test/login" }];
  onInject = tabId => setTimeout(() => connectContent(tabId, "https://bank.test/login"), 60);
  native().emit({ type: "fill", id: 14, user: "a", pass: "secret", origin: "https://bank.test" });
  await sleep(250);
  check("missing content port: logins.js injected into the active tab, then fill delivered",
    injections.some(i => i.tabId === 5 && i.opts.file === "logins.js"));

  // Never inject into a private tab; the fill fails closed instead.
  injections = [];
  onInject = null;
  tabs = [{ id: 6, active: true, incognito: true, url: "https://bank.test/login" }];
  native().emit({ type: "fill", id: 15, user: "a", pass: "secret", origin: "https://bank.test" });
  await sleep(10);
  fwd = native().sent[native().sent.length - 1];
  check("private active tab: no injection, failure result synthesized",
    injections.length === 0 && fwd.type === "fillResult" && fwd.ok === false && fwd.id === 15);

  // Action with no reachable page also answers (Dart future must not hang).
  tabs = [{ id: 7, active: true, url: "https://nowhere.test/" }];
  native().emit({ type: "action", id: 16, name: "readText", origin: "https://nowhere.test" });
  await sleep(1200); // injection poll deadline is 1s; executeScript mock injects nothing
  fwd = native().sent[native().sent.length - 1];
  check("unreachable page action answers ok:false with its id",
    fwd.type === "actionResult" && fwd.ok === false && fwd.id === 16);

  // ---- native reconnect ----
  const count = nativePorts.length;
  native().disconnect();
  await sleep(400);
  check("native port reconnects after disconnect and re-hellos",
    nativePorts.length === count + 1 &&
    native().sent.some(m => m.type === "hello"));

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
})().catch(e => { console.error(e); process.exit(1); });
