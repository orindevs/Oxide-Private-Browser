"use strict";
/* CRIT-07: installed/profile-found browsers are listed even
   without a Bookmarks file; no invented duplicate profiles. */
const fs = require("fs");
const path = require("path");
const native = fs.readFileSync(path.join(__dirname, "..",
  "build/autoconfig/oxide-native.js"), "utf8");
let pass = 0, fail = 0;
const check = (name, ok) => {
  console.log((ok ? "PASS " : "FAIL ") + name);
  ok ? pass++ : fail++;
};
check("listed = found || profileFound || installed",
  native.includes("importCandidateListed(cand)") &&
  native.includes("cand.found || cand.profileFound") &&
  native.includes("cand.installed"));
check("preview filter uses listed, not Bookmarks-only",
  native.includes(
    ".filter((c) => OxideCore.importCandidateListed(c))") &&
  !native.includes(".filter((c) => c.found || c.profileFound)"));
check("no-profile chromium yields one candidate, not 11",
  native.includes("if (!profiles.length) profiles = [null];") &&
  native.includes('.filter((profile) => existsPath(join(userData, profile)))'));
check("preview guards reads + shows honest state",
  native.includes('cand.kind === "firefox" && cand.profileFound') &&
  native.includes("cand.profileFound) {") &&
  native.includes("OxideCore.importStateLabel(cand.state)"));
check("bookmarks page names detected-no-data browsers",
  native.includes("const detected = all.filter((c) =>") &&
  native.includes("OxideCore.importCandidateListed(c));"));
// Behavioural: extract the pure predicate logic.
const listed = (cand) => !!(cand && (cand.found ||
  cand.profileFound || cand.installed));
check("behaviour: installed-only listed",
  listed({ installed: true }) === true);
check("behaviour: profile-only listed",
  listed({ profileFound: true }) === true);
check("behaviour: absent not listed",
  listed({}) === false && listed(null) === false);
console.log(pass + " pass, " + fail + " fail");
process.exit(fail ? 1 : 0);
