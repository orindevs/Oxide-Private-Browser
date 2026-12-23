// Checks the Oxide Shield extension files (no device needed).
// Run: node tools/shield_check.js
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..", "android", "app", "src", "main", "assets", "oxide_shield");
const { blockingAnswer, withGpcHeaders, topPageUrl, SHIELD_WAIT_MS } = require(path.join(root, "shield.js"));
const manifest = JSON.parse(fs.readFileSync(path.join(root, "manifest.json"), "utf8"));
const script = fs.readFileSync(path.join(root, "shield.js"), "utf8");

let pass = 0, fail = 0;
function check(name, ok) {
  if (ok) { pass++; console.log("PASS " + name); }
  else { fail++; console.log("FAIL " + name); }
}
check("blocked reply cancels the request", JSON.stringify(blockingAnswer({ blocked: true })) === JSON.stringify({ cancel: true }));
check("allowed reply lets the request through", JSON.stringify(blockingAnswer({ blocked: false })) === "{}");
check("empty reply lets the request through", JSON.stringify(blockingAnswer(undefined)) === "{}");
check("GPC off leaves the headers unchanged", JSON.stringify(withGpcHeaders([{ name: "Accept", value: "*/*" }], false)) === JSON.stringify([{ name: "Accept", value: "*/*" }]));
check("GPC on adds Sec-GPC and DNT once", JSON.stringify(withGpcHeaders([{ name: "Sec-GPC", value: "0" }, { name: "Accept", value: "*/*" }], true)) === JSON.stringify([{ name: "Accept", value: "*/*" }, { name: "Sec-GPC", value: "1" }, { name: "DNT", value: "1" }]));
check("manifest id matches the Kotlin constant", manifest.browser_specific_settings.gecko.id === "oxide-shield@oxide.browser");
check("manifest asks for blocking webRequest", ["webRequest", "webRequestBlocking"].every(p => manifest.permissions.includes(p)));
check("manifest covers all sites", manifest.permissions.includes("<all_urls>"));
check("script asks the app with the agreed name", script.includes('sendNativeMessage("oxide"'));
check("script fails open when the app does not answer", script.includes("function () { return {}; }") && script.includes("withDeadline("));
check("script deadline covers the 300 ms CNAME wait", SHIELD_WAIT_MS >= 400);
check("payload carries deadlineMs for counter suppression", script.includes("deadlineMs: SHIELD_WAIT_MS"));
check("topPageUrl uses the top frame ancestor, not the iframe",
  topPageUrl({ type: "image", documentUrl: "https://tracker.example/frame", frameAncestors: [{ url: "https://news.example/article" }] }) === "https://news.example/article");
check("topPageUrl for main_frame is the request itself",
  topPageUrl({ type: "main_frame", url: "https://news.example/", originUrl: "https://prev.example/" }) === "https://news.example/");
check("topPageUrl falls back to documentUrl without ancestors",
  topPageUrl({ type: "script", documentUrl: "https://a.example/" }) === "https://a.example/");

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail === 0 ? 0 : 1);
