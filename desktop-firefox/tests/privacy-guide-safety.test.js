"use strict";
/* Privacy Guide + Safety Check (Qasim 2026-12-26, Chrome pattern):
   guided steps + one-tap local check inside Oxide Shield, entry
   rows on top, Settings search finds both. No AI/account/server. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...subs) => subs.every((x) => native.includes(x));

check("guide + safety icons", has("compass:", "badgeCheck:",
  '"Privacy Guide": "compass"', '"Safety Check": "badgeCheck"'));
check("shield top entry rows", has("data-oxide-entry",
  '"Privacy Guide",\n        "Step-by-step review',
  '"Safety Check",\n        "Quick safety check'));
check("guide sections drill-in", has('secthead", "Privacy Guide"',
  'secthead", "Safety Check"', "privacyGuideCard(win)",
  "safetyCheckCard(win)"));
check("guide 7 steps", has('"Oxide Shield"', '"Tracking & cookies"',
  '"Fingerprint protection"', '"Private & Tor"', '"Search engine"',
  '"Who owns this site"', 'title: "Sync"'));
check("guide progress + back/next", has("guidebar", "Step ",
  '"Back"', '"Next"', '"Finish"', "Privacy Guide complete"));
check("guide controls real prefs", has(
  "privacy.trackingprotection.enabled", "network.cookie.cookieBehavior",
  "oxide.identity.preset", "privacy.resistFingerprinting.pbmode",
  "applySearchChoice(win, \"normal\", sel.value)", "oxide.whois.enabled",
  "oxide.sync.enabled"));
check("guide search offers only the 9 Oxide engines",
  native.includes('filter(([id]) => id !== "ddgOnion")'));
check("safety checks all areas", has('"Oxide version"', '"Oxide Shield"',
  '"Fingerprint protection"', '"Cookies"', '"Passwords"',
  '"Extensions"', '"Site permissions"', '"Tor"', '"Sync"'));
check("safety honest states", has("Checks this device ",
  "syncPairLabel()",
  "Nothing is sent to a server"));
check("safety fix buttons open right pages", has("openShieldDrill",
  'openPanel(win, "identity")', 'openPanel(win, "vault")',
  'openPanel(win, "extensions")', 'openPanel(win, "private")',
  'openPanel(win, "sync")', 'openPanel(win, "about")'));
check("guide/safety entries in Shield", has('"Privacy Guide"',
  '"Safety Check"', "Privacy Guide"));
check("no AI/account in guide copy",
  !/privacy guide[^"]*account sign/i.test(native) &&
  native.includes("no AI answers in Oxide"));
console.log(`\nprivacy-guide-safety: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
