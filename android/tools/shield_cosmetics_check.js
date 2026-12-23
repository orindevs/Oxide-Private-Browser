// Checks Oxide Shield cosmetics (no device needed).
// Run: node tools/shield_cosmetics_check.js
const fs = require("fs");
const path = require("path");
const root = path.join(__dirname, "..", "android", "app", "src", "main", "assets", "oxide_shield");
const cosmetics = require(path.join(root, "cosmetics.js"));
const shield = require(path.join(root, "shield.js"));
const manifest = JSON.parse(fs.readFileSync(path.join(root, "manifest.json"), "utf8"));

let pass = 0, fail = 0;
function check(name, ok) {
  if (ok) { pass++; console.log("PASS " + name); }
  else { fail++; console.log("FAIL " + name); }
}
const tick = () => new Promise(r => setTimeout(r, 10));

// ---- manifest ----
const cs = (manifest.content_scripts || [])[0] || {};
check("content script is cosmetics.js at document_start, all frames",
  JSON.stringify(cs.js) === '["cosmetics.js"]' && cs.run_at === "document_start" && cs.all_frames === true);
check("content script matches http/https only",
  JSON.stringify(cs.matches) === '["http://*/*","https://*/*"]');

// ---- CSS building / sanitization ----
check("hide CSS is one display:none!important rule per selector",
  cosmetics.buildHideCss([".ad", "#banner"], []) ===
  ".ad{display:none!important}\n#banner{display:none!important}");
check("exceptions remove matching hide selectors",
  cosmetics.buildHideCss([".ad", ".keep"], [".keep"]) === ".ad{display:none!important}");
check("duplicate selectors collapse",
  cosmetics.buildHideCss([".ad", ".ad"], []) === ".ad{display:none!important}");
check("style-breakout selector rejected",
  cosmetics.sanitizeSelector(".x{}</style><script>") === null &&
  cosmetics.sanitizeSelector("</style>") === null);
check("procedural selector rejected (plain CSS cannot express it)",
  cosmetics.sanitizeSelector("div:has-text(Ad)") === null);
check("attribute selector kept",
  cosmetics.sanitizeSelector('a[href*="doubleclick"]') === 'a[href*="doubleclick"]');
check("overlong selector rejected",
  cosmetics.sanitizeSelector("." + "a".repeat(600)) === null);
check("selector count capped",
  cosmetics.cleanSelectors(Array.from({ length: 5000 }, (_, i) => ".c" + i), []).length ===
  cosmetics.MAX_SELECTORS);
const dirtyStyle = cosmetics.sanitizeStyle(
  "</style><script>alert(1)</script>@import 'evil.css';.a{background:url(http://x/y)}");
check("style sanitization strips breakout, @import and url()",
  !dirtyStyle.includes("</style") && !dirtyStyle.includes("@import") &&
  !dirtyStyle.includes("url("));
check("oversize scriptlet refused, normal one kept",
  cosmetics.cleanScriptlet("x".repeat(cosmetics.MAX_SCRIPTLET_LEN + 1)) === "" &&
  cosmetics.cleanScriptlet("void 0") === "void 0");

// ---- token collection ----
const tokens = cosmetics.collectTokens([
  { id: "ad-slot", className: "ad banner ad" },
  { id: "bad id!", className: "ok also:bad" },
  { id: "", className: "" }
]);
check("tokens: ids/classes collected, non-identifier tokens dropped",
  JSON.stringify(tokens) === JSON.stringify({ classes: ["ad", "banner", "ok"], ids: ["ad-slot"] }));

// ---- verdict extensions (shield.js) ----
check("blocked still cancels; block alias cancels",
  shield.blockingAnswer({ blocked: true }).cancel === true &&
  shield.blockingAnswer({ block: true }).cancel === true);
check("data: redirect honoured, web redirect refused",
  shield.blockingAnswer({ redirect: "data:text/plain,hi" }).redirectUrl === "data:text/plain,hi" &&
  JSON.stringify(shield.blockingAnswer({ redirect: "https://evil.example/" })) === "{}");
check("removeparam strips named params, keeps the rest",
  shield.applyRemoveParam("https://a.example/p?utm_source=x&id=3&fbclid=y", ["utm_source", "fbclid"]) ===
  "https://a.example/p?id=3");
check("removeparam regex entry matches by pattern",
  shield.applyRemoveParam("https://a.example/p?utm_source=x&id=3", ["/^utm_/"]) ===
  "https://a.example/p?id=3");
check("removeparam is loop-safe: cleaned URL rewrites to nothing",
  shield.applyRemoveParam("https://a.example/p?id=3", ["utm_source"]) === "" &&
  JSON.stringify(shield.blockingAnswer(
    { removeparam: ["utm_source"] }, "https://a.example/p?id=3")) === "{}");
check("CSP header value cannot inject headers",
  shield.cleanCsp("script-src 'none'\r\nX-Evil: 1") === "script-src 'none'  X-Evil: 1");

// ---- cosmetic reply normalization ----
const norm = shield.normalizeCosmeticReply({
  hideSelectors: [".ad"], genericHide: true, scriptlets: ["a()", "b()"],
  hideExceptions: [".keep"], style: ".x{color:red}"
});
check("native reply aliases normalize to the cosmetics.js shape",
  norm.hide[0] === ".ad" && norm.generichide === true &&
  norm.injectedScript === "a()\nb()" && norm.exceptions[0] === ".keep");
check("non-object cosmetic reply normalizes to null (fail open)",
  shield.normalizeCosmeticReply(undefined) === null);

// ---- controller with mocked environment ----
function mockEnv(reply, opts = {}) {
  const env = {
    href: opts.href || "https://news.example/article",
    css: {}, scriptlets: [], hiddenCalls: [], cosmeticCalls: [],
    url() { return env.href; },
    requestCosmetics(url) { env.cosmeticCalls.push(url); return Promise.resolve(reply); },
    requestHidden(url, classes, ids, exceptions) {
      env.hiddenCalls.push({ url, classes, ids, exceptions });
      return Promise.resolve({ selectors: [".generic-ad"] });
    },
    applyCss(kind, text) { env.css[kind] = text; },
    runScriptlet(code) { env.scriptlets.push(code); return Promise.resolve(true); },
    scanTokens() { return { classes: ["ad", "story"], ids: ["top"] }; },
    tokensFromRecords() { return { classes: ["late-ad"], ids: [] }; },
    observe(cb) { env.mutationCb = cb; return () => {}; },
    waitMs: 50, throttleMs: 5
  };
  return env;
}

(async () => {
  // Specific cosmetics + generic hide + scriptlet.
  let env = mockEnv({
    hide: [".ad", ".keep"], style: ".x{margin:0!important}",
    injectedScript: "void 0", generichide: false, exceptions: [".keep"]
  });
  let c = cosmetics.createCosmeticController(env);
  c.start();
  await tick();
  check("specific hide CSS + style applied, exception respected",
    env.css.specific.includes(".ad{display:none!important}") &&
    env.css.specific.includes(".x{margin:0!important}") &&
    !env.css.specific.includes(".keep"));
  check("scriptlet run once", env.scriptlets.length === 1);
  check("generic report sends scanned classes/ids + exceptions",
    env.hiddenCalls.length === 1 &&
    env.hiddenCalls[0].classes.join() === "ad,story" &&
    env.hiddenCalls[0].exceptions.join() === ".keep");
  check("generic selectors applied as generic CSS",
    env.css.generic === ".generic-ad{display:none!important}");

  // Mutation delta: only new tokens, throttled.
  env.mutationCb([]);
  await new Promise(r => setTimeout(r, 30));
  check("mutation delta reports only new tokens",
    env.hiddenCalls.length === 2 && env.hiddenCalls[1].classes.join() === "late-ad");

  // SPA navigation re-applies for the new URL.
  env.href = "https://news.example/other";
  c.handleUrlChange();
  await tick();
  check("SPA navigation re-requests cosmetics for the new URL",
    env.cosmeticCalls[env.cosmeticCalls.length - 1] === "https://news.example/other" &&
    c.state().url === "https://news.example/other");
  c.stop();

  // generichide: no class/id reporting at all.
  env = mockEnv({ hide: [".ad"], generichide: true, exceptions: [] });
  c = cosmetics.createCosmeticController(env);
  c.start();
  await tick();
  env.mutationCb([]);
  await new Promise(r => setTimeout(r, 30));
  check("generichide suppresses all class/id reporting",
    env.hiddenCalls.length === 0 && env.css.specific.includes(".ad"));
  c.stop();

  // Fail open: native never answers -> no CSS, no throw, page untouched.
  env = mockEnv(null);
  env.requestCosmetics = () => new Promise(() => {}); // hangs forever
  c = cosmetics.createCosmeticController(env);
  c.start();
  await new Promise(r => setTimeout(r, 120));
  check("hung native reply fails open (no cosmetics, no error)",
    !env.css.specific && env.hiddenCalls.length === 0);
  c.stop();

  // Fail open: native rejects.
  env = mockEnv(null);
  env.requestCosmetics = () => Promise.reject(new Error("no native"));
  c = cosmetics.createCosmeticController(env);
  c.start();
  await tick();
  check("rejected native reply fails open", !env.css.specific);
  c.stop();

  // ---- background router with mocked native ----
  const nativeCalls = [];
  const router = shield.createCosmeticRouter({
    sendNative(msg) {
      nativeCalls.push(msg);
      if (msg.type === "cosmetic") {
        return Promise.resolve({ hide: [".ad"], generichide: false, exceptions: [] });
      }
      if (msg.type === "hiddenSelectors") {
        return Promise.resolve({ selectors: [".g"] });
      }
      return Promise.resolve(null);
    },
    executeScript() { return Promise.resolve([null]); },
    waitMs: 50
  });
  const sender = { tab: { id: 7, url: "https://news.example/", incognito: false }, frameId: 0, url: "https://news.example/" };
  let reply = await router.handleMessage({ type: "oxide-cosmetic", url: "https://news.example/a" }, sender);
  check("router forwards cosmetic request to native {type:cosmetic,url}",
    nativeCalls[0].type === "cosmetic" && nativeCalls[0].url === "https://news.example/a" &&
    reply.hide[0] === ".ad");
  reply = await router.handleMessage({ type: "oxide-cosmetic", url: "https://news.example/a" }, sender);
  check("router caches cosmetic reply per URL (no second native call)",
    nativeCalls.length === 1 && reply.hide[0] === ".ad");
  const incog = { tab: { id: 8, url: "https://news.example/", incognito: true }, frameId: 0, url: "https://news.example/" };
  await router.handleMessage({ type: "oxide-cosmetic", url: "https://news.example/a" }, incog);
  check("incognito cosmetic request bypasses the cache", nativeCalls.length === 2);
  reply = await router.handleMessage(
    { type: "oxide-hidden-selectors", url: "https://news.example/a", classes: ["ad", "bad token"], ids: ["x"], exceptions: [] },
    sender);
  const hiddenMsg = nativeCalls[nativeCalls.length - 1];
  check("router forwards hiddenSelectors with sanitized tokens",
    hiddenMsg.type === "hiddenSelectors" && hiddenMsg.classes.join() === "ad" &&
    reply.selectors[0] === ".g");
  check("router ignores foreign message types",
    router.handleMessage({ type: "something-else" }, sender) === null);
  reply = await router.handleMessage(
    { type: "oxide-scriptlet-fallback", code: "void 0" }, sender);
  check("scriptlet fallback executes via tabs.executeScript path", reply.ran === true);
  reply = await router.handleMessage(
    { type: "oxide-scriptlet-fallback", code: "x".repeat(300000) }, sender);
  check("oversize scriptlet fallback refused", reply.ran === false);

  // Router fail-open on hung native.
  const hungRouter = shield.createCosmeticRouter({
    sendNative: () => new Promise(() => {}),
    executeScript: () => Promise.resolve([]),
    waitMs: 30
  });
  reply = await hungRouter.handleMessage(
    { type: "oxide-cosmetic", url: "https://news.example/a" }, sender);
  check("router fails open (null) when native hangs", reply === null);


  // ---- procedural/action filters (Dec 2026: were dropped in transit) ----
  const proc = cosmetics.parseProcedural([
    JSON.stringify({ selector: [{ CssSelector: "tp-yt-paper-dialog" },
      { HasText: "without the ads" }] }),
    JSON.stringify({ selector: [{ CssSelector: ".ad" }, { Upward: "2" }],
      action: { type: "remove" } }),
    JSON.stringify({ selector: [{ CssSelector: ".x" }],
      action: { type: "style", arg: "margin: 0 !important" } }),
    JSON.stringify({ selector: [{ Xpath: "//div" }] }),
    "not json",
  ]);
  check("procedural: has-text rule parsed for hiding",
    proc.length === 3 && proc[0].selector === "tp-yt-paper-dialog" &&
    proc[0].hasText === "without the ads" && proc[0].action === null);
  check("procedural: upward + remove action parsed",
    proc[1].upward === "2" && proc[1].action.type === "remove");
  check("procedural: style action parsed and sanitized",
    proc[2].action.type === "style" && proc[2].action.arg.includes("margin: 0"));
  check("procedural: unsupported operators and junk dropped", proc.length === 3);
  check("hasTextMatches: substring and /regex/ forms",
    cosmetics.hasTextMatches("Try Premium without the ads", "without the ads") &&
    cosmetics.hasTextMatches("Ad · 0:15", "/^Ad/") &&
    !cosmetics.hasTextMatches("Music", "without the ads"));
  const normProc = shield.normalizeCosmeticReply({
    hide: [], procedural: ['{"selector":[{"CssSelector":".ad"}]}', 42],
  });
  check("normalizeCosmeticReply keeps procedural rules",
    normProc.procedural.length === 1 && normProc.procedural[0].includes("CssSelector"));

  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail === 0 ? 0 : 1);
})().catch(e => { console.error(e); process.exit(1); });
