import 'dart:convert';

import 'host_classification.dart';

/// Data types Oxide Sync can move between devices. Each has its own switch in Settings.
class SyncTypes {
  SyncTypes._();

  static const String bookmarks = 'bookmarks';
  static const String tabs = 'tabs';
  static const String settings = 'settings';
  static const String speedDial = 'speed_dial';
  static const String readingList = 'reading_list';
  static const String shieldExceptions = 'shield_exceptions';
  static const String history = 'history';
  static const String sendToDevice = 'send_to_device';

  static const Set<String> all = {
    bookmarks,
    tabs,
    settings,
    speedDial,
    readingList,
    shieldExceptions,
    history,
    sendToDevice,
  };

  /// On when nothing is stored. Shield exceptions (sites where shields are
  /// down) and history are privacy-sensitive: both default OFF and only
  /// sync when the user switches them on, on both devices.
  static const Set<String> defaultOn = {
    bookmarks,
    tabs,
    settings,
    speedDial,
    readingList,
    sendToDevice,
  };

  /// The only settings a peer may change. Anything not listed here is never taken from a peer,
  /// and the four engine and URL settings below are never listed: a peer cannot set a search or filter address,
  /// a custom rule, Burn on exit, WebRTC policy, or the encrypted DNS provider.
  static const Set<String> settingsAllowed = {
    'defaultEngine',
    'privateEngine',
    'torEngine',
    'shieldLevel',
    'httpsMode',
    'antiFingerprinting',
    'fingerprintStrict',
    'cookieBlocking',
    'cookieAutoReject',
    'googleTranslateEnabled',
    'globalPrivacyControl',
    'stripTrackingParams',
    'stripExif',
    'themeMode',
    'accentColor',
    'textScale',
    'tabLayout',
    'addressBarPosition',
    'animationSpeed', 'glassStyle',
    'reduceMotion',
    'pullToRefresh',
    'swipeToSwitchTabs',
    'swipeDownOpensTabGrid',
    'showSearchSuggestions',
    'showShieldStatsOnHome',
    'showHomeButton',
    'filterEasyList',
    'filterEasyPrivacy',
    'filterFanboyAnnoyance',
    'filterPeterLowe', 'filterPhishingDatabase',
    'filterUboBadware',
    'coreFilterLists',
    'filterAutoUpdate',
    'shieldStandDownWithUblock',
    'regionalFilterLists',
    'extCookieDismiss',
    'extDarkMode',
    'extSponsorBlock',
    'extBypassPaywalls',
    // Container names/colours/icons sync with settings; domain rules
    // (containerDomainsJson) stay denied below — they reveal browsing.
    'containerNames',
    'containerColors',
    'containerIcons',
  };

  /// Settings that stay on the device where they were set: onboarding, download folder, Tor setup,
  /// per-site permissions, and the login options (a shared phone must not turn on auto sign-in elsewhere).
  static const Set<String> settingsDenied = {
    'hasCompletedOnboarding',
    'downloadLocation',
    'torActivation',
    'torPrewarmOnLaunch',
    'torBridge',
    'torBridgeLines',
    'torCircuitIdleTimeout',
    'siteOverridesJson',
    'containerDomainsJson',
    'autoSignIn',
    'passwordSaveMode',
    // The Never Saved list says which sites the user refused, so it stays on this device.
    'neverSaveSites',
  };

  /// Switches saved in SharedPreferences. Nothing stored yet means the
  /// [defaultOn] types are on (shield exceptions and history stay off).
  static Set<String> fromPrefs(List<String>? stored) =>
      stored == null ? defaultOn : stored.where(all.contains).toSet();
}

/// A payload received from another device, after checks.
class SyncPeer {
  final Set<String> types;
  final List<Map<String, dynamic>> bookmarks;
  final List<Map<String, dynamic>> speedDials;
  final Map<String, dynamic>? settings;
  final int settingsAt;
  final List<Map<String, dynamic>> tabs;
  final List<Map<String, dynamic>> readingList;
  final List<String> shieldExceptions;
  final List<Map<String, dynamic>> history;
  final List<Map<String, dynamic>> sentTabs;

  /// Sender's profile name, when it sent one. Display/warning only:
  /// older peers omit it and unknown keys are ignored by both parsers.
  final String? profile;

  const SyncPeer({
    required this.types,
    required this.bookmarks,
    required this.speedDials,
    required this.settings,
    required this.settingsAt,
    required this.tabs,
    this.readingList = const [],
    this.shieldExceptions = const [],
    this.history = const [],
    this.sentTabs = const [],
    this.profile,
  });
}

/// What to apply locally after a merge.
class SyncPlan {
  final List<Map<String, dynamic>> bookmarks;
  final List<Map<String, dynamic>> speedDials;
  final Map<String, dynamic>? settings;
  final int settingsAt;
  final List<Map<String, dynamic>>? tabs;
  final List<Map<String, dynamic>> readingList;
  final List<String> shieldExceptions;
  final List<Map<String, dynamic>> history;
  final List<Map<String, dynamic>> sentTabs;

  const SyncPlan({
    this.bookmarks = const [],
    this.speedDials = const [],
    this.settings,
    this.settingsAt = 0,
    this.tabs,
    this.readingList = const [],
    this.shieldExceptions = const [],
    this.history = const [],
    this.sentTabs = const [],
  });
}

/// Builds the payload for other devices and merges payloads from them.
/// Pure Dart: no storage, no network. Merge rules:
/// - Bookmarks and speed dials: union by URL. Deletions do not sync.
/// - Settings: the newer change wins as a whole (timestamp), allowlist only
/// ([SyncTypes.settingsAllowed]) in both directions.
/// - Open tabs: shown as a list from the other device. They are never merged into local tabs.
/// A type is applied only when both devices have it switched on.
class SyncEngine {
  SyncEngine._();

  static const int version = 1;
  static const int maxItems = 5000;

  static bool isWebUrl(Object? url) {
    if (url is! String || url.isEmpty || url.length > maxUrlChars) return false;
    // No whitespace/control characters, and no embedded credentials: a peer URL
    // must never smuggle userinfo into storage or a later navigation.
    if (url.codeUnits.any((c) => c <= 0x20 || c == 0x7f)) return false;
    final u = Uri.tryParse(url);
    if (u == null ||
        (u.scheme != 'https' && u.scheme != 'http') ||
        u.host.isEmpty) {
      return false;
    }
    if (u.userInfo.isNotEmpty) return false;
    try {
      if (u.hasPort && (u.port < 1 || u.port > 65535)) return false;
    } catch (_) {
      return false;
    }
    return true;
  }

  static String buildPayload({
    required Set<String> types,
    required List<Map<String, dynamic>> bookmarks,
    required List<Map<String, dynamic>> speedDials,
    required Map<String, dynamic> settings,
    required int settingsAt,
    required List<Map<String, dynamic>> tabs,
    required int now,
    List<Map<String, dynamic>> readingList = const [],
    List<String> shieldExceptions = const [],
    List<Map<String, dynamic>> history = const [],
    List<Map<String, dynamic>> sentTabs = const [],
    String? profile,
  }) {
    final out = <String, dynamic>{
      'v': version,
      'at': now,
      'types': types.where(SyncTypes.all.contains).toList()..sort(),
      if (profile != null && profile.trim().isNotEmpty)
        'profile': _cap(profile.trim(), 40),
    };
    if (types.contains(SyncTypes.bookmarks)) {
      out['bookmarks'] = _sanitiseBookmarks(bookmarks, now);
    }
    if (types.contains(SyncTypes.speedDial)) {
      out['speed_dial'] = _sanitiseDials(speedDials);
    }
    if (types.contains(SyncTypes.settings)) {
      // Send exactly what a receiver applies (the allowlist), never every
      // non-denied setting. Mock-location coordinates, auto-shred domains, custom
      // endpoints/rules and other device-local values therefore never leave here.
      out['settings'] = sanitiseSettings(settings);
      out['settingsAt'] = settingsAt < 0 ? 0 : settingsAt;
    }
    if (types.contains(SyncTypes.tabs)) {
      out['tabs'] = _sanitiseTabs(tabs);
    }
    if (types.contains(SyncTypes.readingList)) {
      out['reading_list'] = _sanitiseReading(readingList, now);
    }
    if (types.contains(SyncTypes.shieldExceptions)) {
      out['shield_exceptions'] = _sanitiseHosts(shieldExceptions);
    }
    if (types.contains(SyncTypes.history)) {
      out['history'] = _sanitiseHistory(history, now);
    }
    if (types.contains(SyncTypes.sendToDevice)) {
      out['sent_tabs'] = sanitiseSentTabs(sentTabs, now);
    }
    return jsonEncode(out);
  }

  /// Parses and checks a payload. Null when it is not a version 1 Oxide payload.
  /// Every peer field is type/range checked per entry; a malformed entry
  /// (or field) is dropped/coerced, never passed through to storage or the UI.
  /// [nowMs] is injectable for tests; a `settingsAt` more than [maxClockSkewMs]
  /// in the future drops the settings (other data still syncs) so one skewed or
  /// hostile peer cannot wedge settings sync, and a within-skew future stamp is
  /// clamped to now so it is never stored as a future local change time.
  static SyncPeer? parse(String raw, {int? nowMs}) {
    try {
      if (raw.length > maxPayloadChars) return null;
      final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      final m = jsonDecode(raw);
      if (m is! Map || m['v'] != version) return null;
      final types = (m['types'] is List ? m['types'] as List : const [])
          .take(16)
          .whereType<String>()
          .where(SyncTypes.all.contains)
          .toSet();

      List<Map<String, dynamic>> rawItems(String key) {
        final list = m[key];
        if (list is! List) return const [];
        return list
            .whereType<Map>()
            .take(maxItems)
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }

      Map<String, dynamic>? settings;
      var settingsAt = 0;
      final rawAt = m['settingsAt'];
      if (m['settings'] is Map &&
          rawAt is num &&
          rawAt.isFinite &&
          rawAt >= 0) {
        final at = rawAt.toInt();
        if (at <= now + maxClockSkewMs) {
          // Only the allowlist, with each value validated.
          final clean = sanitiseSettings(
            Map<String, dynamic>.from(m['settings'] as Map),
          );
          if (clean.isNotEmpty) {
            settings = clean;
            settingsAt = at > now ? now : at;
          }
        }
        // else: future-dated beyond skew — settings dropped, settingsAt stays 0.
      }
      return SyncPeer(
        types: types,
        bookmarks: _sanitiseBookmarks(rawItems('bookmarks'), now),
        speedDials: _sanitiseDials(rawItems('speed_dial')),
        settings: settings,
        settingsAt: settingsAt,
        tabs: _sanitiseTabs(rawItems('tabs')),
        readingList: _sanitiseReading(rawItems('reading_list'), now),
        shieldExceptions: _sanitiseHosts(
          (m['shield_exceptions'] is List
                  ? m['shield_exceptions'] as List
                  : const [])
              .whereType<String>()
              .take(maxItems)
              .toList(),
        ),
        history: _sanitiseHistory(rawItems('history'), now),
        sentTabs: sanitiseSentTabs(rawItems('sent_tabs'), now),
        profile: m['profile'] is String
            ? _cap((m['profile'] as String).trim(), 40)
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  // ---- Validation helpers ----

  static const int maxPayloadChars = 10000000;
  static const int maxClockSkewMs = 5 * 60 * 1000;
  static const int maxUrlChars = 8192;
  static const int maxTitleChars = 512;
  static const int maxTabs = 100;

  static String _cap(String v, int max) =>
      v.length <= max ? v : String.fromCharCodes(v.runes.take(max));

  static String _str(Object? v, int max) => v is String ? _cap(v, max) : '';

  static List<Map<String, dynamic>> _sanitiseBookmarks(
    List<Map<String, dynamic>> items,
    int now,
  ) {
    final out = <Map<String, dynamic>>[];
    for (final b in items) {
      if (out.length >= maxItems) break;
      if (!isWebUrl(b['url']) || _isOnion(b['url'])) continue;
      final rawTags = b['tags'];
      final tags = <String>[];
      if (rawTags is List) {
        for (final t in rawTags) {
          if (tags.length >= 32) break;
          if (t is String && t.isNotEmpty && !tags.contains(_cap(t, 64))) {
            tags.add(_cap(t, 64));
          }
        }
      }
      final rawAt = b['at'];
      final at =
          rawAt is num &&
              rawAt.isFinite &&
              rawAt >= 0 &&
              rawAt <= now + maxClockSkewMs
          ? rawAt.toInt()
          : 0;
      out.add({
        'url': b['url'],
        'title': _str(b['title'], maxTitleChars),
        'folder': _str(b['folder'], 128),
        'tags': tags,
        'at': at,
      });
    }
    return out;
  }

  static const int maxHistorySync = 500;
  static const int maxReadingSync = 500;
  static const int maxShieldHosts = 1000;

  static int _at(Object? v, int now) =>
      v is num && v.isFinite && v >= 0 && v <= now + maxClockSkewMs
      ? v.toInt()
      : 0;

  /// Onion check with host normalisation: a trailing-dot spelling
  /// (`host.onion.`) is still an onion address and must never sync
  /// into a standard-tab surface.
  static bool _isOnion(Object? url) => url is String && isOnionUrlString(url);

  /// Reading list rows: URL/title/times only. Article text never syncs
  /// (size, and the peer must not plant reader content).
  static List<Map<String, dynamic>> _sanitiseReading(
    List<Map<String, dynamic>> items,
    int now,
  ) {
    final out = <Map<String, dynamic>>[];
    final seen = <Object?>{};
    for (final r in items) {
      if (out.length >= maxReadingSync) break;
      if (!isWebUrl(r['url']) || _isOnion(r['url']) || !seen.add(r['url'])) {
        continue;
      }
      out.add({
        'url': r['url'],
        'title': _str(r['title'], maxTitleChars),
        'at': _at(r['at'], now),
        if (r['readAt'] != null && _at(r['readAt'], now) > 0)
          'readAt': _at(r['readAt'], now),
      });
    }
    return out;
  }

  /// History rows: newest [maxHistorySync] only, web URLs, no onion.
  static List<Map<String, dynamic>> _sanitiseHistory(
    List<Map<String, dynamic>> items,
    int now,
  ) {
    final rows = <Map<String, dynamic>>[];
    final seen = <Object?>{};
    for (final h in items) {
      if (!isWebUrl(h['url']) || _isOnion(h['url']) || !seen.add(h['url'])) {
        continue;
      }
      rows.add({
        'url': h['url'],
        'title': _str(h['title'], maxTitleChars),
        'at': _at(h['at'], now),
      });
    }
    rows.sort((a, b) => (b['at'] as int).compareTo(a['at'] as int));
    return rows.take(maxHistorySync).toList();
  }

  static const int maxSentTabs = 20;

  /// Send-to-device rows (payload v1 `sent_tabs`): at most [maxSentTabs],
  /// deduped by id. Ids are required (the receiver dedupes on them across
  /// rounds), URLs are http/https only with no userinfo (via [isWebUrl])
  /// and never .onion, titles cap at [maxTitleChars], `from` at 64 chars.
  /// [cap] lets the local inbox reuse the same checks with its larger cap.
  static List<Map<String, dynamic>> sanitiseSentTabs(
    List<Map<String, dynamic>> items,
    int now, {
    int cap = maxSentTabs,
  }) {
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final s in items) {
      if (out.length >= cap) break;
      final rawId = s['id'];
      if (rawId is! String) continue;
      final id = rawId.trim();
      if (id.isEmpty || id.length > 64 || !seen.add(id)) continue;
      if (!isWebUrl(s['url']) || _isOnion(s['url'])) continue;
      out.add({
        'id': id,
        'url': s['url'],
        'title': _str(s['title'], maxTitleChars),
        'at': _at(s['at'], now),
        'from': _str(s['from'], 64),
      });
    }
    return out;
  }

  static final RegExp _hostRe = RegExp(
    r'^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$',
  );

  /// Shield-exception hosts: bare hostnames only — no scheme, port, path,
  /// wildcard, IP literal, or onion host can lower shields via a peer.
  static List<String> _sanitiseHosts(List<String> hosts) {
    final out = <String>[];
    for (final raw in hosts) {
      if (out.length >= maxShieldHosts) break;
      final host = raw.trim().toLowerCase();
      if (host.endsWith('.onion') || !_hostRe.hasMatch(host)) continue;
      if (RegExp(r'^[0-9.]+$').hasMatch(host)) continue;
      if (!out.contains(host)) out.add(host);
    }
    return out..sort();
  }

  static List<Map<String, dynamic>> _sanitiseTabs(
    List<Map<String, dynamic>> items,
  ) {
    final out = <Map<String, dynamic>>[];
    final seen = <Object?>{};
    for (final t in items) {
      if (out.length >= maxTabs) break;
      if (!isWebUrl(t['url']) || _isOnion(t['url']) || !seen.add(t['url'])) {
        continue;
      }
      out.add({'url': t['url'], 'title': _str(t['title'], maxTitleChars)});
    }
    return out;
  }

  static List<Map<String, dynamic>> _sanitiseDials(
    List<Map<String, dynamic>> items,
  ) {
    final out = <Map<String, dynamic>>[];
    for (final d in items) {
      if (out.length >= maxItems) break;
      final dial = normaliseSpeedDial(d);
      if (dial != null) out.add(dial);
    }
    return out;
  }

  /// Enum-valued allowlisted settings and the names the receiver can apply.
  /// `searxng`/`custom` engines are deliberately absent: their endpoint URL is
  /// device-local and never synced, so a peer must not switch this device to an
  /// engine whose address it did not (and cannot) supply.
  static const Map<String, Set<String>> _enumSettings = {
    'defaultEngine': {
      'duckduckgo',
      'startpage',
      'qwant',
      'mojeek',
      'ecosia',
      'google',
      'kagi',
      'wikipedia',
      'ddgOnion',
    },
    'privateEngine': {
      'duckduckgo',
      'startpage',
      'qwant',
      'mojeek',
      'ecosia',
      'google',
      'kagi',
      'wikipedia',
      'ddgOnion',
    },
    'torEngine': {
      'duckduckgo',
      'startpage',
      'qwant',
      'mojeek',
      'ecosia',
      'google',
      'kagi',
      'wikipedia',
      'ddgOnion',
    },
    'shieldLevel': {'aggressive', 'standard', 'disabled'},
    'httpsMode': {'strict', 'balanced', 'off'},
    'cookieBlocking': {'blockThirdParty', 'blockAll', 'crossSiteTrackers'},
    'themeMode': {'oledDark', 'pitchBlack', 'system'},
    // Accent: only the named accents below sync. The white and
    // custom accents (and customAccentHex, which is not
    // allowlisted) are NOT carried: they are dropped here and the
    // receiving device keeps its local accent. Carrying them is a
    // product decision, not a silent change.
    'accentColor': {
      'oxideEmber',
      'torViolet',
      'cobaltBlue',
      'emerald',
      'monochrome',
      'materialYou',
    },
    'tabLayout': {'grid2', 'compactList', 'cardStack'},
    'addressBarPosition': {'top', 'bottom'},
    'animationSpeed': {'full', 'fast', 'reduced'},
    'glassStyle': {'solid', 'subtle', 'vivid'},
  };

  static const Set<String> _boolSettings = {
    'antiFingerprinting',
    'fingerprintStrict',
    'globalPrivacyControl',
    'stripTrackingParams',
    'stripExif',
    'reduceMotion',
    'pullToRefresh',
    'swipeToSwitchTabs',
    'swipeDownOpensTabGrid',
    'showSearchSuggestions',
    'showShieldStatsOnHome',
    'showHomeButton',
    'filterEasyList',
    'filterEasyPrivacy',
    'filterFanboyAnnoyance',
    'filterPeterLowe',
    'filterPhishingDatabase',
    'filterUboBadware',
    'filterAutoUpdate',
    'shieldStandDownWithUblock',
    'extCookieDismiss',
    'extDarkMode',
    'extSponsorBlock',
    'extBypassPaywalls',
    'cookieAutoReject',
    'googleTranslateEnabled',
  };

  /// Core list ids the receiver knows (lib/services/filter_lists.dart).
  static const Set<String> _coreFilterIds = {
    'ubo_filters',
    'ubo_privacy',
    'ubo_quick_fixes',
    'ubo_unbreak',
    'brave_unbreak',
    'brave_specific',
    'brave_social',
    'brave_android_specific',
    'brave_firstparty',
  };

  /// Regional list ids the receiver knows (lib/services/filter_lists.dart).
  static const Set<String> _regionalIds = {
    'de',
    'fr',
    'it',
    'nl',
    'es',
    'ru',
    'zh',
  };

  /// Protective floors for the two settings where a peer value can
  /// weaken this device (same rule as the backup restore floor):
  /// cookie auto-reject `false` and Google Translate `true` (page
  /// text would go to Google) are dropped, keeping the local value.
  /// The strengthening values (auto-reject on, Google Translate off)
  /// sync normally. Weakening either stays a deliberate in-app
  /// choice on each device. Sending shares this sanitiser, so a
  /// weakening value never leaves a device either.
  static const Set<String> _protectiveBoolSettings = {'cookieAutoReject'};
  static const Set<String> _protectiveOffBoolSettings = {
    'googleTranslateEnabled',
  };

  /// Keeps only allowlisted settings whose value has the type/range the receiver
  /// applies; anything else is dropped. Used for both sending and
  /// receiving, so the two sides can never drift apart.
  static Map<String, dynamic> sanitiseSettings(Map<String, dynamic> settings) {
    final out = <String, dynamic>{};
    for (final key in SyncTypes.settingsAllowed) {
      if (!settings.containsKey(key)) continue;
      final e = MapEntry(key, settings[key]);
      final v = e.value;
      final enumValues = _enumSettings[e.key];
      if (enumValues != null) {
        // Brave Search was removed (25 Dec 2026): a peer still on it
        // migrates to DuckDuckGo instead of being dropped.
        final migrated = v == 'brave' ? 'duckduckgo' : v;
        if (migrated is String && enumValues.contains(migrated)) {
          out[e.key] = migrated;
        }
      } else if (_boolSettings.contains(e.key)) {
        if (v is bool &&
            !(v == false && _protectiveBoolSettings.contains(e.key)) &&
            !(v == true && _protectiveOffBoolSettings.contains(e.key))) {
          out[e.key] = v;
        }
      } else if (e.key == 'textScale') {
        // Model range is 0.80–2.00 (kPageTextScaleMin/Max); clamp, never trust.
        if (v is num && v.isFinite) {
          out[e.key] = v.toDouble().clamp(0.80, 2.00).toDouble();
        }
      } else if (e.key == 'coreFilterLists') {
        if (v is String && v.length <= 256) {
          final ids = <String>[];
          for (final id in v.split(',')) {
            final t = id.trim();
            if (_coreFilterIds.contains(t) && !ids.contains(t)) ids.add(t);
          }
          out[e.key] = ids.join(',');
        }
      } else if (e.key == 'regionalFilterLists') {
        if (v is String && v.length <= 256) {
          final ids = <String>[];
          for (final id in v.split(',')) {
            final t = id.trim();
            if (_regionalIds.contains(t) && !ids.contains(t)) ids.add(t);
          }
          out[e.key] = ids.join(',');
        }
      } else if (e.key == 'containerNames' ||
          e.key == 'containerColors' ||
          e.key == 'containerIcons') {
        // Exactly five slots. Names capped; colours/icons allowlisted to
        // the picker vocabularies (container_style.dart).
        const colors = {'blue', 'emerald', 'amber', 'violet', 'rose'};
        const icons = {
          'briefcase',
          'user',
          'shopping_bag',
          'landmark',
          'users',
          'house',
          'star',
          'gamepad_2',
          'plane',
          'heart',
        };
        const defaultColors = ['blue', 'emerald', 'amber', 'violet', 'rose'];
        const defaultIcons = [
          'briefcase',
          'user',
          'shopping_bag',
          'landmark',
          'users',
        ];
        if (v is List) {
          final items = <String>[];
          for (var slot = 0; slot < 5; slot++) {
            final raw = slot < v.length ? v[slot] : null;
            if (e.key == 'containerNames') {
              items.add(raw is String ? _cap(raw.trim(), 20) : '');
            } else if (e.key == 'containerColors') {
              items.add(
                raw is String && colors.contains(raw)
                    ? raw
                    : defaultColors[slot],
              );
            } else {
              items.add(
                raw is String && icons.contains(raw) ? raw : defaultIcons[slot],
              );
            }
          }
          out[e.key] = items;
        }
      }
      // Any future allowlisted key without a validator above is dropped until
      // one is added — fail closed rather than forwarding an unchecked value.
    }
    return out;
  }

  /// Deterministic short hash of a full URL (FNV-1a, 32-bit), for dial ids.
  static String _urlHash(String url) {
    var hash = 0x811c9dc5;
    for (final unit in url.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// Returns a speed dial with a non-empty id, a one-letter initial, and a colour (ARGB int).
  /// Missing fields are filled from the URL. Null when the URL is not a web address.
  /// The fallback id is derived from the full URL, not just the host, so
  /// two dials on one host (different paths) do not share an id.
  static Map<String, dynamic>? normaliseSpeedDial(Map<String, dynamic> d) {
    final url = d['url'];
    if (!isWebUrl(url) || _isOnion(url)) return null;
    final host = Uri.parse(url as String).host;
    final rawTitle = d['title'];
    final title = rawTitle is String && rawTitle.trim().isNotEmpty
        ? _cap(rawTitle.trim(), maxTitleChars)
        : host;
    final rawId = d['id'];
    final id = rawId is String && rawId.trim().isNotEmpty && rawId.length <= 64
        ? rawId.trim()
        : 'sync-$host-${_urlHash(url)}';
    final rawInitial = d['initial'];
    final initial = rawInitial is String && rawInitial.trim().isNotEmpty
        ? _firstLetter(rawInitial.trim())
        : _firstLetter(title);
    final rawColor = d['color'];
    final color = rawColor is int && rawColor >= 0 && rawColor <= 0xffffffff
        ? rawColor
        : 0xFFF4F4F6;
    return {
      'id': id,
      'title': title,
      'url': url,
      'initial': initial,
      'color': color,
      'pinned': d['pinned'] == true,
    };
  }

  static String _firstLetter(String text) {
    if (text.isEmpty) return '?';
    final first = String.fromCharCode(text.runes.first);
    return first.toUpperCase();
  }

  static SyncPlan plan({
    required SyncPeer peer,
    required Set<String> localTypes,
    required List<Map<String, dynamic>> localBookmarks,
    required List<Map<String, dynamic>> localSpeedDials,
    required int localSettingsAt,
    int? nowMs,
    List<Map<String, dynamic>> localReadingList = const [],
    Set<String> localShieldExceptions = const {},
    List<Map<String, dynamic>> localHistory = const [],
  }) {
    bool both(String t) => localTypes.contains(t) && peer.types.contains(t);
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;

    // Re-sanitise even though parse() already did: a SyncPeer can also be built
    // directly, and nothing unvalidated may reach storage.
    var bookmarks = <Map<String, dynamic>>[];
    if (both(SyncTypes.bookmarks)) {
      final known = localBookmarks.map((b) => b['url']).toSet();
      for (final b in _sanitiseBookmarks(peer.bookmarks, now)) {
        if (known.add(b['url'])) bookmarks.add(b);
      }
    }

    var dials = <Map<String, dynamic>>[];
    if (both(SyncTypes.speedDial)) {
      final knownUrls = localSpeedDials.map((d) => d['url']).toSet();
      final usedIds = <String>{
        for (final d in localSpeedDials)
          if (d['id'] is String) d['id'] as String,
      };
      for (final d in peer.speedDials) {
        final dial = normaliseSpeedDial(d);
        if (dial == null || !knownUrls.add(dial['url'])) continue;
        // A peer id (or fallback) that collides with an existing dial
        // is re-keyed deterministically from its URL, so pin/remove/edit by id
        // always affects exactly one dial. Suffixes break any remaining tie.
        var id = dial['id'] as String;
        if (usedIds.contains(id)) {
          final base =
              'sync-${Uri.parse(dial['url'] as String).host}-${_urlHash(dial['url'] as String)}';
          id = base;
          var n = 2;
          while (usedIds.contains(id)) {
            id = '$base-${n++}';
          }
          dial['id'] = id;
        }
        usedIds.add(id);
        dials.add(dial);
      }
    }

    Map<String, dynamic>? settings;
    var settingsAt = localSettingsAt;
    if (both(SyncTypes.settings) &&
        peer.settings != null &&
        peer.settingsAt > localSettingsAt &&
        peer.settingsAt <= now + maxClockSkewMs) {
      final clean = sanitiseSettings(peer.settings!);
      if (clean.isNotEmpty) {
        settings = clean;
        // Never store a future stamp as the local change time.
        settingsAt = peer.settingsAt > now ? now : peer.settingsAt;
      }
    }

    List<Map<String, dynamic>>? tabs;
    if (both(SyncTypes.tabs)) {
      tabs = _sanitiseTabs(peer.tabs);
    }

    // Reading list: union by URL; a peer read-state for a local unread
    // row is included so the merge can OR it in.
    var reading = <Map<String, dynamic>>[];
    if (both(SyncTypes.readingList)) {
      final localByUrl = {for (final r in localReadingList) r['url']: r};
      for (final r in _sanitiseReading(peer.readingList, now)) {
        final local = localByUrl[r['url']];
        if (local == null || (local['readAt'] == null && r['readAt'] != null)) {
          reading.add(r);
        }
      }
    }

    var shieldHosts = <String>[];
    if (both(SyncTypes.shieldExceptions)) {
      shieldHosts = _sanitiseHosts(peer.shieldExceptions)
          .where((h) => !localShieldExceptions.contains(h))
          .toList();
    }

    // History: rows that are new locally or newer than the local visit.
    var historyRows = <Map<String, dynamic>>[];
    if (both(SyncTypes.history)) {
      final localAt = {
        for (final h in localHistory)
          h['url']: h['at'] is num ? (h['at'] as num).toInt() : 0,
      };
      for (final h in _sanitiseHistory(peer.history, now)) {
        if ((localAt[h['url']] ?? -1) < (h['at'] as int)) {
          historyRows.add(h);
        }
      }
    }

    // Send-to-device: exposed only when both sides have it on; the
    // service dedupes by id against ids seen in earlier rounds.
    var sentTabs = <Map<String, dynamic>>[];
    if (both(SyncTypes.sendToDevice)) {
      sentTabs = sanitiseSentTabs(peer.sentTabs, now);
    }

    return SyncPlan(
      bookmarks: bookmarks,
      speedDials: dials,
      settings: settings,
      settingsAt: settingsAt,
      tabs: tabs,
      readingList: reading,
      shieldExceptions: shieldHosts,
      history: historyRows,
      sentTabs: sentTabs,
    );
  }
}
