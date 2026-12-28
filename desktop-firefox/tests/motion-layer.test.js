"use strict";
/* Motion layer (Animation agent, 2026-12-27): Brave/Chrome/Firefox
   timing — hover ~110ms, popup arrival 160ms ease-out, tooltip
   first-wait/warm-neighbour/focus, reduced-motion stills movement. */
const fs = require("fs"), path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const uc = read("profile/chrome/userChrome.css");
const ob = read("onboarding/onboarding.css");
const obNative = read("build/autoconfig/oxide-onboarding.js");
const shield = read("shield/shield.css");
let pass = 0, fail = 0;
const check = (n, ok) => { ok ? pass++ : fail++;
  console.log(ok ? "PASS" : "FAIL", n); };
const has = (s, ...x) => x.every((y) => s.includes(y));

check("motion tokens state 100ms menu 160ms ease-out",
  has(native, "--dur-state:100ms", "--dur-menu:160ms",
    "--ox-ease-out:cubic-bezier(0,0,.2,1)"));
check("toolbar/tab/menu hover transitions, press dip no jitter",
  has(native, ".tabbrowser-tab .tab-background,",
    "#nav-bar .toolbarbutton-1:active>.toolbarbutton-icon",
    "background:var(--brand-pressed) !important") &&
  !uc.includes("transform:scale(.92)"));
check("popup/toast arrival instant, no pop keyframes (batch2)",
  has(native, ":root.ox-anim-on .ox-sheet,:root.ox-anim-on #oxide-main-menu{animation:none}",
    ":root.ox-anim-on #oxide-toast{animation:none}",
    "#oxide-dropdown{animation:none}",
    "menupopup,panel,.tab-group-editor-panel{animation:none !important}") &&
  !native.includes("@keyframes ox-pop-in") &&
  !native.includes("@keyframes ox-toast-in") &&
  !native.includes("transform-origin:top right"));
check("focus-visible parity with hover",
  has(native, "#oxide-main-menu .mm-row:focus-visible",
    ".oxide-urlbar-btn:focus-visible"));
check("reduced motion stills chrome movement",
  has(native, "@media (prefers-reduced-motion:reduce)",
    "transition:none !important;animation:none !important"));
check("tooltip warm neighbour + focus + instant + light",
  has(native, "warmUntil", "warm ? 60 : dwelt ? 150 : 500", "focusin",
    ":focus-visible", "openPopupAtScreen", "ox-light") &&
  !native.includes("opacity 125ms"));
check("userChrome mirror motion + reduced",
  has(uc, '@import url("tokens.css")', "prefers-reduced-motion:reduce"));
check("onboarding compact 760 card + entrance + reduced (both)",
  has(ob, "width:min(760px,100%)", "ox-ob-page-in",
    "prefers-reduced-motion:reduce") && !ob.includes("1060px") &&
  has(obNative, "width:min(760px,96vw)", "@keyframes oxide-ob-in",
    "oxide-ob-step-fwd", "oxide-ob-rise",
    "@media (prefers-reduced-motion:reduce)"));
check("shield popup solid, no glass backdrop",
  shield.includes("background:#1C1C1F;") &&
  !shield.includes("backdrop-filter:blur(22px)"));

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
