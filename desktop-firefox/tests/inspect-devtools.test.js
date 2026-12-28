"use strict";
/* Inspect/DevTools enhancements + Firefox watermark audit fixes.
   Run: node tests/inspect-devtools.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const chrome = read("profile/chrome/userChrome.css");
const branding = read("build/branding/oxide/pref/firefox-branding.js");
const userJs = read("profile/user.js");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const defaults = Object.fromEntries(Core.DEVTOOLS_DEFAULTS);

/* Loader entry + clicked element */
check("inspect uses DevTools loader selectToolCommand",
  native.includes('resource://devtools/shared/loader/Loader.sys.mjs') &&
  native.includes('devtools/client/framework/devtools-browser') &&
  native.includes("selectToolCommand("));
check("clicked-element Inspect via gContextMenu.inspectNode",
  native.includes("win.gContextMenu.inspectNode()") &&
  native.includes("ctx.inspectNode = typeof g.inspectNode"));
check("dead window-global/menu_inspect path gone",
  !native.includes("win.gDevToolsBrowser") &&
  !native.includes('getElementById("menu_inspect")'));
check("silent failure replaced with toast",
  native.includes("Developer tools could not open"));

/* P0 privacy */
check("chrome+remote debugging enforced off by default",
  Core.DEVTOOLS_ENFORCED_OFF.join() ===
    "devtools.chrome.enabled,devtools.debugger.remote-enabled" &&
  native.includes("enforceDevToolsPrivacy") &&
  native.includes('getBool("oxide.devtools.advanced", false)'));
check("selfxss count default 0, not pinned in user.js",
  defaults["devtools.selfxss.count"] === 0 &&
  !userJs.includes('user_pref("devtools.selfxss.count"') &&
  branding.includes('pref("devtools.selfxss.count", 0)'));
check("persistent logs off, HAR bodies off, cache on (defaults)",
  defaults["devtools.webconsole.persistlog"] === false &&
  defaults["devtools.netmonitor.persistlog"] === false &&
  defaults["devtools.netmonitor.har.includeResponseBodies"] === false &&
  defaults["devtools.cache.disabled"] === false);
check("no devtools user.js pins fighting opt-in/choices",
  !/user_pref\("devtools\./.test(userJs));
check("Private/Tor gating in model + context menus",
  Core.devtoolsAllowed({}) === true &&
  Core.devtoolsAllowed({ isPrivate: true }) === false &&
  Core.devtoolsAllowed({ isTor: true }) === false &&
  !Core.contextMenuModel({ kind: "blank", isPrivate: true })
    .some((i) => i.id === "inspect" || i.id === "view-source") &&
  !Core.contextMenuModel({ kind: "link", isTor: true })
    .some((i) => i.id === "inspect") &&
  Core.contextMenuModel({ kind: "blank" })
    .some((i) => i.id === "inspect" && i.accel === "F12"));
check("every DevTools shortcut classified for Private/Tor block",
  Core.devtoolsShortcut({ key: "F12" }) === "toggle" &&
  Core.devtoolsShortcut({ key: "I", ctrlKey: true, shiftKey: true }) === "inspector" &&
  Core.devtoolsShortcut({ key: "J", ctrlKey: true, shiftKey: true }) === "webconsole" &&
  Core.devtoolsShortcut({ key: "E", metaKey: true, shiftKey: true }) === "netmonitor" &&
  Core.devtoolsShortcut({ key: "M", ctrlKey: true, shiftKey: true }) === "responsive" &&
  Core.devtoolsShortcut({ key: "u", ctrlKey: true }) === "view-source" &&
  Core.devtoolsShortcut({ key: "F7", shiftKey: true }) === "styleeditor" &&
  Core.devtoolsShortcut({ key: "O", ctrlKey: true, shiftKey: true }) === null &&
  Core.devtoolsShortcut({ key: "a" }) === null);
check("shortcut block + toolbox close wired in keydown/install",
  native.includes("closeDevTools(win)") &&
  native.includes("Developer tools are off in Private"));
check("profiler external site honestly labelled, no telemetry claim",
  Core.brandDevToolsText("Open profiler.firefox.com") ===
    "Open the external profiler site" &&
  native.includes("external profiler site"));

/* P1 defaults, default-branch only */
check("dock bottom height 320, rulers+measure on, screenshot off",
  defaults["devtools.toolbox.host"] === "bottom" &&
  defaults["devtools.toolbox.footer.height"] === 320 &&
  defaults["devtools.command-button-rulers.enabled"] === true &&
  defaults["devtools.command-button-measure.enabled"] === true &&
  defaults["devtools.command-button-screenshot.enabled"] === false);
check("pseudo elements, beautify copy, timestamps, responsive 390x844",
  defaults["devtools.inspector.show_pseudo_elements"] === true &&
  defaults["devtools.markup.beautifyOnCopy"] === true &&
  defaults["devtools.webconsole.timestampMessages"] === true &&
  defaults["devtools.responsive.viewport.width"] === 390 &&
  defaults["devtools.responsive.viewport.height"] === 844);
check("defaults applied on default branch, not user prefs",
  native.includes("defBranch.setBoolPref") &&
  native.includes("for (const [k, v] of OxideCore.DEVTOOLS_DEFAULTS)") &&
  branding.includes('pref("devtools.toolbox.footer.height", 320)'));

/* Discoverability */
const menu = Core.devtoolsMenuModel({});
check("main menu Developer tools submenu full set + accels",
  menu.map((i) => i.label).join() ===
    "Inspect,Console,Network,Responsive design,Accessibility,View source" &&
  menu[0].accel === "F12" && menu[5].accel === "Ctrl+U" &&
  Core.devtoolsMenuModel({ isPrivate: true }).length === 0 &&
  native.includes('"Developer tools"') &&
  native.includes("openDevTool(win, item.tool)"));
check("responsive via ResponsiveUIManager",
  native.includes("resource://devtools/client/responsive/manager.js"));

/* Branding / watermarks / themes */
check("Light/Dark/Obsidian paint, Obsidian true black, accent follows",
  Core.devtoolsCss("obsidian", "#FF6B2B")
    .includes("--theme-body-background:#000000") &&
  Core.devtoolsCss("dark", "#3B82F6")
    .includes("--theme-selection-background:#3B82F6") &&
  Core.devtoolsCss("light", "#FF6B2B")
    .includes("--theme-body-background:#FFFFFF") &&
  Core.devtoolsCss("dark", "#FF6B2B").includes("GoogleSansFlex"));
check("follow-theme choice toggle respected",
  Core.devtoolsPaintMode(true, "obsidian", "light") === "obsidian" &&
  Core.devtoolsPaintMode(false, "obsidian", "light") === "light" &&
  Core.devtoolsPaintMode(false, "dark", "auto") === "dark" &&
  native.includes('getBool("oxide.devtools.followTheme", true)'));
check("watermark surfaces hidden/branded in paint",
  Core.devtoolsCss("dark", "#FF6B2B")
    .includes("#local-mode-options{display:none") &&
  native.includes("firefox\\.localhost|Local Mode") &&
  native.includes('"Documentation"') &&
  native.includes("developer\\.mozilla\\.org") &&
  Core.brandDevToolsText("Firefox DevTools") ===
    "Oxide developer tools" &&
  Core.brandDevToolsText("Firefox Snapshots") === "Snapshots");
check("undocked toolbox windows painted too",
  native.includes("Services.wm.getEnumerator(null)") &&
  native.includes("devtools-toolbox"));
check("paint observer scoped + throttled, not whole-subtree repaint",
  native.includes("schedulePaintDevTools") &&
  native.includes('getElementById("browser")') &&
  !native.includes("win.__oxideDevToolsObs.observe(win.document.documentElement"));
check("userChrome devtools vars both themes + local mode hidden",
  chrome.includes(":root.theme-dark") && chrome.includes(":root.theme-light") &&
  chrome.includes("--theme-body-background:#121214") &&
  chrome.includes("#local-mode-options{display:none"));
check("data surfaces excluded from branding rewrite",
  native.includes(".webconsole-output") &&
  native.includes(".network-monitor"));

/* Settings */
check("Settings System > Developer tools plain-language rows",
  native.includes('head("Developer tools")') &&
  native.includes("Where developer tools open") &&
  native.includes("Developer tools follow Oxide theme") &&
  native.includes("Rulers and measure buttons") &&
  native.includes("Turn off the cache while developer tools are open") &&
  native.includes("Keep Console and Network logs between pages") &&
  native.includes("Advanced: debug Oxide itself"));

console.log(pass + "/" + (pass + fail));
process.exit(fail ? 1 : 0);
