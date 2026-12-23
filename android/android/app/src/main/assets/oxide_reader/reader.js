// Oxide Reader (content script). Extracts the article text when the app asks, and sends it back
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

  function articleRoot() {
    return document.querySelector('article') || document.querySelector('[role="main"]') ||
           document.querySelector('main') || document.body;
  }

  function extract() {
    try {
      var root = articleRoot();
      var clone = root.cloneNode(true);
      var junk = clone.querySelectorAll('script,style,nav,header,footer,aside,form,iframe,noscript,svg,button,input,select,textarea,[aria-hidden="true"]');
      for (var j = 0; j < junk.length; j++) junk[j].parentNode && junk[j].parentNode.removeChild(junk[j]);
      var nodes = clone.querySelectorAll('h1,h2,h3,p,li,blockquote,pre');
      var blocks = [];
      var seen = typeof Set !== "undefined" ? new Set() : null;
      var seenFallback = Object.create(null);
      var total = 0;
      for (var i = 0; i < nodes.length && blocks.length < MAX_BLOCKS && total < MAX_TOTAL_CHARS; i++) {
        var el = nodes[i];
        var tag = el.tagName.toLowerCase();
        if ((tag === 'li' || tag === 'p') && el.querySelector('p')) continue;
        var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
        if (t.length < (tag === 'p' || tag === 'li' ? 25 : 2)) continue;
        // Per-block cap first, then the running total cap.
        if (t.length > MAX_BLOCK_CHARS) t = t.slice(0, MAX_BLOCK_CHARS);
        if (total + t.length > MAX_TOTAL_CHARS) t = t.slice(0, MAX_TOTAL_CHARS - total);
        if (!t) break;
        var duplicate = seen ? seen.has(t) : seenFallback[t] === true;
        if (duplicate) continue;
        if (seen) seen.add(t); else seenFallback[t] = true;
        total += t.length;
        blocks.push({ t: (tag[0] === 'h' ? 'h' : (tag === 'blockquote' ? 'q' : (tag === 'pre' ? 'c' : 'p'))), x: t });
      }
      var meta = function (sel) { var m = document.querySelector(sel); return m ? (m.getAttribute('content') || '').trim() : ''; };
      var title = (meta('meta[property="og:title"]') || document.title || '').trim().slice(0, 500);
      var byline = (meta('meta[name="author"]') || meta('meta[property="article:author"]') || '').slice(0, 200);
      return { ok: blocks.length > 0, title: title, byline: byline, host: location.host, url: location.href, blocks: blocks };
    } catch (e) {
      return { ok: false, title: (document.title || '').slice(0, 500), byline: '', host: location.host, url: location.href, blocks: [] };
    }
  }

  // Counts only — no article text crosses the bridge for an icon decision.
  function probe() {
    try {
      var root = articleRoot();
      var nodes = root.querySelectorAll('h1,h2,h3,p,li,blockquote,pre');
      var blocks = 0;
      var chars = 0;
      for (var i = 0; i < nodes.length && blocks < MAX_BLOCKS && chars < MAX_TOTAL_CHARS; i++) {
        var tag = nodes[i].tagName.toLowerCase();
        var len = (nodes[i].textContent || '').trim().length;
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
