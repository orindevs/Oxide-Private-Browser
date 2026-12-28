"use strict";
/* Custom search is SearXNG only (Qasim, 2026-12-26): user enters
   own https SearXNG instance in onboarding + Settings, it becomes
   the search engine; no generic custom engine anywhere. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const onb = read("build/autoconfig/oxide-onboarding.js");
const native = read("build/autoconfig/oxide-native.js");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

// Extract + run the native normalizer for real.
const m = native.match(/normalizeSearxngInstance\(raw\) \{([\s\S]*?)\n    \},\n    searxngTemplate/);
check("native normalizer present", !!m);
globalThis.OxideCore = { isPrivateHost: (h) =>
  /^(127\.|10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|localhost$)/.test(h) };
const normalize = new Function("raw", m[1]);
check("https instance kept, trailing slash dropped",
  normalize("https://search.example.com/") === "https://search.example.com");
check("path prefix kept; query-bearing instance rejected",
  normalize("https://example.com/searxng") ===
    "https://example.com/searxng" &&
  normalize("https://example.com/searxng/search?q=x") === null);
check("port kept (public host); LAN instance rejected",
  normalize("https://search.example.com:8443") ===
    "https://search.example.com:8443" &&
  normalize("https://192.168.1.5:8443") === null);
check("http rejected", normalize("http://search.example.com") === null);
check("no scheme rejected", normalize("search.example.com") === null);
check("credentials rejected",
  normalize("https://user:pass@search.example.com") === null);
check("spaces / empty / junk rejected",
  normalize("") === null && normalize("https://exa mple.com") === null &&
  normalize("javascript:alert(1)") === null);
check("onboarding normalizer identical logic",
  has(onb, "function normalizeSearxngInstance(raw)",
    "Services.io.newURI(v)", 'scheme !== "https"',
    "userPass", "search$/i") &&
  native.includes("Services.io.newURI(v)"));

check("Settings: Your own SearXNG row, https input, Use/Remove",
  has(native, "Your own SearXNG",
    "only custom search choice in Oxide",
    'inp.placeholder = "https://search.example.com"',
    '"Use this search"', "applyCustomSearxng(inp.value, win)",
    "removeCustomSearxng(win)"));
check("Settings: installs via addUserEngine + setDefault, prefs saved",
  has(native, "async function applyCustomSearxng(raw, win)",
    'addUserEngine({ name, url: template, alias: "@searxng" })',
    'setStr("oxide.search.searxngInstance", base)',
    'setStr("oxide.search.searxngTemplate", template)',
    'setStr("oxide.search.default", "searxng")',
    'base + "/search?q=%s"'));
check("onboarding: own SearXNG box + validation + becomes engine",
  has(onb, "Your own SearXNG", 'id="ob-searxng-instance"',
    'id="ob-searxng-use"', "Use this search",
    "starting \" +\n                \"with <b>https://</b>",
    'state.engineId = "searxng"',
    'applySearchEngine(win, "searxng"',
    'addUserEngine({ name,'));
check("no generic custom search engine anywhere",
  !native.includes("Custom search engine") &&
  !native.includes("Custom engine name") &&
  !native.includes("oxide.search.customTemplate\", v") &&
  !onb.includes("Custom search engine") &&
  native.includes('clearPref("oxide.search.customTemplate")') &&
  onb.includes('clearUserPref("oxide.search.customTemplate")'));
check("old custom instance replaced, not duplicated",
  has(native, "/^SearXNG \\(/", "svc.removeEngine") &&
  has(onb, "/^SearXNG \\(/", "Services.search.removeEngine"));

console.log(`\ncustom-searxng: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
