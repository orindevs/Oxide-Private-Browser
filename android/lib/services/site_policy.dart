import 'dart:convert';

import 'page_guard.dart';

import '../models/settings_model.dart';
import 'host_classification.dart';

export 'host_classification.dart';

/// Site permissions (rows).
/// [SitePolicySnapshot.fromSettings] builds the JSON that SitePolicy.kt reads. Values are "allow",
/// "block" or "ask". Only location, camera, microphone and DRM can prompt. Any other key that
/// would get "ask" is turned into "block" here, so "ask" can never silently mean "allow".
class SitePolicySnapshot {
  SitePolicySnapshot._();

  /// Keys that can ask the user. Everything else is allow or block only.
  static const askable = {'location', 'camera', 'mic', 'drm', 'notifications'};

  /// Site settings > Location choices. The row writes the global Location Permission Mode.
  static const kSiteLocationOptions = ['Blocked', 'Ask first', 'Mock Location'];

  static String siteLocationForMode(LocationMode m) => switch (m) {
    LocationMode.blockAll => 'Blocked',
    LocationMode.askEveryTime => 'Ask first',
    LocationMode.mock => 'Mock Location',
  };

  static LocationMode locationModeForSiteLabel(String label) => switch (label) {
    'Ask first' => LocationMode.askEveryTime,
    'Mock Location' => LocationMode.mock,
    _ => LocationMode.blockAll,
  };

  static String _choice(String label) => switch (label) {
    'Allowed' => 'allow',
    'Ask first' => 'ask',
    _ => 'block',
  };

  static Map<String, dynamic> fromSettings(SettingsState s) {
    return {
      // Native denies geolocation unless the global mode is Ask, so the snapshot follows the same mode.
      'location': s.locationMode == LocationMode.askEveryTime ? 'ask' : 'block',
      'camera': _choice(s.siteCamera),
      'mic': _choice(s.siteMic),
      'notifications': _choice(s.siteNotifications),
      'drm': _choice(s.siteDrm),
      'autoplay': s.siteAutoplay == 'Allowed' ? 'allow' : 'block',
      'javascript': s.siteJavaScript ? 'allow' : 'block',
      'clipboard': s.siteClipboardBlocked ? 'block' : 'allow',
      'sensors': s.siteSensorsBlocked ? 'block' : 'allow',
      // The popup policy. A page's window.open is refused when this is 'block'.
      'popups': s.sitePopupsBlocked ? 'block' : 'allow',
      'overrides': parseOverrides(s.siteOverridesJson),
    };
  }

  /// Parses the stored override JSON. Invalid entries are dropped, not thrown.
  static Map<String, Map<String, String>> parseOverrides(String raw) {
    final out = <String, Map<String, String>>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return out;
      decoded.forEach((host, value) {
        if (host is! String || value is! Map) return;
        final perms = <String, String>{};
        value.forEach((k, v) {
          if (k is! String || v is! String) return;
          if (!kOverrideKeys.contains(k)) return;
          var choice = v;
          // Location also takes 'spoof' (per-site Mock Location).
          // Zoom stores an integer percentage in 50.300.
          if (k == 'zoom') {
            final pct = int.tryParse(choice);
            if (pct == null || pct < 50 || pct > 300) return;
            perms[k] = '$pct';
            return;
          }
          final okChoice =
              choice == 'allow' ||
              choice == 'block' ||
              choice == 'ask' ||
              (k == 'location' && choice == 'spoof');
          if (!okChoice) return;
          if (choice == 'ask' && !askable.contains(k)) choice = 'block';
          perms[k] = choice;
        });
        final key = normalizeSiteHost(host);
        if (perms.isNotEmpty && key.isNotEmpty) out[key] = perms;
      });
    } catch (_) {
      // Malformed stored JSON: no overrides.
    }
    return out;
  }

  /// Serialises overrides back to the stored form.
  static String encodeOverrides(Map<String, Map<String, String>> overrides) {
    final clean = <String, Map<String, String>>{};
    overrides.forEach((host, perms) {
      final key = normalizeSiteHost(host);
      if (perms.isNotEmpty && key.isNotEmpty) clean[key] = perms;
    });
    return jsonEncode(clean);
  }
}

/// Override keys a site can have.
const kOverrideKeys = <String>{
  'location',
  'camera',
  'mic',
  'drm',
  'notifications',
  'autoplay',
  'javascript',
  'clipboard',
  'sensors',
  'popups',
  'desktop',
  'zoom',
  // Cookie-consent auto-reject per site: 'allow' = exception (leave banner),
  // 'block' = auto-reject even when the global Shield toggle is off.
  'cookieConsent',
};

/// Page-start script for the permissions the engine does not enforce on its own.
/// Clipboard read, Notifications and motion sensors are guarded in JavaScript. The guard reads the
/// same snapshot as native, so an override for the current host applies here too.
String siteGuardScript(SettingsState s) {
  final snapshot = jsonEncode(SitePolicySnapshot.fromSettings(s));
  final suffixes = jsonEncode(kKnownPublicSuffixes.toList());
  return '''
(function(){
  if (window['${pageGuardName('sgd')}']) return;
  Object.defineProperty(window, '${pageGuardName('sgd')}', {value: true});
  var P = $snapshot;
  var SUFFIXES = $suffixes;
  function v(key){
    var h = (location.hostname || '').toLowerCase().replace(/\\.+\$/, '');
    var o = P.overrides || {};
    // Stop at the registrable domain: an override stored for a public suffix or TLD
    // (co.uk, github.io, com) applies to that exact host only, never to its tenants.
    var labels = h ? h.split('.') : [];
    var suffixLabels = 1;
    for (var n = labels.length; n >= 2; n--) {
      if (SUFFIXES.indexOf(labels.slice(labels.length - n).join('.')) >= 0) { suffixLabels = n; break; }
    }
    var minLabels = Math.min(labels.length, suffixLabels + 1);
    while (labels.length >= minLabels && labels.length > 0) {
      var candidate = labels.join('.');
      if (o[candidate] && o[candidate][key] !== undefined) return o[candidate][key];
      labels = labels.slice(1);
    }
    return P[key];
  }
  function denied(){ return Promise.reject(new DOMException('Blocked by Oxide site settings', 'NotAllowedError')); }
  try {
    if (v('clipboard') === 'block' && navigator.clipboard) {
      navigator.clipboard.readText = function(){ return denied(); };
      navigator.clipboard.read = function(){ return denied(); };
    }
  } catch (e) {}
  try {
    if (v('notifications') === 'block' && typeof Notification !== 'undefined') {
      Object.defineProperty(Notification, 'permission', {get: function(){ return 'denied'; }});
      Notification.requestPermission = function(cb){ if (cb) cb('denied'); return Promise.resolve('denied'); };
    }
  } catch (e) {}
  try {
    if (v('sensors') === 'block') {
      ['usb', 'bluetooth', 'nfc'].forEach(function(name){
        try { Object.defineProperty(navigator, name, {get: function(){ return undefined; }}); } catch (e) {}
      });
      var add = EventTarget.prototype.addEventListener;
      var blockedEvents = {devicemotion: 1, deviceorientation: 1, deviceorientationabsolute: 1};
      EventTarget.prototype.addEventListener = function(type){
        if (this === window && blockedEvents[type]) return;
        return add.apply(this, arguments);
      };
    }
  } catch (e) {}
})();
''';
}

/// Host of a page URL, normalised. '' when the URL has none.
String siteHostOf(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null || (u.scheme != 'http' && u.scheme != 'https')) return '';
  return normalizeSiteHost(u.host);
}

/// The override for [host], or for its nearest parent domain down to the registrable domain.
/// The walk never reaches a public suffix or TLD, so an override stored for `co.uk`,
/// `github.io` or `com` applies to that exact host only. Null when none applies.
/// Mirrors SitePolicy.kt, which needs the same boundary (cross-batch).
String? siteOverrideValue(String raw, String host, String key) {
  final h = normalizeSiteHost(host);
  if (h.isEmpty) return null;
  final overrides = SitePolicySnapshot.parseOverrides(raw);
  final labels = h.split('.');
  final minLabels = labels.length < publicSuffixLabelCount(labels) + 1
      ? labels.length
      : publicSuffixLabelCount(labels) + 1;
  for (var n = labels.length; n >= minLabels; n--) {
    final v = overrides[labels.sublist(labels.length - n).join('.')]?[key];
    if (v != null) return v;
  }
  return null;
}

/// Sets (or, with a null [value], clears) one override for [host]. Returns the new JSON.
String siteOverrideSet(String raw, String host, String key, String? value) {
  final h = normalizeSiteHost(host);
  if (h.isEmpty) return raw;
  final overrides = SitePolicySnapshot.parseOverrides(raw);
  final entry = Map<String, String>.from(
    overrides[h] ?? const <String, String>{},
  );
  if (value == null) {
    entry.remove(key);
  } else {
    entry[key] = value;
  }
  if (entry.isEmpty) {
    overrides.remove(h);
  } else {
    overrides[h] = entry;
  }
  return jsonEncode(overrides);
}

/// JavaScript for [host]: its override when one applies, else the global Block JavaScript setting.
bool siteJavaScriptAllowed(SettingsState s, String host) {
  final o = siteOverrideValue(s.siteOverridesJson, host, 'javascript');
  if (o == 'allow') return true;
  if (o == 'block') return false;
  return s.siteJavaScript;
}

/// Autoplay for [host]: its override when set, else the global Autoplay setting.
bool siteAutoplayAllowed(SettingsState s, String host) {
  final o = siteOverrideValue(s.siteOverridesJson, host, 'autoplay');
  if (o == 'allow') return true;
  if (o == 'block') return false;
  return s.siteAutoplay == 'Allowed';
}

/// Pop-ups for [host]: its override when set, else the global Block Pop-ups setting.
bool sitePopupsBlocked(SettingsState s, String host) {
  final o = siteOverrideValue(s.siteOverridesJson, host, 'popups');
  if (o == 'allow') return false;
  if (o == 'block') return true;
  return s.sitePopupsBlocked;
}

/// Location choice for [host]: 'block', 'spoof' or 'ask'. The override first, then the global Location mode.
String siteLocationChoice(SettingsState s, String host) {
  final o = siteOverrideValue(s.siteOverridesJson, host, 'location');
  if (o != null) return o;
  return switch (s.locationMode) {
    LocationMode.mock => 'spoof',
    LocationMode.askEveryTime => 'ask',
    LocationMode.blockAll => 'block',
  };
}

/// Desktop UA override for [host]: true/false when overridden, else null (use global/tab default).
bool? siteDesktopOverride(SettingsState s, String host) {
  final o = siteOverrideValue(s.siteOverridesJson, host, 'desktop');
  if (o == 'allow') return true;
  if (o == 'block') return false;
  return null;
}

/// Text zoom percentage override for [host] (50.300), or null when using global [SettingsState.textScale].
int? siteZoomOverride(SettingsState s, String host) {
  final o = siteOverrideValue(s.siteOverridesJson, host, 'zoom');
  final pct = o == null ? null : int.tryParse(o);
  if (pct == null || pct < 50 || pct > 300) return null;
  return pct;
}

/// Hosts whose Location override is 'spoof'. The page script answers for these hosts only.
List<String> siteMockHosts(String raw) => [
  for (final e in SitePolicySnapshot.parseOverrides(raw).entries)
    if (e.value['location'] == 'spoof') e.key,
];

/// Notifications choice for [host]: override first, else global.
String siteNotificationsChoice(SettingsState s, String host) {
  final o = siteOverrideValue(s.siteOverridesJson, host, 'notifications');
  return switch (o) {
    'allow' => 'Allowed',
    'ask' => 'Ask first',
    'block' => 'Blocked',
    _ => s.siteNotifications,
  };
}
