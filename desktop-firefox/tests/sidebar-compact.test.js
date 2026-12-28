"use strict";
/* Sidebar size restored (Qasim 2026-12-27: keep same way like
   before — compact 212px reverted to 260px; only the category
   merges stay). Run: node tests/sidebar-compact.test.js */
const fs = require("fs"), path = require("path");
const native = fs.readFileSync(path.join(__dirname, "..",
  "build/autoconfig/oxide-native.js"), "utf8");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...x) => x.every((y) => native.includes(y));

check("sidebar back to 260px",
  has("#oxide-native-root .nav{width:260px;flex:0 0 260px;") &&
  !native.includes(".nav{width:212px"));
check("collapsed hover expands to same 260px",
  has(".panel.sidebar-collapsed .nav:hover{width:260px;"));
check("original padding", has("padding:16px 12px;overflow-y:auto"));
check("rows compact 13px (Brave/Chrome scale, 2026-12-27)",
  has("gap:10px;width:100%", "font-size:13px;line-height:18px;" +
    "padding:7px 10px;border-radius:8px"));
check("nav icons 19px",
  has('icon(ic, 19) + "<span>" + esc(label)'));
check("brand compact 26px/16px",
  has("font-size:16px;font-weight:700}",
    ".brand .mark{width:26px;height:26px;flex:0 0 26px"));
check("separators original", has("margin:7px 8px;flex:0 0 1px"));

console.log(pass + "/" + (pass + fail) + " pass");
process.exit(fail ? 1 : 0);
