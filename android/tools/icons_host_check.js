// Behaviour check for the icon fetch host rule in oxide_icons/icons.js (audit fix, 19 Dec 2026).
// Loads the real isPrivateHostName / isPrivateIpv4 functions from icons.js and checks them against
// loopback, private, link-local, CGNAT, unspecified, IPv6 and public-host cases.
// Run: node tools/icons_host_check.js   (exit 0 when every case passes)
"use strict";
const fs = require("fs");
const path = require("path");

const src = fs.readFileSync(
  path.join(__dirname, "..", "android/app/src/main/assets/oxide_icons/icons.js"),
  "utf8"
);
const start = src.indexOf("function isPrivateHostName(");
if (start < 0) {
  console.log("FAIL isPrivateHostName not found in icons.js");
  process.exit(1);
}
// The helper functions sit at the end of icons.js, so they run to the end of the file.
const isPrivateHostName = new Function(src.slice(start) + "\nreturn isPrivateHostName;")();

// [host as URL.hostname gives it, expected private?]
const CASES = [
  ["localhost", true],
  ["localhost.", true],
  ["app.localhost.", true],
  ["printer.local", true],
  ["nas.internal", true],
  ["router.lan", true],
  ["example.onion", true],
  ["example.com.", false],
  ["app.localhost", true],
  ["[::1]", true],
  ["[::]", true],
  ["127.0.0.1", true],
  ["127.5.4.3", true],
  ["10.1.2.3", true],
  ["192.168.0.5", true],
  ["172.16.0.1", true],
  ["172.31.255.1", true],
  ["172.32.0.1", false],
  ["169.254.1.1", true],
  ["100.64.0.1", true],
  ["100.128.0.1", false],
  ["0.0.0.0", true],
  ["224.0.0.1", true],
  ["[fe80::1]", true],
  ["[fe9::1]", true],
  ["[fea::1]", true],
  ["[febf::1]", true],
  ["[fd00::1]", true],
  ["[fc00::1]", true],
  ["[::ffff:7f00:1]", true],
  ["[::ffff:127.0.0.1]", true],
  ["[2001:db8::1]", false],
  ["fcdn.example.com", false],
  ["fdroid.org", false],
  ["feeds.example.com", false],
  ["example.com", false],
  ["8.8.8.8", false],
];

let failed = 0;
for (const [host, want] of CASES) {
  const got = isPrivateHostName(host);
  if (got !== want) {
    failed++;
    console.log(`FAIL ${host}: expected ${want}, got ${got}`);
  }
}
if (failed === 0) {
  console.log(`${CASES.length} passed, 0 failed`);
} else {
  console.log(`${failed} failed of ${CASES.length}`);
}
process.exit(failed === 0 ? 0 : 1);
