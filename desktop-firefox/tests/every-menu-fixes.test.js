"use strict";
/* Every-menu audit fixes: vault bridge timeout, oxide://passwords
   URL, Library own summary, Sync pairing toggle removed, History
   wording without Places. Run: node tests/every-menu-fixes.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const cfg = read("build/autoconfig/oxide.cfg");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

// Passwords merged into Autofill & Password: URL reads settings/autofill
check("cfg maps vault surface to settings",
  has(cfg, '"oxide://settings/autofill"', '"vault.html": "settings"',
    '"about:logins": "settings"', "passwords: ["));
check("native internalUrl passwords",
  has(native, 'if (surface === "vault") return "oxide://settings/autofill"'));

// Bridge: encrypted storage channel (privileged chrome cannot
// message extension pages in stock ESR)
check("vault bridge encrypted storage channel",
  has(native, "ExtensionStorageIDB", "oxideVaultBridge",
    "ECDH", "AES-GCM"));
check("vault bridge waits for background key",
  has(native, "oxideVaultBridge", "did not start in time"));

// Library own summary, not bookmarks duplicate
check("library summary sections",
  has(native, "Library is its own summary surface",
    'section("Bookmarks"', 'section("History"',
    'section("Downloads"', 'section("Reading list"') &&
  !native.includes("return SURFACES.bookmarks(win, body)"));

// Sync pairing status is not a toggle
const sync = native.slice(native.indexOf("    sync(win, body)"),
  native.indexOf("    settings(win, body)"));
check("sync pairing status row, no toggle",
  sync.includes("Pairing status") && !sync.includes('toggleRow(win, "Pairing'));

// History wording: no Places in user-visible strings
const hist = native.slice(native.indexOf("    async history(win, body)"),
  native.indexOf("    async bookmarks(win, body)"));
check("history wording plain, no Places",
  hist.includes("Pages you have visited on this device") &&
  !/from Places|Places\./.test(hist));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
