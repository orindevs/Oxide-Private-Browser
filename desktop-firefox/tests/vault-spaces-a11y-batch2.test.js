"use strict";
/* Audit batch 2 slice A: Vault + Spaces accessibility/labels.
   Static pins: real labels (not placeholder-only), describedby/
   invalid wiring, live regions, backup gating before unlock,
   Spaces UUID subtitle + plural + ON-toggle + neutral headings.
   White text on orange primaries is Qasim's rule (not black). */
const fs = require("fs"), path = require("path"), assert = require("assert");
const root = path.join(__dirname, "..");
const read = (f) => fs.readFileSync(path.join(root, f), "utf8");
let pass = 0;
const ok = (cond, msg) => { assert(cond, msg); pass++; };

const vhtml = read("vault/vault.html"), vjs = read("vault/vault.js"),
  vcss = read("vault/vault.css");
for (const label of ["Master password", "Repeat master password",
  "Bitwarden master password", "2FA code (only if asked)", "Name",
  "Site", "Username", "Password", "Notes (optional)",
  "Backup master password (import only)", "New master password",
  "Repeat new password"])
  ok(vhtml.includes(`<span>${label}</span>`), "vault visible label: " + label);
ok(vhtml.includes('for="vaultSearch"'), "vault search label");
ok(vhtml.includes('for="neverSites"'), "never-sites label");
ok((vhtml.match(/aria-describedby=/g) || []).length >= 15,
  "vault aria-describedby wiring");
ok(vjs.includes('setAttribute("aria-invalid", "true")'),
  "vault aria-invalid set on error");
ok(vjs.includes('removeAttribute("aria-invalid")'),
  "vault aria-invalid cleared on edit");
ok(vhtml.includes('id="vaultLive" role="status" aria-live="polite"'),
  "vault-local live region");
ok((vhtml.match(/aria-live="polite"/g) || []).length >= 6,
  "vault hints/chip are live regions");
for (const id of ["exportBtn", "importCsvBtn", "changePwBtn",
  "newMasterPw", "newMasterPwConfirm"])
  ok(new RegExp(`id="${id}"[^>]*disabled`).test(vhtml),
    id + " disabled before unlock in HTML");
ok(!/id="importBackupBtn"[^>]*disabled/.test(vhtml),
  "import backup stays enabled while locked (restore path)");
ok(vjs.includes("syncVaultGates(st.locked)"),
  "gates follow real lock state");
ok(vhtml.includes('id="exportBtn" type="button" disabled aria-describedby="backupHint"'),
  "export disabled reason is describedby backupHint");
ok(vcss.includes("--on-accent:#FFFFFF"), "white text on orange kept");
ok(!/payment/i.test(vhtml), "no payment surface in vault");

const sjs = read("spaces/spaces.js"), shtml = read("spaces/spaces.html"),
  scss = read("spaces/spaces.css");
ok(sjs.includes('"Extension page"'), "UUID subtitle -> plain text");
ok(sjs.includes("moz-extension:"), "extension URL handled in domainOf");
ok(sjs.includes('${tabs.length} tab${tabs.length === 1 ? "" : "s"}'),
  "1 tab grammar in header meta");
ok(sjs.includes('${gt.length} tab${gt.length === 1 ? "" : "s"}'),
  "1 tab grammar in group count");
ok(!sjs.includes("${tabs.length} tabs"), "no hard-coded plural header");
ok(scss.includes(".section-head h2{color:var(--text-c)}"),
  "spaces headings neutral");
ok(scss.includes(".toggle:disabled{opacity:1"),
  "ON toggle not dimmed by disabled");
ok(scss.includes(".toggle.on:disabled{background:var(--accent)}"),
  "ON toggle full accent while read-only");
ok(shtml.includes("On · set in Settings, under Performance"),
  "toggle state + reason written beside switch");
ok(sjs.includes("syncToggleState"), "toggle state text stays truthful");
ok(scss.includes("--on-accent:#FFFFFF"), "spaces white on orange kept");

const phtml = read("profiles/profiles.html");
for (const id of ["newName", "newIcon", "assignSite", "assignContainer"])
  ok(phtml.includes(`for="${id}"`), "profiles label for " + id);
ok(phtml.includes('aria-label="Auto-open assigned sites"'),
  "profiles switch labelled");

console.log(`vault-spaces-a11y-batch2: ${pass} passed`);
