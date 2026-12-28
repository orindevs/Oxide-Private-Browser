"use strict";
/* Desktop fixes batch 2026-12-27: installer per-user, onboarding,
   Chrome polish, Burn/Home, import detection, toolbar open state,
   History sidebar, Vault host/timeout, screenshot, print/PDF,
   suggestions/favicon. Static + pure-model checks. */
const fs = require("fs"), path = require("path");
const { execFileSync } = require("child_process");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const onb = read("build/autoconfig/oxide-onboarding.js");
const userChrome = read("profile/chrome/userChrome.css");
let pass = 0, fail = 0;
const assert = require("assert");
const check = (n, ok) => { try { if (typeof ok === "function") ok(); else if (!ok) throw new Error("false"); pass++; } catch (e) { fail++; console.log("  " + e.message); }
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

// Extract OxideCore pure model by evaluating its literal head is
// heavy; pin pure helpers by source + behaviour via regex copies.
check("installer patcher: title/per-user/HKCU/no-UAC/version",
  has(read("build/patch-installer.py"), "Oxide Browser Setup",
    "NONADMIN_ELEVATE removed", "RequestExecutionLevel",
    "$LOCALAPPDATA\\Programs\\Oxide", "WriteRegStr",
    "OriginalFilename", "Orin Developers", "Unknown publisher"));
check("branding.nsi obsidian + unsigned honest",
  has(read("build/branding/oxide/branding.nsi"), "0x121214",
    "Unknown publisher", 'CompanyName           "Orin Developers"') &&
  !read("build/branding/oxide/branding.nsi").includes("DigiCert"));
check("fixver: Oxide Browser Setup version + icon replace",
  has(read("build/windows/pullback-0.1.0-beta/fixver.py"),
    '"FileDescription","Oxide Browser Setup"',
    '"OriginalFilename","oxide-desktop-0.1.0-beta-win64.exe"',
    "icon frames replaced", "refusing to ship Firefox logo"));
check("apply-branding stages XPIs/signing/vault/installer",
  has(read("build/apply-branding.sh"), "distribution/extensions",
    "bundled XPIs", "oxide-signing-prefs.js", "oxide-vault",
    "patch-installer.py", "extensions.installDistroAddons"));
check("signing prefs defaults complete",
  has(read("packaging/oxide-signing-prefs.js"),
    "xpinstall.signatures.required", "extensions.installDistroAddons",
    "extensions.autoDisableScopes", "extensions.enabledScopes"));
check("vault host fragment HKCU + launcher + manifest",
  has(read("build/windows/vault-keychain/installer-vault.nsh"),
    'WriteRegStr HKCU "Software\\Mozilla\\NativeMessagingHosts\\oxide_vault_keychain"',
    "oxide_vault_keychain.py", "oxide_vault_keychain.bat",
    '"vault@oxide.orin"') &&
  has(read("build/windows/vault-keychain/oxide_vault_keychain.bat"),
    "python\\python.exe", "py -3"));
check("tor host HKCU not HKLM",
  !read("build/windows/tor/installer-tor.nsh").includes("HKLM"));

check("onboarding smaller/responsive/animations/reduced-motion",
  has(onb, "width:min(920px,96vw);height:min(640px,100%)",
    "@keyframes oxide-ob-step", "prefers-reduced-motion",
    "@media (max-height:700px)", "@media (max-width:560px)"));
check("onboarding persistent progress + finish Home retry",
  has(onb, "oxide.onboarding.step", "savedStep",
    "nat2.openHome(win)", "openHomeRetry") &&
  !onb.includes('openTrustedLinkIn("about:newtab"'));
check("blank gradient: brandErrorPages Home + applyHome guard",
  has(native, "__oxideHomeRedirectAt", "oxideHomeUrl()",
    "getElementById('tiles')") &&
  !native.includes('newURI("about:newtab")'));
check("chrome polish: tab merge, no red outline, shield right, neutral lock",
  has(native, "margin-bottom:-1px", "outline:none !important",
    "#oxide-lock{color:#C9C9D1", "page-action-buttons") &&
  has(userChrome, "margin-bottom:-1px"));
check("burn post-wipe Home loadURI + select",
  has(native, "__oxideBurnFresh", "burn home load",
    "w.gBrowser.selectedTab = tab"));
check("home toolbar native goHome private/tor guards",
  has(native, "function goHome(win)", "private-home", "loadTorHome",
    "__oxideGoHomeHook") &&
  has(read("home/background.js"), "tab.incognito"));
check("home customize/clock/top sites integrated",
  has(read("home/home.js"), "toggleCustomizePanel", "browser.topSites.get",
    "showClock") && has(read("home/home.html"), 'id="customize"',
    'id="clock"', 'data-section="topSites"'));
check("import detection registry/dirsvc/env/states",
  has(native, "App Paths", "LocalAppData", "LOCALAPPDATA",
    "importProfileState", "installed-no-profile",
    "IMPORT_APP_PATHS"));
check("toolbar hover/active ember ESR vars + closeSheets clears open",
  has(native, "--toolbarbutton-background-color-hover",
    "--button-background-color-active", 'removeAttribute("open")',
    'setAttribute("aria-expanded", "false")'));
check("history sidebar professional spacing",
  has(native, ".panel.history-sidebar .nav button",
    "padding:10px 12px !important;min-height:42px"));
check("vault bridge timeout honest + keychain timeout",
  has(native, "did not start in time", "timed out and did not answer",
    "its bundled part is not there") &&
  has(read("vault/keychain.js"), "TIMEOUT_MS",
    "did not \" +\n            \"answer in time"));
check("screenshot actual page + plain title, no internal URL",
  has(native, "plainPageTitle", "Capture the page actually on screen",
    "Oxide Shield", "}, blocked);"));
check("print/PDF one pipeline, Ctrl+P routing, theme",
  has(native, "printOrPdf(win, saveAsPdf)", "SAVE_TO_PDF_PRINTER",
    "Open a web page first, then print", ".tabDialogBox") &&
  has(native, 'String(event.key || "").toLowerCase() === "p"'));
check("suggestions: no Firefox Suggest/search pill, favicon fix",
  has(native, '.urlbarView-row[type="sponsored"]',
    "#urlbar-search-mode-indicator", "keeps its own favicon") &&
  has(read("build/branding/oxide/pref/firefox-branding.js"),
    "browser.urlbar.suggest.quicksuggest.all"));

// Behavioural: patch-installer on a fixture tree (idempotent).
const os = require("os");
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "oxide-inst-"));
const nsis = path.join(tmp, "browser/installer/windows/nsis");
fs.mkdirSync(nsis, { recursive: true });
fs.writeFileSync(path.join(nsis, "app.tag"),
  ';!@Install@!UTF-8!\nTitle="Mozilla Firefox"\nRunProgram="setup.exe"\n');
fs.writeFileSync(path.join(nsis, "installer.nsi"), [
  "!define NONADMIN_ELEVATE",
  "RequestExecutionLevel admin",
  "SetShellVarContext all",
  'InstallDir "$PROGRAMFILES64\\${BrandFullNameInternal}"',
  'WriteRegStr HKLM "Software\\Mozilla" "x" "y"',
  'ReadRegStr $0 HKLM "Software\\Mozilla" "x"',
  'VIAddVersionKey "FileDescription" "Firefox"',
  '!define MUI_ICON "firefox.ico"',
].join("\n"));
execFileSync("python3", [path.join(root, "build/patch-installer.py"), tmp]);
execFileSync("python3", [path.join(root, "build/patch-installer.py"), tmp]);
const tag = fs.readFileSync(path.join(nsis, "app.tag"), "utf8");
const inst = fs.readFileSync(path.join(nsis, "installer.nsi"), "utf8");
check("patch-installer fixture: title", tag.includes('Title="Oxide Browser Setup"'));
check("patch-installer fixture: no elevate/admin",
  !inst.includes("!define NONADMIN_ELEVATE") &&
  inst.includes("RequestExecutionLevel user"));
check("patch-installer fixture: per-user dir/context/HKCU write, HKLM read kept",
  inst.includes("$LOCALAPPDATA\\Programs\\Oxide") &&
  inst.includes("SetShellVarContext current") &&
  inst.includes('WriteRegStr HKCU') &&
  inst.includes('ReadRegStr $0 HKLM'));
check("patch-installer fixture: version + icon",
  inst.includes('VIAddVersionKey "FileDescription" "Oxide Browser Setup"') &&
  inst.includes("MOZ_BRANDING_DIRECTORY"));
fs.rmSync(tmp, { recursive: true, force: true });


// --- Identity UA modern (Google basic-layout fix) ---
check("balanced keeps real UA: device surface off in balanced", () => {
  assert.ok(native.includes('"location", "letterbox", "device"]'));
  assert.ok(read("identity/content.js").includes(
    '"location","letterbox","device"].includes(id)'));
});
check("no outdated Chrome 131 / Safari 18.2 UA remains", () => {
  const c = read("identity/content.js");
  assert.ok(!c.includes("131") && !c.includes("18.2"));
  assert.ok(c.includes('const CHROME = "143"'));
  assert.ok(c.includes("Version/26.2 Safari"));
  assert.ok(native.includes("Chrome/143.0.0.0"));
});
check("client hints only for chrome/edge, platform-matched, full list", () => {
  const c = read("identity/content.js");
  assert.ok(c.includes('c.uaStyle === "chrome" || c.uaStyle === "edge"'));
  assert.ok(c.includes('def(navigator, "userAgentData", undefined)'));
  assert.ok(c.includes("fullVersionList: full"));
  assert.ok(c.includes('"Microsoft Edge"') && c.includes('"Google Chrome"'));
});
check("header UA override aligned, cleared for balanced", () => {
  assert.ok(native.includes("identityUaOverride(preset, values, toggles)"));
  assert.ok(native.includes(
    'if (uaOverride) setStr("general.useragent.override", uaOverride)'));
  assert.ok(native.includes('clearPref("general.useragent.override")'));
});
check("suggestions domain-only + real favicon, no globe/tracking URL", () => {
  assert.ok(native.includes("cleanSuggestionDomain(text)"));
  assert.ok(native.includes('replace(/^www\\./i, "")'));
  assert.ok(native.includes('"page-icon:https://" + host + "/"'));
  assert.ok(native.includes("no generic globe, ever"));
  assert.ok(native.includes("cleanUrlbarSuggestions(win);"));
});
check("translate in-page both engines, no translate.goog/panel", () => {
  assert.ok(native.includes("translate.googleapis.com/translate_a/single")); // chrome-driven, widget bootstrap was blocked (2026-12-28)
  assert.ok(!native.includes("translate_a/element.js"));
  assert.ok(!native.includes("openInCurrentTab(win, OxideCore.googleTranslateUrl"));
  assert.ok(native.includes("TP.getTranslationsActor(ctx.browser)"));
  assert.ok(native.includes("actor.translate("));
  assert.ok(!native.includes('addTrustedTab("about:translations"'));
  assert.ok(native.includes(".translations-panel-view{width:min(31em"));
});
check("find in page native findbar + Ctrl+F routing", () => {
  assert.ok(native.includes("async function openFindInPage(win)"));
  assert.ok(native.includes("win.gBrowser.getFindBar("));
  assert.ok(native.includes("findBar.startFind(findBar.FIND_NORMAL)"));
  assert.ok(native.includes('toLowerCase() === "f"'));
});
check("zoom label repaints after async fullZoom settles", () => {
  assert.ok(native.includes("win.setTimeout(paint, 60)"));
  assert.ok(native.includes("win.setTimeout(paintPct, 250)"));
});
check("privacy guide step survives re-render, nav always drawn", () => {
  assert.ok(native.includes("win.__oxideGuideStep"));
  assert.ok(native.includes("setStep(Math.min(steps.length, step + 1))"));
  assert.ok(native.includes("This step could not load its controls"));
});
check("shield sheet solid compact internal scroll", () => {
  assert.ok(native.includes("max-height:min(620px,calc(100vh - 120px))"));
  assert.ok(native.includes("backdrop-filter:none !important"));
  assert.ok(native.includes("#oxide-shield-sheet,#oxide-site-sheet{background:var(--ox-surface,#1C1C1F) !important"));
});

console.log(`\n${pass} pass, ${fail} fail`);
process.exit(fail ? 1 : 0);
