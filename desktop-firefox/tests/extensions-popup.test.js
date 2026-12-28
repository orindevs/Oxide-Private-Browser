"use strict";
/* Extensions toolbar popup (Qasim 2026-12-27): installed user
   extensions list with proper icons, click opens main settings
   (options page, else Manage details), internal slices hidden. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const native = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-native.js"), "utf8");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };

check("puzzle click opens popup sheet anchored to button",
  /closest\("#unified-extensions-button"\)\) \{[^}]*openExtensionsSheet\(win,\s*doc\.getElementById\("unified-extensions-button"\)\)/s.test(native));
check("popup lists only user extensions (slices/system partitioned out)",
  native.includes("function openExtensionsSheet") &&
  /openExtensionsSheet[\s\S]*?OxideCore\.partitionExtensions\(/.test(native) &&
  native.includes('getAddonsByTypes(["extension"])'));
check("proper icon per extension (icon64/iconURL, puzzle fallback)",
  native.includes("a.icon64URL || a.iconURL") &&
  native.includes('ic.innerHTML = icon("puzzle", 22)'));
check("click opens options page when present and on",
  native.includes("if (a.optionsURL && a.isActive)") &&
  native.includes("win.gBrowser.addTrustedTab(a.optionsURL"));
check("no-options/off click + gear open Manage details deep link",
  native.includes('setStr("oxide.extensions.openManageId", a.id)') &&
  native.includes('getStr("oxide.extensions.openManageId", "")') &&
  native.includes("[data-manage="));
check("footer Manage extensions + Get extensions, honest empty state",
  native.includes("Manage extensions") &&
  native.includes("No extensions installed yet") &&
  native.includes("addons.mozilla.org/firefox/extensions/"));
check("internal slices hidden in stock panel too",
  native.includes('#unified-extensions-panel [extension-id$="@oxide.orin"]'));
check("Chrome-style flat panel (no medallion/gradient/button clutter)",
  native.includes("#oxide-menu-sheet.extensions-sheet{width:360px") &&
  native.includes('menuHead(win, sheet, "Extensions", "")') &&
  !/extensions-sheet\{[^}]*linear-gradient/.test(native) &&
  native.includes("ext-foot-btn"));
check("pin to toolbar + more-actions menu per row",
  native.includes("ext-pin") && native.includes("ext-more") &&
  native.includes("addWidgetToArea(widgetId(a), \"nav-bar\", at)") &&
  native.includes("Remove from Oxide") &&
  native.includes("Turn off"));
check("off state shown plainly, no version clutter / raw ids",
  native.includes('>Off</span>') &&
  !native.includes("\u00b7 Version"));
check("pinned extensions between Downloads and Extensions icon",
  native.includes("orderPinnedExtensions") &&
  native.includes('"unified-extensions-button")') &&
  /pinned extensions sit between Downloads/i.test(native));
console.log("extensions-popup " + pass + "/" + (pass + fail) + " pass");
process.exit(fail ? 1 : 0);
