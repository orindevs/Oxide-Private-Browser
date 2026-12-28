"use strict";
/* Search engines technical wiring (2026-12-26): all 9 registered
   by policy Add (templates + suggestions), onboarding/Settings set
   the real Services default + Oxide prefs both ways, Home label/
   search, Paste/search-selection, separate private default, Tor
   onion pref consumed by Tor routing, suggestions toggle.
   Run: node tests/search-engines.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const onb = read("build/autoconfig/oxide-onboarding.js");
const home = read("home/home.js");
const privTor = read("private-tor/private-tor.js");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

const NINE = ["duckduckgo", "startpage", "qwant", "mojeek", "ecosia",
  "google", "kagi", "searxng", "wikipedia"];
check("9 engines + Tor onion entry, no Brave/AI",
  NINE.every((id) => Core.SEARCH_ENGINES.some(([i]) => i === id)) &&
  Core.SEARCH_ENGINES.length === 10 &&
  !/brave|perplexity|chatgpt|copilot|gemini/i
    .test(JSON.stringify(Core.SEARCH_ENGINES)));
check("searchUrlFor uses chosen engine, encodes query",
  Core.searchUrlFor("qwant", "a b&c") ===
    "https://www.qwant.com/?q=a%20b%26c" &&
  Core.searchUrlFor("google", "x") ===
    "https://www.google.com/search?q=x" &&
  Core.searchUrlFor("ddgOnion", "x").includes(".onion/?q=x"));
check("own SearXNG instance replaces name/template",
  Core.searchEngineById("searxng", "https://s.example.com").name ===
    "SearXNG (s.example.com)" &&
  Core.searchUrlFor("searxng", "x", "https://s.example.com") ===
    "https://s.example.com/search?q=x" &&
  Core.searchEngineById("searxng", "").template.includes("priv.au"));
check("engineIdForName maps installed names back to Oxide ids",
  Core.engineIdForName("Wikipedia (en)") === "wikipedia" &&
  Core.engineIdForName("SearXNG (s.example.com)") === "searxng" &&
  Core.engineIdForName("Qwant") === "qwant" &&
  Core.engineIdForName("Bing") === null &&
  Core.engineIdForName("Perplexity") === null);
check("context labels use chosen engine, not hardcoded DuckDuckGo",
  Core.contextMenuModel({ kind: "text", searchEngineName: "Qwant" })
    .some((i) => i.label === "Search Qwant for selection") &&
  Core.contextMenuModel({ kind: "urlbar", searchEngineName: "Google" })
    .some((i) => i.label === "Paste and search Google") &&
  !native.includes('"Search DuckDuckGo for selection"') &&
  !native.includes('"Paste and search DuckDuckGo"'));

for (const rel of ["distribution/policies.json",
                   "build/distribution/policies.json"]) {
  const pol = JSON.parse(read(rel)).policies;
  const se = pol.SearchEngines;
  check(rel + ": Add registers all 9 with templates",
    se.Add.length === 9 &&
    se.Add.every((e) => e.Name && e.URLTemplate.includes("{searchTerms}")) &&
    ["DuckDuckGo", "Startpage", "Qwant", "Mojeek", "Ecosia", "Google",
     "Kagi", "SearXNG", "Wikipedia"]
      .every((n) => se.Add.some((e) => e.Name === n)));
  check(rel + ": suggestions where engine offers them (not Mojeek)",
    se.Add.filter((e) => e.SuggestURLTemplate).length === 8 &&
    se.Add.every((e) => !e.SuggestURLTemplate ||
      e.SuggestURLTemplate.includes("{searchTerms}")) &&
    !se.Add.find((e) => e.Name === "Mojeek").SuggestURLTemplate);
  check(rel + ": DDG default + separate private default, Google kept",
    se.Default === "DuckDuckGo" && se.DefaultPrivate === "DuckDuckGo" &&
    !se.Remove.includes("Google") && se.Remove.includes("Bing") &&
    se.Remove.includes("Perplexity") &&
    !("SearchSuggestEnabled" in pol));
  check(rel + ": policy templates match OxideCore templates",
    se.Add.every((e) => {
      const id = Core.engineIdForName(e.Name);
      return Core.searchEngineById(id).template ===
        e.URLTemplate.replace("{searchTerms}", "%s");
    }));
}

check("native: SearchService import (Services.search undefined in AutoConfig)",
  has(native, "function searchService(win)",
    "moz-src:///toolkit/components/search/SearchService.sys.mjs") &&
  !/[^.]Services\.search\.(get|set|add)/.test(native));
check("native: ensure/register fallback + all-9 registration",
  has(native, "async function ensureSearchEngine(svc, entry)",
    "async function ensureAllSearchEngines(win)",
    'alias: "@" + entry.id', "initSearchSync(win)"));
check("native: apply choice = prefs + setDefault + setDefaultPrivate",
  has(native, "async function applySearchChoice(win, scope, id)",
    'setStr("oxide.search.default", entry.id)',
    'setStr("oxide.search.engine", entry.name)',
    'setStr("oxide.search.private", entry.id)',
    'setStr("oxide.search.tor", entry.id)',
    "svc.setDefaultPrivate(hit, reason)", "svc.setDefault(hit, reason)",
    '"browser.search.separatePrivateDefault"'));
check("native: reverse sync from service + observer",
  has(native, "async function syncSearchPrefsFromService(win)",
    "svc.getDefaultPrivate()", '"browser-search-engine-modified"',
    '"engine-default-private"'));
check("Settings pickers/top select/guide all applySearchChoice",
  has(native, 'applySearchChoice(win, "normal", sel.value)',
    'applySearchChoice(win, "normal", v)',
    'applySearchChoice(win, "private", v)',
    'applySearchChoice(win, "tor", v)'));
check("suggestions toggle sets both prefs, off by default",
  has(native, 'setBool("browser.search.suggest.enabled", v)',
    'setBool("browser.urlbar.suggest.searches", v)',
    'getBool("browser.search.suggest.enabled", false)'));
check("paste/selection search uses chosen engine + Tor routing",
  has(native, "chosenSearchUrl(win, ctx, ctx.selection",
    "chosenSearchUrl(win, ctx, pasted)",
    'searchScope(win, ctx) === "tor"') &&
  !native.includes('openUrl(win, "https://duckduckgo.com/?q="'));
check("Home prefs carry engine/template; Android placeholder, no engine line",
  has(native, "engine: chosenSearchEngine(null, \"normal\").name",
    "searchTemplate: chosenSearchEngine(null, \"normal\").template",
    "content.__oxideSearch=",
    'JSON.stringify("Search or enter address")') &&
  has(home, "homePrefs.searchTemplate", "window.__oxideSearch",
    '"Search or enter address"') &&
  !home.includes("engine-name"));
check("Tor pref consumed on Private/Tor page, onion default, fail-closed",
  has(native, "function applySearchToBrowser(browser)",
    'chosenSearchEngine(null, "tor")',
    'chosenSearchEngine(null, "private")') &&
  has(privTor, "window.__oxideSearchEngines", "chosenEngine()",
    ".onion/?q=%s", "Connect Tor first") &&
  read("private-tor/private-tor.html").includes('id="engine-name"'));
check("onboarding installs missing pick + setDefault + Home refresh",
  has(onb, "const SEARCH_TEMPLATES", "SEARCH_TEMPLATES[id]",
    "Services.search.addUserEngine({ name,",
    "Services.search.setDefault(hit,",
    "OxideNative.appearance.applyHome(win)"));
check("custom SearXNG uses searchService, remove falls back to DDG",
  has(native, "const svc = searchService(win);",
    'applyCustomSearxng(inp.value, win)', "removeCustomSearxng(win)",
    'applySearchChoice(win, "normal", "duckduckgo")'));

console.log(`search-engines: ${pass}/${pass + fail}`);
process.exit(fail ? 1 : 0);
