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
  has("#oxide-native-root .nav{flex:0 0 260px;",
    ".panel.settings-search-top .nav{",
    "margin-top:60px !important;max-height:calc(100% - 60px) !important;",
    "width:260px !important;flex:0 0 260px !important;",
    "#oxide-native-root .nav{width:260px;flex-basis:260px;padding:12px 10px}") &&
  !native.includes(".nav{width:212px"));
check("collapsed hover expands to same 260px",
  has(".panel.sidebar-collapsed .nav:hover{width:260px;"));
check("nav padding winner 16/12 tokens, scrollable",
  has("padding:var(--sp-4) var(--sp-3) !important}",
    "--sp-4:16px;", "overflow-y:auto;overflow-x:hidden;min-height:0;"));
check("rows compact 13px token (Brave/Chrome scale, 2026-12-27)",
  has(".panel.settings-search-top .nav button{",
    "gap:var(--sp-3) !important;font-size:var(--text) !important;",
    "line-height:var(--lh) !important;",
    "padding:var(--sp-2) var(--sp-3) !important;",
    "border-radius:var(--r-md) !important;margin-bottom:0 !important;",
    "--text:13px;--text-sm:12px;--lh:18px;"));
check("nav icons 19px",
  has('icon(ic, 19) + "<span>" + esc(label)'));
check("brand compact 26px/16px",
  has("font-size:16px;font-weight:700}",
    ".brand .mark{width:26px;height:26px;flex:0 0 26px"));
check("separators original", has("margin:7px 8px;flex:0 0 1px"));

console.log(pass + "/" + (pass + fail) + " pass");
process.exit(fail ? 1 : 0);
