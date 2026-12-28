"use strict";
/* Settings heading only once, small (Qasim 2026-12-27):
   keep the small section heading, remove the bigger main
   heading on every Settings category.
   Run: node tests/settings-heading-once.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...x) => x.every((y) => native.includes(y));

check("bigger main heading hidden on settings surface",
  has("#oxide-native-root.ox-settings-surface .head{display:none}"));
check("settings surface class toggled in renderSurface",
  has('root.classList.toggle("ox-settings-surface", surface === "settings")'));
check("small section heading NOT hidden",
  !native.includes(".secthead.catdup") &&
  !native.includes('classList.add("catdup")'));
check("primary small heading is the page heading (a11y)",
  has('h.setAttribute("role", "heading")',
    'h.setAttribute("aria-level", "1")'));
check("every category has a primary section heading in body",
  Core.SETTINGS_CATEGORIES.filter(Boolean).every((c) =>
    native.includes('head("' + c[2] + '")')) &&
  Core.SETTINGS_CATEGORIES.filter(Boolean).length === 10);
check("every primary heading has an ember drill icon",
  Core.SETTINGS_CATEGORIES.filter(Boolean).every((c) =>
    native.includes('"' + c[2] + '":')));

console.log(pass + "/" + (pass + fail) + " pass");
process.exit(fail ? 1 : 0);
