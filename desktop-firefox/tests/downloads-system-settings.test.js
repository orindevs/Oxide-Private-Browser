"use strict";
/* Downloads + System Settings categories (Qasim 2026-12-26, Chrome
   categories). Static wiring audit: real engine prefs, icons,
   drill-ins, search-visible text, honest auto-open/certificates.
   Run: node tests/downloads-system-settings.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");

let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (...subs) => subs.every((x) => native.includes(x));

check("drill icons Downloads/System",
  has('"Downloads": "download"', '"System": "monitor"'));
check("sidebar categories Downloads settings/System",
  has('["downloads-settings", "Downloads settings", "Downloads", "download"]',
      '["system", "System", "System", "monitor"]'));
check("Downloads section head", has('head("Downloads")'));
check("download location shows real folder", has("downloadsDir()",
  "Download location", "system Downloads folder"));
check("change folder via file picker -> dir+folderList prefs",
  has("@mozilla.org/filepicker;1", "modeGetFolder",
      'setStr("browser.download.dir"', 'setInt("browser.download.folderList", 2)'));
check("reset folder clears pref",
  has('clearPref("browser.download.dir")',
      'setInt("browser.download.folderList", 1)'));
check("ask where to save -> useDownloadDir inverted",
  has('"Ask where to save each file"',
      'setBool("browser.download.useDownloadDir", !v)',
      "syncDownloadsSlice()"));
check("ask-where not duplicated in General",
  (native.match(/"Ask where to save/g) || []).length === 1);
check("show downloads on start pref",
  has("browser.download.alwaysOpenPanel"));
check("auto-open honest: never opens on its own",
  has("Auto-open: Oxide never opens a downloaded file"));
check("PDF exception row reuses pdfjs switch",
  has('"Open PDFs in Oxide instead of downloading"', '"pdfjs.disabled", false, true'));
check("System section head", has('head("System")'));
check("hardware acceleration -> layers.acceleration.disabled, restart honest",
  has('"Use graphics chip for pages"', "layers.acceleration.disabled",
      "restart to apply"));
check("proxy type select -> network.proxy.type",
  has('setInt("network.proxy.type"', '"No proxy (direct)"',
      '"Use system proxy"', '"Automatic"'));
check("manual proxy host/port saved http+ssl",
  has('setStr("network.proxy.http"', 'setInt("network.proxy.http_port"',
      'setStr("network.proxy.ssl"', "network.proxy.share_proxy_settings"));
check("proxy desc honest re Tor fail-closed",
  has("Tor tabs still route through", "Tor never does"));
check("certificates row honest + enterprise roots toggle",
  has(">Certificates<", "security.enterprise_roots.enabled",
      "Trust certificates installed by your computer"));
check("client certificates honest not built in",
  has("personal certificates", "not supported yet"));
check("https-only toggle", has("dom.security.https_only_mode"));
check("search finds new rows by text",
  has("Download location", "Use graphics chip for pages", "Proxy",
      "Certificates", '"Search settings"'));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
