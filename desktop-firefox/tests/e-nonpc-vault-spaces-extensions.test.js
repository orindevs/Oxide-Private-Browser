"use strict";
/* E non-PC partials (2026-12-27): Bitwarden origins grant, Spaces
   group picker, native vault backup, extension private-window /
   update / blocklist / install-confirm controls. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (f) => fs.readFileSync(path.join(root, f), "utf8");
let pass = 0, fail = 0;
const check = (name, ok) => { ok ? pass++ : fail++;
  console.log((ok ? "ok   " : "FAIL ") + name); };

const BW = require(path.join(root, "vault/bitwarden.js"));
check("bitwarden origins: cloud grants identity+api, not vault",
  JSON.stringify(BW.origins("https://vault.bitwarden.com")) ===
  JSON.stringify(["https://identity.bitwarden.com/*",
    "https://api.bitwarden.com/*"]));
check("bitwarden origins: eu cloud",
  BW.origins("https://vault.bitwarden.eu")
    .includes("https://identity.bitwarden.eu/*"));
check("bitwarden origins: self-hosted single origin",
  JSON.stringify(BW.origins("https://vault.example.com/base")) ===
  JSON.stringify(["https://vault.example.com/*"]));
check("bitwarden origins: localhost http allowed",
  BW.origins("http://127.0.0.1:8767")[0] === "http://127.0.0.1/*");
const vaultManifest = JSON.parse(read("vault/manifest.json"));
check("vault optional permissions cover localhost servers",
  vaultManifest.optional_permissions.includes("http://127.0.0.1/*") &&
  vaultManifest.optional_permissions.includes("http://localhost/*"));

const spaces = read("spaces/spaces.js");
check("spaces fallback New group is a picker, not first-3 auto-group",
  spaces.includes("groupPicker") &&
  spaces.includes("data-group-pick") &&
  !spaces.includes(".slice(0, 3)"));
check("spaces picker groups only ticked tabs, named by user",
  spaces.includes("const ids = picked()") &&
  spaces.includes("groupPickName"));

const native = read("build/autoconfig/oxide-native.js");
check("native Bitwarden save grants fetch origins to vault slice",
  native.includes("vault:bitwardenOrigins") &&
  native.includes('EP.add("vault@oxide.orin"'));
check("vault popup has Export backup / Import backup / Import CSV",
  native.includes('"Export backup"') &&
  native.includes('"Import backup…"') &&
  native.includes('"Import CSV…"') &&
  native.includes('type: "vault:export"') &&
  native.includes('type: "vault:importRecord"') &&
  native.includes('type: "vault:importCsv"'));
check("extension Private windows uses internal permission",
  native.includes('"internal:privateBrowsingAllowed"') &&
  !native.includes("a.privateBrowsingAllowed = v"));
check("extension card/details show engine-disabled + blocklist",
  native.includes("Turned off by Oxide for safety") &&
  native.includes("a.blocklistState") &&
  native.includes("flagged as unsafe"));
check("extension per-addon update check + auto-update control",
  native.includes('"Automatic updates"') &&
  native.includes("applyBackgroundUpdates") &&
  native.includes("findUpdates") &&
  native.includes('"Install update"'));
check("install from file confirms permissions before installing",
  native.includes("Only install extension files from people you trust") &&
  native.indexOf("const confirmed = await") <
    native.indexOf("install.install();",
      native.indexOf("const confirmed = await")));

console.log(`\ne-nonpc: ${pass}/${pass + fail} pass`);
process.exit(fail ? 1 : 0);
