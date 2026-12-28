"use strict";
/* Batch B page tools (Qasim 2026-12-26): native screenshot, QR share,
   translate, PDF, Now Playing in build/autoconfig/oxide-native.js.
   Pure-core behaviour + static wiring audit, no network.
   Run: node tests/batch-b.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const toolsJs = read("tools/tools.js");
const userJs = read("profile/user.js");
const readerJs = read("reader/reader.js");
const readerHtml = read("reader/reader.html");

require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
const OxideQR = require(path.join(root, "tools/qr.js"));

let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (s, ...subs) => subs.every((x) => s.includes(x));

/* QR: native encoder matches the proven fallback encoder exactly */
for (const payload of ["https://example.com/", "https://duckduckgo.com/?q=oxide",
    "http://127.0.0.1:8767/seed.html", "https://example.com/" + "a".repeat(80)]) {
  const a = Core.qrEncode(payload), b = OxideQR.encode(payload);
  check("qr matrix parity: " + payload.slice(0, 42),
    JSON.stringify(a) === JSON.stringify(b));
}
check("qr too long -> null (no QR service fallback)",
  Core.qrEncode("https://example.com/" + "a".repeat(120)) === null &&
  Core.qrSvg("https://example.com/" + "a".repeat(120)) === null);
check("qr empty -> null", Core.qrEncode("") === null);
const svg = Core.qrSvg("https://example.com/");
check("qr svg has quiet zone + obsidian modules",
  svg.includes('viewBox="-2 -2') && svg.includes('fill="#121214"') &&
  svg.includes('fill="#FFFFFF"'));
check("fallback qr svg also has quiet zone",
  OxideQR.toSvg("https://example.com/").includes('viewBox="-2 -2'));
check("qr finder patterns present", (() => {
  const m = Core.qrEncode("https://example.com/");
  return m[0][0] && m[0][6] && m[6][0] && !m[1][1] && m[3][3];
})());

/* Translate guard: Google default ON normal only, never Private/Tor */
check("translate google allowed normal+enabled",
  Core.translateDecision({ url: "https://example.com/", engine: "google",
    googleEnabled: true }).allowed === true);
check("translate google refused when switched off",
  Core.translateDecision({ url: "https://example.com/", engine: "google",
    googleEnabled: false }).allowed === false);
check("translate bergamot allowed normal",
  Core.translateDecision({ url: "https://example.com/", engine: "bergamot",
    googleEnabled: false }).engine === "bergamot");
for (const engine of ["google", "bergamot"]) {
  check("translate " + engine + " refused in Private",
    Core.translateDecision({ url: "https://example.com/", engine,
      googleEnabled: true, isPrivate: true }).allowed === false);
  check("translate " + engine + " refused in Tor",
    Core.translateDecision({ url: "https://example.com/", engine,
      googleEnabled: true, isTor: true }).allowed === false);
}
check("translate refused on non-web page",
  Core.translateDecision({ url: "about:blank", engine: "google",
    googleEnabled: true }).allowed === false);
check("google translate url encodes page + language",
  Core.googleTranslateUrl("https://example.com/a b?x=1&y=2", "ur") ===
  "https://translate.google.com/translate?sl=auto&tl=ur&u=" +
  encodeURIComponent("https://example.com/a b?x=1&y=2"));
check("native google default ON (pref read default true)",
  has(native, 'getBool("oxide.translate.google", true)',
    '"oxide.translate.google", true'));
check("translate defaults in branding, not pinned in user.js",
  !userJs.includes('user_pref("oxide.translate.google"') &&
  !userJs.includes('user_pref("oxide.translate.engine"'));
check("fallback defaults google on (stored choice still wins)",
  has(toolsJs, 'translateEngine: "google", googleTranslateOptIn: true'));
check("fallback refuses both engines in private",
  has(toolsJs, "Translation is off in Private and Tor windows."));
check("reader fallback google default + private refusal",
  has(readerJs, 'store.get("engine", "google")',
    "Translation is off in Private and Tor windows.") &&
  readerHtml.includes('value="google" checked'));
check("native bergamot wiring (engine pref + invoke + honest fallback)",
  has(native, "browser.translations.enable", "TranslationsParent",
    "about:translations", "browser.translations.alwaysTranslateLanguages"));

/* Screenshot naming + capture caps */
check("screenshot filename visible",
  Core.screenshotFilename("example.com", false, new Date("2026-12-26T10:11:12Z")) ===
  "oxide-screenshot-example.com-2026-12-26-10-11-12.png");
check("screenshot filename full + host sanitised",
  Core.screenshotFilename("exa mple.com/x", true, new Date("2026-12-26T10:11:12Z"))
    .startsWith("oxide-screenshot-exa-mple.com-x-full-"));
check("capture rect caps at 16384 and flags truncation",
  (() => { const r = Core.captureRect(1200, 40000, true);
    return r.width === 1200 && r.height === 16384 && r.truncated; })());
check("capture rect normal page not truncated",
  Core.captureRect(1280, 3000, true).truncated === false);
check("native screenshot uses drawSnapshot + PNG + Downloads write",
  has(native, "drawSnapshot", '"image/png"', "IOUtils.write",
    "downloadsDir()", "DfltDwnld", "makeDirectory"));
check("no PathUtils.homeDir anywhere (undefined in chrome scope)",
  !native.includes("win.PathUtils.homeDir"));
check("native screenshot full-page size from frame script",
  has(native, "Oxide:PageSize", "scrollHeight", "resetScrollPosition"));
check("native screenshot clipboard copy wired",
  has(native, "ClipboardItem", "navigator.clipboard.write"));
check("screenshot + QR blocked in Private/Tor",
  has(native, "Screenshots are blocked in Private and Tor windows.",
    "QR sharing is off in"));

/* PDF + Now Playing wiring */
check("pdf viewer prefs wired",
  has(native, "pdfjs.disabled", "pdfjs.defaultZoomValue", "pdfjs.enableScripting"));
check("save as PDF via engine print preview",
  has(native, "PrintUtils.startPrintWindow", 'goDoCommand("cmd_print")'));
check("pdf annotate note honest (viewer toolbar, no merge claim)",
  has(native, "highlight, text and drawing annotation tools",
    "Merging and splitting PDFs are not built in."));
check("mediaTabs keeps only audible/muted",
  Core.mediaTabs([{ soundplaying: true }, { muted: true }, {}, null])
    .length === 2);
check("now playing controls wired (mute/pip/play-pause/switch)",
  has(native, "toggleMuteAudio", "requestPictureInPicture",
    "soundplaying", "Media controls", "Picture in picture",
    "Previous track", "Next track"));

/* Entry points: page actions are small anchored dropdowns, never
   a big Page tools popup (Qasim 2026-12-26) */
check("nav has NO Page tools", !native.includes('["tools", "Page tools"'));
check("no tools surface", !native.includes("tools(win, body)"));
check("oxide:// action routes -> dropdowns (tools=palette page, graph-B)",
  Core.routeAction("tools") === null &&
  Core.routeAction("palette") === null &&
  Core.routeAction("screenshot") === "screenshot" &&
  Core.routeAction("qr") === "share" &&
  Core.routeAction("translate") === "translate" &&
  Core.routeAction("pdf") === "print" &&
  Core.routeAction("media") === "media" &&
  Core.routeAction("settings") === null);
check("tools.html intercepted to page action, not surface",
  has(native, "actionForSpec", "tools.html") &&
  !native.includes('"tools.html": "tools"'));
check("Alt+Shift+P opens screenshot dropdown",
  Core.shortcutAction({ key: "P", altKey: true, shiftKey: true }) ===
    "screenshot" &&
  has(native, 'case "screenshot": PageActions.screenshot(win, anchor)') &&
  !native.includes('openPanel(win, "tools")'));
check("main menu entries screenshot/print/pdf/translate/share",
  has(native, "oxide-appmenu-screenshot", "oxide-appmenu-print",
    "oxide-appmenu-pdf", "Save as PDF", "appMenu-mainView"));
check("url-bar share/translate + toolbar media icons",
  has(native, "oxide-share-btn", "oxide-translate-btn",
    "oxide-media-btn", "page-action-buttons"));
check("page action visibility rules (only when needed)",
  (() => {
    const v = (o) => Core.pageActionVisibility(o);
    return v({ isWeb: true }).share === true &&
      v({ isWeb: true, isPrivate: true }).share === false &&
      v({ isWeb: false }).share === false &&
      v({ isWeb: true, pageLang: "fr", uiLang: "en" }).translate === true &&
      v({ isWeb: true, pageLang: "en-US", uiLang: "en" }).translate === false &&
      v({ isWeb: true, pageLang: "", uiLang: "en" }).translate === false &&
      v({ isWeb: true, pageLang: "fr", isTor: true }).translate === false &&
      v({ mediaCount: 1 }).media === true &&
      v({ mediaCount: 0 }).media === false;
  })());
check("translate auto-detect (sl=auto + detected lang shown)",
  has(native, "sl=auto", "Oxide:PageLang", "Detected: "));
check("pdf/translate settings stay in Settings surface",
  has(native, 'head("Translate & PDF")', "pdfjs.defaultZoomValue",
    "oxide.translate.google"));
check("no Brave Search/AI in page-action code (Brave as bookmarks-import source is allowed)",
  !/brave search|chatgpt|perplexity|copilot|gemini/i.test(
    native.slice(native.indexOf("Page actions (Qasim"),
      native.indexOf("const SURFACES"))));

/* Fixes: duplicate Fingerprinting rows + site-sheet bottom cut */
check("shield has exactly one Fingerprinting protection row",
  (native.match(/"Fingerprinting protection"/g) || []).length === 1 &&
  !native.includes("Fingerprinting Protection (engine)"));
check("single fingerprint row drives both engine prefs",
  has(native, "privacy.trackingprotection.fingerprinting.enabled",
    "privacy.fingerprintingProtection"));
check("sheet height clamped to space below address bar",
  has(native, "win.innerHeight - top - 14", "node.style.maxHeight"));
check("sheet compact flat + bottom spacing",
  has(native, "width:360px", "padding:16px", "scroll-padding-bottom:16px",
    ".ox-sheet .permrow{display:flex"));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
