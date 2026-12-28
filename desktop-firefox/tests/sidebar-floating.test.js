"use strict";
/* Floating sidebar (Qasim 2026-12-26): separate from header,
   rounded corners, own border/shadow, gap from content. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };

check("panel gap padding: Settings sp-3, other panels 10px",
  /\.panel\.settings-search-top\{\s*padding:var\(--sp-3\) !important;gap:var\(--sp-3\) !important;/.test(native) &&
  /#oxide-native-root \.panel\{padding:10px;gap:10px\}/.test(native) &&
  native.includes("--sp-3:12px;"));
check("nav rounded 16px all corners incl right side",
  /\.nav\{[^}]*border-radius:16px/.test(native));
check("nav own border + shadow, no border-right-only join",
  /\.nav\{[^}]*border:1px solid #2C2C32/.test(native) &&
  /\.nav\{[^}]*box-shadow:0 12px 36px/.test(native) &&
  !/\.nav\{[^}]*border-right/.test(native));
check("collapsed rail also floating with inset",
  /sidebar-collapsed \.nav\{position:absolute;left:14px;top:14px;\s*bottom:14px/.test(native));
check("collapsed main clears floating rail + gap",
  /sidebar-collapsed \.main\{margin-left:82px\}/.test(native));

console.log(`\nsidebar-floating: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
