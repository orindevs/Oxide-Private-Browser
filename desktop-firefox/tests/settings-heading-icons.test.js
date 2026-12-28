"use strict";
/* Settings main heading icons (Qasim 2026-12-28): every
   category main heading shows its own icon -- orange in the
   Light (white) theme, grey in Dark and Obsidian.
   Run: node tests/settings-heading-icons.test.js */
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

check("head icon visible, grey in Dark/Obsidian",
  has("#oxide-native-root .head .headicon{display:flex;color:var(--muted,#9E9EA8);"));
check("head icon not hidden anywhere",
  !native.includes(".head .headicon{display:none"));
check("light (white) theme head icon orange",
  has(":root.ox-light #oxide-native-root .head .headicon{color:#E04F16}"));
check("section heading icons grey dark, orange light",
  has("#oxide-native-root .secthead .drillicon{display:flex;flex:0 0 22px;",
    "align-items:center;justify-content:center;color:var(--muted,#9E9EA8)}",
    ":root.ox-light #oxide-native-root .secthead .drillicon{color:#E04F16}"));
check("settings heading uses category's own icon",
  has("if (cat) headIc = cat[3];",
    "headIcon.innerHTML = icon(headIc, 26)"));
check("every settings category has an icon",
  Core.SETTINGS_CATEGORIES.filter(Boolean)
    .every((c) => typeof c[3] === "string" && c[3].length > 0) &&
  Core.SETTINGS_CATEGORIES.filter(Boolean).length === 10);

console.log(pass + "/" + (pass + fail) + " pass");
process.exit(fail ? 1 : 0);
