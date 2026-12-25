// Oxide Reader background: extraction runs via tabs.executeScript when the
// app asks over the native port. GeckoView has no browser windows, so
// tabs.query must not filter on currentWindow (that returns no tabs);
// query all and prefer the active one.
var port = null;
var reconnectDelayMs = 1000;
function connect() {
  try { port = browser.runtime.connectNative("oxide_reader"); } catch (e) { return; }
  try { port.postMessage({ type: "hello" }); } catch (e) {}
  port.onMessage.addListener(function (msg) {
    reconnectDelayMs = 1000;
    if (!msg || (msg.type !== "extract" && msg.type !== "probe")) return;
    var code = "(" + extractInPage.toString() + ")()";
    var chosen = null;
    pickTab(msg).then(function (tab) {
      chosen = tab;
      return browser.tabs.executeScript(tab.id, { code: code });
    }).then(function (results) {
      var article = results && results[0];
      // The tab may have navigated between the query and extraction; never
      // return a different origin's article for this request.
      if (article && article.url && chosen && chosen.url &&
          originOf(article.url) !== originOf(chosen.url)) {
        throw new Error("tab_mismatch");
      }
      if (msg.type === "probe") {
        var blocks = article && article.blocks ? article.blocks.length : 0;
        var chars = 0;
        if (article && article.blocks) article.blocks.forEach(function (b) { chars += (b.x || "").length; });
        port.postMessage({ type: "probe", id: msg.id, ok: blocks >= 3 && chars >= 600, blocks: blocks, chars: chars, url: article ? article.url : "" });
      } else {
        port.postMessage({ type: "article", id: msg.id, json: article ? JSON.stringify(article) : "" });
      }
    }).catch(function (err) {
      var reason = String(err && err.message ? err.message : err).slice(0, 200);
      if (msg.type === "probe") port.postMessage({ type: "probe", id: msg.id, ok: false, blocks: 0, chars: 0, url: "", error: reason });
      else port.postMessage({ type: "article", id: msg.id, json: "", error: reason });
    });
  });
  port.onDisconnect.addListener(function () { port = null; var d = reconnectDelayMs; reconnectDelayMs = Math.min(reconnectDelayMs * 2, 30000); setTimeout(connect, d); });
}
function extractInPage() {
  // Loaded content only: extract the article text the page has already
  // loaded into the DOM, skipping paywall/subscribe/sign-in overlay
  // subtrees and their call-to-action copy. Nothing is fetched,
  // unlocked or circumvented beyond the loaded content; if the site
  // never loaded the rest, only the loaded part comes back and
  // `gated` tells the app a gate was present so it can say so.
  // Self-contained (serialised via toString into the page): keep in
  // sync with reader.js, which carries the same logic.
  var MAX_BLOCK_CHARS = 8000, MAX_TOTAL_CHARS = 60000, MAX_BLOCKS = 400;
  var OVERLAY_SELECTOR =
    '.tp-modal, .tp-backdrop, #didomi-host, [aria-modal="true"], ' +
    '[id*="paywall" i], [class*="paywall" i], ' +
    '[id*="regwall" i], [class*="regwall" i], ' +
    '[id*="subscribe" i], [class*="subscribe" i], ' +
    '[id*="subscription" i], [class*="subscription" i], ' +
    '.meter, [class*="-meter" i], [class*="meter-" i], [id*="-meter" i]';
  var JUNK_SELECTOR =
    'script,style,nav,header,footer,aside,form,iframe,noscript,svg,' +
    'button,input,select,textarea,[aria-hidden="true"],' + OVERLAY_SELECTOR;
  var CTA_RE =
    /^(subscribe|sign in|log in|create (a |an |your )?account|already (a subscriber|subscribed|have an account|a paid subscriber)|to continue reading|continue reading (with|by)|keep reading (with|by)|start (your )?(free )?trial|this article is for subscribers|member-only( story)?|members only|read the full (story|article)|join [^ ]+ to read|sign up to (read|continue)|this story is for members|become a member|get unlimited access|you have reached your (free )?article limit|skip to (main )?content|skip to navigation|skip to site index)/i;
  function blockText(el) { return (el.textContent || '').replace(/\s+/g, ' ').trim(); }
  // Navigation/footer lists merge into one huge block (header <li>
  // holding every section link: Guardian/NYT/Substack). Mostly-link
  // text across many links is chrome, not article prose.
  function isLinkHeavy(el, textLen) {
    var links = el.querySelectorAll ? el.querySelectorAll('a') : [];
    if (links.length < 4 || !textLen) return false;
    var linkChars = 0;
    for (var i = 0; i < links.length; i++) linkChars += blockText(links[i]).length;
    return linkChars > textLen * 0.55;
  }
  function isSkipped(el, root, rootLen) {
    var node = el;
    while (node && node !== root) {
      if (node.matches && node.matches(JUNK_SELECTOR)) {
        // A misnamed article container can match (e.g. class
        // "subscriber-article"): never skip the element holding most
        // of the root's text.
        if (blockText(node).length <= rootLen * 0.5) return true;
      }
      node = node.parentNode;
    }
    return false;
  }
  function paragraphScore(root) {
    var nodes = root.querySelectorAll('p,li,blockquote,pre');
    var rootLen = blockText(root).length;
    var score = 0;
    for (var i = 0; i < nodes.length; i++) {
      if (isSkipped(nodes[i], root, rootLen)) continue;
      var len = blockText(nodes[i]).length;
      if (isLinkHeavy(nodes[i], len)) continue;
      if (len >= 25) score += Math.min(len, MAX_BLOCK_CHARS);
    }
    return score;
  }

  // Site-declared alternates + access routes, read from the loaded
  // page only: AMP/print/feed <link> tags the site itself publishes,
  // library/institution sign-in links it offers, and gift/friend
  // link parameters already in this URL. Nothing is guessed (no
  // /amp or ?output=1 URL inventing) and nothing is fetched here.
  function siteAlternates() {
    var out = [], seen = {};
    function add(kind, href) {
      if (!href || seen[kind]) return;
      try {
        var u = new URL(href, location.href);
        if (u.protocol !== 'https:' && u.protocol !== 'http:') return;
        // Same site only: an off-site AMP cache would send the
        // article URL to a third party.
        var h = location.hostname, uh = u.hostname;
        if (uh !== h && !uh.endsWith('.' + h) && !h.endsWith('.' + uh)) return;
        seen[kind] = true;
        out.push({ k: kind, u: u.href.slice(0, 2000) });
      } catch (e) {}
    }
    var links = document.querySelectorAll('link[rel="amphtml"],link[rel="alternate"]');
    for (var i = 0; i < links.length; i++) {
      var rel = (links[i].getAttribute('rel') || '').toLowerCase();
      var type = (links[i].getAttribute('type') || '').toLowerCase();
      var media = (links[i].getAttribute('media') || '').toLowerCase();
      var href = links[i].getAttribute('href') || '';
      if (rel.indexOf('amphtml') >= 0) add('amp', href);
      else if (media.indexOf('print') >= 0) add('print', href);
      else if (type.indexOf('rss') >= 0 || type.indexOf('atom') >= 0) add('feed', href);
    }
    return out;
  }
  function accessHints() {
    var out = [];
    var q = '';
    try { q = location.search || ''; } catch (e) {}
    if (/[?&](sk|gift|friend|unlocked|share_token|gift_token)=/i.test(q)) {
      out.push({ k: 'gift', u: '' });
    }
    var anchors = document.querySelectorAll('a[href]');
    for (var i = 0; i < anchors.length && out.length < 3; i++) {
      var href = anchors[i].getAttribute('href') || '';
      var text = blockText(anchors[i]);
      if (/library|institution|openathens|shibboleth/i.test(text + ' ' + href) &&
          /sign in|log in|access|library|institution/i.test(text)) {
        try {
          var u = new URL(href, location.href);
          if (u.protocol === 'https:' || u.protocol === 'http:') {
            out.push({ k: 'library', u: u.href.slice(0, 2000) });
            break;
          }
        } catch (e) {}
      }
    }
    return out;
  }
  // JSON-LD articleBody the site itself embedded in the loaded page
  // (SEO structured data). Loaded content only, like the DOM text.
  function jsonLdBlocks() {
    var scripts = document.querySelectorAll('script[type="application/ld+json"]');
    var best = '';
    function walk(v) {
      if (!v || typeof v !== 'object') return;
      if (typeof v.articleBody === 'string' && v.articleBody.length > best.length) {
        best = v.articleBody;
      }
      for (var k in v) walk(v[k]);
    }
    for (var i = 0; i < scripts.length; i++) {
      try { walk(JSON.parse(scripts[i].textContent || '')); } catch (e) {}
    }
    if (best.length < 600) return null;
    var text = best.replace(/<[^>]+>/g, '\n').replace(/&nbsp;/gi, ' ')
      .replace(/&amp;/gi, '&').replace(/&lt;/gi, '<').replace(/&gt;/gi, '>')
      .replace(/&quot;/gi, '"').replace(/&#39;|&apos;/gi, "'");
    var parts = text.split(/\n{1,}/), out = [], seenT = {};
    for (var j = 0; j < parts.length && out.length < MAX_BLOCKS; j++) {
      var t = parts[j].replace(/\s+/g, ' ').trim();
      if (t.length < 25 || seenT[t]) continue;
      if (t.length < 200 && CTA_RE.test(t)) continue;
      seenT[t] = true;
      out.push({ t: 'p', x: t.slice(0, MAX_BLOCK_CHARS) });
    }
    return out.length >= 3 ? out : null;
  }

  // Best-scoring article container, not the first <article> (often a
  // teaser card); prefer a focused container over <body> when it
  // holds most of the text.
  function articleRoot() {
    var candidates = document.querySelectorAll(
      'article, [itemprop="articleBody"], .article-body, .article__body, ' +
      '.post-content, .entry-content, main, [role="main"]');
    var body = document.body;
    var bodyScore = body ? paragraphScore(body) : 0;
    var best = null, bestScore = 0, art = null, artScore = 0;
    for (var i = 0; i < candidates.length; i++) {
      var score = paragraphScore(candidates[i]);
      if (score > bestScore) { best = candidates[i]; bestScore = score; }
      var isArt = candidates[i].tagName === 'ARTICLE' ||
        candidates[i].getAttribute('itemprop') === 'articleBody';
      if (isArt && score > artScore) { art = candidates[i]; artScore = score; }
    }
    // A real article element (has the h1, real paragraph text) wins
    // over <main>/<body> even when a recommended-stories rail below
    // it outweighs a gated preview (Medium member-only, 25 Dec 2026).
    if (art && artScore >= 500 && artScore >= bodyScore * 0.25 &&
        art.querySelector('h1')) return art;
    if (best && bestScore >= bodyScore * 0.6) return best;
    return body || best || document.documentElement;
  }
  var root = articleRoot();
  if (!root) return null;
  var rootLen = blockText(root).length;
  // A gate counts only when it is not the article container itself
  // (same >50% guard as isSkipped) and carries gate copy or is a
  // modal/paywall element.
  var gated = /\bmember-only story\b/i.test(blockText(root).slice(0, 1000));
  var overlays = document.querySelectorAll(OVERLAY_SELECTOR);
  for (var o = 0; o < overlays.length && !gated; o++) {
    var ot = blockText(overlays[o]);
    if (ot.length > rootLen * 0.5 && overlays[o] !== root) continue;
    if (CTA_RE.test(ot) || /subscribe|sign in|create (a |an |your )?account|continue reading/i.test(ot.slice(0, 400))) gated = true;
  }
  var nodes = root.querySelectorAll('h1,h2,h3,h4,h5,h6,p,li,blockquote,pre,figcaption,dt,dd,div');
  var blocks = [], seen = typeof Set !== 'undefined' ? new Set() : null;
  var seenFallback = Object.create(null);
  var total = 0;
  for (var i = 0; i < nodes.length && blocks.length < MAX_BLOCKS && total < MAX_TOTAL_CHARS; i++) {
    var el = nodes[i], tag = el.tagName.toLowerCase();
    if ((tag === 'li' || tag === 'p') && el.querySelector('p')) continue;
    // Leaf divs only: many sites mark paragraphs as <div>, but a
    // container div would duplicate everything inside it.
    if (tag === 'div' && el.querySelector('p,div,h1,h2,h3,li,blockquote')) continue;
    if (isSkipped(el, root, rootLen)) continue;
    var t = blockText(el);
    if (isLinkHeavy(el, t.length)) continue;
    if (t.length < (tag === 'div' ? 80 : (tag === 'p' || tag === 'li' || tag === 'figcaption' || tag === 'dd' ? 25 : 2))) continue;
    if (t.length < 200 && CTA_RE.test(t)) { gated = true; continue; }
    if (blocks.length >= 3 && tag[0] === 'h' &&
        /^(more from |recommended|most popular|related (stories|articles)|you may also like)/i.test(t)) break;
    if (t.length > MAX_BLOCK_CHARS) t = t.slice(0, MAX_BLOCK_CHARS);
    if (total + t.length > MAX_TOTAL_CHARS) t = t.slice(0, MAX_TOTAL_CHARS - total);
    if (!t) break;
    var duplicate = seen ? seen.has(t) : seenFallback[t] === true;
    if (duplicate) continue;
    if (seen) seen.add(t); else seenFallback[t] = true;
    total += t.length;
    blocks.push({ t: tag[0] === 'h' ? 'h' : (tag === 'blockquote' ? 'q' : (tag === 'pre' ? 'c' : 'p')), x: t });
  }
  var ld = jsonLdBlocks();
  if (ld) {
    var ldChars = 0;
    ld.forEach(function (b) { ldChars += b.x.length; });
    // Prefer the site's own structured copy only when it plainly
    // holds more of the article than the visible DOM extraction.
    if (ldChars > total * 1.3 && ldChars >= 600) blocks = ld;
  }
  if (!blocks.length) return null;
  var meta = function (sel) { var m = document.querySelector(sel); return m ? (m.getAttribute('content') || '').trim() : ''; };
  var title = (meta('meta[property="og:title"]') || document.title || '').trim().slice(0, 500);
  var byline = (meta('meta[name="author"]') || meta('meta[property="article:author"]') || '').slice(0, 200);
  return { ok: true, title: title, byline: byline, host: location.hostname, url: location.href, gated: gated, blocks: blocks, alternates: siteAlternates(), access: accessHints() };
}

// Tab binding (audit F-47f1fc559e). Native sends {expectedUrl,
// expectedTabKind, privateMode} for the requesting (active) tab and
// re-verifies the reply URL. An unbound request may only run
// in the *active, non-incognito* tab -- never the last-tab fallback, and
// never an incognito tab, because an unbound request cannot be told apart
// from a standard-tab request that raced a tab switch. A bound extract may
// run in its named incognito tab (manual Reader in private/Tor, user tap);
// a probe is refused in incognito tabs unconditionally.
function originOf(u) {
  try { return new URL(u).origin; } catch (e) { return ""; }
}
function stripHash(u) { return String(u || "").split("#")[0]; }
function pickTab(msg) {
  var wantId = typeof msg.tabId === "number" ? msg.tabId : null;
  // Native (ReaderExtension.kt) binds requests with expectedUrl +
  // privateMode; url/pageUrl accepted for older senders.
  var wantUrl = typeof msg.expectedUrl === "string" && msg.expectedUrl ? msg.expectedUrl
    : (typeof msg.url === "string" && msg.url ? msg.url
    : (typeof msg.pageUrl === "string" && msg.pageUrl ? msg.pageUrl : ""));
  var wantOrigin = typeof msg.origin === "string" && msg.origin ? msg.origin : "";
  var wantIncognito = typeof msg.incognito === "boolean" ? msg.incognito
    : (typeof msg.privateMode === "boolean" ? msg.privateMode
    : (typeof msg.private === "boolean" ? msg.private : null));
  if (msg.type === "probe" && wantIncognito === true) {
    return Promise.reject(new Error("incognito_refused"));
  }
  return browser.tabs.query({}).then(function (tabs) {
    if (!tabs || !tabs.length) throw new Error("no tabs");
    var tab = null;
    for (var i = 0; i < tabs.length; i++) {
      if (wantId !== null ? tabs[i].id === wantId : tabs[i].active) {
        tab = tabs[i]; break;
      }
    }
    if (!tab) throw new Error(wantId !== null ? "tab_gone" : "no_active_tab");
    if (wantIncognito !== null && !!tab.incognito !== wantIncognito) {
      throw new Error("tab_mismatch");
    }
    if (wantUrl && stripHash(tab.url) !== stripHash(wantUrl)) {
      throw new Error("tab_mismatch");
    }
    if (wantOrigin && originOf(tab.url) !== wantOrigin) {
      throw new Error("tab_mismatch");
    }
    // Manual extract in private/Tor is a user tap and must work, but
    // only when bound: native named this exact URL and said the tab
    // is private, and both matched above. An unbound request still
    // never runs in an incognito tab; probes never do.
    var bound = wantId !== null || (wantUrl && wantIncognito === true);
    if (tab.incognito && (msg.type === "probe" || !bound)) {
      throw new Error("incognito_refused");
    }
    return tab;
  });
}
connect();
