"use strict";
/* One-time splash (2026-12-28): fresh profile only, before
   onboarding, oxide.splash.seen gate, system Light/Dark, real
   two-arc logo, Beta pill, pineapple footer, ember bottom
   indeterminate bar, fade <=200ms, min 700ms / max 1.8s, click/Esc/Enter
   skip, reduced-motion static, never rerun/Private/Tor/update.
   Run: node tests/splash.test.js */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const onb = fs.readFileSync(
  path.join(root, "build/autoconfig/oxide-onboarding.js"), "utf8");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (...x) => x.every((y) => onb.includes(y));
const splash = onb.slice(onb.indexOf("const SPLASH_CSS"),
  onb.indexOf("function maybeShowFirstRun"));

check("timing constants: min 700ms, max 1.8s",
  has("const SPLASH_MIN_MS = 700", "const SPLASH_MAX_MS = 1800",
    "win.setTimeout(handOff, SPLASH_MIN_MS)",
    "win.setTimeout(handOff, SPLASH_MAX_MS)",
    "win.requestAnimationFrame(() =>"));
check("fade <=200ms cap (160ms), background paints first frame",
  splash.includes("animation:oxide-splash-in .16s ease both") &&
  splash.includes("background:var(--bg)") &&
  !splash.includes(".24s") &&
  !/oxide-splash-in \.(2[1-9]|[3-9])/.test(splash));
check("gate: seen + done + onboarding-step user value + Private/Tor",
  has('getBool("oxide.splash.seen", false)',
    'getBool("oxide.onboarding.done", false)',
    'hasUserValue("oxide.onboarding.step")',
    'getAttribute("privatebrowsingmode") === "temporary"'));
check("seen set when shown (+ flushed) and on onboarding finish",
  (onb.match(/setBool\("oxide\.splash\.seen", true\)/g) || [])
    .length === 2 &&
  onb.includes("prefs.savePrefFile(null)") &&
  onb.indexOf('setBool("oxide.splash.seen", true)') <
    onb.indexOf("function maybeShowFirstRun"));
check("fresh path: splash ASAP, no 700ms wait before it",
  has("splashEligible(win) &&",
    "showSplash(win, () => show(win, { rerun: false }))",
    "install(subject); // earliest chance: splash ASAP") &&
  onb.includes('addEventListener("DOMContentLoaded"'));
check("rerun path never shows splash (show() has no splash call)",
  !onb.slice(onb.indexOf("function show(win, opts)"),
    onb.indexOf("const SPLASH_MIN_MS")).includes("showSplash") &&
  onb.includes("show(win, { rerun: true })"));
const splashFn = onb.slice(onb.indexOf("function showSplash"),
  onb.indexOf("function maybeShowFirstRun"));
check("system Light/Dark only, never Obsidian/stored theme",
  splashFn.includes("root.dataset.theme = osTheme(win)") &&
  splash.includes('#oxide-splash[data-theme="light"]') &&
  !splash.includes('[data-theme="obsidian"]') &&
  !splashFn.includes("explicitTheme"));
check("real two-arc LOGO, wordmark, tagline, Beta pill, footer",
  has("'<div class=\"inner\"><span class=\"mark\">' + LOGO",
    "<h1>Oxide Browser</h1>",
    "Your browser, your rules.",
    '"Beta " + version',
    'getStr("oxide.desktop.version", "")',
    "Made in Love with Pineapple 🍍",
    "© 2026 Orin Developers",
    "Click anywhere to skip"));
check("ember indeterminate bar on bottom edge, transform only",
  splash.includes("#oxide-splash .bar{position:absolute;left:0;right:0;bottom:0") &&
  splash.includes("background:var(--ember)") &&
  splash.includes("oxide-splash-indeterminate") &&
  splash.includes("from{transform:translateX(-100%)}") &&
  splash.includes("to{transform:translateX(286%)}") &&
  splash.includes('class="bar" aria-hidden="true"'));
check("no fake timer progress: no width sweep, no --splash-ms",
  !splash.includes("oxide-splash-progress") &&
  !splash.includes("--splash-ms") &&
  !/@keyframes oxide-splash-indeterminate\{[^}]*width/.test(splash) &&
  !splash.includes("animation:none;width:100%"));
check("click / Esc / Enter skip, key swallowed from onboarding",
  has('root.addEventListener("click", handOff)',
    'e.key !== "Escape" && e.key !== "Enter"',
    "e.preventDefault(); e.stopPropagation()",
    'win.addEventListener("keydown", onKey, true)',
    'win.removeEventListener("keydown", onKey, true)'));
check("reduced motion + animations-off are static",
  splash.includes("@media (prefers-reduced-motion:reduce)") &&
  splash.includes('#oxide-splash[data-animations="off"] .inner{animation:none}') &&
  splash.includes('#oxide-splash[data-animations="off"] .bar i{animation:none;') &&
  splash.includes("#oxide-splash .bar i{animation:none;transform:translateX(93%)}") &&
  splash.includes("transform:translateX(93%)}") &&
  splash.includes('getBool("oxide.appearance.animations", true)'));
check("full window: inset:0 cover + toolbox hidden, no header/tab/URL",
  splash.includes("#oxide-splash{position:fixed;inset:0;") &&
  splash.includes("z-index:2147483647") &&
  splash.includes("background:var(--bg)") &&
  splash.includes("html.oxide-splash-active #navigator-toolbox") &&
  splash.includes("html.oxide-splash-active #nav-bar") &&
  splashFn.includes('classList.add("oxide-splash-active")') &&
  splashFn.includes('classList.remove("oxide-splash-active")') &&
  !splashFn.includes("root.style.top") &&
  !splashFn.includes("getBoundingClientRect"));
check("hand-off removes splash+style before onboarding shows",
  splash.includes("root.remove(); style.remove();") &&
  splash.indexOf("root.remove(); style.remove();") <
    splash.indexOf("done();"));
check("no gradient/glow, no fake version hard-coded in pill",
  !splash.includes("radial-gradient") &&
  !/Beta 0\./.test(splash));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
