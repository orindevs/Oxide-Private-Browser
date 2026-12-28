"use strict";
/* Task 4 (Qasim 2026-12-26): vault secure popup inside Passwords
   page, Extensions separate Chrome-style screen, Tabs+Spaces+
   Split merged into one page, swatch + split naming fixes.
   Run: node tests/vault-popup-extensions-tabs.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;
const VaultCore = require(path.join(root, "vault/vault-core.js"));
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...x) => x.every((y) => native.includes(y));

/* A) Vault secure popup */
check("Passwords page has Open Vault button, no items on page",
  has('"Open Vault"', "oxide-open-vault", "openVaultPopup(win)",
    "never a new tab or window"));
check("popup is modal inside page, master password only",
  has("oxide-vault-popwrap", 'aria-modal', "Vault is locked",
    "no fingerprint or face unlock", '"vault:unlock"'));
check("items/add/edit inside popup",
  has("Search saved logins", "Add a login", '"vault:add"',
    '"vault:update"', "Save changes",
    "New password (blank keeps current)"));
check("edit blank password keeps current (vault core)",
  VaultCore.normalizeItem(
    { title: "X", url: "https://x.example", username: "u", password: "" },
    { id: "1", password: "old-secret", notes: "n", createdAt: 1 })
    .password === "old-secret");
check("right-click/selection/copy/drag disabled in popup",
  has('"contextmenu", "copy", "cut", "dragstart", "selectstart"',
    "#oxide-vault-pop *{user-select:none"));
check("reveal timed 15s, clipboard clear 30s only if unchanged",
  Core.VAULT_REVEAL_MS === 15000 &&
  Core.VAULT_CLIPBOARD_CLEAR_MS === 30000 &&
  Core.clipboardShouldClear("pw", "pw") === true &&
  Core.clipboardShouldClear("other", "pw") === false &&
  Core.clipboardShouldClear(null, "pw") === false &&
  has("scheduleClipboardClear", "emptyClipboard"));
check("auto-lock on close/blur/minimize/hidden/tab-switch, blur visual",
  has("closeAndLock", 'win.addEventListener("blur", onFocusLoss)',
    "sizemodechange", "STATE_MINIMIZED", "visibilitychange",
    "oxide-vault-autolock", 'pop.classList.add("blurred")',
    "#oxide-vault-pop.blurred .vault-pop-body{filter:blur(14px)"));
check("honest screenshot/WDA limit stated",
  has("cannot yet " , "block screenshots or screen recording",
    "Screenshot blocking is not available yet"));
check("bridge sends serialized (timeout clobber fix)",
  has("bridgeQueues", "extBridgeSendNow",
    "Serialize sends per extension"));

/* B) Extensions separate screen */
check("partition: oxide slices + hidden are built-in, rest user",
  (() => {
    const { user } = Core.partitionExtensions([
      { id: "vault@oxide.orin", name: "Oxide Vault" },
      { id: "uBlock0@raymondhill.net", name: "uBlock Origin" },
      { id: "hidden@mozilla.org", name: "Hidden", hidden: true },
      { id: "sys@mozilla.org", name: "System", scope: 8 },
      { id: "notes@example.com", name: "Notes" }]);
    const parts = Core.partitionExtensions([
      { id: "vault@oxide.orin", name: "Oxide Vault" },
      { id: "sys@mozilla.org", name: "System", scope: 8 }]);
    return user.map((a) => a.name).join() === "Notes,uBlock Origin" &&
      parts.system.length === 1 && !("builtin" in parts);
  })());
check("permission labels plain, all-urls + sites",
  (() => {
    const labels = Core.extensionPermissionLabels(
      ["tabs", "cookies", "weirdPerm"], ["<all_urls>"]);
    return labels.includes("See your open tabs") &&
      labels.includes("Read and change cookies") &&
      labels.includes("Access all websites") &&
      !labels.includes("tabs");
  })());
check("user cards own icon + Manage + settings/permissions/remove",
  has("ext-card", "a.iconURL", '"Manage"', "What it can access",
    "Extension options", "Remove extension", "ID: ", "a.optionsURL", "a.uninstall()",
    "Remove for good?"));
check("install from file + honest store link",
  has("Install extension…", "getInstallForFile", "*.xpi",
    "addons.mozilla.org/firefox/extensions/",
    "has no extension store of its own yet",
    "files Oxide cannot verify",
    "onInstallCancelled"));
check("no built-in section; install behind its toggle",
  has("Install extension from file", "oxide.extensions.developerMode",
    "partitionExtensions") && !native.includes("Built into Oxide"));

/* C) Tabs+Spaces+Split merged */
check("spaces/split/profiles routes resolve to tabs page",
  Core.resolveSurface("spaces") === "tabs" &&
  Core.resolveSurface("split") === "tabs" &&
  Core.resolveSurface("profiles") === "tabs" &&
  has('spaces: "tabs"', 'split: "tabs"'));
check("one page, three sections in order",
  has("SURFACES.tabsSection(win, body)",
    "SURFACES.spacesSection(win, body)",
    "SURFACES.splitSection(win, body)",
    '"Tabs & Spaces"'));
check("colour swatches namespaced small circles (giant semicircle fix)",
  has(".gswatch{width:22px;height:22px;flex:0 0 22px",
    '"gswatch" + (group.color') &&
  !native.includes('"swatch" + (group.color'));
check("split candidate naming friendly, no raw internal URLs",
  Core.splitCandidateLabel("", "about:blank?oxide=tabs") ===
    "Tabs & Spaces — Oxide" &&
  Core.splitCandidateLabel("", "about:home") === "Home — Oxide" &&
  Core.splitCandidateLabel("", "about:blank") === "Blank tab" &&
  Core.splitCandidateLabel("Example", "https://example.com/a") ===
    "Example" &&
  Core.splitCandidateSub("moz-extension://abc-123/page.html") ===
    "Extension page" &&
  Core.splitCandidateSub("https://example.com/a/b") ===
    "example.com/a/b");
check("split candidates exclude internal/blank tabs",
  Core.isSplitCandidate("https://example.com/") === true &&
  Core.isSplitCandidate("about:blank?oxide=vault") === false &&
  Core.isSplitCandidate("about:blank") === false &&
  Core.isSplitCandidate("about:home") === true);

console.log(`\nvault-popup-extensions-tabs: ${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
