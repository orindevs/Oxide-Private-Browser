"use strict";
/* Context menus everywhere (Qasim 2026-12-26): Chrome-style,
   Oxide-themed, Lucide icon every item, Private/Tor leak rules.
   Run: node tests/context-menus.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
require(path.join(root, "build/autoconfig/oxide-native.js"));
const Core = globalThis.OxideCore;

let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (s, ...subs) => subs.every((x) => s.includes(x));
const ids = (ctx) => Core.contextMenuModel(ctx).map((i) => i.id).filter(Boolean);
const labels = (ctx) => Core.contextMenuModel(ctx).map((i) => i.label).filter(Boolean);

/* Clean link */
check("cleanLink strips trackers, keeps real params",
  Core.cleanLink("https://example.com/a?utm_source=x&id=3&fbclid=zz#top") ===
  "https://example.com/a?id=3#top");
check("cleanLink leaves plain link alone",
  Core.cleanLink("https://example.com/a") === "https://example.com/a");

/* Link menu */
const link = ids({ kind: "link", linkText: "Example" });
check("link menu full set",
  ["open", "open-new-tab", "open-new-window", "open-private", "open-tor",
   "open-container", "save-link", "copy-clean-link", "copy-link-text",
   "share-qr", "reading-list", "inspect"].every((i) => link.includes(i)));
check("private link menu: no QR/share leak",
  !ids({ kind: "link", isPrivate: true }).includes("share-qr") &&
  !ids({ kind: "link", isTor: true }).includes("share-qr"));

/* Image menu, no Lens */
const img = ids({ kind: "image" });
check("image menu full set, no Google Lens",
  ["open-image-tab", "save-image", "copy-image", "copy-image-address",
   "share-qr", "image-wallpaper", "inspect"]
    .every((i) => img.includes(i)) &&
  !labels({ kind: "image" }).join(" ").match(/lens/i));
check("image menu Chrome options: window/private/tor/space/bookmark/send",
  ["open-image-window", "open-image-private", "open-image-tor",
   "open-image-container", "bookmark-image", "send-to-device"]
    .every((i) => img.includes(i)) &&
  Core.contextMenuModel({ kind: "image" })
    .find((i) => i.id === "open-image-container").submenu === "containers" &&
  has(native, '"open-image-window"', '"open-image-private"',
    '"open-image-tor"', '"bookmark-image"'));
check("image-in-link menu adds link doors, plain image does not",
  ["open-link-tab", "open-link-window", "open-link-private",
   "save-link-target", "copy-link-address-target"]
    .every((i) => ids({ kind: "image",
      linkURL: "https://example.com/" }).includes(i)) &&
  !img.includes("open-link-tab"));
check("private/tor image menu: no bookmark/share/wallpaper/inspect leak",
  !["bookmark-image", "share-qr", "image-wallpaper", "inspect",
    "send-to-device"].some((i) =>
    ids({ kind: "image", isPrivate: true }).includes(i) ||
    ids({ kind: "image", isTor: true }).includes(i)));

/* Media / text / editable */
check("media menu controls",
  ["media-playpause", "media-mute", "media-pip", "media-fullscreen",
   "media-loop", "media-speed", "save-media", "copy-media-address",
   "now-playing"].every((i) =>
     ids({ kind: "media", mediaURL: "https://x/v.mp4" }).includes(i)));
check("text menu copy/search/translate/read aloud",
  ["copy", "search-selection", "translate-selection", "read-aloud"]
    .every((i) => ids({ kind: "text" }).includes(i)) &&
  !ids({ kind: "text", isPrivate: true }).includes("translate-selection"));
check("editable menu undo/cut/paste-plain/spellcheck preserved",
  ["undo", "redo", "cut", "copy", "paste", "paste-plain", "select-all",
   "fill-password"].every((i) => ids({ kind: "editable" }).includes(i)) &&
  has(native, '[id^="spell-"],.spell-suggestion', "cmd_pasteNoFormatting"));

/* Blank page */
const blank = ids({ kind: "blank", canGoBack: true });
check("blank menu full set",
  ["back", "forward", "reload", "bookmark-page", "reading-list",
   "save-page", "print", "screenshot", "translate-page", "share-qr",
   "view-source", "shield-sheet", "site-settings", "inspect"]
    .every((i) => blank.includes(i)));
check("private blank: no screenshot/translate/QR",
  !["screenshot", "translate-page", "share-qr"].some((i) =>
    ids({ kind: "blank", isPrivate: true }).includes(i)));
check("back disabled honestly when no history",
  Core.contextMenuModel({ kind: "blank", canGoBack: false })
    .find((i) => i.id === "back").disabled === true);

/* Home blank vs shortcut tile are different menus */
check("home blank menu customize/add/wallpaper/settings",
  ["customize-home", "add-shortcut", "change-wallpaper", "new-tab",
   "new-private", "new-tor", "open-settings"]
    .every((i) => ids({ kind: "home" }).includes(i)));
check("home tile menu edit/remove separate",
  ["edit-shortcut", "remove-shortcut", "open", "open-new-tab"]
    .every((i) => ids({ kind: "home-tile" }).includes(i)) &&
  !ids({ kind: "home" }).includes("remove-shortcut"));

/* Tab / bookmark / urlbar / toolbar / row */
check("tab menu full set (Chrome: Add tab to group submenu)",
  ["tab-reload", "tab-duplicate", "tab-pin", "tab-mute", "tab-group-add",
   "tab-space", "copy-clean-link", "share-qr", "reopen-closed",
   "tab-close", "tab-close-others", "tab-close-right"]
    .every((i) => ids({ kind: "tab" }).includes(i)) &&
  !ids({ kind: "tab" }).includes("tab-group") &&
  ids({ kind: "tab", grouped: true }).includes("tab-group"));
check("bookmark/urlbar/toolbar/row menus",
  ids({ kind: "bookmark" }).includes("bookmark-delete") &&
  ids({ kind: "urlbar" }).includes("urlbar-paste-search") &&
  ids({ kind: "toolbar" }).includes("toolbar-hide") &&
  ids({ kind: "row" }).includes("row-delete"));

/* Every item has an icon; submenus have chevrons in builders */
check("every menu item has a Lucide icon name",
  ["link", "image", "media", "text", "editable", "blank", "home",
   "home-tile", "tab", "bookmark", "urlbar", "toolbar", "row"]
    .every((kind) => Core.contextMenuModel({ kind })
      .filter((i) => !i.sep).every((i) => !!i.icon)));
check("submenu chevrons + submenu builders",
  has(native, 'class="chev"', "submenuItems", '"containers"',
    '"image-formats"', '"speeds"', '"wallpapers"'));

/* Theming: obsidian/ember, never white/native-default */
check("XUL content menu themed obsidian",
  has(native, "menupopup menuitem,menupopup menu{",
    "background:transparent !important") &&
  !native.includes('mi.setAttribute("image", iconDataUri(it.icon))'));
check("XUL popup opaque Oxide surface, no transparent/black corners",
  has(native, "--panel-background:#1C1C1F",
    "background:#1C1C1F !important;color:#F4F4F6 !important") &&
  !native.includes("--panel-background:transparent"));
check("HTML cursor menu themed + clamped + keyboard",
  has(native, "#oxide-context-menu{position:fixed", "clampContextMenu",
    "ArrowDown", "ArrowUp", "Escape"));
check("content menu rebuilt from gContextMenu",
  has(native, "buildContentContextMenu", "win.gContextMenu",
    "popupshowing", "contentAreaContextMenu"));
check("home/home-tile/image use rounded HTML menu like tab, not square XUL box",
  has(native, '["home", "home-tile", "image"].includes(ctx.kind)',
    "ev.preventDefault();", "contentMenuPoint(win, ev)",
    "openContextMenu(win, pt.x, pt.y, ctx)",
    "#oxide-context-menu{position:fixed;z-index:2147483647;width:300px",
    "border-radius:14px;padding:8px"));
check("content menu point from engine screen/client coords",
  has(native, "gContextMenu.contentData", "screenXDevPx",
    "mozInnerScreenX", "c.clientX", "g.mediaURL || g.originalMediaURL"));
check("HTML menu backdrop dismisses on page click",
  has(native, "oxide-context-backdrop",
    'backdrop.addEventListener("mousedown"',
    'backdrop.addEventListener("contextmenu"'));
check("stock menu items preserved hidden, never deleted",
  has(native, ".oxide-ctx-item", "n.hidden = true") &&
  !native.includes('popup.innerHTML = ""'));
check("chrome right-clicks: tab/bookmark/urlbar/row/toolbar",
  has(native, 'closest(".tabbrowser-tab")', 'closest(".bookmark-item")',
    'closest("#urlbar")', "#oxide-native-root .listitem"));
check("reading list wiring (menu -> Library)",
  has(native, "addToReadingList", "oxide.readingList",
    '"Reading list"'));
check("tor open fail-closed via Tor container or Private surface",
  has(native, "openInTor", "containerIdentities"));
check("no Brave Search/AI in context menu code (Brave as bookmarks-import source is allowed)",
  !/brave search|chatgpt|perplexity|copilot|gemini|lens/i.test(
    native.slice(native.indexOf("Context menus (Qasim"),
      native.indexOf("const SURFACES"))));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
