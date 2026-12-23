import 'dart:convert';

import 'page_guard.dart';

import '../models/settings_model.dart';
import 'host_classification.dart';

/// Per-site Boosts (Arc-style, local only): darken, widen, hide sticky bars,
/// hide images, a per-site font size, and element-zapper hidden selectors.
/// Stored as one JSON document in [SettingsState.siteBoostsJson]:
/// `{host: {darken, widen, hideSticky, hideImages, fontPct, hidden: [css]}}`.
/// Nothing leaves the device; the page script below is generated locally and
/// pushed through the existing page-rules channel. Private/onion hosts are
/// never written (the UI guards that, like the other per-site chips).
class SiteBoost {
  final bool darken;
  final bool widen;
  final bool hideSticky;
  final bool hideImages;

  /// Per-site font size percent (70.160), or null for the site default.
  /// Distinct from the native text zoom: this scales the CSS root font.
  final int? fontPct;

  /// Zapper-hidden element selectors for this host (sanitised, capped).
  final List<String> hidden;

  const SiteBoost({
    this.darken = false,
    this.widen = false,
    this.hideSticky = false,
    this.hideImages = false,
    this.fontPct,
    this.hidden = const [],
  });

  bool get isEmpty =>
      !darken &&
      !widen &&
      !hideSticky &&
      !hideImages &&
      fontPct == null &&
      hidden.isEmpty;

  SiteBoost copyWith({
    bool? darken,
    bool? widen,
    bool? hideSticky,
    bool? hideImages,
    int? fontPct,
    bool clearFontPct = false,
    List<String>? hidden,
  }) => SiteBoost(
    darken: darken ?? this.darken,
    widen: widen ?? this.widen,
    hideSticky: hideSticky ?? this.hideSticky,
    hideImages: hideImages ?? this.hideImages,
    fontPct: clearFontPct ? null : (fontPct ?? this.fontPct),
    hidden: hidden ?? this.hidden,
  );

  Map<String, dynamic> toJson() => {
    if (darken) 'darken': true,
    if (widen) 'widen': true,
    if (hideSticky) 'hideSticky': true,
    if (hideImages) 'hideImages': true,
    if (fontPct != null) 'fontPct': fontPct,
    if (hidden.isNotEmpty) 'hidden': hidden,
  };
}

const int kBoostMaxHosts = 200;
const int kBoostMaxHiddenPerHost = 50;
const int kBoostFontMin = 70;
const int kBoostFontMax = 160;

/// A zapper selector is only ever a plain CSS selector path. Anything that
/// could break out of a stylesheet rule (braces, semicolons, url(), comments,
/// @-rules) is refused, so a stored selector can never inject CSS.
bool isSafeBoostSelector(String raw) {
  final s = raw.trim();
  if (s.isEmpty || s.length > 300) return false;
  if (RegExp(r'[{};\\]|/\*|url\s*\(|expression\s*\(|@').hasMatch(s)) {
    return false;
  }
  // Tag/class/id/attribute/nth-of-type paths only.
  return RegExp(r'^[a-zA-Z0-9_\-\s.#:()\[\]=*^$~|+>~,]+$').hasMatch(s);
}

String? cleanBoostSelector(String raw) {
  final s = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  return isSafeBoostSelector(s) ? s : null;
}

/// Parses the stored boosts JSON. Invalid hosts/entries are dropped.
Map<String, SiteBoost> parseSiteBoosts(String raw) {
  final out = <String, SiteBoost>{};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return out;
    decoded.forEach((host, value) {
      if (out.length >= kBoostMaxHosts) return;
      if (host is! String || value is! Map) return;
      final key = normalizeSiteHost(host);
      if (key.isEmpty) return;
      final font = value['fontPct'];
      final hiddenRaw = value['hidden'];
      final hidden = <String>[];
      if (hiddenRaw is List) {
        for (final e in hiddenRaw) {
          if (hidden.length >= kBoostMaxHiddenPerHost) break;
          if (e is! String) continue;
          final clean = cleanBoostSelector(e);
          if (clean != null && !hidden.contains(clean)) hidden.add(clean);
        }
      }
      final boost = SiteBoost(
        darken: value['darken'] == true,
        widen: value['widen'] == true,
        hideSticky: value['hideSticky'] == true,
        hideImages: value['hideImages'] == true,
        fontPct:
            font is num &&
                font.round() >= kBoostFontMin &&
                font.round() <= kBoostFontMax
            ? font.round()
            : null,
        hidden: hidden,
      );
      if (!boost.isEmpty) out[key] = boost;
    });
  } catch (_) {
    // Malformed stored JSON: no boosts.
  }
  return out;
}

String encodeSiteBoosts(Map<String, SiteBoost> boosts) => jsonEncode({
  for (final e in boosts.entries)
    if (!e.value.isEmpty) e.key: e.value.toJson(),
});

/// The boost for [host], or its nearest parent down to the registrable
/// domain (same boundary as site overrides: never a public suffix).
SiteBoost siteBoostFor(SettingsState s, String host) {
  final h = normalizeSiteHost(host);
  if (h.isEmpty) return const SiteBoost();
  final boosts = parseSiteBoosts(s.siteBoostsJson);
  final labels = h.split('.');
  final minLabels = labels.length < publicSuffixLabelCount(labels) + 1
      ? labels.length
      : publicSuffixLabelCount(labels) + 1;
  for (var n = labels.length; n >= minLabels; n--) {
    final b = boosts[labels.sublist(labels.length - n).join('.')];
    if (b != null) return b;
  }
  return const SiteBoost();
}

/// Returns the new stored JSON with [boost] set for [host] (removed when empty).
String siteBoostSet(String raw, String host, SiteBoost boost) {
  final h = normalizeSiteHost(host);
  if (h.isEmpty) return raw;
  final boosts = parseSiteBoosts(raw);
  if (boost.isEmpty) {
    boosts.remove(h);
  } else if (boosts.containsKey(h) || boosts.length < kBoostMaxHosts) {
    boosts[h] = boost;
  }
  return encodeSiteBoosts(boosts);
}

/// Adds one zapper selector for [host]. Returns the new stored JSON
/// (unchanged when the selector is unsafe, a duplicate, or over the cap).
String siteBoostAddHidden(String raw, String host, String selector) {
  final clean = cleanBoostSelector(selector);
  if (clean == null) return raw;
  final h = normalizeSiteHost(host);
  if (h.isEmpty) return raw;
  final boosts = parseSiteBoosts(raw);
  final current = boosts[h] ?? const SiteBoost();
  if (current.hidden.contains(clean) ||
      current.hidden.length >= kBoostMaxHiddenPerHost) {
    return raw;
  }
  return siteBoostSet(
    raw,
    h,
    current.copyWith(hidden: [...current.hidden, clean]),
  );
}

/// Removes one zapper selector (Undo / manage list).
String siteBoostRemoveHidden(String raw, String host, String selector) {
  final h = normalizeSiteHost(host);
  final boosts = parseSiteBoosts(raw);
  final current = boosts[h];
  if (current == null) return raw;
  return siteBoostSet(
    raw,
    h,
    current.copyWith(
      hidden: [
        for (final e in current.hidden)
          if (e != selector) e,
      ],
    ),
  );
}

/// CSS for one boost. Pure, so tests can pin every rule.
String siteBoostCss(SiteBoost b) {
  final parts = <String>[
    if (b.darken)
      'html{filter:invert(1) hue-rotate(180deg) !important;background:#fff !important}'
          'img,picture,video,canvas,iframe{filter:invert(1) hue-rotate(180deg) !important}',
    if (b.widen)
      'main,article,[role="main"],.container,.content,#content,#main'
          '{max-width:100% !important;width:auto !important}'
          'body>*{max-width:100% !important}',
    if (b.hideImages)
      // Render-level hide at document start. The request may still be made;
      // blocking image loads needs an engine pref GeckoView does not expose.
      'img,picture,source,video[poster]{visibility:hidden !important}'
          '*{background-image:none !important}',
    if (b.fontPct != null) 'html{font-size:${b.fontPct}% !important}',
    for (final sel in b.hidden) '$sel{display:none !important}',
  ];
  return parts.join('\n');
}

/// Document-start page script applying the current host's boost. Empty when
/// no boost is stored anywhere, so the common case costs nothing.
/// Host matching mirrors the site guard: parent domains down to the
/// registrable domain, never a public suffix.
String siteBoostScript(SettingsState s) {
  final boosts = parseSiteBoosts(s.siteBoostsJson);
  if (boosts.isEmpty) return '';
  final payload = jsonEncode({
    for (final e in boosts.entries)
      e.key: {'css': siteBoostCss(e.value), 'sticky': e.value.hideSticky},
  });
  final suffixes = jsonEncode(kKnownPublicSuffixes.toList());
  return '''
(function(){
  if (window['${pageGuardName('bst')}']) return;
  Object.defineProperty(window, '${pageGuardName('bst')}', {value: true});
  var B = $payload;
  var SUFFIXES = $suffixes;
  function boostFor(){
    var h = (location.hostname || '').toLowerCase().replace(/\\.+\$/, '');
    var labels = h ? h.split('.') : [];
    var suffixLabels = 1;
    for (var n = labels.length; n >= 2; n--) {
      if (SUFFIXES.indexOf(labels.slice(labels.length - n).join('.')) >= 0) { suffixLabels = n; break; }
    }
    var minLabels = Math.min(labels.length, suffixLabels + 1);
    while (labels.length >= minLabels && labels.length > 0) {
      var candidate = labels.join('.');
      if (B[candidate]) return B[candidate];
      labels = labels.slice(1);
    }
    return null;
  }
  var boost = boostFor();
  if (!boost) return;
  function applyCss(){
    if (!boost.css || document.getElementById('oxide-boost')) return;
    var style = document.createElement('style');
    style.id = 'oxide-boost';
    style.textContent = boost.css;
    (document.head || document.documentElement).appendChild(style);
  }
  applyCss();
  if (!boost.sticky) return;
  // Hide sticky/fixed bars: short bars pinned to the top or bottom edge.
  // Full-screen overlays and dialogs are left alone (height guard).
  function zapSticky(){
    if (!document.body) return;
    var els = document.body.querySelectorAll('header,footer,nav,div,section,aside');
    var vh = window.innerHeight || 0;
    for (var i = 0; i < els.length; i++) {
      var el = els[i];
      if (el.getAttribute('data-oxide-sticky') === '1') continue;
      var cs;
      try { cs = getComputedStyle(el); } catch (e) { continue; }
      if (cs.position !== 'fixed' && cs.position !== 'sticky') continue;
      var r = el.getBoundingClientRect();
      if (r.height === 0 || r.height > vh * 0.35) continue;
      var pinnedTop = r.top <= 2;
      var pinnedBottom = vh - r.bottom <= 2;
      if (!pinnedTop && !pinnedBottom) continue;
      el.setAttribute('data-oxide-sticky', '1');
      el.style.setProperty('display', 'none', 'important');
    }
  }
  var pending = false;
  function schedule(){
    if (pending) return;
    pending = true;
    setTimeout(function(){ pending = false; applyCss(); zapSticky(); }, 250);
  }
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', schedule);
  } else { schedule(); }
  try {
    new MutationObserver(schedule).observe(document.documentElement, {childList: true, subtree: true});
  } catch (e) {}
  setTimeout(function(){ zapSticky(); }, 3000);
})();
''';
}
