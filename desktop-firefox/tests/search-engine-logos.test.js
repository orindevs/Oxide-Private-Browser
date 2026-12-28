"use strict";
/* Search-engine logos (Qasim 2026-12-26): onboarding Search step +
   Settings Search show each engine's logo, original official favicon/logo files bundled as data URIs,
   no network fetch. Settings picker superseded 2026-12-27 by the
   Brave Change-dialog pattern (handover defect 22): row = current
   logo+name+Change, dialog = modal radio list, no inline list. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const onb = read("build/autoconfig/oxide-onboarding.js");
const native = read("build/autoconfig/oxide-native.js");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const IDS = ["duckduckgo","startpage","qwant","mojeek","ecosia",
  "google","kagi","searxng","wikipedia"];
const logosOf = (src) => {
  const i = src.indexOf("ENGINE_LOGOS");
  const slice = src.slice(i, src.indexOf("engineLogo", i));
  const out = {};
  for (const m of slice.matchAll(/(\w+): '([^']+)'/g)) out[m[1]] = m[2];
  return out;
};
const a = logosOf(native), b = logosOf(onb);
check("all 9 engines have a logo in native + onboarding",
  IDS.every((id) => a[id] && b[id]));
check("logo maps identical in both files (no drift)",
  JSON.stringify(a) === JSON.stringify(b));
check("logos are original official files as local data URIs, no fetch",
  IDS.every((id) => a[id].startsWith("data:image/png;base64,") &&
    !/https?:|url\(|fetch/.test(a[id])));
check("original logo files + sources bundled in engine-logos/",
  IDS.every((id) => fs.existsSync(path.join(root,
    "build/autoconfig/engine-logos",
    id + (id === "mojeek" ? ".jpg" : ".png")))) &&
  read("build/autoconfig/engine-logos/SOURCES.md").includes("duckduckgo.com"));
check("onboarding Search step uses engineLogo 26, not letter tile",
  onb.includes('choice("engine", id,\n              ' +
    "'<span class=\"tiletop\">' + engineLogo(id, 26)"));
check("Settings Search: Change-dialog picker default/private/Tor",
  native.includes("function enginePickerRow") &&
  native.includes('enginePickerRow(win, "Default search engine"') &&
  native.includes('enginePickerRow(win, "Private window search engine"') &&
  native.includes('enginePickerRow(win, "Tor search engine"') &&
  native.includes('el(win, "button", "btn ghost engbtn", "Change")') &&
  native.includes('btn.setAttribute("aria-haspopup", "dialog")') &&
  native.includes('"ox-eng-dialog-wrap"') &&
  native.includes('ov.setAttribute("aria-modal", "true")') &&
  native.includes('list.setAttribute("role", "radiogroup")') &&
  native.includes('b.setAttribute("role", "radio")') &&
  native.includes("OxideCore.engineLogo(v, 20)") &&
  native.includes(">Recommended</span>") &&
  native.includes('"Set as default"') &&
  native.includes("save.disabled = picked === get()") &&
  !native.includes('el(win, "div", "englist")'));
check("Settings picker row shows current logo 20 + name once",
  native.includes("const paintBtn = () =>") &&
  native.includes("OxideCore.engineLogo(c[0], 20)") &&
  native.includes('cur.setAttribute("data-engine", c[0])') &&
  native.includes("wrap.__oxideRepaint = paintBtn"));
check("DDG Onion reuses DDG logo with onion badge",
  native.includes('id === "ddgOnion" ? "duckduckgo" : id') &&
  native.includes("#A855F7"));
console.log(`search-engine-logos: ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
