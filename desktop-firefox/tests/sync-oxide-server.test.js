"use strict";
/* Sync with Oxide server: top option, disabled Coming soon. */
const fs = require("fs"), path = require("path");
const native = fs.readFileSync(path.join(__dirname, "..",
  "build/autoconfig/oxide-native.js"), "utf8");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const iServer = native.indexOf("Sync with Oxide server");
/* Anchor after the server row: the universal-search index (2026-12-27)
   mentions these labels earlier in the file. */
const iWifi = native.indexOf("Same Wi-Fi pairing", iServer);
const iNas = native.indexOf("Your own home server", iServer);
const iManual = native.indexOf("Manual code / file", iServer);
check("Oxide server above Wi-Fi/NAS/manual",
  iServer > 0 && iServer < iWifi && iWifi < iNas && iNas < iManual);
check("Coming soon + not set up yet wording",
  native.includes("Coming soon") &&
  native.includes("Not set up yet"));
check("disabled: aria-disabled, dimmed, no pointer events",
  native.includes('oxideServerRow.setAttribute("aria-disabled", "true")') &&
  native.includes('oxideServerRow.style.pointerEvents = "none"') &&
  native.includes('oxideServerRow.style.cursor = "not-allowed"'));
console.log(pass + "/" + (pass + fail));
process.exit(fail ? 1 : 0);
