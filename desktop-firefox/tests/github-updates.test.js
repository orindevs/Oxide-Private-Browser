"use strict";
/* GitHub update detection (Qasim 2026-12-27): About Check for
   updates + automatic detection connected to GitHub releases
   desktop-vX.Y.Z; in-app download stays signed-manifest gated.
   Run: node tests/github-updates.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const branding = read("build/branding/oxide/pref/firefox-branding.js");
const userJs = read("profile/user.js");
const Core = (require(path.join(root,
  "build/autoconfig/oxide-native.js")), globalThis.OxideCore);
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (src, ...x) => x.every((y) => src.includes(y));

check("detection always connected, download key-gated",
  has(native, "connected: () => true",
    "signedDownload: () => !!Updater.publicKeyB64()",
    "if (!Updater.signedDownload() || !mAsset || !sAsset)"));
check("github releases api, repo, no credentials/referrer",
  has(native, '"https://api.github.com/repos/" + repo +',
    '"/releases?per_page=20"', 'credentials: "omit"',
    'referrerPolicy: "no-referrer"',
    '"orindevs/Oxide-Private-Browser"'));
check("current version 0.1.2 beta channel defaults",
  has(native, 'getBakedStr("oxide.desktop.version", "0.1.2")',
    'getStr("oxide.update.channel", "beta")') &&
  has(branding, 'pref("oxide.desktop.version", "0.1.2");',
    'pref("oxide.update.channel", "beta");',
    'pref("oxide.update.enabled", true);') &&
  has(userJs, 'user_pref("oxide.update.enabled", true);'));
check("auto check on launch + hourly, default on, toast once",
  has(native, "win.setTimeout(autoUpdateCheck, 15000)",
    "win.setInterval(autoUpdateCheck, 60 * 60 * 1000)",
    'getBool("oxide.update.enabled", true)',
    "oxide.update.notifiedVersion",
    "is ready — see About Oxide to get it."));
check("about check + get update opens github release",
  has(native, '"Check for updates"',
    '"See if a newer Oxide is ready on GitHub"',
    '"Get update"', "r.notesUrl",
    '"oxide.update.available"', '"oxide.update.notesUrl"'));
check("no not-connected copy left",
  !native.includes("not-connected") &&
  !native.includes("Update checking is not available"));
check("pickRelease: newer beta desktop tag only",
  Core.pickRelease([
    { tag_name: "desktop-v0.1.0", prerelease: true },
    { tag_name: "v9.9.9" },
    { tag_name: "desktop-v0.2.0", prerelease: true,
      html_url: "https://github.com/x/y/releases/tag/desktop-v0.2.0" },
    { tag_name: "desktop-v0.3.0", draft: true },
  ], "0.1.0", "beta").version === "0.2.0" &&
  Core.pickRelease([{ tag_name: "desktop-v0.2.0", prerelease: true }],
    "0.1.0", "stable") === null &&
  Core.pickRelease([{ tag_name: "desktop-v0.1.0" }],
    "0.1.0", "beta") === null);
console.log(pass + "/" + (pass + fail) + " pass");
process.exit(fail ? 1 : 0);
