"use strict";
/* Native onboarding redesign (2026-12-26): 8-step chrome overlay,
   live theme/shield/search, honest import/sync/default. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const onb = read("build/autoconfig/oxide-onboarding.js");
const native = read("build/autoconfig/oxide-native.js");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

check("8 steps in order",
  onb.includes('const STEP_NAMES = ["Welcome", "Theme", "Shield", "Search",') &&
  onb.includes('"Import", "Sync", "Default browser", "Finish"]'));
check("welcome: logo, no account, no AI",
  has(onb, "Your browser,", "No account, nothing sent home", "No AI",
    "no AI anywhere in Oxide", "Private &amp; Tor windows"));
check("theme Light/Dark/Obsidian + System small row, live preview",
  has(onb, 'themeCard("light", "Light"', 'themeCard("dark", "Dark"',
    'themeCard("obsidian", "Obsidian"', 'choice("theme", "system"',
    "prev-light", "prev-dark", "prev-obsidian",
    'setStr("oxide.appearance.theme", theme)',
    "root.dataset.theme = resolvedTheme",
    "nat.appearance.apply(win)", "nat.appearance.applyHome(win)"));
check("shield levels write oxide.security.level + level prefs",
  has(onb, 'shieldCard("standard", "Standard", "Recommended"',
    'shieldCard("safer", "Safer"', 'shieldCard("safest", "Safest"',
    'setStr("oxide.security.level", lv)',
    "SECURITY_LEVEL_PREFS[lv]"));
// The replicated map must match OxideCore.securityLevelPrefs exactly.
const mapOf = (src, startMarker) => {
  const i = src.indexOf(startMarker);
  const slice = src.slice(i, i + 900);
  const out = {};
  for (const m of slice.matchAll(/"([a-z.]+)": (true|false)/g))
    (out[m[1]] = out[m[1]] || []).push(m[2]);
  return out;
};
const a = mapOf(onb, "const SECURITY_LEVEL_PREFS");
const b = mapOf(native, "securityLevelPrefs(level)");
check("security pref map identical to oxide-native.js",
  JSON.stringify(a) === JSON.stringify(b) &&
  a["javascript.enabled"].join() === "true,true,false" &&
  a["webgl.disabled"].join() === "false,false,true");
check("safest JS-off warning is honest",
  onb.includes("Safest turns JavaScript off for all sites"));
check("search: Android list, DDG default, no Brave/AI engines",
  has(onb, '["duckduckgo", "DuckDuckGo"', '["startpage", "Startpage"',
    '["qwant", "Qwant"', '["mojeek", "Mojeek"', '["ecosia", "Ecosia"',
    '["google", "Google"', '["kagi", "Kagi"', '["searxng", "SearXNG"',
    '["wikipedia", "Wikipedia"', "No Brave, no AI answer engines") &&
  !/\["brave"/i.test(onb.slice(onb.indexOf("const SEARCH_ENGINES"),
    onb.indexOf("const IMPORT_SOURCES"))) &&
  !/perplexity|chatgpt|copilot/i.test(onb));
check("search writes oxide.search.engine + .default + Services.search",
  has(onb, 'setStr("oxide.search.engine", name)',
    'setStr("oxide.search.default", id)',
    "moz-src:///toolkit/components/search/SearchService.sys.mjs",
    "Services.search.getEngineByName",
    "Services.search.getVisibleEngines", "Services.search.setDefault",
    "not available yet"));
check("import browsers + HTML + Skip, choice pref, no fake import",
  has(onb, '["chrome", "Chrome"', '["edge", "Edge"', '["firefox", "Firefox"',
    '["brave", "Brave"', '["opera", "Opera"', '["vivaldi", "Vivaldi"',
    '["safari", "Safari"', '["html", "Bookmarks file"', '["skip", "Skip import"',
    'setStr("oxide.onboarding.importChoice", value)',
    "Nothing is imported yet", "Data &amp; Transfer",
    "nat.openImport(win, state.importChoice)",
    "Bookmarks on · history off",
    "Bookmarks via file · history off",
    "Bookmarks via exported file",
    "Bookmarks only, no history") &&
  !onb.includes("Bookmarks & history"));
check("sync cards + Oxide server Coming soon disabled + Not now",
  has(onb, 'choice("sync", "wifi"', "Same Wi-Fi",
    'choice("sync", "nas"', "Your own home server",
    'choice("sync", "manual"', "Manual code / file",
    'choice("sync", "oxide-server"', "Coming soon", "{ disabled: true }",
    'choice("sync", "not-now"', "Not now",
    'setStr("oxide.onboarding.syncChoice", value)'));
check("default browser via ShellService, honest status",
  has(onb, "ShellService.sys.mjs", "nsIShellService", "isDefaultBrowser",
    "setDefaultBrowser(true, false)", "Make default",
    "already your default browser", "could not set the default browser"));
check("finish summary + pineapple signature + Get started -> Home",
  has(onb, "You're set.", "Made in Love with Pineapple 🍍",
    "© 2026 Orin Developers", '"Get started"',
    'nat2.openHome(win)',
    'prefs.setBoolPref("oxide.onboarding.done", true)'));
check("progress bar + step label + Back/Skip + skip setup",
  has(onb, 'class="progress"', "Step ' + (state.step + 1) + \" of \"",
    'id="ob-back"', 'id="ob-skip"', 'id="ob-skip-setup"', "Skip setup"));
check("keyboard Enter/Esc-skip/arrows, focus heading",
  has(onb, 'e.key === "Enter"', 'e.key === "Escape"',
    "Esc skips this step", 'e.key === "ArrowRight"',
    'heading.focus({ preventScroll: true })', ":focus-visible"));
check("left rail steps on wide, hidden narrow; flat rows",
  has(onb, 'class="rail"', 'class="steps"', "@media (max-width:760px)",
    ".rail{display:none}", ".rows .choice{border:0",
    "background:transparent"));
check("Lucide icons + GoogleSansFlex + ember, no tab/URL",
  has(onb, "Lucide icons", "GoogleSansFlex", "#FF6B2B",
    'root.id = "oxide-onboarding"', "privatebrowsingmode") &&
  !onb.includes("addTrustedTab"));
check("choices apply live on click (theme/shield/search/import/sync)",
  has(onb, "applyTheme(win, root, value)", "applyShieldLevel(value, true)",
    "await applySearchEngine(win, hit[0], hit[1], state.searxngInstance)"));

check("real Oxide logo (not icon) header/default/sync-server/finish",
  has(onb, 'class="brand"><span class="mark">\' + LOGO',
    '<span class="ic logo">${LOGO}</span>',
    "'<span class=\"ic logo\">' + LOGO + '</span><span class=\"grow\"><b>Oxide server</b>'",
    ".ic.logo{background:transparent}") &&
  !onb.includes("ICON.compass") && !onb.includes("ICON.cloud"));

/* Browser logos in import (Qasim 2026-12-26) */
check("browser logos original official files bundled, all 7, no network/letters",
  ["chrome","edge","firefox","brave","opera","vivaldi","safari"]
    .every((id) => onb.includes(id + ": 'data:image/") && native.includes(id + ": 'data:image/")) &&
  onb.includes("browserLogo(id, 28)") && native.includes("browserLogo(name, 26)") &&
  native.includes("browserLogo(cand.name, 22)") &&
  onb.includes("browser-logos/") && native.includes("browser-logos/") &&
  !/https?:\/\//.test(onb.slice(onb.indexOf("const BROWSER_LOGOS"), onb.indexOf("const STEP_NAMES"))) &&
  !onb.includes("ob-edge") && !native.includes("ox-edge"));
/* OS auto theme (Qasim, 2026-12-26): Light/Dark preselected from
   the computer, Obsidian manual-only, stored choice respected. */
check("OS theme detection via prefers-color-scheme, Light/Dark only",
  has(onb, "function osTheme(win)",
    'win.matchMedia("(prefers-color-scheme: dark)")',
    '? "dark" : "light"', "Obsidian stays manual-only"));
check("no stored theme -> OS preselect; stored theme respected",
  has(onb, "function explicitTheme()",
    'prefs.prefHasUserValue("oxide.appearance.theme")',
    "theme: storedTheme || osTheme(win)",
    "themeAuto: !storedTheme",
    "is showing to match your computer",
    "without picking and Oxide stays on <b>System</b>"));
check("live OS change follows only until user picks",
  has(onb, 'osMq.addEventListener("change", onOsTheme)',
    "if (!state.themeAuto || state.themePicked) return;",
    "state.themePicked = true;",
    'osMq.removeEventListener("change", onOsTheme)'));
check("unpicked finish keeps System, never freezes OS Light/Dark",
  has(onb, 'state.themeAuto && !state.themePicked ? "system" : state.theme',
    "const keepSystem = state.themeAuto && !state.themePicked;",
    '" now, follows your computer)"',
    'finishing unpicked stores "system"') &&
  !onb.includes("stores the OS-preselected Light/Dark") &&
  native.includes('stores "system" on Finish if the user'));
check("light onboarding contrast: darkened ember text + faint",
  has(onb, "--ember-text:#C2410C", "h1 em{color:var(--ember-text)",
    "--faint:#6E6E78", '[data-theme="light"]', '[data-theme="obsidian"]'));
check("native: no stored theme resolves like System (OS)",
  has(native, "function storedTheme()",
    'if (!prefs.prefHasUserValue("oxide.appearance.theme"))',
    "const theme = storedTheme();",
    "const t = storedTheme();", "() => storedTheme(),"));
check("native: ui.systemUsesDarkTheme forced only when explicit",
  has(native, 'if (theme === "system") clearPref("ui.systemUsesDarkTheme");',
    'else setInt("ui.systemUsesDarkTheme", light ? 0 : 1);',
    '"browser.theme.content-theme", stock'));
/* Chunk1 audit fixes (2026-12-26): appearance namespace, shield
   pbmode/fingerprinting pair, dead pref, re-run forcing. */
check("appearance namespace matches native export (chrome+Home live)",
  has(onb, "function applyNativeAppearance(win)",
    "if (nat && nat.appearance)", "nat.appearance.apply(win);",
    "nat.appearance.applyHome(win);") &&
  (onb.match(/applyNativeAppearance\(win\)/g) || []).length >= 4 &&
  !onb.includes("internal.appearance") &&
  has(native, "appearance: {",
    "apply: (win) => applyAppearance(win),",
    "applyHome: (win) => applyHomeAllTabs(win),"));
check("shield extras: cookie pbmode + fingerprinting pair, no dead pref",
  has(onb, 'extraBool("privacy.trackingprotection.enabled")',
    'extraBool("privacy.trackingprotection.pbmode")',
    'extraBool("privacy.fingerprintingProtection")',
    'extraBool("privacy.trackingprotection.fingerprinting.enabled")',
    'extraBool("privacy.globalprivacycontrol.enabled")',
    '"network.cookie.cookieBehavior.pbmode"') &&
  !onb.includes("oxide.shield.enabled") &&
  !native.includes("oxide.shield.enabled"));
check("re-run finish does not force user-set extras/search/homepage",
  has(onb, "function applyShieldLevel(level, forceExtras)",
    "if (forceExtras || !hasUserValue(k)) setBool(k, true);",
    "if (state.levelPicked || !opts.rerun)",
    "applyShieldLevel(state.level, false);",
    "if (state.enginePicked || !opts.rerun)",
    'if (!hasUserValue("browser.startup.homepage"))',
    "levelPicked: false, enginePicked: false,",
    "passing") &&
  onb.includes("through on a re-run leaves your Settings choices alone"));
/* Chunk3 (2026-12-26): Finish import/sync/default accuracy. */
check("finish: import first filtered, sync next, skip-setup neither",
  has(onb, "nat.openImport(win, state.importChoice)",
    "nat.openSyncChoice(win, state.syncChoice)",
    "finish({ skipSetup: true })",
    '"Open import"', '"Open Sync setup"',
    "Sync setup is one tap away after import"));
check("finish summary never claims import/sync/search applied",
  has(onb, "Import and sync are not done yet",
    "not imported yet; Data & Transfer",
    "not imported yet; the file",
    "not paired yet",
    "saved, not available yet",
    "address-bar search is unchanged",
    "state.engineApplied = await applySearchEngine",
    "Could not set it here — unchanged",
    "Asked your computer — confirm there if it prompts") &&
  !onb.includes("Everything below is already applied"));
check("native: data-transfer is a category, pending import/sync API",
  has(native, "function openOnboardingImport(win, choice)",
    "function openOnboardingSync(win, choice)",
    'win.__oxideNative.settingsCat = "data-transfer"',
    'setStr("oxide.settings.category", "data-transfer")',
    "openImport: (win, choice) => openOnboardingImport(win, choice)",
    "openSyncChoice: (win, choice) => openOnboardingSync(win, choice)",
    "pendingOnboardingChoice(win, \"Import\")",
    "pendingOnboardingChoice(win, \"Sync\")",
    "oxide-transfer-pending-sync", "Open Sync setup"));
check("native: filtered preview + HTML importer + defaults toggles",
  has(native, "OxideCore.importCandidateMatches(filterChoice, c)",
    "oxide-transfer-import-filter", "Show all browsers",
    "oxide-transfer-html-section", "oxide-transfer-html-import",
    "oxide-transfer-html-drop", "oxide-transfer-html-confirm",
    "OxideCore.parseBookmarksHtml(text)",
    "oxide-transfer-browser-bookmarks",
    "oxide-transfer-browser-history",
    "oxide-transfer-browser-settings",
    "Bookmarks are on by default",
    "cannot be read directly here"));
check("native: sync preselect/enable wifi, nas/manual focus, server off",
  has(native, "if (target.enable) {", 'sync:setEnabled',
    "oxide-sync-choice-", "oxide-sync-pending-banner",
    "oxide-sync-wifi-section", "oxide-sync-nas-section",
    "oxide-sync-manual-section", "oxide-sync-nas-url",
    "oxide-sync-manual-pass", "Chosen in setup",
    "Nothing is paired yet") &&
  !native.includes("cannot read it cannot read") &&
  !onb.includes("an locked sync code"));
console.log(`browser-logos: ${pass} pass, ${fail} fail`);
if (fail) process.exitCode = 1;

console.log(`\nonboarding: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
