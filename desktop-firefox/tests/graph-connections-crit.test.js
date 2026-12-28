"use strict";
/* Graph critical chains (File-1): Tor context, duplicate Settings,
   Reading List single store, packaging reproducibility. */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
let pass = 0, fail = 0;
const check = (name, ok) => {
  console.log((ok ? "PASS " : "FAIL ") + name);
  ok ? pass++ : fail++;
};

const native = read("build/autoconfig/oxide-native.js");
check("CRIT-02 no global oxide.tor.active read remains",
  !/getBool\("oxide\.tor\.active"/.test(native));
check("CRIT-02 Tor context is per-window (isTorWindow) at former sites",
  native.includes('if (!ctx && win && isTorWindow(win)) return "tor"') &&
  native.includes("if (isTorWindow(win)) return \"tor\"") &&
  native.includes("const tor = isTorWindow(win)"));
check("CRIT-02 legacy tor pref cleared at init",
  native.includes('clearUserPref("oxide.tor.active")'));

const settings = read("settings/settings.js");
check("CRIT-03 shadow inline controls nativeOwned disabled",
  settings.includes("nativeOwned") &&
  settings.includes("Changed in Oxide Settings") &&
  settings.includes("el.disabled = true"));

const libBg = read("library/background.js");
const libPage = read("library/library.js");
const subpanels = read("settings/subpanels.js");
check("CRIT-08 library slice enqueues to native reading store",
  libBg.includes("oxideReadingQueue") &&
  !libBg.includes('libStore.set("readingList", readingList)'));
check("CRIT-08 old encrypted readingList migrated + cleared",
  libBg.includes('libStore.set("readingList", [])'));
check("CRIT-08 fallback page uses queue, not second store",
  libPage.includes("oxideReadingQueue") &&
  !libPage.includes('libStore.set("readingList", reading)'));
check("CRIT-08 no shadow readingList store in subpanels",
  !subpanels.includes("saved.readingList"));
check("CRIT-08 native merges queue + RSS/Page-Watch reachable",
  native.includes("pollReadingQueue") &&
  native.includes('"RSS feeds", "rss"') &&
  native.includes('"Page Watch", "watch"') &&
  native.includes('hash === "rss" || hash === "watch"'));

const stage = read("build/stage-package.py");
const patcher = read("build/patch-installer.py");
const branding = read("build/apply-branding.sh");
check("CRIT-01 stage-package covers payload + exact XPI set",
  stage.includes("oxide-onboarding.js") &&
  stage.includes("defaults/profile/user.js") &&
  stage.includes("distribution/extensions") &&
  stage.includes("rebuild_xpis"));
check("CRIT-01 installer Files payload + invokes host macros",
  patcher.includes("oxide-payload") &&
  patcher.includes("!insertmacro OxideTorInstall") &&
  patcher.includes("!insertmacro OxideVaultInstall") &&
  patcher.includes("!insertmacro OxideTorUninstall"));
check("CRIT-01/04 apply-branding always repacks + stages payload",
  branding.includes('python3 "$ROOT/build-xpis.py"') &&
  !branding.includes("home/home.js\" -nt") &&
  branding.includes("stage-package.py"));
check("CRIT-09 user extension context-menu items preserved",
  native.includes('id.includes("-menuitem-")') &&
  native.includes('!id.includes("_oxide_orin-menuitem-")') &&
  native.includes("extItems.forEach((n) => popup.appendChild(n))"));

check("duplicate encrypted-store copies verbatim",
  read("shared/oxide-encrypted-store.js") ===
  read("library/oxide-encrypted-store.js"));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
