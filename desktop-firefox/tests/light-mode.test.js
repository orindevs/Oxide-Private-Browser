"use strict";
/* Light / Dark / Obsidian / System themes: complete coverage. */
const fs = require("fs"), path = require("path");
const read = (...p) => fs.readFileSync(path.join(__dirname, "..", ...p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const homeCss = read("home/home.css"), homeJs = read("home/home.js");
const chrome = read("profile/chrome/userChrome.css");
const content = read("profile/chrome/userContent.css");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
check("theme options Light/Dark/Obsidian/System",
  native.includes('[["light", "Light"], ["dark", "Dark"], ["obsidian", "Obsidian"]') &&
  native.includes('["system", "dark", "light", "obsidian"]'));
check("obsidian class toggled, pitch black #000",
  native.includes('classList.toggle("ox-obsidian", obsidian)') &&
  native.includes(":root.ox-obsidian #oxide-native-root") &&
  native.includes("background:#000000"));
check("light toolbar/tabs/url",
  native.includes(":root.ox-light #navigator-toolbox") &&
  native.includes(":root.ox-light .tabbrowser-tab[selected] .tab-background") &&
  native.includes(":root.ox-light #urlbar-background"));
check("light menus main/context/menupopup/urlbarView",
  native.includes(":root.ox-light #oxide-main-menu") &&
  native.includes(":root.ox-light #oxide-context-menu") &&
  native.includes(":root.ox-light menupopup::part(arrowscrollbox)") &&
  native.includes(":root.ox-light .urlbarView"));
check("light settings components drill/pick/seg/toggle/ext",
  native.includes(":root.ox-light #oxide-native-root .drillrow") &&
  native.includes(":root.ox-light #oxide-native-root .pickitem") &&
  native.includes(":root.ox-light #oxide-native-root .seg") &&
  native.includes(":root.ox-light #oxide-native-root .ext-card"));
check("light popups sheets/cert/toast/vault/warn",
  native.includes(":root.ox-light #oxide-shield-sheet") &&
  native.includes(":root.ox-light #oxide-cert-pop") &&
  native.includes(":root.ox-light #oxide-toast") &&
  native.includes(":root.ox-light #oxide-vault-pop") &&
  native.includes(":root.ox-light #oxide-native-root .ox-warn"));
check("light accent text darkened for contrast",
  native.includes("accentTextDark") &&
  native.includes('setProperty("--ox-accent-text", vars.accentTextDark)'));
check("system follows OS + live change listener",
  native.includes('matchMedia("(prefers-color-scheme: dark)")') &&
  native.includes('addEventListener("change"'));
check("stock in-content dark-mode follows theme",
  native.includes('setBool("browser.in-content.dark-mode", !light)'));
check("home warm dark glass, light glass in Light (batch3), theme wired",
  homeCss.includes("html[data-theme=light] body,html[data-theme=dark] body,html[data-theme=obsidian] body") &&
  homeCss.includes("--cream:#F7EFE6") &&
  homeCss.includes("html[data-theme=light] body{background-color:#F4F4F6;") &&
  homeCss.includes("--glass:linear-gradient(160deg,rgba(255,255,255,.80),rgba(244,244,246,.80))") &&
  native.includes("dataset.theme=") &&
  homeJs.includes('"obsidian"'));
check("profile chrome+content light/obsidian",
  chrome.includes(":root.ox-light") && chrome.includes(":root.ox-obsidian") &&
  content.includes("prefers-color-scheme: light"));
check("light+glass sidebar nav is light glass (labels readable)",
  native.includes(":root.ox-light.ox-glass-subtle #oxide-native-root .nav{background:rgba(255,255,255,.86)}") &&
  native.includes(":root.ox-light.ox-glass-strong #oxide-native-root .nav{background:rgba(255,255,255,.78)}"));
console.log(pass + "/" + (pass + fail));
process.exit(fail ? 1 : 0);
