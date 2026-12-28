"use strict";
/* Remaining-audit batch (2026-12-26): Translate&PDF / System /
   General / Data / Reset / About + Sync / Tabs&Spaces /
   Extensions. Every fake control fixed or honestly disabled.
   Run: node tests/translate-system-general-data-sync-tabs-extensions-audit.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const userJs = read("profile/user.js");
const branding = read("build/branding/oxide/pref/firefox-branding.js");
const applyBranding = read("build/apply-branding.sh");
const syncBg = read("sync/background.js");
const syncCoreSrc = read("sync/sync-core.js");
const Core = (require(path.join(root,
  "build/autoconfig/oxide-native.js")), globalThis.OxideCore);
const SyncCore = require(path.join(root, "sync/sync-core.js"));
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (src, ...x) => x.every((y) => src.includes(y));

/* Translate & PDF */
check("user.js pins removed (translate/pdf/bookmarks/check-default)",
  !/user_pref\("(oxide\.translate\.|browser\.translations\.|pdfjs\.enableScripting|browser\.tabs\.loadBookmarksInTabs|browser\.shell\.checkDefaultBrowser)/.test(userJs));
check("branding defaults: popup, roots, update honest defaults",
  has(branding, "browser.translations.automaticallyPopup",
    "security.enterprise_roots.enabled",
    'pref("oxide.desktop.version", "0.1.0");',
    'pref("oxide.update.publicKey", "0fhdqrbIosskUQ3998vM3YWsZcB4rekoC9kjzMfxVUM=");',
    'pref("oxide.update.channel", "beta");',
    'pref("oxide.update.enabled", true);'));
check("translateDecision: offline-off + google-off + private/tor",
  Core.translateDecision({ url: "https://example.com/", engine: "bergamot", offlineEnabled: false }).allowed === false &&
  Core.translateDecision({ url: "https://example.com/", engine: "bergamot", offlineEnabled: true }).allowed === true &&
  Core.translateDecision({ url: "https://example.com/", engine: "google", googleEnabled: false }).allowed === false &&
  Core.translateDecision({ url: "https://example.com/", engine: "google", isTor: true }).allowed === false);
check("always-translate source list helper",
  Core.alwaysTranslateWith("fr,de", "es", true) === "fr,de,es" &&
  Core.alwaysTranslateWith("fr,es", "es", false) === "fr");
check("pdf zoom normalized to viewer values",
  Core.pdfZoomValue("page-fit") === "page-fit" &&
  Core.pdfZoomValue("150") === "150" &&
  Core.pdfZoomValue("bogus") === "auto" &&
  Core.pdfZoomValue("99999") === "auto");
check("context menu gates: now playing / screenshot / translate",
  (() => {
    const media = Core.contextMenuModel({ kind: "media",
      nowPlayingEnabled: false });
    const blank = Core.contextMenuModel({ kind: "blank",
      screenshotEnabled: false });
    const sel = Core.contextMenuModel({ kind: "selection",
      translateEngine: "google", googleTranslateEnabled: false });
    const ids = (m) => m.filter((i) => i.id).map((i) => i.id);
    return !ids(media).includes("now-playing") &&
      !ids(blank).includes("screenshot") &&
      !ids(sel).includes("translate-selection");
  })());
check("translate sheet/target/always rows wired",
  has(native, "oxide.translate.target",
    "Always translate pages in this language (offline)",
    "offlineEnabled: getBool(\"browser.translations.enable\""));

/* System */
check("proxy helpers: host strip, type labels",
  JSON.stringify(Core.normalizeProxyHost("https://user@proxy.example:8080/path")) ===
    JSON.stringify({ host: "proxy.example", port: 8080 }) &&
  Core.proxyTypeLabel(4) !== Core.proxyTypeLabel(5) &&
  /auto-detect/i.test(Core.proxyTypeLabel(4)));
check("proxy PAC field + SOCKS + free-text bypass",
  has(native, "oxide-proxy-pac-url", "network.proxy.autoconfig_url",
    "network.proxy.socks", "socks_remote_dns", "oxide-proxy-bypass",
    "network.proxy.no_proxies_on"));
check("HTTPS-only single owner (Shield), not in System",
  (native.match(/Use secure connections; warn before unsecured sites/g) || []).length === 1);
check("update prefs canonical, beta prereleases, no fake version",
  !native.includes('setStr("oxide.updates.') && !native.includes('setBool("oxide.updates.') &&
  has(native, "oxide.update.channel", "oxide.update.enabled",
    "api.github.com/repos/", "displayVersion", "Get update") &&
  !native.includes("not-connected") &&
  Core.pickRelease([{ tag_name: "desktop-v2.0.0", prerelease: true }], "1.0.0", "stable") === null &&
  Core.pickRelease([{ tag_name: "desktop-v2.0.0", prerelease: true }], "1.0.0", "beta").version === "2.0.0" &&
  Core.pickRelease([{ tag_name: "desktop-v3.0.0", draft: true }], "1.0.0", "beta") === null);
check("crash local log + viewer; background honest disabled",
  has(native, "oxide.crash.localLog", "installCrashLog",
    "No crashes recorded. Nothing is ever sent anywhere.",
    "Not available yet. Oxide closes fully") &&
  !native.includes('boolRow(win, "Keep running in background"'));
check("branding script bakes version/key",
  has(applyBranding, "OXIDE_DESKTOP_VERSION", "OXIDE_UPDATE_PUBLIC_KEY"));

/* General */
check("accept_languages fallback preserved",
  Core.mergeAcceptLanguages("en-GB,en;q=0.8", "ur") ===
    "ur,en-GB,en;q=0.8");
check("handlers wired to protocol-handler prefs",
  has(native, "network.protocol-handler.",
    "warn-external-default", "handlerPrefWrites") &&
  Core.handlerPrefWrites("mailto", "ignore")[
    "network.protocol-handler.expose.mailto"] === false &&
  Core.handlerPrefWrites("tel", "system")[
    "network.protocol-handler.external.tel"] === true);
check("spell dictionary, sidebar immediate, smooth/reduce owner",
  has(native, "spellDictionaryRow", "spellchecker.dictionary",
    "applySidebarPinned", "oxide-smooth-scroll-row",
    "if (v) setBool(\"general.smoothScroll\", false)"));
check("github auto-check default on, toggleable",
  has(native, 'getBool("oxide.update.enabled", true)'));

/* Data & Transfer + Reset */
check("Tor/.onion excluded in sync collect + sanitize",
  has(syncBg, "torStore", "\\.onion") &&
  SyncCore.sanitizePayload({ tabs: [
    { url: "http://abc.onion/", title: "x" },
    { url: "https://example.com/", title: "y" }] }).tabs.length === 1);
check("caps/flattening disclosed; preview snapshot exact",
  has(syncCoreSrc, "CAPS_NOTE", "flattened") &&
  has(syncBg, "transferPreviewCache", "usePreview") &&
  has(native, "usePreview: true", "capsNote"));
check("rollback closes restored tabs + vault restore path",
  has(syncBg, "openedTabUrls", "tabsClosed") &&
  has(native, "restored tabs closed", "Previous saved passwords restored"));
check("import cap 2000 + homepage startup + history dates",
  has(native, "2,000 new bookmarks", 'setInt("browser.startup.page", 1)',
    "visits: [{ date:") &&
  has(syncBg, "visitTime: h.lastVisitTime"));
check("reset prefixes + rerender + kept-data copy",
  has(native, '"network.proxy."', '"intl.accept_languages"',
    '"network.protocol-handler."', "resetSettingsPrefs()") &&
  /renderSurface\(win, "settings"\)/.test(native));

/* Sync */
check("sync enabled gate in background handle",
  has(syncBg, "requireSyncEnabled", "oxideSyncEnabled",
    "sync:setEnabled") &&
  (syncBg.match(/requireSyncEnabled\(\)/g) || []).length >= 8);
check("manual file buttons + QR honest + SAS disabled state",
  has(native, "Export sync file", "Import sync file",
    "Scanning a QR code with the camera is not available",
    "keepDisabled") &&
  !native.includes("too long for a QR code"));
check("open-received choice, leave off, NAS/device persistence",
  has(native, "oxide.sync.openReceivedTabs",
    'setBool("oxide.sync.enabled", false)',
    "not saved", "nameTimer"));
check("settings/shortcuts/reading/shield/send collect+apply",
  has(native, "syncNativeData", "applyPendingSyncNative",
    "oxide.sync.sendQueue", "Send to device") &&
  has(syncCoreSrc, "cleanNativeSettings", "shieldExceptions") &&
  has(syncBg, "oxideSyncPendingNative"));
check("TOTP visible toggle default off + vault handoff",
  has(native, '["totp", "Authenticator codes"', "totpForSync",
    "claimTotpImport") &&
  syncBg.includes("totp: false") &&
  SyncCore.applySelection({ totpItems: [{ host: "a" }] }, {})
    .totpItems.length === 0);
check("legacy sync/settings shadow panels retired",
  read("sync/sync.html").includes("Sync lives in Oxide itself") &&
  !read("settings/subpanels.js").includes('"sync@oxide.orin"'));

/* Tabs & Spaces */
check("vertical drag resize persisted",
  has(native, "vt-resize", "oxide.tabs.vertical.width",
    "ArrowLeft"));
check("Spaces CRUD native, Personal/Tor protected",
  has(native, "CIS.create(v, newColor", "CIS.update(space.userContextId",
    "CIS.remove(space.userContextId)", "New tab in "));
check("grouped tabs tickable + move; sleep single owner",
  has(native, "if (!tab.pinned) {", "ungroupTab(t)") &&
  !read("spaces/spaces.js").includes("setInterval(async () => {\n  const { sleepAfter"));

/* Extensions */
check("real optional perms/private/file; no fake ext prefs",
  has(native, "ExtensionPermissions.sys.mjs", "privateBrowsingAllowed",
    "optionalPermissions", "onInstallCancelled",
    "Reload extension") &&
  !/oxide\.ext\.(siteAccess|private|fileUrls)/.test(native) &&
  !native.includes("mayUninstall") &&
  !native.includes("Built into Oxide"));
check("get-extensions copy honest; enabled await repaint",
  has(native, "Mozilla's Add-ons site") &&
  has(native, "await set(v);"));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
