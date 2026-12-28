"use strict";
/* Sidebar icons grey (ember preview reverted, Qasim 2026-12-27):
   icons inherit the row colour; no ember icon rule remains.
   Run: node tests/sidebar-icons-ember.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };

check("sidebar icons inherit grey row colour (no ember rule)",
  native.includes("#oxide-native-root .nav button>svg{flex:0 0 auto}") &&
  !native.includes(".nav button>svg{color:#FF6B2B") &&
  !native.includes(".nav button>svg{color:#E04F16"));
check("rows keep grey label colour",
  native.includes("color:#C9C9D1;font-size:14.5px"));
check("active row keeps accent highlight",
  native.includes("#oxide-native-root .nav button.active{") &&
  native.includes("color:var(--ox-accent-text,#FF8A4D)"));

console.log(pass + "/" + (pass + fail) + " pass");
process.exit(fail ? 1 : 0);
