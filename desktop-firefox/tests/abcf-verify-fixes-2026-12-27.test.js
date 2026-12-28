"use strict";
/* A/B/C/F remaining-actions fixes (2026-12-27): fallback onboarding
   accent/RTL/skip, native adoption of fallback completion, error
   overlay session-restore/crashed, DoH/security drill retention,
   Privacy Guide search-step paint guard. Static pins; fresh-profile
   ESR proof in ~/workspace/your_files/oxide-abcf-verify-2026-12-27/. */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const fallback = read("onboarding/onboarding.js");
let pass = 0, fail = 0;
const check = (name, ok) => {
  console.log((ok ? "PASS " : "FAIL ") + name);
  ok ? pass++ : fail++;
};
const has = (s, ...parts) => parts.every((p) => s.includes(p));

// A-015/016/017 fallback onboarding
check("fallback accent hex follows chosen swatch, not hardcoded ember",
  !/customAccentHex:\s*"#FF6B2B"/.test(fallback) &&
  has(fallback, "customAccentHex"));
check("fallback sets lang/dir, ar/ur RTL",
  has(fallback, "document.documentElement.lang",
    "document.documentElement.dir"));
check("fallback Skip resets to defaults before persist",
  /skip/i.test(fallback) && has(fallback, "defaults"));
check("native adopts fallback completion into oxide.onboarding.done",
  has(native, "pollOnboardingDone", "onboarding@oxide.orin",
    "oxideOnboarding", "oxide.onboarding.done"));

// F-009..F-012 error overlay
check("error overlay does not cover session restore",
  !/sessionrestore/.test(
    (native.match(/errorOverlay[\s\S]{0,4000}/) || [""])[0]
      .split("\n").filter((l) => !l.trim().startsWith("//")).join("\n")
      .match(/about:[^"']*sessionrestore/)?.[0] || ""));
check("crashed tab gets its own title/body",
  has(native, "This tab crashed"));

// B-049/B-051 drill retention across re-render
check("DoH provider change stays in Private lookup drill",
  has(native, '__oxideShieldDrill =\n                     { title: "Private site-address lookup"'));
check("security level change stays in Security level drill",
  has(native, '{ title: "Security level", at: Date.now() }'));

// B-027 guide search step cannot lose dropdown to a paint throw
check("guide search paint guarded, sync promise caught",
  has(native, "privacy guide search paint",
    "Promise.resolve(syncSearchPrefsFromService(win))"));

check("guide search row has no bare XHTML attribute", !native.includes("data-guide-engine>"));
console.log(pass + "/" + (pass + fail) + " passed");
process.exit(fail ? 1 : 0);
