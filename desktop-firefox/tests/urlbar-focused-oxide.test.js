"use strict";
/* Focused URL bar on Settings pages must read oxide://<name>,
   never about:blank?oxide=<name> (Qasim 2026-12-26); on Home/
   History/etc. it must be EMPTY, never a URL (2026-12-27).
   Firefox refills the raw uri on focus; both display layers
   rewrite that fill, without fighting text the user typed.
   Run: node tests/urlbar-focused-oxide.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const cfg = read("build/autoconfig/oxide.cfg");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const rw = Core.urlBarShouldRewrite;
const spec = "about:blank?oxide=sync", mapped = "oxide://sync";

check("focused raw focus-fill rewritten",
  rw(spec, mapped, mapped, true, spec) === true);
check("focused already oxide:// left alone",
  rw(mapped, mapped, mapped, true, spec) === false);
check("focused stale oxide:// we wrote rewritten",
  rw("oxide://settings", mapped, "oxide://settings", true, spec) === true);
check("focused user-typed address never fought",
  rw("example.com", mapped, mapped, true, spec) === false &&
  rw("oxide://syn", mapped, mapped, true, spec) === false &&
  rw("", mapped, mapped, true, spec) === false);
check("unfocused always mapped",
  rw(spec, mapped, null, false, spec) === true &&
  rw("anything", mapped, null, false, spec) === true);
check("focused empty surface: raw fill cleared, typing kept",
  rw("about:blank?oxide=history", "", null, true,
    "about:blank?oxide=history") === true &&
  rw("about:home", "", null, true, "about:home") === true &&
  rw("oxide://history", "", null, true,
    "about:blank?oxide=history") === false &&
  rw("example.com", "", null, true,
    "about:blank?oxide=home") === false);
check("no mapping, no rewrite",
  rw(spec, null, null, true, spec) === false);
check("native layer uses helper + focus listener + reselect",
  native.includes("OxideCore.urlBarShouldRewrite(bar.value, mapped") &&
  native.includes('win.gURLBar.addEventListener("focus", onUrlFocus, true)') &&
  native.includes("bar.select()") &&
  !native.includes("if (!win.gURLBar.focused)\n          win.gURLBar.value"));
check("cfg layer rewrites raw fill while focused + focus listener",
  cfg.includes("bar.value === spec") &&
  cfg.includes('win.gURLBar.addEventListener("focus", onUrlFocus, true)') &&
  cfg.includes("bar.select()"));
check("honest branded-protocol limit stated",
  native.includes("real oxide: protocol") &&
  cfg.includes("real oxide: protocol"));
console.log(pass + "/" + (pass + fail));
process.exit(fail ? 1 : 0);
