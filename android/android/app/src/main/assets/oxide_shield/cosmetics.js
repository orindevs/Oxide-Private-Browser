// Oxide Shield cosmetic filtering (adblock-rust). Content script,
// document_start, all frames (http/https only; see manifest.json).
//
// What it does, per frame:
//   1. Asks the background page (shield.js) for this URL's cosmetic resources,
//      which forwards to the app's native engine. Injects hide CSS + the
//      engine's style rules, and runs scriptlets in the page context.
//   2. Unless the engine says generichide, reports the classes/ids present in
//      the DOM (initial scan + throttled MutationObserver deltas) so generic
//      ##.class / ## #id rules can hide matching elements.
//   3. Watches for SPA navigation (popstate/hashchange + periodic URL check;
//      a content script cannot hook the page's history.pushState from its
//      isolated world) and re-applies for the new URL.
//
// Privacy: cosmetics are local rules. Nothing here touches the network.
// Classes/ids go only to the app process (content -> background -> native),
// never to a server, and are never logged. That is why this runs in private
// and Tor tabs too, exactly like Shield network blocking: turning it off
// there would leave ads/trackers visible in the modes users pick for
// privacy, for no privacy gain. The one private-mode concession is in
// shield.js: cosmetic replies for incognito tabs are not cached.
//
// Fail open everywhere: a slow/missing native answer means no cosmetics for
// that page, never a broken or delayed page. All native-supplied strings are
// capped and sanitized before they reach the DOM (see limits below), even
// though they come from the app's own engine: filter lists are third-party
// data, so a hostile list must not be able to break out of the style element
// or inject arbitrary markup.

var COSMETIC_WAIT_MS = 1000;      // deadline for the background/native reply
var MAX_SELECTORS = 2000;         // hide selectors applied per frame
var MAX_SELECTOR_LEN = 512;
var MAX_STYLE_LEN = 262144;       // engine style rules, chars
var MAX_SCRIPTLET_LEN = 262144;   // injectedScript, chars
var MAX_TOKENS_PER_KIND = 1000;   // classes (and separately ids) per report
var MAX_TOKENS_TOTAL = 5000;      // classes+ids reported per URL, lifetime
var MAX_SCAN_ELEMENTS = 5000;     // elements inspected per scan
var MUTATION_THROTTLE_MS = 750;   // min gap between generic-hide reports
var URL_POLL_MS = 1000;           // SPA navigation poll

// Pure: resolves with the promise's value, or [fallback] when late/failed.
function cosmeticDeadline(promise, ms, fallback) {
  return new Promise(function (resolve) {
    var done = false;
    var timer = setTimeout(function () {
      if (!done) { done = true; resolve(fallback); }
    }, ms);
    Promise.resolve(promise).then(function (value) {
      if (!done) { done = true; clearTimeout(timer); resolve(value); }
    }, function () {
      if (!done) { done = true; clearTimeout(timer); resolve(fallback); }
    });
  });
}

// Pure: a selector we are willing to put in a stylesheet. Rejects anything
// that could break out of a rule or the style element, control characters,
// comments, and procedural-selector syntax (:has-text(...) etc.) that plain
// CSS cannot express — one invalid selector in a comma list kills the whole
// rule, so buildHideCss also emits one rule per selector.
function sanitizeSelector(sel) {
  if (typeof sel !== "string") return null;
  var s = sel.trim();
  if (!s || s.length > MAX_SELECTOR_LEN) return null;
  if (/[<>{};\u0000-\u001f\u007f]/.test(s)) return null;
  if (s.indexOf("/*") !== -1 || s.indexOf("*/") !== -1) return null;
  if (/:(has-text|has|matches-css|matches-attr|matches-path|upward|xpath|contains|style|remove|nth-ancestor|min-text-length)\b/.test(s)) return null;
  if (/url\s*\(|expression\s*\(|javascript:/i.test(cssUnescape(s))) return null;
  return s;
}

// Pure: sanitized, de-duplicated selector list with exceptions removed.
// Exceptions (#@# rules) win over hide rules, exact-match as the engine
// emits them.
function cleanSelectors(selectors, exceptions) {
  var excepted = {};
  (exceptions || []).forEach(function (e) {
    var s = sanitizeSelector(e);
    if (s) excepted[s] = true;
  });
  var seen = {};
  var out = [];
  var list = Array.isArray(selectors) ? selectors : [];
  for (var i = 0; i < list.length && out.length < MAX_SELECTORS; i++) {
    var s = sanitizeSelector(list[i]);
    if (s && !seen[s] && !excepted[s]) { seen[s] = true; out.push(s); }
  }
  return out;
}

// Pure: hide CSS, one rule per selector so a single selector the browser
// rejects cannot take the rest down with it.
function buildHideCss(selectors, exceptions) {
  return cleanSelectors(selectors, exceptions)
    .map(function (s) { return s + "{display:none!important}"; })
    .join("\n");
}

// Pure: engine style rules (already full CSS rules, e.g. from
// :style(...) cosmetic rules). Strip anything that could leave the style
// element or fetch a resource; the text is assigned via textContent, never
// innerHTML, so this is defense in depth against a hostile filter list.
// Pure: decode CSS escapes (\\75 rl, \\u, ...) so escaped function names
// cannot smuggle url()/image-set() past the checks below.
function cssUnescape(s) {
  return s.replace(/\\([0-9a-fA-F]{1,6})\s?/g, function (m, hex) {
    var cp = parseInt(hex, 16);
    return cp > 0 && cp <= 0x10ffff ? String.fromCodePoint(cp) : "";
  }).replace(/\\(.)/g, "$1");
}

function sanitizeStyle(style) {
  if (typeof style !== "string" || !style) return "";
  var s = style.slice(0, MAX_STYLE_LEN);
  s = s.replace(/<\/?\s*style[^>]*>/gi, "");
  s = s.replace(/\/\*[\s\S]*?\*\//g, ""); // comments cannot hide tokens
  s = cssUnescape(s);
  s = s.replace(/@(import|font-face|namespace|charset)\b[^;{]*(;|\{[^}]*\})?/gi, "");
  // Every CSS function that can fetch or reference an external resource
  // (audit F-46a6f727ba: image-set("https://...") needs no url()).
  // Repeated so nested calls (image-set(url(...))) are fully removed.
  var fetchFn = /\b(url|image-set|cross-fade|element|paint|src|expression)\s*\([^()]*\)/gi;
  for (var i = 0; i < 8 && fetchFn.test(s); i++) {
    fetchFn.lastIndex = 0;
    s = s.replace(fetchFn, "none");
  }
  // A fetch function left unbalanced after that: drop the whole sheet
  // rather than guess where the call ends.
  if (/\b(url|image-set|cross-fade|element|paint|src|expression)\s*\(/i.test(s)) {
    return "";
  }
  s = s.replace(/\b(javascript|vbscript)\s*:/gi, "");
  s = s.replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, "");
  return s.trim();
}

// Pure: scriptlet code we are willing to run, or "" (over cap / not a string).
function cleanScriptlet(code) {
  if (typeof code !== "string" || !code.trim()) return "";
  if (code.length > MAX_SCRIPTLET_LEN) return "";
  return code;
}


// Pure: parse adblock-rust procedural/action filters (JSON strings like
// {"selector":[{"CssSelector":".ad"},{"HasText":"Sponsored"}],
//  "action":{"type":"remove"}}) into the subset Oxide interprets:
// a plain CSS selector plus optional :has-text() / :upward(), and an
// action of hide (default), remove, style, remove-attr or remove-class.
// Anything else (xpath, matches-css, ...) is dropped, never guessed at.
// These rules used to be discarded between the engine and the page, so
// e.g. YouTube premium-popup :has-text() rules never applied.
function parseProcedural(list) {
  var out = [];
  var items = Array.isArray(list) ? list : [];
  for (var i = 0; i < items.length && out.length < 500; i++) {
    var raw = items[i];
    var parsed = null;
    try { parsed = typeof raw === "string" ? JSON.parse(raw) : raw; } catch (e) {}
    if (!parsed || !Array.isArray(parsed.selector)) continue;
    var rule = { selector: null, hasText: null, upward: null, action: null };
    var ok = true;
    for (var j = 0; j < parsed.selector.length; j++) {
      var op = parsed.selector[j];
      if (!op || typeof op !== "object") { ok = false; break; }
      if (typeof op.CssSelector === "string" && !rule.selector) {
        rule.selector = sanitizeSelector(op.CssSelector);
        if (!rule.selector) { ok = false; break; }
      } else if (typeof op.HasText === "string") {
        rule.hasText = op.HasText.slice(0, 512);
      } else if (typeof op.Upward === "string") {
        rule.upward = op.Upward.slice(0, 512);
      } else { ok = false; break; }
    }
    if (!ok || !rule.selector) continue;
    var action = parsed.action;
    if (action && typeof action.type === "string") {
      if (action.type === "remove") rule.action = { type: "remove" };
      else if (action.type === "style" && typeof action.arg === "string") {
        rule.action = { type: "style", arg: sanitizeStyle("x{" + action.arg + "}").slice(2, -1) };
      } else if ((action.type === "remove-attr" || action.type === "remove-class") &&
                 typeof action.arg === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(action.arg)) {
        rule.action = { type: action.type, arg: action.arg };
      } else continue;
    }
    out.push(rule);
  }
  return out;
}

var MAX_HAS_TEXT_CHARS = 4096;  // text tested per element
var MAX_HAS_TEXT_REGEX = 256;   // pattern length accepted
var hasTextRegexCache = new Map();

// Pure: reject regex shapes prone to catastrophic backtracking against
// page text (audit F-3fb7847dc4): a quantified group whose body itself
// contains a quantifier ((a+)+, (.*)*, (x|y+){2,}), or repeated greedy
// wildcards (.*.*). Conservative: a rejected rule simply does not apply.
function regexLooksUnsafe(pattern) {
  if (pattern.length > MAX_HAS_TEXT_REGEX) return true;
  if (/\.\*\.\*|\.\+\.\+/.test(pattern)) return true;
  var groupRe = /\((?:\?[:=!]|\?<[=!])?([^()]*)\(?(?:[^()]*)\)?\s*(?:[+*]|\{\d+,?\d*\})/g;
  var m;
  while ((m = groupRe.exec(pattern)) !== null) {
    if (/[+*]|\{\d+,?\d*\}/.test(m[1])) return true;
  }
  // Simpler direct form: (...quantifier...)quantifier with no nesting.
  if (/\([^()]*[+*][^()]*\)\s*(?:[+*]|\{\d+,?\d*\})/.test(pattern)) return true;
  if (/\([^()]*\|[^()]*\)\s*(?:[+*]|\{\d+,?\d*\})/.test(pattern) &&
      /[+*]/.test(pattern)) return true;
  return false;
}

// Pure: does [text] satisfy a :has-text() argument (plain substring, or
// /regex/flags as lists write it)? Text and pattern are capped, unsafe
// patterns are refused, and compiled regexes are cached (g/y stripped so
// lastIndex cannot leak between elements).
function hasTextMatches(text, arg) {
  if (!arg) return true;
  var capped = String(text || "").slice(0, MAX_HAS_TEXT_CHARS);
  var m = String(arg).match(/^\/(.+)\/([a-z]*)$/);
  if (m) {
    if (regexLooksUnsafe(m[1])) return false;
    var flags = m[2].replace(/[gy]/g, "");
    var key = flags + "\n" + m[1];
    var re = hasTextRegexCache.get(key);
    if (!re) {
      try { re = new RegExp(m[1], flags); } catch (e) { return false; }
      if (hasTextRegexCache.size >= 128) hasTextRegexCache.clear();
      hasTextRegexCache.set(key, re);
    }
    return re.test(capped);
  }
  return capped.indexOf(arg) !== -1;
}

var TOKEN_RE = /^[A-Za-z0-9_-]{1,64}$/;

// Pure: classes/ids from an iterable of element-like objects ({id, className}
// or getAttribute). Only plain identifier tokens are reported: generic rules
// are .class/#id, and anything else is noise we should not send anywhere.
function collectTokens(elements, cap) {
  var classes = [], ids = [], seenC = {}, seenI = {};
  var limit = cap || MAX_SCAN_ELEMENTS;
  var count = 0;
  for (var i = 0; i < (elements || []).length && count < limit; i++) {
    var el = elements[i];
    if (!el) continue;
    count++;
    var id = typeof el.id === "string" ? el.id
      : (el.getAttribute ? el.getAttribute("id") : "");
    if (id && TOKEN_RE.test(id) && !seenI[id] && ids.length < MAX_TOKENS_PER_KIND) {
      seenI[id] = true; ids.push(id);
    }
    var cls = typeof el.className === "string" ? el.className
      : (el.getAttribute ? el.getAttribute("class") : "");
    if (cls) {
      var parts = String(cls).split(/\s+/);
      for (var j = 0; j < parts.length; j++) {
        var t = parts[j];
        if (t && TOKEN_RE.test(t) && !seenC[t] && classes.length < MAX_TOKENS_PER_KIND) {
          seenC[t] = true; classes.push(t);
        }
      }
    }
  }
  return { classes: classes, ids: ids };
}

// Pure: tokens in [found] not already in [sent] (a {token:true} map per kind).
function tokenDelta(found, sent) {
  function delta(list, seen) {
    return (list || []).filter(function (t) { return !seen[t]; });
  }
  return { classes: delta(found.classes, sent.classes), ids: delta(found.ids, sent.ids) };
}

// Controller with injected environment, so tools/shield_cosmetics_check.js
// can drive it with mocks. env:
//   url() -> current href
//   requestCosmetics(url) -> Promise<reply|null>
//   requestHidden(url, classes, ids, exceptions) -> Promise<reply|null>
//   applyCss(kind, cssText)   kind: "specific" | "generic"
//   runScriptlet(code) -> Promise<boolean> (true = ran in page context)
//   scanTokens() -> {classes, ids} for the whole document
//   observe(cb) -> disconnect fn; cb(records) on DOM mutations
//   tokensFromRecords(records) -> {classes, ids}
//   setTimeout/clearTimeout/setInterval/clearInterval (optional overrides)
//   waitMs, throttleMs, pollMs (optional overrides)
function createCosmeticController(env) {
  var setT = env.setTimeout || setTimeout;
  var clearT = env.clearTimeout || clearTimeout;
  var waitMs = env.waitMs || COSMETIC_WAIT_MS;
  var throttleMs = env.throttleMs || MUTATION_THROTTLE_MS;

  var currentUrl = null;
  var exceptions = [];
  var generichide = false;
  var sent = { classes: {}, ids: {} };
  var sentTotal = 0;
  var scriptletRanFor = {};   // url -> true, SPA revisits do not re-run
  var proceduralRules = [];   // parsed procedural/action rules for this URL
  var pendingReport = null;   // throttle timer
  var queuedTokens = { classes: {}, ids: {} };
  var generation = 0;         // bumped per navigation; stale replies dropped
  var disconnect = null;

  function reportTokens(found) {
    if (generichide || !currentUrl) return;
    var delta = tokenDelta(found, sent);
    // Respect the per-URL lifetime cap; classes first (generic rules are
    // overwhelmingly class-based).
    var budget = MAX_TOKENS_TOTAL - sentTotal;
    if (budget <= 0) return;
    delta.classes = delta.classes.slice(0, Math.min(MAX_TOKENS_PER_KIND, budget));
    budget -= delta.classes.length;
    delta.ids = delta.ids.slice(0, Math.min(MAX_TOKENS_PER_KIND, budget));
    if (!delta.classes.length && !delta.ids.length) return;
    delta.classes.forEach(function (t) { sent.classes[t] = true; });
    delta.ids.forEach(function (t) { sent.ids[t] = true; });
    sentTotal += delta.classes.length + delta.ids.length;
    var gen = generation, url = currentUrl, exc = exceptions.slice();
    cosmeticDeadline(
      Promise.resolve().then(function () {
        return env.requestHidden(url, delta.classes, delta.ids, exc);
      }),
      waitMs, null
    ).then(function (reply) {
      if (gen !== generation || !reply) return; // navigated away / fail open
      var css = buildHideCss(reply.selectors || reply.hide, exc);
      if (css) env.applyCss("generic", css);
    });
  }

  function queueTokens(found) {
    if (generichide) return;
    found.classes.forEach(function (t) { queuedTokens.classes[t] = true; });
    found.ids.forEach(function (t) { queuedTokens.ids[t] = true; });
    if (pendingReport !== null) return;
    pendingReport = setT(function () {
      pendingReport = null;
      var batch = {
        classes: Object.keys(queuedTokens.classes),
        ids: Object.keys(queuedTokens.ids)
      };
      queuedTokens = { classes: {}, ids: {} };
      reportTokens(batch);
    }, throttleMs);
  }

  function applyForUrl(url) {
    generation++;
    var gen = generation;
    currentUrl = url;
    exceptions = [];
    generichide = false;
    proceduralRules = [];
    sent = { classes: {}, ids: {} };
    sentTotal = 0;
    queuedTokens = { classes: {}, ids: {} };
    if (pendingReport !== null) { clearT(pendingReport); pendingReport = null; }
    env.applyCss("specific", "");
    env.applyCss("generic", "");

    cosmeticDeadline(
      Promise.resolve().then(function () { return env.requestCosmetics(url); }),
      waitMs, null
    ).then(function (reply) {
      if (gen !== generation) return;      // SPA moved on; reply is stale
      if (!reply) return;                  // fail open: no cosmetics
      exceptions = Array.isArray(reply.exceptions) ? reply.exceptions.slice(0, MAX_SELECTORS) : [];
      generichide = reply.generichide === true;
      var css = buildHideCss(reply.hide || reply.selectors, exceptions);
      var style = sanitizeStyle(reply.style);
      env.applyCss("specific", [css, style].filter(Boolean).join("\n"));
      proceduralRules = parseProcedural(reply.procedural);
      if (proceduralRules.length && env.applyProcedural) {
        try { env.applyProcedural(proceduralRules); } catch (e) {}
      }
      var code = cleanScriptlet(reply.injectedScript);
      if (code && !scriptletRanFor[url]) {
        scriptletRanFor[url] = true;
        Promise.resolve(env.runScriptlet(code)).catch(function () {});
      }
      if (!generichide) reportTokens(env.scanTokens());
    });
  }

  return {
    start: function () {
      applyForUrl(env.url());
      if (env.observe) {
        disconnect = env.observe(function (records) {
          if (proceduralRules.length && env.applyProcedural) {
            try { env.applyProcedural(proceduralRules); } catch (e) {}
          }
          if (generichide) return;
          queueTokens(env.tokensFromRecords(records));
        });
      }
    },
    // SPA navigation: same document, new URL. Full re-apply for the new URL
    // (background caches per URL, so this is cheap); scriptlets run once
    // per URL.
    handleUrlChange: function () {
      var url = env.url();
      if (url && url !== currentUrl) applyForUrl(url);
    },
    stop: function () {
      generation++;
      if (disconnect) disconnect();
      if (pendingReport !== null) clearT(pendingReport);
    },
    // Test/inspection hooks.
    state: function () {
      return {
        url: currentUrl, generichide: generichide,
        exceptions: exceptions.slice(), sentTotal: sentTotal
      };
    }
  };
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = {
    sanitizeSelector: sanitizeSelector,
    cleanSelectors: cleanSelectors,
    buildHideCss: buildHideCss,
    sanitizeStyle: sanitizeStyle,
    cleanScriptlet: cleanScriptlet,
    parseProcedural: parseProcedural,
    hasTextMatches: hasTextMatches,
    collectTokens: collectTokens,
    tokenDelta: tokenDelta,
    cosmeticDeadline: cosmeticDeadline,
    createCosmeticController: createCosmeticController,
    COSMETIC_WAIT_MS: COSMETIC_WAIT_MS,
    MAX_SELECTORS: MAX_SELECTORS,
    MAX_SCRIPTLET_LEN: MAX_SCRIPTLET_LEN,
    MAX_TOKENS_TOTAL: MAX_TOKENS_TOTAL
  };
}

// ---- Browser wiring (content script only; skipped under node) ----
if (typeof browser !== "undefined" && typeof document !== "undefined" &&
    browser.runtime && browser.runtime.sendMessage) {
  (function () {
    if (!/^https?:$/.test(location.protocol)) return;

    var styleEls = { specific: null, generic: null };
    function applyCss(kind, cssText) {
      var el = styleEls[kind];
      if (!cssText) {
        if (el && el.parentNode) el.parentNode.removeChild(el);
        styleEls[kind] = null;
        return;
      }
      if (!el) {
        el = document.createElement("style");
        el.setAttribute("data-oxide-shield", kind);
        styleEls[kind] = el;
      }
      // textContent, never innerHTML: the CSS cannot become markup.
      el.textContent = cssText;
      var root = document.documentElement || document.head || document.body;
      if (root && el.parentNode !== root) root.appendChild(el);
    }

    // Scriptlets must run in the page context (they patch page globals like
    // window.JSON / setTimeout). Tiers, best first:
    //  1. Inline <script> element: page context, synchronous. A marker
    //     attribute set by the wrapper proves it ran; page CSP
    //     (script-src without 'unsafe-inline') can block this tier.
    //  2. wrappedJSObject.eval: Firefox content scripts can evaluate in the
    //     page scope through the Xray waiver. Not subject to the page's CSP
    //     in the same way, but availability varies by GeckoView build, so it
    //     is feature-detected, never assumed.
    //  3. Ask the background for tabs.executeScript: extension-privileged,
    //     CSP-immune, but runs in the isolated content-script world, so
    //     scriptlets that patch page globals have no page effect there.
    //     DOM-only scriptlets still work. Last resort, and the reason
    //     scriptlet coverage is "best effort" under strict page CSP.
    function runScriptlet(code) {
      var marker = "data-oxide-shield-ran";
      try {
        var root = document.documentElement;
        if (root) {
          root.removeAttribute(marker);
          var s = document.createElement("script");
          s.textContent = "(function(){try{\n" + code +
            "\n}catch(e){}})();document.documentElement.setAttribute('" +
            marker + "','1');";
          root.appendChild(s);
          var ran = root.getAttribute(marker) === "1";
          root.removeAttribute(marker);
          if (s.parentNode) s.parentNode.removeChild(s);
          if (ran) return Promise.resolve(true);
        }
      } catch (e) { /* fall through */ }
      try {
        if (window.wrappedJSObject && typeof window.wrappedJSObject.eval === "function") {
          window.wrappedJSObject.eval(code);
          return Promise.resolve(true);
        }
      } catch (e) { /* fall through */ }
      return browser.runtime.sendMessage({
        type: "oxide-scriptlet-fallback", code: code
      }).then(function (r) { return !!(r && r.ran); }, function () { return false; });
    }

    function scanTokens() {
      try {
        return collectTokens(document.querySelectorAll("[class],[id]"));
      } catch (e) {
        return { classes: [], ids: [] };
      }
    }

    function tokensFromRecords(records) {
      var els = [];
      (records || []).forEach(function (rec) {
        if (rec.type === "attributes" && rec.target) els.push(rec.target);
        (rec.addedNodes || []).forEach(function (node) {
          if (!node || node.nodeType !== 1) return;
          els.push(node);
          if (node.querySelectorAll) {
            var sub = node.querySelectorAll("[class],[id]");
            for (var i = 0; i < sub.length && els.length < MAX_SCAN_ELEMENTS; i++) {
              els.push(sub[i]);
            }
          }
        });
      });
      return collectTokens(els);
    }

    var proceduralLastRun = 0;
    var proceduralTimer = null;
    function applyProcedural(rules) {
      // Mutation-driven re-runs are throttled: a busy page (YouTube)
      // mutates constantly, and querySelectorAll per mutation is waste.
      var nowMs = Date.now();
      if (nowMs - proceduralLastRun < 500) {
        if (proceduralTimer === null) {
          proceduralTimer = setTimeout(function () {
            proceduralTimer = null;
            applyProcedural(rules);
          }, 500);
        }
        return;
      }
      proceduralLastRun = nowMs;
      // Total matching budget per run (audit F-3fb7847dc4): a hostile
      // list/page pair must not monopolise the main thread on every
      // mutation batch. Remaining rules retry on the next batch.
      var deadline = nowMs + 50;
      for (var r = 0; r < rules.length; r++) {
        if (Date.now() > deadline) break;
        var rule = rules[r];
        var els;
        try { els = document.querySelectorAll(rule.selector); } catch (e) { continue; }
        for (var i = 0; i < els.length && i < 200; i++) {
          if ((i & 15) === 0 && Date.now() > deadline) break;
          var el = els[i];
          if (rule.hasText && !hasTextMatches(el.textContent, rule.hasText)) continue;
          var target = el;
          if (rule.upward) {
            if (/^\d+$/.test(rule.upward)) {
              var hops = parseInt(rule.upward, 10);
              while (hops-- > 0 && target.parentElement) target = target.parentElement;
            } else {
              var up = null;
              try { up = el.closest(rule.upward); } catch (e) {}
              if (!up) continue;
              target = up;
            }
          }
          try {
            if (!rule.action) target.style.setProperty("display", "none", "important");
            else if (rule.action.type === "remove") target.remove();
            else if (rule.action.type === "style") target.style.cssText += ";" + rule.action.arg;
            else if (rule.action.type === "remove-attr") target.removeAttribute(rule.action.arg);
            else if (rule.action.type === "remove-class") target.classList.remove(rule.action.arg);
          } catch (e) {}
        }
      }
    }

    var controller = createCosmeticController({
      applyProcedural: applyProcedural,
      url: function () { return location.href; },
      requestCosmetics: function (url) {
        return browser.runtime.sendMessage({ type: "oxide-cosmetic", url: url });
      },
      requestHidden: function (url, classes, ids, exceptions) {
        return browser.runtime.sendMessage({
          type: "oxide-hidden-selectors", url: url,
          classes: classes, ids: ids, exceptions: exceptions
        });
      },
      applyCss: applyCss,
      runScriptlet: runScriptlet,
      scanTokens: scanTokens,
      tokensFromRecords: tokensFromRecords,
      observe: function (cb) {
        if (typeof MutationObserver === "undefined") return null;
        var observer = new MutationObserver(cb);
        var target = document.documentElement || document;
        observer.observe(target, {
          childList: true, subtree: true,
          attributes: true, attributeFilter: ["class", "id"]
        });
        return function () { observer.disconnect(); };
      }
    });

    controller.start();
    window.addEventListener("popstate", controller.handleUrlChange);
    window.addEventListener("hashchange", controller.handleUrlChange);
    setInterval(controller.handleUrlChange, URL_POLL_MS);
  })();
}
