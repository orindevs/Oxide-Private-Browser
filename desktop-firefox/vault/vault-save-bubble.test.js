// Findings 15-17: save-password bubble grammar, autofill tint,
// passwords list search/copy/empty states (vault slice only).
"use strict";
const test = require("node:test");
const assert = require("node:assert");
const fs = require("node:fs");
const path = require("node:path");
const read = (f) => fs.readFileSync(path.join(__dirname, f), "utf8");

test("bubble: Save/Never/eye/username-dropdown/x, non-modal", () => {
  const html = read("vault.html"), js = read("vault.js"),
    bg = read("background.js"), css = read("vault.css");
  for (const id of ["pendingSave", "pendingUsername", "pendingUsernames",
      "pendingUsernameChevron", "pendingPassword", "pendingEye",
      "pendingNever", "pendingConfirm", "pendingDismiss",
      "pendingReminder", "pendingReview"])
    assert.ok(html.includes(`id="${id}"`), id + " in vault.html");
  assert.match(html, />Save password\?</);
  assert.match(html, /id="pendingNever"[^>]*>Never</);
  assert.match(html, /id="pendingConfirm"[^>]*>Save</);
  // Masked by default, no value baked into markup.
  assert.match(html, /id="pendingPassword" type="password" readonly value=""/);
  // Non-modal: no overlay/scrim element or dimming rule for the bubble.
  assert.doesNotMatch(html, /scrim|overlay/i);
  assert.doesNotMatch(css, /\.save-bubble\{[^}]*position:\s*fixed/);
  // × hides + reminder (not a decision); Never feeds never-saved.
  assert.match(js, /pendingHidden = true/);
  assert.match(js, /vault:neverSave/);
  assert.match(bg, /case "vault:neverSave"/);
  assert.match(bg, /neverSites: \[\.\.\.\(ui\.neverSites/);
  // Eye reveal is on-demand, unlocked, extension-page only, re-masked.
  assert.match(js, /vault:pendingReveal/);
  assert.match(js, /maskPendingPassword/);
  assert.match(bg, /case "vault:pendingReveal": \{\s*\/\/[^\n]*\n(?:.*\n)*?\s*requireUnlocked\(\);/);
  // Status never carries the pending password.
  const statusBlock = bg.slice(bg.indexOf("pendingSave: pendingSave"),
    bg.indexOf("async function openSettingsPanel"));
  assert.doesNotMatch(statusBlock, /item\.password/);
  // Username editable/pickable and sent on Save; background retargets.
  assert.match(js, /vault:confirmSave",\s*\n?\s*username:/);
  assert.match(bg, /msg\.username\.trim\(\)\.slice\(0, 500\)/);
});

test("list/settings: search, copy beside edit/remove, empty states", () => {
  const html = read("vault.html"), js = read("vault.js");
  assert.match(html, /placeholder="Search passwords"/);
  assert.match(html, /Sites which never save passwords will appear here\./);
  assert.match(html, /Offer to save passwords/);
  assert.match(html, /id="saveModeSub"/);
  assert.match(html, /Auto sign-in[\s\S]*?Never on private or Tor tabs\. Never submits a form\./);
  assert.match(js, /SAVE_MODE_SUBS/);
  assert.match(js, /data-copy=/);
  assert.match(js, />Copy password</);
  assert.match(js, /data-edit=/);
  assert.match(js, /data-del=/);
  assert.match(js, /No saved logins match/);
  assert.match(js, /••••••••/); // masked password in list rows
});

test("content: autofill tint, tap-confirm, never submits/auto private", () => {
  const content = read("content.js"), bg = read("background.js");
  assert.match(content, /function tintFilled/);
  assert.match(content, /tintFilled\(user\); tintFilled\(pw\)/);
  assert.match(content, /rgba\(138,180,248/);
  // Auto sign-in excluded in private; Tor gets no pill at all.
  assert.match(bg, /autoSignin: !!ui\.autoSignin && !tab\.incognito/);
  assert.match(bg, /if \(await isTorTab\(tab\)\) return \{ provider: "tor"/);
  assert.match(content, /state\.provider === "tor"/);
  // Fill never submits a form.
  assert.doesNotMatch(content, /\.submit\(\)|requestSubmit/);
});
