"use strict";
/* Shield parity (Android 2026-12-26): Identity full controls inside
   Shield, cookie 3-way, query stripping, DoH providers, WebRTC
   policy, filter-lists honest status, site settings customized-top
   + named-host binding. Run: node tests/shield-parity.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
const userJs = fs.readFileSync(path.join(root, "profile/user.js"), "utf8");
const branding = fs.readFileSync(path.join(root,
  "build/branding/oxide/pref/firefox-branding.js"), "utf8");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...x) => x.every((y) => native.includes(y));

/* Cookie 3-way */
check("cookie modes are Android's three, engine values 5/2/4",
  JSON.stringify(Core.COOKIE_MODES.map((m) => m[0])) === "[5,2,4]" &&
  Core.cookieModeFor(2) === 2 && Core.cookieModeFor(4) === 4 &&
  Core.cookieModeFor(0) === 5 && Core.cookieModeFor("x") === 5);
check("cookie mode writes normal + private prefs",
  has('setInt("network.cookie.cookieBehavior", mode)',
      'setInt("network.cookie.cookieBehavior.pbmode", mode)'));

/* Query stripping + bounce tracking */
check("query stripping toggle writes ESR prefs",
  has('"privacy.query_stripping.enabled"',
      '"privacy.query_stripping.enabled.pbmode"',
      "Remove tracking codes from links"));
check("bounce tracking toggle writes mode pref",
  has('"privacy.bounceTrackingProtection.mode"', "Block bounce tracking"));

/* DoH */
check("DoH providers = Android list (12 + custom, Cloudflare first)",
  Core.DOH_PROVIDERS.length === 13 &&
  Core.DOH_PROVIDERS[0][2] ===
    "https://mozilla.cloudflare-dns.com/dns-query" &&
  Core.DOH_PROVIDERS[12][0] === "custom" &&
  Core.dohProviderForUrl("https://dns.quad9.net/dns-query") === "quad9" &&
  Core.dohProviderForUrl("https://example.com/dns") === "custom");
check("custom DoH validation: https, no password/fragment",
  Core.validDohUrl("https://dns.nextdns.io/abc") &&
  !Core.validDohUrl("http://dns.nextdns.io/abc") &&
  !Core.validDohUrl("https://user:pw@dns.example.com/dns") &&
  !Core.validDohUrl("https://dns.example.com/dns#x") &&
  !Core.validDohUrl("https://localhost/dns"));
check("DoH applier writes trr mode/uri, strict fail-closed",
  has('setInt("network.trr.mode", !on ? 0 : strict ? 3 : 2)',
      'setStr("network.trr.uri", url)', "Strict",
      "Not used in Tor tabs"));

/* WebRTC */
check("WebRTC policies map to ice prefs",
  Core.webrtcPrefs("protected")["media.peerconnection.ice.no_host"] &&
  Core.webrtcPrefs("proxy")["media.peerconnection.ice.proxy_only"] &&
  Core.webrtcPrefs("off")["media.peerconnection.enabled"] === false &&
  Core.webrtcModeFor({ enabled: false }) === "off" &&
  Core.webrtcModeFor({ enabled: true, proxyOnly: true }) === "proxy" &&
  Core.webrtcModeFor({ enabled: true }) === "protected");

/* Identity inside Shield */
check("identity presets incl Off; Maximum = engine RFP only",
  JSON.stringify(Core.IDENTITY_PRESETS) ===
    '["balanced","maximum","custom","off"]' &&
  Core.identityPresetPrefs("maximum")["privacy.resistFingerprinting"] &&
  !Core.identityPresetPrefs("balanced")["privacy.resistFingerprinting"] &&
  Core.identityPresetPrefs("balanced")["privacy.fingerprintingProtection"] &&
  !Core.identityPresetPrefs("off")["privacy.fingerprintingProtection"] &&
  Core.identityPreset("bogus") === "balanced");
check("identity surfaces = content-script keys",
  JSON.stringify(Core.IDENTITY_SURFACES) === JSON.stringify(
    ["canvas","webgl","audio","fonts","screen","hardware","timezone",
     "language","device","navigator","mediaDevices","speechVoices",
     "hideExtensions","location","motionSensors","battery",
     "letterbox"]));
check("identity controls render inside Shield section",
  has('"Identity Shield"', "identityShieldNodes(win, body",
      'data-identity-preset', "PC profile", "Canvas noise",
      "Mock location", "Battery, sensors & plugins"));
check("identity syncs to identity slice storage + engine prefs",
  has('"oxideIdentity-level"', '"oxideIdentity-toggles"',
      '"oxideIdentity-custom"', "syncIdentityStorage()",
      'setBool("webgl.enable-debug-renderer-info", !on)',
      'setBool("dom.battery.enabled", !on)',
      'setBool("device.sensors.enabled", !on)'));
check("any surface change moves to Custom; honest limits copy",
  has('applyIdentityPreset("custom", win)',
      "never mocked", "Page-level mocks can be raced"));
check("no misleading identity/uBlock claims left",
  !native.includes("Full Identity controls are being moved") &&
  !native.includes("uBlock Origin stays on") &&
  !native.includes("Balanced mocks canvas"));

/* Filter lists honest status */
check("filter lists honest: Oxide lists, counts, no uBO claim",
  has('"uBlock0@raymondhill.net"', "Update now",
      "uBlock Origin is not included in Oxide", "Ad blocking",
      "oxide.shield.ublock", "oxideFilterMeta", "oxideFilterHosts",
      "oxideFilterUpdateRequest", "update once a day"));

/* Site settings customized-top + named host */
check("customized sites model dedupes/joins/sorts, empty stays empty",
  JSON.stringify(Core.customizedSitesModel([
    { host: ".Example.com", why: "camera blocked" },
    { host: "example.com", why: "shred on close" },
    { host: "a.example", why: "Shields down" }, { host: "", why: "x" }])) ===
  JSON.stringify([
    { host: "a.example", why: "Shields down" },
    { host: "example.com", why: "camera blocked · shred on close" }]) &&
  Core.customizedSitesModel([]).length === 0);
check("site settings: customized top, exact empty text, all sites below",
  has("Customized sites", "No website settings customized", "All sites") &&
  native.indexOf("Customized sites") < native.indexOf('"All sites"') ||
  native.indexOf("Customized sites") <
    native.indexOf("allHead.innerHTML"));
check("site controls bind to named host principal, not effective tab",
  has("createContentPrincipal", "hostPermState(host, type)",
      "setHostPerm(host, type", '"Site settings for " + host',
      "Every control on this page applies to this site only",
      "No site chosen yet"));
check("shred + shields-down per named site in site settings",
  has("Delete this site's data when the tab closes", '"Shields down for this site"',
      'hostPermState(host, "trackingprotection")'));

/* Defaults not pinned in user.js */
check("Shield choices not pinned in user.js; defaults in branding",
  !/^user_pref\("network\.trr\.mode"/m.test(userJs) &&
  !/^user_pref\("network\.cookie\.cookieBehavior"/m.test(userJs) &&
  !/^user_pref\("media\.peerconnection\.ice\.no_host"/m.test(userJs) &&
  branding.includes('pref("network.trr.mode", 2)') &&
  branding.includes('pref("privacy.query_stripping.enabled", true)') &&
  branding.includes('pref("privacy.bounceTrackingProtection.mode", 1)'));

console.log(`\nshield-parity: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
