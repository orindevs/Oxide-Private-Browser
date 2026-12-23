import 'dart:convert';

import 'page_guard.dart';

import '../models/settings_model.dart';

/// Page-level ad blocking for YouTube.
/// Network rules cannot stop in-video ads, because they arrive in the same player data as the
/// video. This script runs at document start, before the page's own scripts, on every frame. It
/// is our own code, written from the idea of uBlock Origin's approach. No code is copied from
/// uBlock Origin (its scriptlets are GPL).
/// On youtube.com and youtube-nocookie.com only:
/// 1. Pruning (hardened): removes the ad keys (adPlacements, playerAds, adSlots,
/// adBreakHeartbeatParams) wherever they appear in JSON the page reads — JSON.parse,
/// Response.json, XHR response text, and the first-load ytInitialPlayerResponse /
/// ytInitialData. The walk is deep (bounded, cycle-safe) because current player data nests
/// the ad keys under playerResponse, array entries and prefetch endpoints, where the old
/// "looks like a player response" gate missed them. These keys only ever carry ads, so
/// deleting them anywhere on a YouTube host does not touch video data. This script is the
/// synchronous first-load defence: it runs in the page world at document start (pagerules),
/// unlike Shield scriptlets, which arrive over an async native round-trip and can lose the
/// race against the player's first parse.
/// 2. Hides known ad containers with CSS.
/// 3. While the player shows an ad, clicks the skip button when one appears and moves the video to
/// its end.
/// Empty when Shields are off. Sites on the Shields-off list are skipped too.
/// Limit: server-stitched (SABR) ad segments with no ad keys in the player data cannot be
/// pruned here; the skip/seek fallback below is what covers those.
String youtubeAdScriptFor({
  required ShieldLevel level,
  required Set<String> shieldOffHosts,
}) {
  if (level == ShieldLevel.disabled) return '';
  final off = jsonEncode(shieldOffHosts.map((h) => h.toLowerCase()).toList());
  return (r'''
(function(){
  var h = (location.hostname || '').toLowerCase();
  if (!/(^|\.)youtube(-nocookie)?\.com$/.test(h)) return;
  var OFF = ''' +
          off +
          r''';
  for (var i = 0; i < OFF.length; i++) {
    var o = OFF[i];
    if (h === o || h.slice(-(o.length + 1)) === '.' + o) return;
  }
  if (window['__GUARD__']) return;
  Object.defineProperty(window, '__GUARD__', {value: true});

  var AD_KEYS = ['adPlacements', 'playerAds', 'adSlots', 'adBreakHeartbeatParams'];

  // Deep, bounded, cycle-safe walk deleting the ad keys wherever they
  // sit (top level, playerResponse, array entries, prefetch endpoints).
  function prune(o) {
    try {
      var seen = (typeof WeakSet !== 'undefined') ? new WeakSet() : null;
      var stack = [o];
      var budget = 20000;
      while (stack.length && budget-- > 0) {
        var node = stack.pop();
        if (!node || typeof node !== 'object') continue;
        if (seen) {
          if (seen.has(node)) continue;
          seen.add(node);
        }
        if (Array.isArray(node)) {
          for (var i = 0; i < node.length; i++) stack.push(node[i]);
          continue;
        }
        for (var k = 0; k < AD_KEYS.length; k++) {
          if (AD_KEYS[k] in node) delete node[AD_KEYS[k]];
        }
        for (var key in node) {
          var v = node[key];
          if (v && typeof v === 'object') stack.push(v);
        }
      }
    } catch (e) {}
    return o;
  }

  function textMayCarryAds(text) {
    return typeof text === 'string' &&
      (text.indexOf('adPlacements') !== -1 || text.indexOf('playerAds') !== -1 ||
       text.indexOf('adSlots') !== -1 || text.indexOf('adBreakHeartbeatParams') !== -1);
  }

  // 1a. JSON.parse: most player data passes through here. The substring
  // pre-check keeps the walk off the hot path for ordinary JSON.
  try {
    var origParse = JSON.parse;
    JSON.parse = function(text, reviver) {
      var obj = origParse.call(JSON, text, reviver);
      return textMayCarryAds(text) ? prune(obj) : obj;
    };
  } catch (e) {}

  // 1b. Response.json: the fetch path.
  try {
    if (window.Response && Response.prototype && Response.prototype.json) {
      var origJson = Response.prototype.json;
      Response.prototype.json = function() {
        return origJson.apply(this, arguments).then(prune);
      };
    }
  } catch (e) {}

  // 1c. XHR: player/next data also arrives as response text the page
  // parses itself; prune it before the page's handlers read it.
  try {
    var xhrProto = window.XMLHttpRequest && XMLHttpRequest.prototype;
    if (xhrProto && xhrProto.open && xhrProto.send) {
      var origOpen = xhrProto.open;
      var origSend = xhrProto.send;
      xhrProto.open = function(method, url) {
        this.__ytUrl = String(url || '');
        return origOpen.apply(this, arguments);
      };
      xhrProto.send = function() {
        var xhr = this;
        if (/youtubei|\/player|get_watch|resolve_url/.test(xhr.__ytUrl || '')) {
          xhr.addEventListener('readystatechange', function() {
            if (xhr.readyState !== 4) return;
            try {
              var type = xhr.responseType;
              if (type && type !== 'text' && type !== 'json') return;
              var text = xhr.responseText;
              if (!textMayCarryAds(text)) return;
              var obj = prune(JSON.parse(text));
              var pruned = JSON.stringify(obj);
              Object.defineProperty(xhr, 'responseText', { value: pruned });
              Object.defineProperty(xhr, 'response',
                { value: type === 'json' ? obj : pruned });
            } catch (e) {}
          });
        }
        return origSend.apply(this, arguments);
      };
    }
  } catch (e) {}

  // 1d. The first page load stores player/browse data in globals.
  ['ytInitialPlayerResponse', 'ytInitialData'].forEach(function(name) {
    try {
      var stored;
      Object.defineProperty(window, name, {
        configurable: true,
        enumerable: true,
        get: function() { return stored; },
        set: function(v) { stored = prune(v); }
      });
    } catch (e) {}
  });

  // 2. Hide ad containers.
  var css = '.ytp-ad-module,.ytp-ad-overlay-container,.ytp-ad-image-overlay,.ytp-ad-text-overlay,' +
      'ytd-display-ad-renderer,ytd-promoted-sparkles-web-renderer,ytd-promoted-video-renderer,' +
      'ytd-in-feed-ad-layout-renderer,ytd-ad-slot-renderer,ytd-banner-promo-renderer,' +
      'ytd-statement-banner-renderer,ytd-action-companion-ad-renderer,#player-ads' +
      '{display:none!important}';
  function addStyle(){
    if (document.getElementById('yt-ads-style')) return;
    var parent = document.head || document.documentElement;
    if (!parent) return;
    var s = document.createElement('style');
    s.id = 'yt-ads-style';
    s.textContent = css;
    parent.appendChild(s);
  }
  addStyle();

  // 3. Skip what is still shown.
  function tick(){
    try {
      addStyle();
      var player = document.querySelector('.html5-video-player');
      if (!player) return;
      var skip = document.querySelector('.ytp-ad-skip-button,.ytp-ad-skip-button-modern,.ytp-skip-ad-button');
      if (skip) skip.click();
      if (player.classList.contains('ad-showing')) {
        var v = player.querySelector('video');
        if (v && isFinite(v.duration) && v.duration > 0) v.currentTime = v.duration;
      }
    } catch (e) {}
  }
  setInterval(tick, 300);
})();
''')
      .replaceAll('__GUARD__', pageGuardName('yta'));
}
