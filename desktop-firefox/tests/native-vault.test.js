"use strict";
/* Native Passwords surface (Qasim 2026-12-26): vault screenshot was
   the extension HTML page with no sidebar/header and lots missing.
   Passwords now opens the native full-window surface
   (oxide://passwords, floating sidebar shell) wired to the real
   vault background via hidden bridge; vault.html is fallback only.
   Run: node tests/native-vault.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const bridge = read("vault/background.js");
const manifest = JSON.parse(read("vault/manifest.json"));
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;

let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (s, ...subs) => subs.every((x) => s.includes(x));

check("address bar reads oxide://settings/autofill (merged)",
  Core.internalUrl("vault") === "oxide://settings/autofill" &&
  Core.internalUrl("settings", "autofill") === "oxide://settings/autofill");
check("typed oxide://passwords routes to Autofill & Password",
  has(native, 'passwords: "settings"', 'passwords: "autofill"'));
check("native surface has create/unlock/lock/change/auto-lock/provider",
  has(native, "Create your Oxide vault", "Unlock vault", "Lock vault",
    "Change master password", "Auto-lock vault",
    'dataset.provider', "Bitwarden / Vaultwarden loaded only when you tap",
    "External password manager", "Search saved logins", "Add a login"));
check("native surface talks to real vault background",
  has(native, "vaultSend", "oxideVaultBridge", "vault@oxide.orin",
    "ExtensionStorageIDB", "ECDH", "AES-GCM",
    '"vault:status"', '"vault:create"', '"vault:unlock"',
    '"vault:lock"', '"vault:changePassword"', '"vault:list"',
    '"vault:add"', '"vault:delete"', '"vault:setUi"'));
check("master password typed twice, no recovery, desktop-only wording",
  has(native, "do not match", "cannot recover",
    "no fingerprint or face unlock"));
check("bridge encrypted, vault: messages only, deduped",
  has(bridge, "oxideVaultBridgePub", "ECDH", "AES-GCM",
    'startsWith("vault:")', "bridgeSeen"));
check("no bridge page shipped / not web-accessible",
  !manifest.web_accessible_resources &&
  !require("fs").existsSync(path.join(root, "vault/bridge.html")));
check("vault.html remains fallback, native intercepts its navigation",
  has(native, '"vault.html": "settings"', '"passwords/vault": "settings"'));
check("password inputs styled in native shell",
  has(native, "input[type=password]", ".pwrow"));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
