"use strict";
/* Keyboard shortcuts audit (Qasim 2026-12-27): one registry drives
   the Settings list + Oxide-handled keys; engine-standard keys
   pass through. Run: node tests/keyboard-shortcuts.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const toolsManifest = JSON.parse(read("tools/manifest.json"));
const Core = (require(path.join(root,
  "build/autoconfig/oxide-native.js")), globalThis.OxideCore);
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const ev = (key, o) => Object.assign(
  { key, ctrlKey: false, metaKey: false, altKey: false,
    shiftKey: false }, o || {});
const items = Core.SHORTCUTS.flatMap(([, xs]) => xs);

check("registry covers tabs/nav/find/bookmarks/oxide/dev groups",
  Core.SHORTCUTS.length === 6 && items.length >= 70);
check("no duplicate key combos in registry",
  new Set(items.map(([k]) => k)).size === items.length);
check("every Oxide action has a dispatch case",
  items.filter(([, , a]) => a)
    .every(([, , a]) => native.includes('case "' + a + '":')));
check("Ctrl+Shift+O shield, plain Ctrl+O passes through (open file)",
  Core.shortcutAction(ev("O", { ctrlKey: true, shiftKey: true })) ===
    "shield" &&
  Core.shortcutAction(ev("o", { ctrlKey: true })) === null);
check("Ctrl+Shift+S shield sheet, not devtools debugger",
  Core.shortcutAction(ev("S", { ctrlKey: true, shiftKey: true })) ===
    "shield-sheet" &&
  Core.devtoolsShortcut(ev("S", { ctrlKey: true, shiftKey: true })) ===
    null);
check("private Ctrl+Shift+N and Ctrl+Shift+P, tor Alt+Shift+N",
  Core.shortcutAction(ev("N", { ctrlKey: true, shiftKey: true })) ===
    "private" &&
  Core.shortcutAction(ev("P", { ctrlKey: true, shiftKey: true })) ===
    "private" &&
  Core.shortcutAction(ev("N", { altKey: true, shiftKey: true })) ===
    "tor");
check("downloads Ctrl+J + Ctrl+Shift+Y, history Ctrl+H",
  Core.shortcutAction(ev("j", { ctrlKey: true })) === "downloads" &&
  Core.shortcutAction(ev("Y", { ctrlKey: true, shiftKey: true })) ===
    "downloads" &&
  Core.shortcutAction(ev("h", { ctrlKey: true })) === "history");
check("settings Ctrl+comma, extensions Ctrl+Shift+A",
  Core.shortcutAction(ev(",", { ctrlKey: true })) === "settings" &&
  Core.shortcutAction(ev("A", { ctrlKey: true, shiftKey: true })) ===
    "extensions");
check("oxide Alt+Shift keys: identity/burn/vault/spaces/media/sync",
  [["I", "identity"], ["B", "burn"], ["V", "vault"],
   ["S", "spaces"], ["M", "media"], ["Y", "sync"],
   ["P", "screenshot"]]
    .every(([k, a]) => Core.shortcutAction(
      ev(k, { altKey: true, shiftKey: true })) === a));
check("split Ctrl+Shift+backslash, mute Ctrl+M, clear Ctrl+Shift+Del",
  Core.shortcutAction(ev("\\", { ctrlKey: true, shiftKey: true })) ===
    "split" &&
  Core.shortcutAction(ev("m", { ctrlKey: true })) === "mute" &&
  Core.shortcutAction(ev("Delete",
    { ctrlKey: true, shiftKey: true })) === "clear-data");
check("mac Cmd counts as Ctrl",
  Core.shortcutAction(ev("O", { metaKey: true, shiftKey: true })) ===
    "shield");
check("engine keys never intercepted (Ctrl+T/W/F, F12, Ctrl+Tab)",
  [ev("t", { ctrlKey: true }), ev("w", { ctrlKey: true }),
   ev("f", { ctrlKey: true }), ev("F12"),
   ev("Tab", { ctrlKey: true }), ev("d", { ctrlKey: true })]
    .slice(0, 5).every((e) => Core.shortcutAction(e) === null));
check("Ctrl+D bookmark-add wired to Oxide sheet",
  Core.shortcutAction(ev("d", { ctrlKey: true })) ===
    "bookmark-add" &&
  native.includes("openAddBookmarkSheet(win,"));
check("dispatcher guards private/tor data surfaces",
  native.includes("is not available in Private and Tor windows") &&
  native.includes('case "history":') &&
  native.includes("if (priv) blocked("));
check("repeat keydown does not re-fire toggles",
  native.includes("if (!event.repeat) runShortcutAction"));
check("settings list renders registry under Accessibility",
  native.includes('note("Keyboard shortcuts")') &&
  native.includes("for (const [group, items] of OxideCore.SHORTCUTS)") &&
  native.includes('class="kbd"'));
check("universal search finds keyboard shortcuts",
  native.includes('"Keyboard shortcuts", "Accessibility"') &&
  native.includes("keyboard shortcuts keys"));
check("tools palette moved off Alt+Shift+P (screenshot)",
  toolsManifest.commands["open-palette"].suggested_key.default ===
    "Alt+Shift+K");

console.log(`\nkeyboard-shortcuts: ${pass}/${pass + fail} pass`);
process.exit(fail ? 1 : 0);
