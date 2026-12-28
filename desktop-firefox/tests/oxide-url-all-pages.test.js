"use strict";
/* Address-bar display for internal pages (Qasim 2026-12-27:
   "Home screen shouldn't have url. Except whole settings
   nothing should have url."). Home/History/Bookmarks/Downloads/
   Library (+reading-list/rss) and Private/Tor landings show an
   EMPTY bar + placeholder; only the Settings window keeps
   oxide:// (categories oxide://settings/<category>, sidebar
   sections oxide://<name>). Typed oxide:// routes still resolve
   for every surface. Focused and unfocused, both display layers
   (oxide-native.js + oxide.cfg) must agree.
   Run: node tests/oxide-url-all-pages.test.js */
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

// Non-Settings surfaces -> EMPTY bar + placeholder, never a URL
const EMPTY = ["home", "history", "bookmarks", "downloads",
  "library", "reading-list", "rss", "spaces", "private-home", "tor-home"];
for (const surface of EMPTY)
  check(surface + " displays empty (no url)",
    Core.internalUrl(surface) === "");
check("EMPTY_URL_SURFACES is exactly the empty set",
  JSON.stringify(Core.EMPTY_URL_SURFACES) === JSON.stringify(EMPTY));
for (const surface of ["home", "history", "bookmarks",
    "downloads", "library", "reading-list", "rss"])
  check(surface + " placeholder is search placeholder",
    Core.landingPlaceholder(surface) ===
      "Search or enter address");
check("private/tor placeholders kept",
  Core.landingPlaceholder("private-home") ===
    "Search privately\u2026" &&
  Core.landingPlaceholder("tor-home") ===
    "Search DuckDuckGo Onion or enter address");
check("settings surfaces have no landing placeholder",
  Core.landingPlaceholder("settings") === null &&
  Core.landingPlaceholder("shield") === null &&
  Core.isLandingPlaceholder("Search or enter address") &&
  !Core.isLandingPlaceholder("Search with DuckDuckGo or enter address"));

// Settings window surfaces keep oxide://<name>
const SURFACES = {
  shield: "oxide://shield", burn: "oxide://shield",
  vault: "oxide://settings/autofill", sync: "oxide://sync",
  tabs: "oxide://tabs", extensions: "oxide://extensions",
  about: "oxide://about", site: "oxide://site-controls",
  private: "oxide://private",
};
for (const [surface, url] of Object.entries(SURFACES))
  check(surface + " displays " + url, Core.internalUrl(surface) === url);

// Every Settings category -> oxide://settings/<category>
const cats = Core.SETTINGS_CATEGORIES.filter(Boolean).map((c) => c[0]);
check("10 settings categories (startup/translate/reset merged)", cats.length === 10);
for (const cat of cats)
  check("settings/" + cat,
    Core.internalUrl("settings", cat) === "oxide://settings/" + cat);
check("settings default category appearance",
  Core.internalUrl("settings") === "oxide://settings/appearance");
check("languages/default aliases land in general",
  Core.internalUrl("settings", "languages") ===
    "oxide://settings/general" &&
  Core.internalUrl("settings", "default") ===
    "oxide://settings/general");
check("unknown category falls back appearance",
  Core.internalUrl("settings", "nope") ===
    "oxide://settings/appearance");

// Typed routes resolve back (copy/paste + Enter)
for (const cat of cats) {
  const r = Core.parseOxideRoute("oxide://settings/" + cat);
  check("typed oxide://settings/" + cat,
    r && r.name === "settings" && r.category === cat);
}
check("typed plain + trailing slash + case",
  Core.parseOxideRoute("oxide://sync").name === "sync" &&
  Core.parseOxideRoute("OXIDE://Settings/General/").category ===
    "general");
check("typed unknown subpath rejected",
  Core.parseOxideRoute("oxide://sync/extra") === null &&
  Core.parseOxideRoute("example.com") === null);

// Focused + unfocused rewrite for a settings category address:
// raw focus-fill and stale category we wrote are rewritten;
// user typing is never fought.
const spec = "about:blank?oxide=settings";
const mapped = "oxide://settings/general";
const rw = Core.urlBarShouldRewrite;
check("focused raw fill -> settings/general",
  rw(spec, mapped, mapped, true, spec) === true);
check("focused stale category -> settings/general",
  rw("oxide://settings/appearance", mapped,
     "oxide://settings/appearance", true, spec) === true);
check("focused user typing untouched",
  rw("oxide://settings/gen", mapped, mapped, true, spec) === false);
check("unfocused always mapped",
  rw(spec, mapped, null, false, spec) === true);

// Typed oxide:// routes still resolve for empty-bar surfaces
// (typing is not display): parse + native route table + cfg ROUTES.
for (const name of ["home", "history", "bookmarks", "downloads",
    "library", "reading-list", "rss"]) {
  const r = Core.parseOxideRoute("oxide://" + name);
  check("typed oxide://" + name + " still parses",
    r && r.name === name && r.category === null);
}
check("typed empty-surface routes kept in both route tables",
  native.includes('history: "history", bookmarks: "bookmarks", downloads: "downloads"') &&
  native.includes('"reading-list": "library", rss: "library"') &&
  cfg.includes('home: ["home@oxide.orin", "home.html"]') &&
  cfg.includes('history: ["settings@oxide.orin", "settings.html#tabs/history"]') &&
  cfg.includes('bookmarks: ["settings@oxide.orin", "settings.html#tabs/bookmarks"]') &&
  cfg.includes('downloads: ["settings@oxide.orin", "settings.html#downloads/list"]') &&
  cfg.includes('library: ["settings@oxide.orin", "settings.html#tabs/library"]'));

// Focused bar on an empty surface: Firefox's raw focus fill is
// cleared, user-typed text (incl. a typed oxide:// route) is not.
for (const surface of ["home", "history", "bookmarks",
    "downloads", "library"]) {
  const s2 = "about:blank?oxide=" + surface;
  check("focused raw fill cleared on " + surface,
    rw(s2, "", "oxide://shield", true, s2) === true &&
    rw("moz-extension://uuid/" + surface + ".html", "", null,
      true, s2) === true);
  check("focused user typing kept on " + surface,
    rw("example.com", "", null, true, s2) === false &&
    rw("oxide://" + surface, "", null, true, s2) === false &&
    rw("oxide://" + surface.slice(0, 4), "", null, true, s2) ===
      false);
  check("unfocused stale oxide://" + surface + " cleared",
    rw("oxide://" + surface, "", null, false, s2) === true);
}
check("stale oxide:// we wrote cleared moving shield -> history",
  rw("oxide://shield", "", "oxide://shield", true,
    "about:blank?oxide=history") === true);
check("about:home/newtab/downloads fills cleared",
  rw("about:home", "", null, true, "about:home") === true &&
  rw("about:newtab", "", null, true, "about:newtab") === true &&
  rw("about:downloads", "", null, true, "about:downloads") ===
    true);

// Both display layers agree (native + cfg poll must not fight)
check("native display passes current category",
  native.includes("currentSettingsCategory(win) : null") &&
  native.includes("updateOxideUrlDisplay(win);\n    } else openPanel"));
check("cfg display carries settings category + site-controls",
  cfg.includes('"oxide://settings/"') &&
  cfg.includes('"oxide.settings.category"') &&
  cfg.includes('"oxide://site-controls"') &&
  cfg.includes('"downloads-settings"') &&
  cfg.includes('"data-transfer"'));
check("blank tab is not oxide://blank",
  !cfg.includes('"about:blank": "blank"'));
check("cfg typed settings/<category> accepted",
  cfg.includes('m[1] !== "settings"'));
check("cfg empty set mirrors native EMPTY_URL_SURFACES",
  cfg.includes('const EMPTY_NAME = new Set(["home", "history", "bookmarks",') &&
  cfg.includes('"downloads", "library", "reading-list", "rss",') &&
  cfg.includes('"private-home", "tor-home"])') &&
  cfg.includes("if (EMPTY_NAME.has(name)) return \"\";") &&
  cfg.includes("EMPTY_NAME.has(ABOUT_NAME[about])"));
check("cfg about:home/newtab/downloads + slice pages empty via name",
  cfg.includes('"about:home": "home", "about:newtab": "home"') &&
  cfg.includes('"about:downloads": "downloads"') &&
  cfg.includes('"home.html": "home"') &&
  cfg.includes('"library.html": "library"') &&
  cfg.includes('"downloads.html": "downloads"') &&
  cfg.includes('bookmarks: "bookmarks", history: "history"'));
check("cfg placeholder per surface + restore + status empty",
  cfg.includes('"Search or enter address"') &&
  cfg.includes("restorePlaceholder") &&
  cfg.includes("if (s !== null) status.value = s;"));
check("native home spec handled + placeholder restore",
  native.includes('home\\.html|about:(home|newtab)') &&
  native.includes("function restoreUrlPlaceholder(win)") &&
  native.includes("restoreUrlPlaceholder(win);"));
check("enter handler parses settings/<category>",
  native.includes("OxideCore.parseOxideRoute(win.gURLBar.value)") &&
  native.includes("openSettingsCategory(win, cat)"));
console.log(pass + "/" + (pass + fail));
process.exit(fail ? 1 : 0);
