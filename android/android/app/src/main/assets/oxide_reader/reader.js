// Oxide Reader extraction logic (mirror). NOTE: the live path is
// background.js extractInPage (tabs.executeScript); this file is not
// wired as a content script in manifest.json. Keep the two in sync.
// Extracts the article text when the app asks, and sends it back
// as plain text blocks. Output is data only: the app shows it as text, never as HTML.
//
// dedupe uses a Set (a block reading "constructor"/"toString" is
// no longer dropped as an inherited Object property), every block is capped
// before it counts toward the total, and title/byline are capped too, so one
// huge <pre> cannot blow past the extraction budget.
// a lightweight "probe" message returns only counts (no article
// text) for the reader-icon check, and extract/article messages echo the
// request id and page URL so the app can discard stale results after
// navigation. Existing {type:"extract"} -> {type:"article", json} shape is kept.
(function () {
  var port = null;
  try {
    port = browser.runtime.connectNative("oxide_reader");
  } catch (e) {
    return;
  }

  var MAX_BLOCK_CHARS = 8000;
  var MAX_TOTAL_CHARS = 60000;
  var MAX_BLOCKS = 400;

  // Overlay / gate containers (paywall, subscribe, sign-in walls).
  // Reader only ever extracts text the page has already loaded into
  // the DOM: overlays are skipped so their "Subscribe to continue"
  // copy never pollutes or truncates the article, and nothing is
  // fetched, unlocked or circumvented beyond the loaded content.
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
  // Short call-to-action copy from a gate that matched no selector.
  var CTA_RE =
    /^(subscribe|sign in|log in|create (a |an |your )?account|already (a subscriber|subscribed|have an account|a paid subscriber)|to continue reading|continue reading (with|by)|keep reading (with|by)|start (your )?(free )?trial|this article is for subscribers|member-only( story)?|members only|read the full (story|article)|join [^ ]+ to read|sign up to (read|continue)|this story is for members|become a member|get unlimited access|you have reached your (free )?article limit|skip to (main )?content|skip to navigation|skip to site index)/i;

  function blockText(el) {
    return (el.textContent || '').replace(/\s+/g, ' ').trim();
  }

  // Navigation/footer lists merge into one huge block (e.g. a header
  // <li> holding every section link, Guardian/NYT/Substack). A block
  // whose text is mostly link text across many links is chrome, not
  // article prose; legitimate article paragraphs/lists are not.
  function isLinkHeavy(el, textLen) {
    var links = el.querySelectorAll ? el.querySelectorAll('a') : [];
    if (links.length < 4 || !textLen) return false;
    var linkChars = 0;
    for (var i = 0; i < links.length; i++) linkChars += blockText(links[i]).length;
    return linkChars > textLen * 0.55;
  }

  function isSkipped(el, root) {
    var node = el;
    while (node && node !== root) {
      if (node.matches && node.matches(JUNK_SELECTOR)) {
        // A misnamed article container can match (e.g. class
        // "subscriber-article"): never skip the element holding most
        // of the root's text.
        if (blockText(node).length <= blockText(root).length * 0.5) {
          return true;
        }
      }
      node = node.parentNode;
    }
    return false;
  }

  function paragraphScore(root) {
    var nodes = root.querySelectorAll('p,li,blockquote,pre');
    var score = 0;
    for (var i = 0; i < nodes.length; i++) {
      if (isSkipped(nodes[i], root)) continue;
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

  // The loaded article, not the first <article> on the page (often a
  // teaser card): score the usual article containers by real
  // paragraph text and take the best, preferring a focused container
  // over <body> when it holds most of the text.
  function articleRoot() {
    var candidates = document.querySelectorAll(
      'article, [itemprop="articleBody"], .article-body, .article__body, ' +
      '.post-content, .entry-content, main, [role="main"]'
    );
    var body = document.body;
    var bodyScore = body ? paragraphScore(body) : 0;
    var best = null;
    var bestScore = 0;
    var art = null;
    var artScore = 0;
    for (var i = 0; i < candidates.length; i++) {
      var score = paragraphScore(candidates[i]);
      if (score > bestScore) {
        best = candidates[i];
        bestScore = score;
      }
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

  function extract() {
    try {
      var root = articleRoot();
      var gated = /\bmember-only story\b/i.test(blockText(root).slice(0, 1000));
      var overlays = document.querySelectorAll(OVERLAY_SELECTOR);
      for (var o = 0; o < overlays.length && !gated; o++) {
        var ot = blockText(overlays[o]);
        if (ot.length > blockText(root).length * 0.5 && overlays[o] !== root) continue;
        if (/subscribe|sign in|create (a |an |your )?account|continue reading/i.test(ot.slice(0, 400))) gated = true;
      }
      var nodes = root.querySelectorAll('h1,h2,h3,h4,h5,h6,p,li,blockquote,pre,figcaption,dt,dd,div');
      var blocks = [];
      var seen = typeof Set !== "undefined" ? new Set() : null;
      var seenFallback = Object.create(null);
      var total = 0;
      for (var i = 0; i < nodes.length && blocks.length < MAX_BLOCKS && total < MAX_TOTAL_CHARS; i++) {
        var el = nodes[i];
        var tag = el.tagName.toLowerCase();
        if ((tag === 'li' || tag === 'p') && el.querySelector('p')) continue;
      if (tag === 'div' && el.querySelector('p,div,h1,h2,h3,li,blockquote')) continue;
    // Leaf divs only: many sites mark paragraphs as <div>, but a
    // container div would duplicate everything inside it.
    if (tag === 'div' && el.querySelector('p,div,h1,h2,h3,li,blockquote')) continue;
        if (isSkipped(el, root)) continue;
        var t = blockText(el);
        if (isLinkHeavy(el, t.length)) continue;
        if (t.length < (tag === 'div' ? 80 : (tag === 'p' || tag === 'li' || tag === 'figcaption' || tag === 'dd' ? 25 : 2))) continue;
        if (t.length < 200 && CTA_RE.test(t)) { gated = true; continue; }
        // Per-block cap first, then the running total cap.
        if (blocks.length >= 3 && tag[0] === 'h' &&
        /^(more from |recommended|most popular|related (stories|articles)|you may also like)/i.test(t)) break;
    if (t.length > MAX_BLOCK_CHARS) t = t.slice(0, MAX_BLOCK_CHARS);
        if (total + t.length > MAX_TOTAL_CHARS) t = t.slice(0, MAX_TOTAL_CHARS - total);
        if (!t) break;
        var duplicate = seen ? seen.has(t) : seenFallback[t] === true;
        if (duplicate) continue;
        if (seen) seen.add(t); else seenFallback[t] = true;
        total += t.length;
        blocks.push({ t: (tag[0] === 'h' ? 'h' : (tag === 'blockquote' ? 'q' : (tag === 'pre' ? 'c' : 'p'))), x: t });
      }
      var ld = jsonLdBlocks();
      if (ld) {
        var ldChars = 0;
        ld.forEach(function (b) { ldChars += b.x.length; });
        if (ldChars > total * 1.3 && ldChars >= 600) blocks = ld;
      }
      var meta = function (sel) { var m = document.querySelector(sel); return m ? (m.getAttribute('content') || '').trim() : ''; };
      var title = (meta('meta[property="og:title"]') || document.title || '').trim().slice(0, 500);
      var byline = (meta('meta[name="author"]') || meta('meta[property="article:author"]') || '').slice(0, 200);
      return { ok: blocks.length > 0, title: title, byline: byline, host: location.host, url: location.href, gated: gated, blocks: blocks, alternates: siteAlternates(), access: accessHints() };
    } catch (e) {
      return { ok: false, title: (document.title || '').slice(0, 500), byline: '', host: location.host, url: location.href, blocks: [] };
    }
  }

  // Counts only — no article text crosses the bridge for an icon decision.
  function probe() {
    try {
      var root = articleRoot();
      var gated = false;
      var overlays = document.querySelectorAll(OVERLAY_SELECTOR);
      for (var o = 0; o < overlays.length && !gated; o++) {
        var ot = blockText(overlays[o]);
        if (ot.length > blockText(root).length * 0.5 && overlays[o] !== root) continue;
        if (/subscribe|sign in|create (a |an |your )?account|continue reading/i.test(ot.slice(0, 400))) gated = true;
      }
      var nodes = root.querySelectorAll('h1,h2,h3,h4,h5,h6,p,li,blockquote,pre,figcaption,dt,dd,div');
      var blocks = 0;
      var chars = 0;
      for (var i = 0; i < nodes.length && blocks < MAX_BLOCKS && chars < MAX_TOTAL_CHARS; i++) {
        var tag = nodes[i].tagName.toLowerCase();
        if (isSkipped(nodes[i], root)) continue;
        var len = blockText(nodes[i]).length;
        if (isLinkHeavy(nodes[i], len)) continue;
        if (len < (tag === 'p' || tag === 'li' ? 25 : 2)) continue;
        blocks++;
        chars += Math.min(len, MAX_BLOCK_CHARS);
      }
      return { ok: blocks > 0, blocks: blocks, chars: chars, url: location.href };
    } catch (e) {
      return { ok: false, blocks: 0, chars: 0, url: location.href };
    }
  }

  port.onMessage.addListener(function (msg) {
    if (!msg) return;
    // echo the request id/nonce (whichever the app sent) so a stale
    // page's answer can be told apart from the current request's. Additive:
    // older app builds that send neither get nulls and keep working.
    var echoId = typeof msg.id === 'string' || typeof msg.id === 'number' ? msg.id : null;
    var echoNonce = typeof msg.nonce === 'string' || typeof msg.nonce === 'number' ? msg.nonce : null;
    if (msg.type === 'extract') {
      port.postMessage({
        type: 'article',
        id: echoId,
        nonce: echoNonce,
        url: location.href,
        json: JSON.stringify(extract())
      });
    } else if (msg.type === 'probe') {
      var result = probe();
      port.postMessage({
        type: 'probe',
        id: echoId,
        nonce: echoNonce,
        ok: result.ok,
        blocks: result.blocks,
        chars: result.chars,
        url: result.url
      });
    }
  });
})();
