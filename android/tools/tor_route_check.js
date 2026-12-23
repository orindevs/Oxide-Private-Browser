// Checks the Oxide Tor Route rules and manifest (no device needed).
// Run: node tools/tor_route_check.js
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..", "android", "app", "src", "main", "assets", "oxide_tor_route");
const { decideRoute, FAIL_CLOSED } = require(path.join(root, "route.js"));
const torStores = new Set(["oxide-tor-store-1"]);
const manifest = JSON.parse(fs.readFileSync(path.join(root, "manifest.json"), "utf8"));
const script = fs.readFileSync(path.join(root, "tor_session.js"), "utf8");

let pass = 0, fail = 0;
function check(name, ok) {
  if (ok) { pass++; console.log("PASS " + name); }
  else { fail++; console.log("FAIL " + name); }
}
const torSet = new Set([7]);
const onPort = 9150;
const isTor = (r, port) => r.type === "socks" && r.host === "127.0.0.1" && r.port === port && r.proxyDNS === true;
const isFail = r => JSON.stringify(r) === JSON.stringify(FAIL_CLOSED);
const isDirect = r => r.type === "direct";

// Tor tab ids are routed. Tabless private-context requests fail closed while
// a Tor tab is open, unless their specific cookie store is a Tor store.
check("Tor tab id uses Tor when Tor is on", isTor(decideRoute({ tabId: 7 }, torSet, onPort), onPort));
check("Tor tab id fails closed when Tor is off", isFail(decideRoute({ tabId: 7 }, torSet, 0)));
check("regular tab goes direct when Tor is on", isDirect(decideRoute({ tabId: 3 }, torSet, onPort)));
check("regular tab goes direct when Tor is off", isDirect(decideRoute({ tabId: 3 }, torSet, 0)));
check("private tab (incognito) goes direct, not Tor", isDirect(decideRoute({ tabId: 4, incognito: true }, torSet, onPort)));
check("private tab with a Tor-like cookie store goes direct", isDirect(decideRoute({ tabId: 4, incognito: true, cookieStoreId: "firefox-container-3" }, torSet, onPort)));
check("tabless normal request (incognito false) goes direct while Tor is on", isDirect(decideRoute({ tabId: -1, incognito: false }, torSet, onPort)));
check("tabless private request fails closed while Tor is on", isFail(decideRoute({ tabId: -1, incognito: true }, torSet, onPort)));
check("tabless request from a recorded Tor cookie store uses Tor", isTor(decideRoute({ tabId: -1, incognito: true, cookieStoreId: "oxide-tor-store-1" }, torSet, onPort, torStores), onPort));
check("tabless request from a Tor store fails closed when Tor is off", isFail(decideRoute({ tabId: -1, incognito: true, cookieStoreId: "oxide-tor-store-1" }, torSet, 0, torStores)));
check("tabless request with the generic private store still fails closed", isFail(decideRoute({ tabId: -1, incognito: true, cookieStoreId: "firefox-private" }, torSet, onPort, new Set(["firefox-private"]))));
check("tabless onion request fails closed, never direct DNS", isFail(decideRoute({ tabId: -1, incognito: true, url: "http://example.onion/" }, torSet, onPort)));
check("tabless request with an unknown context fails closed while Tor is on", isFail(decideRoute({ tabId: -1 }, torSet, onPort)));
check("tabless request of unknown context fails closed while Tor is on", isFail(decideRoute({}, torSet, onPort)));
// re-registration outstanding after a background restart.
check("unregistered private tab fails closed while reregistering", isFail(decideRoute({ tabId: 9, incognito: true }, new Set(), onPort, null, true)));
check("unregistered unknown-context tab fails closed while reregistering", isFail(decideRoute({ tabId: 9 }, new Set(), onPort, null, true)));
check("normal-context tab still direct while reregistering", isDirect(decideRoute({ tabId: 9, incognito: false }, new Set(), onPort, null, true)));
check("tabless private fails closed while reregistering with no registrations", isFail(decideRoute({ tabId: -1, incognito: true }, new Set(), onPort, null, true)));
check("registered Tor tab still uses Tor while reregistering", isTor(decideRoute({ tabId: 7, incognito: true }, torSet, onPort, null, true), onPort));
// extension pages are local and go direct, including from a Tor tab. A network request from a Tor tab does not.
check("moz-extension page inside a Tor tab goes direct", isDirect(decideRoute({ tabId: 7, url: "moz-extension://1f2e3d4c-0000-4000-8000-000000000001/options.html" }, torSet, onPort)));
check("moz-extension page while Tor is off goes direct", isDirect(decideRoute({ tabId: 7, url: "moz-extension://1f2e3d4c-0000-4000-8000-000000000001/options.html" }, torSet, 0)));
check("moz-extension tabless request while Tor is on goes direct", isDirect(decideRoute({ tabId: -1, incognito: true, url: "moz-extension://1f2e3d4c-0000-4000-8000-000000000001/x.js" }, torSet, onPort)));
check("http request inside a Tor tab still goes through Tor", isTor(decideRoute({ tabId: 7, url: "https://example.com/" }, torSet, onPort), onPort));
check("http request inside a Tor tab fails closed when Tor is off", isFail(decideRoute({ tabId: 7, url: "https://example.com/" }, torSet, 0)));
check("about: page inside a Tor tab goes direct", isDirect(decideRoute({ tabId: 7, url: "about:blank" }, torSet, onPort)));
check("tabless request goes direct when no Tor tab is open", isDirect(decideRoute({ tabId: -1, incognito: true }, new Set(), onPort)));
check("removing a Tor tab id sends it direct again", isDirect(decideRoute({ tabId: 7 }, new Set(), onPort)));
check("fail-closed route is never direct", FAIL_CLOSED.type === "socks" && FAIL_CLOSED.port === 1);
check("SOCKS route always asks for remote DNS", isTor(decideRoute({ tabId: 7 }, torSet, onPort), onPort) && decideRoute({ tabId: 7 }, torSet, onPort).proxyDNS === true);
check("manifest id matches the Kotlin constant", manifest.browser_specific_settings.gecko.id === "oxide-tor-route@oxide.browser");
check("manifest asks for proxy, tabs and the native messaging permissions", ["proxy", "tabs", "nativeMessaging", "geckoViewAddons", "nativeMessagingFromContent"].every(p => manifest.permissions.includes(p)));
check("manifest does not ask for webRequest", !manifest.permissions.includes("webRequest"));
check("content script matches about:blank too", manifest.content_scripts[0].match_about_blank === true && manifest.content_scripts[0].js.join() === "tor_session.js");
check("content script uses the agreed port names", script.includes("oxide_tor_session") && script.includes("oxide-tor-tab"));

// loading route.js with a stubbed `browser` must ack every config
// with the applied port, before/independent of resync's tabs.query.
(function configAckCheck() {
  const posted = [];
  let nativeListener = null;
  global.browser = {
    runtime: {
      connectNative: () => ({
        onMessage: { addListener: fn => { nativeListener = fn; } },
        onDisconnect: { addListener: () => {} },
        postMessage: msg => posted.push(msg),
      }),
      onConnect: { addListener: () => {} },
    },
    tabs: { onRemoved: { addListener: () => {} }, query: () => Promise.resolve([]) },
    proxy: { onRequest: { addListener: () => {} } },
  };
  delete require.cache[require.resolve(path.join(root, "route.js"))];
  require(path.join(root, "route.js"));
  check("config listener registered", typeof nativeListener === "function");
  nativeListener({ type: "config", socksPort: 9150 });
  check("config acks the applied socksPort",
    posted.some(m => m.type === "configAck" && m.socksPort === 9150));
  posted.length = 0;
  nativeListener({ type: "config", socksPort: 70000 });
  check("invalid config acks 0, never the requested port",
    posted.some(m => m.type === "configAck" && m.socksPort === 0) &&
    !posted.some(m => m.type === "configAck" && m.socksPort === 70000));
  posted.length = 0;
  nativeListener({ type: "config", socksPort: 9150.5 });
  check("non-integer config acks 0",
    posted.some(m => m.type === "configAck" && m.socksPort === 0));
  delete global.browser;
})();

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail === 0 ? 0 : 1);
