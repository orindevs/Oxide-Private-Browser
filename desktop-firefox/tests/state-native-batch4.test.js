"use strict";
/* State/edge layer, audit batch4 slice B (finding 10): native
   Settings/Sync + Private/Tor Home in oxide-native.js and the
   Home slice copy of the batch3 shared helper.
   Run: node tests/state-native-batch4.test.js */
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const native = read("build/autoconfig/oxide-native.js");
const homeHtml = read("home/home.html");
const homeJs = read("home/home.js");
const homeCss = read("home/home.css");

let pass = 0, fail = 0;
function check(name, ok, detail) {
  if (ok) { pass++; console.log("PASS", name); }
  else { fail++; console.log("FAIL", name, detail || ""); }
}
const has = (s, ...subs) => subs.every((x) => s.includes(x));

/* Native scope: Settings/Sync + Private/Tor Home only */
check("state surfaces scoped",
  has(native, 'const OX_STATE_SURFACES = ["settings", "sync", "private-home"',
    '"tor-home"]', 'root.setAttribute("data-ox-state", surface)',
    'root.removeAttribute("data-ox-state")'));
check("offline banner + listeners",
  has(native, 'win.addEventListener("offline"',
    'win.addEventListener("online"', "You appear to be offline",
    '"Back online."', "ox-state-offline"));
check("error role=alert + live region",
  has(native, 'kind === "error" ? "alert" : "status"',
    'live.setAttribute("aria-live", "polite")',
    "oxideStateAnnounce(win,"));
check("aria-busy helper with spinner + restore",
  has(native, 'node.setAttribute("aria-busy", "true")',
    '"ox-spinner"', "oxideStateBusy(win, body, r,"));
check("surface failure is role=alert when scoped",
  has(native, "stateScoped ? ' role=\"alert\"' : \"\"",
    "This surface could not load. "));
check("sync buttons busy + error announce",
  has(native, "await oxideStateBusy(win, b,",
    "oxideStateAnnounce(win, e.message, true)"));
check("sync refresh busy on status",
  has(native, 'oxideStateBusy(win, status, refresh(), "Checking sync…")'));
check("native forced-colors + narrow CSS",
  has(native, "@media (forced-colors:active)",
    "#oxide-native-root[data-ox-state] .ox-state-banner",
    "background:Canvas!important", "@media (max-width:760px)",
    "overflow-wrap:anywhere"));
check("state API exported",
  has(native, "state: {", "offline: (win) => oxideStateOffline(win)"));

/* Home slice: byte-identical helper copy, wired */
check("home helper copies byte-identical to shared",
  read("home/state-edge.js") === read("shared/oxide-state-edge.js") &&
  read("home/state-edge.css") === read("shared/oxide-state-edge.css"));
check("home.html loads helper before home.js",
  homeHtml.indexOf('src="state-edge.js"') > -1 &&
  homeHtml.indexOf('src="state-edge.js"') <
    homeHtml.indexOf('src="home.js"') &&
  homeHtml.includes('href="state-edge.css"'));
check("home weather offline refusal + busy + alert",
  has(homeJs, "OxideState.isOffline()", "nothing was sent",
    'error.setAttribute("role", "alert")',
    'OxideState.busy($("weather-card")'));
check("home boot busy",
  has(homeJs, 'OxideState.busy(document.querySelector("main"), bootLoad,'));
check("home forced-colors chip/customize Canvas",
  has(homeCss, "@media (forced-colors:active)",
    "#search,.chip,.customize,.weather-pill",
    "background:Canvas!important"));

console.log(`\n${pass} pass, ${fail} fail`);
process.exit(fail ? 1 : 0);
