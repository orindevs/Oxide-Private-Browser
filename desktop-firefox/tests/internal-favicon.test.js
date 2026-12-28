"use strict";
/* Internal-page tab favicon = real Oxide two-arc logo everywhere
   (Qasim 2026-12-26: Burn/settings tab favicon looked changed).
   Run: node tests/internal-favicon.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(path.join(root,
  "build/autoconfig/oxide-native.js"), "utf8");
const logoFile = fs.readFileSync(path.join(root,
  "home/oxide-logo.svg"), "utf8");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
check("logo is the real two-arc mark (both arc paths + colours)",
  Core.OXIDE_LOGO_SVG.includes('d="M33.2 88A60 60 0 0 1 150.8 88"') &&
  Core.OXIDE_LOGO_SVG.includes('d="M49.2 112A60 60 0 0 0 166.8 112"') &&
  Core.OXIDE_LOGO_SVG.includes('stroke="#FF6B2B"') &&
  Core.OXIDE_LOGO_SVG.includes('stroke="#E04F16"'));
check("logo matches home/oxide-logo.svg paths exactly",
  ["M33.2 88A60 60 0 0 1 150.8 88", "M49.2 112A60 60 0 0 0 166.8 112"]
    .every((d) => logoFile.includes(d) &&
      Core.OXIDE_LOGO_SVG.includes(d)));
check("favicon uri is data svg of the logo",
  Core.oxideFaviconUri() === "data:image/svg+xml," +
    encodeURIComponent(Core.OXIDE_LOGO_SVG));
check("plain dashed-C lookalike gone from native UI",
  !native.includes("stroke-dasharray") &&
  !native.includes('viewBox=\\"0 0 24 24\\"><circle'));
check("every setIcon call uses the shared logo favicon",
  (native.match(/gBrowser\.setIcon\(/g) || []).length >= 2 &&
  (native.match(/setIcon\(tab, OxideCore\.oxideFaviconUri\(\)\)/g) || [])
    .length >= 2 &&
  native.includes('win.gBrowser.setIcon(tab, "")')); // web-tab undo
check("mountOxidePage (all internal surfaces) sets the logo",
  /function mountOxidePage[\s\S]{0,900}setIcon\(tab, OxideCore\.oxideFaviconUri\(\)\)/
    .test(native));
console.log(pass + "/" + (pass + fail));
process.exit(fail ? 1 : 0);
