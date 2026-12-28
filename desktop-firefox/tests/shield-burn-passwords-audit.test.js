"use strict";
/* Shield/Burn/Passwords/Autofill audit fixes (2026-12-26):
   one source of truth, no policy locks killing toggles, Burn
   truthfulness, Identity wiring, site settings, Safety Check,
   vault Tor exclusion. Run: node tests/shield-burn-passwords-audit.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const shield = read("shield/background.js");
const vault = read("vault/background.js");
const vaultContent = read("vault/content.js");
const bitwarden = read("vault/bitwarden.js");
const identityContent = read("identity/content.js");
const userJs = read("profile/user.js");
const branding = read("build/branding/oxide/pref/firefox-branding.js");
const polA = read("build/distribution/policies.json");
const polB = read("distribution/policies.json");
const settings = read("settings/settings.js");
const subpanels = read("settings/subpanels.js");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

/* 1. One source of truth */
check("shield slice never writes engine prefs",
  !shield.includes("applyPrivacy") &&
  !/browser\.privacy\.[a-z]+\.set/.test(shield) &&
  !shield.includes("trackingProtectionMode"));
check("native syncs shield state + exceptions to slice",
  has(native, "syncShieldSlice", "oxideShieldExceptions",
    "oxide.shield.adblock", "oxide.shield.sync"));
check("native adblock toggle + honest filter status, no uBO claim",
  has(native, '"Ad blocking"', "oxideFilterMeta",
    "uBlock Origin is not included in Oxide", "Update now") &&
  !native.includes("uBlock Origin stays on"));
check("slice filter status + update request handler",
  has(shield, "oxide-filter-status", "oxideFilterUpdateRequest",
    "bundledHosts", "autoUpdate"));

/* 2. No locks killing Settings choices */
const pol = JSON.parse(polA).policies;
check("policies aligned + contradicting locks removed",
  polA === polB &&
  !("HttpsOnlyMode" in pol) && !("PasswordManagerEnabled" in pol) &&
  !("OfferToSaveLogins" in pol) &&
  !("AutofillCreditCardEnabled" in pol) &&
  !("NetworkPrediction" in pol) &&
  !("PromptForDownloadLocation" in pol));
check("user.js pins removed, branding defaults instead",
  !/user_pref\("signon\./.test(userJs) &&
  !/user_pref\("geo\.enabled"/.test(userJs) &&
  !/user_pref\("browser\.search\.suggest/.test(userJs) &&
  !/user_pref\("extensions\.formautofill/.test(userJs) &&
  has(branding, 'pref("signon.rememberSignons", false)',
    'pref("oxide.shield.adblock", true)'));
check("real Oxide password controls, no built-in rows",
  has(native, "vaultSaveControls", "Save passwords",
    "Never save passwords for these sites", "Auto sign-in",
    "Generate a strong password") &&
  !native.includes('"Built-in password saving"') &&
  !native.includes('"Offer to save passwords"'));
check("provider select sends vault:setUi; switch locks vault",
  has(native, '{ type: "vault:setUi", patch: { provider: v } }') &&
  has(vault, "Switching provider locks the Oxide vault"));

/* 3. Burn truthfulness */
check("private closeTabs off + tor summaries never claim wiped",
  Core.burnSummary("private", 0, "all", { closeTabs: false })
    .startsWith("Nothing burned") &&
  Core.burnSummary("tor", 2, "all", {}).includes("Tor cookies") &&
  Core.burnConfirmBody("tor", "all", {}).includes("Nothing will be cleared") &&
  has(native, "tor-not-available", "private-windows-still-open"));
check("burn-on-exit discloses range ignored; range unified",
  has(native, "does not apply here", "setBurnRange",
    "syncBurnSlice") &&
  subpanels.includes('"all", "Everything"') &&
  !subpanels.includes('["everything", "Everything"]'));
check("clear data passwords label = built-in only, cookies+site data",
  settings.includes("Built-in saved passwords") &&
  settings.includes("Your Oxide vault is not touched") &&
  settings.includes("data.localStorage = true"));

/* 4. Identity */
check("seed wired into noise; burn identity row; per-site surfaced",
  has(identityContent, "oxideIdentity-seed") &&
  has(native, "Burn identity", "Identity for specific sites",
    "never overrides a global Off") &&
  identityContent.includes('cfg.preset !== "off"'));
check("off reverts engine side-effects; max->custom warns",
  has(native, "clearUserPref", "strongest built-in protection",
    "reload open pages to apply"));
check("city auto-enables location; PC profile full; sync failure honest",
  has(native, "custom.location", "MOCK_PROFILE_VALUES",
    "page-level protection may not be applying") &&
  Object.keys(Core.MOCK_PROFILE_VALUES).length >= 8 &&
  Core.MOCK_PROFILE_VALUES.macPro.gpu !== undefined);

/* 5. Site settings */
check("shred last-tab + site data; boosts/hide reapply on navigation",
  has(native, "clearSiteData", "remaining", "applyBoostsToBrowser",
    "hiddenSelectors", "oxide-boost-hidden",
    "cookies and site data when its last tab closes"));
check("shields-down scope + private exception + reload; geo allow on",
  has(native, "Shields down for this site only",
    "trackingprotection-pb", 'setBool("geo.enabled", true)',
    "windows and Spaces keep their own choices"));

/* 6. Safety Check */
check("safety passwords via vault, tor excluded, real sync pairing",
  has(native, "vault:safetyCheck", "sync:status",
    "Tor is excluded until it ships", "not checked") &&
  !native.includes("Services.logins.getAllLogins"));

/* 7. Vault */
check("tor-tab exclusion fill/save/totp/generate",
  has(vault, "isTorTab", 'provider: "tor"') &&
  (vault.match(/isTorTab\(/g) || []).length >= 7 &&
  vaultContent.includes('"tor"'));
check("export unlock, import replace confirm, pending extend, tick safe",
  has(vault, "exporting needs an unlocked vault",
    "confirmReplace", "pendingSave.expires = Date.now()",
    "lock(true)"));
check("bitwarden validation/check + totp code, secret never returned",
  has(vault, "vault:bitwardenCheck", "totpCode",
    "delete item.totpSecret") &&
  has(bitwarden, "login.totp", "totpSecret"));

/* 8. Tracking pbmode, cookie label, real defaults */
check("tracking sets pbmode; behavior 5 label; real engine defaults",
  has(native, "privacy.trackingprotection.pbmode",
    "Block tracker cookies, keep others separate by site",
    "getDefaultBranch"));

console.log(`\nshield-burn-passwords-audit: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
