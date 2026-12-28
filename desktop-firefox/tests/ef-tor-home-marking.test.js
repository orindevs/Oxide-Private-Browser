"use strict";
/* EF verify 2026-12-27: rendering Tor Home in a normal window
   must not mark the whole window as a Tor window. */
const fs = require("fs"), path = require("path");
const native = fs.readFileSync(path.join(__dirname, "..",
  "build/autoconfig/oxide-native.js"), "utf8");
let pass = 0, fail = 0;
const check = (n, ok) => { console.log(ok ? "PASS" : "FAIL", n);
  ok ? pass++ : fail++; };

const i = native.indexOf('"tor-home"(win, body)');
const seg = native.slice(i, i + 1600);
check("tor-home render does not unconditionally mark window",
  !/fetches a favicon or any remote content\.\n\s*markTorWindow\(win\);/.test(seg));
check("tor-home marks only Tor-container/tagged tabs",
  seg.includes("tab.userContextId === tor.userContextId") &&
  seg.includes('tab.getAttribute("oxide-tor") === "true"'));
check("openTorWindow still marks the new window",
  /function openTorWindow[\s\S]{0,400}markTorWindow\(w\)/.test(native));
console.log(`\nef-tor-home-marking: ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
