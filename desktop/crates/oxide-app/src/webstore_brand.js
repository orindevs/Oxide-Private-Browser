// Oxide branding for Google's Chrome Web Store pages.
//
// Injected by the shell (CEF execute_java_script) only into
// chromewebstore.google.com / chrome.google.com/webstore pages, in
// a normal Oxide tab (Brave parity: the store is just a tab).
// Desktop parity with the Android AMO relabel ("Add to Oxide" /
// "Remove from Oxide").
//
// Why an Oxide button of our own: Brave is a Chromium fork, so the
// store's install API (chrome.webstorePrivate) exists in its tabs.
// In CEF, Alloy-style tabs never get webstorePrivate — only
// Chrome-style windows do — so the store's own button is inert here.
// On detail pages the banner therefore carries a real "Add to
// Oxide" button that hands the extension id to the shell
// (oxide://install-extension/<id>, intercepted before navigation);
// the shell downloads the signed CRX from Google, shows an Oxide
// permission prompt, and installs it into the profile. The store's
// own buttons are still only relabelled, never intercepted.
//  * Editorial content is left alone: a text node is rewritten only
//    when it is inside a button-like element, or when the whole node
//    is exactly one of the install phrases (toasts/status lines). An
//    extension description that mentions "Add to Chrome" in prose
//    stays as the author wrote it.
//  * Honest banner: the store is still Google's; only the install
//    target is Oxide. Dismissal is in-memory only (nothing is stored
//    on Google's origin).
//  * Installed-state detection is best-effort from the page itself:
//    a "Remove from Oxide"/"Added to Oxide" button means installed,
//    "Add to Oxide" means available, anything else is "unknown".
//    Exposed as <html data-oxide-webstore-state="..."> and in the
//    banner. It is a page signal, not proof of persistence.
(function (global) {
  'use strict';
  if (global.__oxideWebStoreBrand) return;
  global.__oxideWebStoreBrand = true;

  var REPLACEMENTS = [
    [/\bAdd to Chrome\b/gi, 'Add to Oxide'],
    [/\bRemove from Chrome\b/gi, 'Remove from Oxide'],
    [/\bAdded to Chrome\b/gi, 'Added to Oxide'],
    [/\bInstall(?:ed)? in Chrome\b/gi, function (m) {
      return /installed/i.test(m) ? 'Installed in Oxide' : 'Install in Oxide';
    }],
  ];
  var EXACT = /^\s*(add to chrome|remove from chrome|added to chrome|installed in chrome)\s*[.!]?\s*$/i;

  function relabelText(text) {
    var out = String(text == null ? '' : text);
    for (var i = 0; i < REPLACEMENTS.length; i++) {
      out = out.replace(REPLACEMENTS[i][0], REPLACEMENTS[i][1]);
    }
    return out;
  }

  // labels: button labels AFTER relabelling.
  function detectState(labels) {
    var installed = false, available = false;
    (labels || []).forEach(function (label) {
      var t = String(label || '').trim().toLowerCase();
      if (t === 'remove from oxide' || t === 'added to oxide' ||
          t === 'installed in oxide') installed = true;
      if (t === 'add to oxide' || t === 'install in oxide') available = true;
    });
    if (installed) return 'installed';
    if (available) return 'available';
    return 'unknown';
  }

  function isButtonLike(el) {
    if (!el || el.nodeType !== 1) return false;
    var tag = (el.tagName || '').toUpperCase();
    if (tag === 'BUTTON' || tag === 'A') return true;
    var role = el.getAttribute && el.getAttribute('role');
    return role === 'button' || role === 'menuitem' || role === 'link';
  }

  function insideButtonLike(node) {
    var el = node && node.parentNode;
    for (var depth = 0; el && depth < 6; depth++, el = el.parentNode) {
      if (isButtonLike(el)) return true;
      // Stop at the shadow-root boundary: host element is button-like
      // for store custom elements wrapping a real <button> anyway.
      if (el.nodeType === 11 && el.host) el = el.host;
    }
    return false;
  }

  // Walk one root (document or shadow root), relabelling in place.
  // Returns button labels found (post-relabel) for state detection,
  // and any nested shadow roots so the caller can observe them.
  function relabelTree(root, labels, shadowRoots) {
    labels = labels || [];
    shadowRoots = shadowRoots || [];
    if (!root) return { labels: labels, shadowRoots: shadowRoots };
    var stack = [root];
    while (stack.length) {
      var node = stack.pop();
      if (!node) continue;
      if (node.nodeType === 3) {
        var value = node.nodeValue || '';
        if (/chrome/i.test(value) &&
            (EXACT.test(value) || insideButtonLike(node))) {
          var next = relabelText(value);
          if (next !== value) node.nodeValue = next;
        }
        continue;
      }
      if (node.nodeType === 1) {
        ['aria-label', 'title'].forEach(function (attr) {
          var v = node.getAttribute && node.getAttribute(attr);
          if (v && /chrome/i.test(v)) {
            var next = relabelText(v);
            if (next !== v) node.setAttribute(attr, next);
          }
        });
        if (isButtonLike(node)) {
          var label = (node.getAttribute && node.getAttribute('aria-label')) ||
            node.textContent || '';
          // Only exact install labels count for state; a long
          // aria-label like "Add to Oxide: uBlock" still counts via
          // its leading phrase.
          var m = /^\s*(add to oxide|remove from oxide|added to oxide|installed in oxide|install in oxide)\b/i
            .exec(relabelText(label));
          if (m) labels.push(m[1]);
        }
        if (node.shadowRoot) {
          shadowRoots.push(node.shadowRoot);
          stack.push(node.shadowRoot);
        }
      }
      var kids = node.childNodes || [];
      for (var i = kids.length - 1; i >= 0; i--) stack.push(kids[i]);
    }
    return { labels: labels, shadowRoots: shadowRoots };
  }

  function detailId(pathname) {
    var seg = String(pathname || '').split('/').filter(Boolean);
    var i = seg.indexOf('detail');
    if (i < 0) return null;
    var ok = function (v) { return /^[a-p]{32}$/.test(v || ''); };
    if (ok(seg[i + 1])) return seg[i + 1];
    if (ok(seg[i + 2])) return seg[i + 2];
    return null;
  }

  var api = {
    detailId: detailId,
    relabelText: relabelText,
    detectState: detectState,
    relabelTree: relabelTree,
    BANNER_TEXT: 'You are browsing Google\u2019s Chrome Web Store in Oxide. ' +
      'Buttons say \u201CAdd to Oxide\u201D because installs go to Oxide, not Chrome; ' +
      'Google still operates this store, its sign-in and reviews.',
  };
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = api;
    return;
  }

  // ---- browser side (page context only) ----
  var loc = global.location || {};
  var onStore = loc.hostname === 'chromewebstore.google.com' ||
    (loc.hostname === 'chrome.google.com' &&
     (loc.pathname || '').indexOf('/webstore') === 0);
  if (!onStore || typeof document === 'undefined') return;

  var dismissed = false;
  var observed = typeof WeakSet !== 'undefined' ? new WeakSet() : null;
  var scheduled = false;

  function ensureBanner(state) {
    if (dismissed || !document.body) return;
    var banner = document.getElementById('oxide-webstore-banner');
    if (!banner) {
      banner = document.createElement('div');
      banner.id = 'oxide-webstore-banner';
      banner.setAttribute('role', 'note');
      banner.style.cssText =
        'position:sticky;top:0;z-index:2147483646;display:flex;gap:12px;' +
        'align-items:center;padding:8px 14px;background:#241a12;color:#f5e6d3;' +
        'border-bottom:1px solid #b45309;font:13px/1.45 system-ui,sans-serif';
      var text = document.createElement('span');
      text.id = 'oxide-webstore-banner-text';
      text.style.flex = '1';
      var close = document.createElement('button');
      close.type = 'button';
      close.textContent = '\u00D7';
      close.setAttribute('aria-label', 'Dismiss Oxide store notice');
      close.style.cssText =
        'background:none;border:0;color:inherit;font-size:18px;' +
        'cursor:pointer;padding:2px 6px;line-height:1';
      close.addEventListener('click', function () {
        dismissed = true;
        if (banner.parentNode) banner.parentNode.removeChild(banner);
      });
      var add = document.createElement('button');
      add.id = 'oxide-webstore-add';
      add.type = 'button';
      add.textContent = 'Add to Oxide';
      add.style.cssText =
        'background:#d97706;border:0;border-radius:999px;color:#fff7ed;' +
        'font:600 13px system-ui,sans-serif;padding:7px 16px;cursor:pointer;' +
        'white-space:nowrap';
      add.addEventListener('click', function () {
        var id = detailId(global.location.pathname);
        if (id) global.location.href = 'oxide://install-extension/' + id;
      });
      banner.appendChild(text);
      banner.appendChild(add);
      banner.appendChild(close);
      document.body.insertBefore(banner, document.body.firstChild);
    }
    var label = document.getElementById('oxide-webstore-banner-text');
    var suffix = state === 'installed'
      ? ' This extension is already installed in Oxide.'
      : state === 'available'
        ? ' Use \u201CAdd to Oxide\u201D to install it here.'
        : '';
    var wanted = api.BANNER_TEXT + suffix;
    if (label && label.textContent !== wanted) label.textContent = wanted;
    var addBtn = document.getElementById('oxide-webstore-add');
    if (addBtn) {
      // Only detail pages have something to install.
      addBtn.style.display = detailId(global.location.pathname) ? '' : 'none';
    }
  }

  function scan() {
    scheduled = false;
    var result = relabelTree(document, [], []);
    var state = detectState(result.labels);
    if (document.documentElement &&
        document.documentElement.dataset.oxideWebstoreState !== state) {
      document.documentElement.dataset.oxideWebstoreState = state;
    }
    ensureBanner(state);
    if (typeof MutationObserver !== 'undefined') {
      result.shadowRoots.forEach(observe);
    }
  }
  function schedule() {
    if (scheduled) return;
    scheduled = true;
    setTimeout(scan, 50);
  }
  function observe(root) {
    if (!root || (observed && observed.has(root))) return;
    if (observed) observed.add(root);
    try {
      new MutationObserver(schedule).observe(root, {
        childList: true, subtree: true, characterData: true,
        attributes: true, attributeFilter: ['aria-label', 'title'],
      });
    } catch (e) { /* interval fallback below still runs */ }
  }

  function start() {
    observe(document.documentElement || document);
    scan();
    // SPA route changes / wholesale DOM swaps can outrun observers
    // on replaced roots; a light periodic rescan keeps labels honest.
    setInterval(scan, 2000);
  }
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', start);
  } else {
    start();
  }
})(typeof window !== 'undefined' ? window : globalThis);
