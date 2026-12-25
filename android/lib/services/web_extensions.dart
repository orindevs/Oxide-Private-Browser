import 'dart:convert';

import 'page_guard.dart';

/// Built-in page tweaks. Each is a fixed script written here, never from
/// a file or a web link. Pure Dart, so the tests check the output without a device.

/// Settings text scale becomes a text zoom percentage.
int textZoomPercentFor(double scale) => (scale * 100).round().clamp(80, 200);

String _css(String id, String css) {
  return "(function(){var s=document.createElement('style');s.id=${jsonEncode(id)};"
      "s.textContent=${jsonEncode(css)};(document.head||document.documentElement).appendChild(s);})();";
}

/// Rewrites `user-scalable=no` and `maximum-scale=1` in the viewport tag. Watches for tags added later.
final String _forceZoomJs =
    r'''
(function () {
  if (window[__GUARD__]) return;
  window[__GUARD__] = true;
  function fix() {
    var metas = document.querySelectorAll('meta[name="viewport"]');
    for (var i = 0; i < metas.length; i++) {
      var c = metas[i].getAttribute('content') || '';
      var n = c.replace(/user-scalable\s*=\s*no/gi, 'user-scalable=yes')
               .replace(/maximum-scale\s*=\s*1(\.0*)?(?![\d.])/gi, 'maximum-scale=5');
      if (n !== c) metas[i].setAttribute('content', n);
    }
  }
  fix();
  new MutationObserver(fix).observe(document, { childList: true, subtree: true });
})();
'''
        .replaceAll('__GUARD__', pageGuardJs('zf'));

/// Reduce Motion. GeckoView 162 has no public pref API, so the page is told in two ways:
/// `matchMedia` answers `prefers-reduced-motion: reduce` for scripts, and a stylesheet ends animations and
/// transitions for CSS. A CSS media query cannot be answered from script, so the stylesheet is the
/// fallback for those.
final String _reduceMotionJs =
    r'''
(function () {
  if (window[__GUARD__]) return;
  window[__GUARD__] = true;
  var mm = window.matchMedia;
  if (typeof mm === 'function') {
    window.matchMedia = function (q) {
      var s = String(q);
      if (/prefers-reduced-motion/i.test(s)) {
        var reduce = /prefers-reduced-motion\s*:\s*reduce/i.test(s);
        return { matches: reduce, media: s, onchange: null,
          addListener: function () {}, removeListener: function () {},
          addEventListener: function () {}, removeEventListener: function () {}, dispatchEvent: function () { return false; } };
      }
      return mm.call(window, q);
    };
  }
})();
'''
        .replaceAll('__GUARD__', pageGuardJs('rm'));

/// Always Show Page Scrollbars. Asks for classic scrollbars on web content. On Android the
/// platform may still use overlay scrollbars, so this is best-effort.
const String _pageScrollbarsCss =
    'html,body{scrollbar-width:auto !important;scrollbar-color:#8a8f98 transparent !important}';

/// Scripts that apply to every tab, including private and onion tabs: zoom, focus rings, motion and
/// scrollbars.
String accessibilityScript({
  required bool forceZoom,
  required bool highContrast,
  bool reduceMotion = false,
  bool pageScrollbars = false,
}) {
  final parts = <String>[
    if (forceZoom) _forceZoomJs,
    if (highContrast)
      _css(
        'oxide-focus',
        ':focus-visible{outline:3px solid #FFD400 !important;outline-offset:2px !important}',
      ),
    if (reduceMotion) _reduceMotionJs,
    if (reduceMotion)
      _css(
        'oxide-reduce-motion',
        '*,*::before,*::after{animation-duration:0.001ms !important;animation-iteration-count:1 !important;'
            'transition-duration:0.001ms !important;scroll-behavior:auto !important}',
      ),
    if (pageScrollbars) _css('oxide-scrollbars', _pageScrollbarsCss),
  ];
  return parts.join('\n');
}

/// Common cookie-banner containers. The banners are hidden; no buttons are clicked.
const String _cookieSelectors =
    '#onetrust-banner-sdk, #CybotCookiebotDialog, #cookie-notice, .cc-window, .cookie-consent, '
    '[id*="cookie-banner" i], [class*="cookie-banner" i], [id*="cookieconsent" i], [class*="cookie-notice" i]';

/// Common paywall overlays. A heuristic: it hides the overlay element and restores scrolling.
/// Loaded content only: hiding an overlay never fetches or unlocks text the
/// site did not load. Deliberately no broad [class*="subscribe"] rule here:
/// CSS cannot tell a subscribe box from a misnamed article container
/// (e.g. "subscriber-article"), so that filtering lives in Reader
/// extraction, which can. Normal tabs only (tweaks extension is
/// incognito:not_allowed); Reader Mode is the private/Tor route.
const String _paywallSelectors =
    '.tp-modal, .tp-backdrop, #didomi-host, [id*="paywall" i], [class*="paywall" i], '
    '[id*="regwall" i], [class*="regwall" i]';

/// Account-prompt hiding, live version: gates often inject seconds
/// after load, so a static stylesheet misses them. This watches for
/// gate overlays (paywall/regwall classes, or a modal dialog whose
/// copy is a subscribe/sign-in call to action), hides them, restores
/// page scrolling, and removes blur/clip the gate put on the loaded
/// article. Loaded content only: it never fetches, unlocks or
/// rewrites text the site did not load, and it never clicks anything.
final String _paywallHideJs =
    r'''
(function () {
  if (window[__GUARD__]) return;
  window[__GUARD__] = true;
  var SEL = '.tp-modal,.tp-backdrop,#didomi-host,[id*="paywall" i],[class*="paywall" i],[id*="regwall" i],[class*="regwall" i]';
  var CTA = /create (a |an |your )?account to (read|continue)|subscribe to (continue|read)|sign in to continue reading|member-only story|read the full (story|article)|you have reached your (free )?article limit/i;
  function hide(el) {
    if (el && el.style) el.style.setProperty('display', 'none', 'important');
  }
  function sweep() {
    var nodes = document.querySelectorAll(SEL);
    for (var i = 0; i < nodes.length; i++) hide(nodes[i]);
    var dialogs = document.querySelectorAll('[aria-modal="true"],[role="dialog"]');
    for (var j = 0; j < dialogs.length; j++) {
      var t = (dialogs[j].textContent || '').replace(/\s+/g, ' ');
      if (t.length < 600 && CTA.test(t)) hide(dialogs[j]);
    }
    var root = document.documentElement, body = document.body;
    [root, body].forEach(function (el) {
      if (!el || !el.style) return;
      if (el.style.overflow === 'hidden') el.style.setProperty('overflow', 'auto', 'important');
      if (el.style.position === 'fixed') el.style.setProperty('position', 'static', 'important');
    });
    var blurred = document.querySelectorAll('article,main,[itemprop="articleBody"]');
    for (var k = 0; k < blurred.length; k++) {
      var st = blurred[k].style;
      if (st && /blur/.test(st.filter || '')) st.setProperty('filter', 'none', 'important');
      if (st && st.maxHeight && st.maxHeight !== 'none' && /hidden/.test(st.overflow || '')) {
        st.setProperty('max-height', 'none', 'important');
        st.setProperty('overflow', 'visible', 'important');
      }
    }
  }
  sweep();
  var timer = null;
  new MutationObserver(function () {
    if (timer) return;
    timer = setTimeout(function () { timer = null; sweep(); }, 300);
  }).observe(document.documentElement, { childList: true, subtree: true });
})();
'''
        .replaceAll('__GUARD__', pageGuardJs('pw'));

/// SponsorBlock: YouTube watch pages only. Uses the public hash-prefix API, so the full video ID
/// is not sent. Skipped segments are jumped over once each.
final String _sponsorBlockJs =
    r'''
(function () {
  if (window[__GUARD__]) return;
  window[__GUARD__] = true;
  // Anchored host test: youtube.com and youtube-nocookie.com (and their
  // subdomains) only. A substring test also ran on notyoutube.com and
  // youtube.com.evil.example, leaking a hash prefix + timing to SponsorBlock
  // from sites that are not YouTube at all.
  if (!/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) return;
  var current = null, segments = [], segmentsFor = null, lastSkipped = -1;
  var CATS = ['sponsor', 'selfpromo', 'interaction', 'intro', 'outro'];
  function hex(buf) {
    return Array.prototype.map.call(new Uint8Array(buf), function (b) {
      return ('0' + b.toString(16)).slice(-2);
    }).join('');
  }
  function load(id) {
    if (!window.crypto || !crypto.subtle) return;
    crypto.subtle.digest('SHA-256', new TextEncoder().encode(id)).then(function (d) {
      // The viewer may have moved to another video while this was in flight;
      // a stale result must never be installed over the new video.
      if (id !== current) return null;
      var url = 'https://sponsor.ajay.app/api/skipSegments/' + hex(d).slice(0, 4) +
        '?categories=' + encodeURIComponent(JSON.stringify(CATS));
      return fetch(url, { credentials: 'omit', referrerPolicy: 'no-referrer' });
    }).then(function (r) { return r && r.ok ? r.json() : []; }).then(function (list) {
      if (id !== current) return;
      var found = [];
      (list || []).forEach(function (item) {
        if (item && item.videoID === id && Array.isArray(item.segments)) {
          item.segments.forEach(function (s) {
            var seg = s && s.segment;
            if (Array.isArray(seg) && isFinite(seg[0]) && isFinite(seg[1]) && seg[1] > seg[0]) found.push(seg);
          });
        }
      });
      segments = found;
      segmentsFor = id;
      lastSkipped = -1;
    }).catch(function () {});
  }
  function tick() {
    var onWatch = location.pathname === '/watch' || location.pathname.indexOf('/watch/') === 0;
    var id = onWatch ? new URL(location.href).searchParams.get('v') : null;
    if (id !== current) { current = id; segments = []; segmentsFor = null; lastSkipped = -1; if (id) load(id); }
    var v = document.querySelector('video');
    if (!v || segmentsFor !== current || !segments.length) return;
    var t = v.currentTime;
    for (var i = 0; i < segments.length; i++) {
      var s = segments[i][0], e = segments[i][1];
      if (t >= s && t < e - 0.2 && lastSkipped !== i) { v.currentTime = e; lastSkipped = i; break; }
    }
  }
  setInterval(tick, 500);
})();
'''
        .replaceAll('__GUARD__', pageGuardJs('sb'));

/// The four built-in tweaks. Empty string when all are off. Only standard tabs get these.
String builtInExtensionsScript({
  required bool darkMode,
  required bool sponsorBlock,
  required bool cookieDismiss,
  required bool paywallBypass,
}) {
  final parts = <String>[
    if (darkMode)
      _css(
        'oxide-dark',
        'html{filter:invert(1) hue-rotate(180deg) !important;background:#fff !important}'
            'img,picture,video,canvas,iframe{filter:invert(1) hue-rotate(180deg) !important}',
      ),
    if (cookieDismiss)
      _css(
        'oxide-cookie',
        '$_cookieSelectors{display:none !important}'
            'html,body{overflow:auto !important}',
      ),
    if (paywallBypass)
      _css(
        'oxide-paywall',
        '$_paywallSelectors{display:none !important}'
            'html,body{overflow:auto !important;position:static !important}',
      ),
    if (paywallBypass) _paywallHideJs,
    if (sponsorBlock) _sponsorBlockJs,
    if (addonStoreLabel) addonStoreLabelScript,
  ];
  return parts.join('\n');
}

/// Off until the owner approves the relabel. Interception of the store's .xpi works without it.
const bool addonStoreLabel = false;

/// Store page only (addons.mozilla.org): the install button says "Add to Oxide". The link is not
/// changed. The add-on file is then installed by Oxide itself (see AddonService and GeckoEngine).
const String addonStoreLabelScript = r'''
(function () {
  if (location.hostname !== 'addons.mozilla.org') return;
  function relabel() {
    var els = document.querySelectorAll('a, button');
    for (var i = 0; i < els.length; i++) {
      var el = els[i];
      if (el.getAttribute('data-oxide-label') === '1') continue;
      if ((el.textContent || '').trim() === 'Add to Firefox') {
        el.setAttribute('data-oxide-label', '1');
        el.textContent = 'Add to Oxide';
      }
    }
  }
  relabel();
  new MutationObserver(relabel).observe(document.documentElement, { childList: true, subtree: true });
})();
''';
