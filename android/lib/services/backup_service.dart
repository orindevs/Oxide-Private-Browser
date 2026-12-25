// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:convert';

import '../models/reading_item.dart';
import '../models/tab_group.dart';
import 'customise_layout.dart';
import 'host_classification.dart';
import 'identity_shield.dart';
import 'sync_engine.dart';

/// Encrypted local backup envelope.
/// Pure Dart: building, parsing and validating the plaintext JSON that
/// rides the existing passphrase channel (`vaultExport`/`vaultImport`,
/// AES-256-GCM + PBKDF2 in native VaultTransfer). No storage, no UI.
/// Data-loss / trust rules baked in here:
/// - Settings pass an explicit allowlist in BOTH directions. Device-local
/// secrets and fetch addresses (Tor bridge lines, download folder,
/// custom search/filter URLs and rules, site/container domain maps,
/// mock-location coordinates, never-save list, login auto-sign-in)
/// never enter a backup and are never accepted from one, so a hostile
/// or stale file cannot weaken this device even with the passphrase.
/// - Every row is re-validated like sync peer input (style):
/// web URLs only, no embedded credentials, no .onion, capped counts
/// and string lengths. Malformed rows are dropped, never stored raw.
/// - The native file is hex-encoded ciphertext (2x plaintext) and the
/// restore read caps at 5 MB, so the plaintext envelope is capped at
/// [maxPlaintextChars]. Overflow trims reading-list article bodies
/// first, then oldest history, and reports exactly what was trimmed
/// so the UI can warn before writing — never a silent truncation.
/// - The vault is separate and optional (Phase 2, v2): when the user
/// opts in, logins ride as their own inner passphrase-encrypted blob
/// (`vault.blob`, same native AES-256-GCM/PBKDF2 channel, own salt/IV)
/// inside this envelope, never as plaintext rows. Without the opt-in
/// there is no vault section at all; the standalone .oxidevault
/// export also remains. NAS backups never offer the vault option.
class BackupService {
  BackupService._();

  static const String format = 'oxide-backup';
  static const int version = 2;

  /// Oldest envelope this build can restore (v1 = no vault section).
  static const int minVersion = 1;

  /// Canonical Phase 2 file name. Restore accepts any extension
  /// (content is sniffed after decryption), so legacy `.oxidebackup`
  /// files keep working.
  static String fileName(DateTime now) =>
      'oxide-backup-${now.toIso8601String().substring(0, 10)}.oxide';

  static bool isBackupFileName(String name) =>
      RegExp(r'^oxide-backup-[A-Za-z0-9._-]+\.(oxide|oxidebackup)$')
          .hasMatch(name) &&
      !name.contains('..');

  /// Cap for the inner vault blob (hex ciphertext). Keeps room for
  /// the rest of the envelope under [maxPlaintextChars].
  static const int maxVaultBlobChars = 1500000;
  static const int maxVaultEntries = 5000;

  /// ~2.3M chars plaintext -> ~4.6M chars hex ciphertext + JSON wrapper,
  /// safely under the 5 MB restore read cap.
  static const int maxPlaintextChars = 2300000;
  static const int maxBookmarks = 5000;
  static const int maxHistory = 2000;
  static const int maxSpeedDials = 500;
  static const int maxReadingItems = 500;
  static const int maxShieldOffHosts = 1000;

  /// Settings a backup may carry. Broader than the sync allowlist
  /// (this file is user-carried to their own phone) but still explicit.
  /// Anything not listed is excluded on export AND dropped on restore.
  static const Set<String> settingsAllowed = {
    // Search (engine names only; custom/SearXNG URLs stay local)
    'defaultEngine', 'privateEngine', 'torEngine',
    'showSearchSuggestions',
    'showLocalSuggestions',
    'showTopSites', 'showSpeedDialOnHome', 'showJumpBackIn',
    'deAmpLinks',
    'searchBangsEnabled',
    // Appearance
    'themeMode', 'accentColor', 'addressBarPosition', 'dockMode',
    'dockStyle',
    'toolbarShortcut',
    'showShieldStatsOnHome',
    'showHomeButton',
    'animationSpeed',
    'glassStyle', 'customAccentHex', 'customiseLayoutJson',
    'appLanguage', 'liteMode', 'backgroundPlay', 'updateReminderEnabled',
    // Tabs & navigation
    'tabLayout', 'autoCloseTabs', 'inactiveTabsAfter', 'sleepTabsAfter',
    'swipeToSwitchTabs',
    'swipeDownOpensTabGrid', 'edgeSwipeNavigation',
    'openLinksInBackground', 'newTabOpens', 'pullToRefresh',
    'externalLinkBehavior', 'blockAppDeepLinkHijacking', 'cleanShareQr',
    // Containers: names/colours/icons only, never domain rules
    'containerNames', 'containerColors', 'containerIcons',
    // Shields & privacy toggles (no custom lists/rules/addresses)
    'shieldLevel', 'filterEasyList', 'filterEasyPrivacy',
    'filterUboBadware',
    'coreFilterLists',
    'filterAutoUpdate',
    'shieldStandDownWithUblock',
    'filterFanboyAnnoyance',
    'filterPeterLowe',
    'filterPhishingDatabase',
    'regionalFilterLists', 'cookieBlocking', 'cookieAutoReject',
    'stripTrackingParams',
    'blockCnameCloaking', 'blockBounceTracking', 'httpsMode',
    'encryptedDns', 'strictDns', 'encryptedDnsProvider',
    'autoRedirectOnion', 'webrtcPolicy', 'blockScreenshotsPrivate',
    'globalPrivacyControl', 'blockLocalNetworkAccess', 'standardDiskCache',
    'torSecurityLevel', 'rdapWhoisEnabled', 'virusTotalEnabled',
    // Anti-fingerprinting
    'antiFingerprinting', 'fpCanvasNoise', 'fpWebglSpoof',
    'fpAudioNoise', 'fpFontProtection', 'fpHardwareNormalize',
    'fpTimezoneUtc', 'fingerprintStrict',
    'identityPreset', 'fpDeviceModel', 'identityDeviceId',
    'identityUaStyle', 'fpScreen', 'identityScreenWidth',
    'identityScreenHeight', 'identityScreenDpr', 'fpLanguage',
    'identityLanguage', 'fpBattery', 'fpHideExtensions', 'fpNavigator',
    'fpMediaDevices', 'fpSpeechVoices',
    // Site defaults
    'siteLocation', 'siteCamera', 'siteMic', 'siteNotifications',
    'siteJavaScript', 'sitePopupsBlocked', 'siteClipboardBlocked',
    'siteAutoplay', 'siteDrm', 'siteDesktopDefault', 'siteSensorsBlocked',
    // Downloads (folder path stays local)
    'askWhereToSave', 'stripExif', 'wifiOnlyLargeDownloads',
    'parallelDownloader', 'downloadViaTor',
    // Extensions & accessibility
    'extDarkMode', 'extSponsorBlock', 'extCookieDismiss',
    'extBypassPaywalls', 'googleTranslateEnabled',
    'textScale', 'forceEnableZoom', 'translateTargetLanguage',
    'highContrastFocus', 'fontInflation', 'reduceMotion',
    'pageScrollbars', 'showReaderButton', 'simplifiedTabList',
  };

  /// Named exclusions, for UI copy and tests. Not exhaustive: the
  /// allowlist above is the authority; this documents the intent.
  static const Set<String> settingsExcluded = {
    'hasCompletedOnboarding',
    'searxngUrl',
    'customSearchName',
    'customSearchUrl',
    'customFilterUrls',
    'customRules',
    'torActivation',
    'torPrewarmOnLaunch',
    'torBridge',
    'torBridgeLines',
    'torCircuitIdleTimeout',
    'downloadLocation',
    'siteOverridesJson',
    'containerDomainsJson',
    'neverSaveSites',
    'autoShredDomains',
    'passwordSaveMode',
    'autoSignIn',
    'lockPrivateTabs',
    'burnOnExit',
    'devConsole',
    'locationMode',
    'mockPlace',
    'mockLatitude',
    'mockLongitude',
    'mockTimezone',
    'mockJitterKm',
    'mockTimezoneMatch',
    'blockMotionSensors',
    // Secrets / fetch addresses / per-domain maps / device state:
    'virusTotalApiKey',
    'customDnsUrl',
    'siteBoostsJson',
    'notificationPermissionAsked',
  };

  static const Set<String> _boolSettings = {
    'showSearchSuggestions',
    'showLocalSuggestions',
    'searchBangsEnabled',
    'showShieldStatsOnHome',
    'showHomeButton',
    'swipeToSwitchTabs',
    'swipeDownOpensTabGrid',
    'edgeSwipeNavigation',
    'openLinksInBackground',
    'pullToRefresh',
    'blockAppDeepLinkHijacking',
    'cleanShareQr',
    'filterEasyList',
    'filterEasyPrivacy',
    'filterUboBadware',
    'filterFanboyAnnoyance',
    'filterPeterLowe',
    'filterPhishingDatabase',
    'filterAutoUpdate',
    'shieldStandDownWithUblock',
    'stripTrackingParams',
    'blockCnameCloaking',
    'blockBounceTracking',
    'encryptedDns',
    'strictDns',
    'autoRedirectOnion',
    'blockScreenshotsPrivate',
    'globalPrivacyControl',
    'blockLocalNetworkAccess',
    'standardDiskCache',
    'antiFingerprinting',
    'fpCanvasNoise',
    'fpWebglSpoof',
    'fpAudioNoise',
    'fpFontProtection',
    'fpHardwareNormalize',
    'fpTimezoneUtc',
    'fingerprintStrict',
    'fpDeviceModel',
    'fpScreen',
    'fpLanguage',
    'fpBattery',
    'fpHideExtensions',
    'fpNavigator',
    'fpMediaDevices',
    'fpSpeechVoices',
    'siteJavaScript',
    'sitePopupsBlocked',
    'siteClipboardBlocked',
    'siteSensorsBlocked',
    'askWhereToSave',
    'stripExif',
    'wifiOnlyLargeDownloads',
    'parallelDownloader',
    'downloadViaTor',
    'extDarkMode',
    'extSponsorBlock',
    'extCookieDismiss',
    'extBypassPaywalls',
    'cookieAutoReject',
    'googleTranslateEnabled',
    'forceEnableZoom',
    'highContrastFocus',
    'fontInflation',
    'reduceMotion',
    'pageScrollbars',
    'showReaderButton',
    'simplifiedTabList',
    'showSpeedDialOnHome',
    'showJumpBackIn',
    'liteMode',
    'backgroundPlay',
    'updateReminderEnabled',
    'rdapWhoisEnabled',
    'virusTotalEnabled',
  };

  /// Enum/string settings and the values a restore may apply. Engine
  /// values exclude searxng/custom: their endpoint URL is device-local
  /// and never in the backup, so a restore must not select them.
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
    'themeMode': {'oledDark', 'pitchBlack', 'system'},
    // Accent: every accent is carried (Phase 2 "all"); the custom
    // hue rides in customAccentHex, validated as #RRGGBB below.
    'accentColor': {
      'oxideEmber',
      'torViolet',
      'cobaltBlue',
      'emerald',
      'monochrome',
      'white',
      'materialYou',
      'custom',
    },
    'appLanguage': {
      'english',
      'spanish',
      'arabic',
      'french',
      'german',
      'hindi',
      'portuguese',
      'italian',
      'japanese',
      'korean',
      'chinese',
      'russian',
      'turkish',
      'indonesian',
      'urdu',
      'bengali',
    },
    'torSecurityLevel': {'standard', 'safer', 'safest'},
    'addressBarPosition': {'top', 'bottom'},
    'dockMode': {'alwaysVisible', 'autoHideOnScroll', 'minimalist'},
    'dockStyle': {'floating', 'docked'},
    'toolbarShortcut': {'none', 'bookmark', 'share', 'downloads', 'reader'},
    'animationSpeed': {'full', 'fast', 'reduced'},
    'glassStyle': {'solid', 'subtle', 'vivid'},
    'tabLayout': {'grid2', 'compactList', 'cardStack'},
    'autoCloseTabs': {
      'never',
      'after1Day',
      'after7Days',
      'after30Days',
      'after90Days',
    },
    'inactiveTabsAfter': {'never', 'after7Days', 'after21Days', 'after30Days'},
    'sleepTabsAfter': {
      'never',
      'after30Minutes',
      'after1Hour',
      'after6Hours',
      'after24Hours',
    },
    'newTabOpens': {'speedDialHome', 'blankPage'},
    'externalLinkBehavior': {
      'newPrivateTab',
      'standardTab',
      'askEveryTime',
      'newTorTab',
    },
    'shieldLevel': {'aggressive', 'standard', 'disabled'},
    'cookieBlocking': {'blockThirdParty', 'blockAll', 'crossSiteTrackers'},
    'httpsMode': {'strict', 'balanced', 'off'},
    'encryptedDnsProvider': {
      'cloudflare',
      'quad9',
      'mullvad',
      'mullvadAdblock',
      'adguard',
      'adguardUnfiltered',
      'controlD',
      'controlDAds',
      'nextDns',
      'google',
      'openDns',
      'wikimedia',
      'custom',
    },
    'webrtcPolicy': {'Disable Non-Proxied UDP', 'Default', 'Disable'},
    'siteLocation': {'Blocked', 'Ask first', 'Allowed'},
    'siteCamera': {'Blocked', 'Ask first', 'Allowed'},
    'siteMic': {'Blocked', 'Ask first', 'Allowed'},
    'siteNotifications': {'Blocked', 'Ask first', 'Allowed'},
    'siteAutoplay': {'Blocked', 'Ask first', 'Allowed'},
    'siteDrm': {'Blocked', 'Ask first', 'Allowed'},
    'siteDesktopDefault': {'Mobile', 'Desktop'},
    'identityPreset': {'balanced', 'maximum', 'custom'},
    'identityUaStyle': {'firefox', 'chrome'},
  };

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

  static const Set<String> _regionalIds = {
    'de',
    'fr',
    'it',
    'nl',
    'es',
    'ru',
    'zh',
  };

  /// Enum values that weaken protection. A restore never applies
  /// them: the current local value survives, so a hostile or stale
  /// backup cannot silently turn shields/HTTPS off or grant site
  /// permissions even with the passphrase. (Export drops them too,
  /// since both directions share this sanitiser.)
  static const Map<String, Set<String>> _weakeningEnumValues = {
    'shieldLevel': {'disabled'},
    'httpsMode': {'off'},
    'cookieBlocking': {'crossSiteTrackers'},
    'webrtcPolicy': {'Default'},
    'siteLocation': {'Allowed'},
    'siteCamera': {'Allowed'},
    'siteMic': {'Allowed'},
    'siteNotifications': {'Allowed'},
    'siteAutoplay': {'Allowed'},
    'siteDrm': {'Allowed'},
    // Default is safer; a backup must not lower Tor security.
    'torSecurityLevel': {'standard'},
  };

  /// Protective toggles where `false` weakens protection; a restore
  /// carrying `false` for one of these is dropped, keeping the local
  /// value. Turning a protection off stays a deliberate in-app choice.
  static const Set<String> _protectiveBoolSettings = {
    'filterEasyList',
    'filterEasyPrivacy',
    'filterUboBadware',
    'filterFanboyAnnoyance',
    'filterPeterLowe',
    'filterPhishingDatabase',
    'stripTrackingParams',
    'blockCnameCloaking',
    'blockBounceTracking',
    'encryptedDns',
    'strictDns',
    'autoRedirectOnion',
    'blockScreenshotsPrivate',
    'globalPrivacyControl',
    'blockLocalNetworkAccess',
    'antiFingerprinting',
    'fpCanvasNoise',
    'fpWebglSpoof',
    'fpAudioNoise',
    'fpFontProtection',
    'fpHardwareNormalize',
    'fpTimezoneUtc',
    'fingerprintStrict',
    'fpDeviceModel',
    'fpScreen',
    'fpLanguage',
    'fpBattery',
    'fpHideExtensions',
    'fpNavigator',
    'fpMediaDevices',
    'fpSpeechVoices',
    'sitePopupsBlocked',
    'siteClipboardBlocked',
    'siteSensorsBlocked',
    'stripExif',
    // Auto-rejecting cookie banners is a protection: a restore
    // carrying `false` must not weaken it on this device.
    'cookieAutoReject',
  };

  /// Toggles where `true` weakens protection; a restore carrying
  /// `true` is dropped, keeping the local value (the mirror of
  /// [_protectiveBoolSettings]). Google Translate sends page text to
  /// Google, so a backup can carry the opt-out (`false`) but can
  /// never force it on. Turning it on stays a deliberate in-app
  /// choice. Export shares this sanitiser, so a weakening value
  /// never enters a backup either.
  static const Set<String> _protectiveOffBoolSettings = {
    'googleTranslateEnabled',
    // Disk cache on leaves standard-tab traces on disk; a backup may
    // carry the opt-out (`false`), never force it back on.
    'standardDiskCache',
    // Both send site data to a third party when on; a backup may
    // carry the opt-out, never force them on.
    'rdapWhoisEnabled',
    'virusTotalEnabled',
  };

  /// Keeps only allowlisted settings with a valid type/value. Invalid
  /// values are dropped (current local value survives), never coerced
  /// to a default that would overwrite the user's setting.
  /// Privacy-weakening values are dropped the same way (see
  /// [_weakeningEnumValues] / [_protectiveBoolSettings]).
  static Map<String, dynamic> sanitiseSettings(Map<String, dynamic> settings) {
    final out = <String, dynamic>{};
    for (final key in settingsAllowed) {
      if (!settings.containsKey(key)) continue;
      final v = settings[key];
      final enumValues = _enumSettings[key];
      if (enumValues != null) {
        // Brave Search was removed (25 Dec 2026): an old backup still
        // naming it restores as DuckDuckGo instead of being dropped.
        final migrated = v == 'brave' ? 'duckduckgo' : v;
        if (migrated is String &&
            enumValues.contains(migrated) &&
            !(_weakeningEnumValues[key]?.contains(migrated) ?? false)) {
          out[key] = migrated;
        }
      } else if (_boolSettings.contains(key)) {
        if (v is bool &&
            !(v == false && _protectiveBoolSettings.contains(key)) &&
            !(v == true && _protectiveOffBoolSettings.contains(key))) {
          out[key] = v;
        }
      } else if (key == 'identityDeviceId') {
        if (v is String && kIdentityDevices.any((d) => d.id == v)) {
          out[key] = v;
        }
      } else if (key == 'identityLanguage') {
        if (v is String && kIdentityLanguages.any((l) => l.code == v)) {
          out[key] = v;
        }
      } else if (key == 'identityScreenWidth' ||
          key == 'identityScreenHeight') {
        if (v is num && v.isFinite) out[key] = v.toInt().clamp(0, 4000);
      } else if (key == 'identityScreenDpr') {
        if (v is num && v.isFinite) {
          out[key] = v.toDouble().clamp(0.0, 5.0).toDouble();
        }
      } else if (key == 'textScale') {
        if (v is num && v.isFinite) {
          out[key] = v.toDouble().clamp(0.80, 2.00).toDouble();
        }
      } else if (key == 'coreFilterLists') {
        if (v is String && v.length <= 256) {
          final ids = <String>[];
          for (final id in v.split(',')) {
            final t = id.trim();
            if (_coreFilterIds.contains(t) && !ids.contains(t)) ids.add(t);
          }
          // An empty core list would switch every core filter off.
          if (ids.isNotEmpty) out[key] = ids.join(',');
        }
      } else if (key == 'regionalFilterLists') {
        if (v is String && v.length <= 256) {
          final ids = <String>[];
          for (final id in v.split(',')) {
            final t = id.trim();
            if (_regionalIds.contains(t) && !ids.contains(t)) ids.add(t);
          }
          out[key] = ids.join(',');
        }
      } else if (key == 'customAccentHex') {
        if (v is String) {
          final m = RegExp(r'^#?([0-9a-fA-F]{6})$').firstMatch(v.trim());
          if (m != null) out[key] = '#${m.group(1)!.toUpperCase()}';
        }
      } else if (key == 'translateTargetLanguage') {
        if (v is String &&
            (v.isEmpty ||
                RegExp(r'^[a-z]{2,3}(-[A-Za-z]{2,4})?$').hasMatch(v))) {
          out[key] = v;
        }
      } else if (key == 'customiseLayoutJson') {
        final clean = _sanitiseLayout(v);
        if (clean != null) out[key] = clean;
      } else if (key == 'containerNames' ||
          key == 'containerColors' ||
          key == 'containerIcons') {
        if (v is List) {
          final items = <String>[];
          for (final e in v.take(5)) {
            if (e is! String || e.length > 64) {
              items.clear();
              break;
            }
            items.add(e);
          }
          if (items.isNotEmpty) out[key] = items;
        }
      }
      // Any allowlisted key without a validator is dropped: fail closed.
    }
    return out;
  }

  static bool _isBackupUrl(Object? url) {
    if (!SyncEngine.isWebUrl(url)) return false;
    return !isOnionHost(Uri.parse(url as String).host);
  }

  static String _cap(String v, int max) =>
      v.length <= max ? v : String.fromCharCodes(v.runes.take(max));

  static String _str(Object? v, int max) => v is String ? _cap(v, max) : '';

  static int _at(Object? v, int now) {
    if (v is num && v.isFinite && v >= 0 && v <= now + 86400000) {
      return v.toInt();
    }
    return 0;
  }

  static List<Map<String, dynamic>> _sanitiseBookmarks(
    List<Map<String, dynamic>> items,
    int now,
  ) {
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final b in items) {
      if (out.length >= maxBookmarks) break;
      if (!_isBackupUrl(b['url']) || !seen.add(b['url'] as String)) continue;
      final tags = <String>[];
      if (b['tags'] is List) {
        for (final t in b['tags'] as List) {
          if (tags.length >= 32) break;
          if (t is String && t.isNotEmpty && !tags.contains(_cap(t, 64))) {
            tags.add(_cap(t, 64));
          }
        }
      }
      out.add({
        'url': b['url'],
        'title': _str(b['title'], 512),
        'folder': _str(b['folder'], 128),
        'tags': tags,
        'at': _at(b['at'], now),
      });
    }
    return out;
  }

  static List<Map<String, dynamic>> _sanitiseHistory(
    List<Map<String, dynamic>> items,
    int now,
  ) {
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final h in items) {
      if (out.length >= maxHistory) break;
      if (!_isBackupUrl(h['url']) || !seen.add(h['url'] as String)) continue;
      out.add({
        'url': h['url'],
        'title': _str(h['title'], 512),
        'at': _at(h['at'], now),
      });
    }
    // Newest first, matching DataStore history order.
    out.sort((a, b) => (b['at'] as int).compareTo(a['at'] as int));
    return out;
  }

  static List<Map<String, dynamic>> _sanitiseDials(
    List<Map<String, dynamic>> items,
  ) {
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final d in items) {
      if (out.length >= maxSpeedDials) break;
      if (!_isBackupUrl(d['url'])) continue;
      final dial = SyncEngine.normaliseSpeedDial(d);
      if (dial == null || !seen.add(dial['url'] as String)) continue;
      out.add(dial);
    }
    return out;
  }

  static List<Map<String, dynamic>> _sanitiseGroups(
    List<Map<String, dynamic>> items,
  ) {
    final out = <Map<String, dynamic>>[];
    final seenIds = <String>{};
    for (final g in items) {
      if (out.length >= kMaxTabGroups) break;
      final group = TabGroup.tryFromJson(g);
      if (group == null || group.id.length > 64) continue;
      if (!seenIds.add(group.id)) continue;
      final saved = [
        for (final s in group.saved)
          if (_isBackupUrl(s.url))
            {
              'url': s.url,
              'title': _cap(s.title, 512),
              'at': s.savedAt.millisecondsSinceEpoch,
            },
      ];
      out.add({
        'id': group.id,
        'name': group.name,
        'color': group.colorValue,
        'collapsed': group.collapsed,
        'saved': saved,
      });
    }
    return out;
  }

  static List<Map<String, dynamic>> _sanitiseReading(
    List<Map<String, dynamic>> items, {
    required bool includeArticleBodies,
  }) {
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final r in items) {
      if (out.length >= maxReadingItems) break;
      final item = ReadingItem.tryFromJson(r);
      if (item == null || !_isBackupUrl(item.url)) continue;
      if (!seen.add(item.url)) continue;
      out.add({
        'url': item.url,
        'title': _cap(item.title, 512),
        'at': item.savedAt,
        if (item.readAt != null) 'readAt': item.readAt,
        if (includeArticleBodies && item.articleJson != null)
          'article': item.articleJson,
      });
    }
    return out;
  }

  static List<String> _sanitiseShieldOff(List<String> hosts) {
    final out = <String>[];
    final seen = <String>{};
    for (final h in hosts) {
      if (out.length >= maxShieldOffHosts) break;
      final host = h.trim().toLowerCase();
      if (host.isEmpty || host.length > 253) continue;
      if (host.contains('/') || host.contains(':') || host.contains(' ')) {
        continue;
      }
      if (isOnionHost(host)) continue;
      if (!RegExp(r'^[a-z0-9.-]+$').hasMatch(host)) continue;
      if (seen.add(host)) out.add(host);
    }
    out.sort();
    return out;
  }

  /// Layout JSON: only the four known lists, only known item ids.
  static String? _sanitiseLayout(Object? v) {
    if (v is! String || v.length > 4096) return null;
    try {
      final m = jsonDecode(v);
      if (m is! Map) return null;
      List<String> ids(String key, List<String> known) {
        final raw = m[key];
        if (raw is! List) return const [];
        final out = <String>[];
        for (final e in raw) {
          if (e is String && known.contains(e) && !out.contains(e)) {
            out.add(e);
          }
        }
        return out;
      }

      return jsonEncode({
        'toolbarOrder': ids('toolbarOrder', kToolbarItemIds),
        'toolbarHidden': ids('toolbarHidden', kToolbarItemIds),
        'menuOrder': ids('menuOrder', kMenuItemIds),
        'menuHidden': ids('menuHidden', kMenuItemIds),
      });
    } catch (_) {
      return null;
    }
  }

  /// A vault section is only ever the native inner-encrypted blob:
  /// shape-checked here, decrypted (and tag-verified) natively.
  static bool isVaultBlob(Object? v) {
    if (v is! String || v.isEmpty || v.length > maxVaultBlobChars) {
      return false;
    }
    try {
      final m = jsonDecode(v);
      return m is Map &&
          m['format'] == 'oxide-vault' &&
          m['version'] == 1 &&
          m['data'] is String &&
          (m['data'] as String).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Builds the plaintext envelope. [includeHistory] is opt-in (history
  /// is the most sensitive section). Returns the JSON plus a report of
  /// any size trimming, so the UI warns instead of truncating silently.
  static BackupBuild build({
    required List<Map<String, dynamic>> bookmarks,
    required List<Map<String, dynamic>> history,
    required bool includeHistory,
    required List<Map<String, dynamic>> speedDials,
    required List<Map<String, dynamic>> tabGroups,
    required List<Map<String, dynamic>> readingList,
    required List<String> siteShieldOff,
    required Map<String, dynamic> settings,
    required int now,
    String? vaultBlob,
    int vaultCount = 0,
  }) {
    final includeVault =
        isVaultBlob(vaultBlob) &&
        vaultCount > 0 &&
        vaultCount <= maxVaultEntries;
    var reading = _sanitiseReading(readingList, includeArticleBodies: true);
    var hist = includeHistory
        ? _sanitiseHistory(history, now)
        : const <Map<String, dynamic>>[];
    var articleBodiesDropped = 0;
    var historyDropped = 0;

    String encode() => jsonEncode({
      'format': format,
      'version': version,
      'exportedAt': now,
      'bookmarks': _sanitiseBookmarks(bookmarks, now),
      if (includeHistory) 'history': hist,
      'speedDials': _sanitiseDials(speedDials),
      'tabGroups': _sanitiseGroups(tabGroups),
      'readingList': reading,
      'siteShieldOff': _sanitiseShieldOff(siteShieldOff),
      'settings': sanitiseSettings(settings),
      if (includeVault) 'vault': {'blob': vaultBlob, 'count': vaultCount},
    });

    var json = encode();
    if (json.length > maxPlaintextChars) {
      // Article bodies are re-extractable; drop them before history.
      final before = reading.where((r) => r.containsKey('article')).length;
      if (before > 0) {
        reading = _sanitiseReading(readingList, includeArticleBodies: false);
        articleBodiesDropped = before;
        json = encode();
      }
    }
    while (json.length > maxPlaintextChars && hist.isNotEmpty) {
      // Drop oldest quarter (at least one) until it fits.
      final drop = (hist.length / 4).ceil().clamp(1, hist.length);
      hist = hist.sublist(0, hist.length - drop);
      historyDropped += drop;
      json = encode();
    }
    return BackupBuild(
      json: json,
      fits: json.length <= maxPlaintextChars,
      articleBodiesDropped: articleBodiesDropped,
      historyDropped: historyDropped,
    );
  }

  /// Parses and validates a decrypted envelope. Null when it is not a
  /// supported Oxide backup or is oversized/truncated. Sections that
  /// are absent stay null (not selected / not in file); present but
  /// malformed sections sanitise to empty rather than failing the
  /// whole restore.
  /// [allowSiteShieldOffRestore] must be set only after the user has
  /// been shown the actual hosts whose shields would be lowered.
  /// Without it the section parses to empty: a restore preview that
  /// shows only a count is not informed consent to exempt
  /// attacker-chosen hosts, so additions are dropped by default.
  static BackupData? parse(
    String raw, {
    int? nowMs,
    bool allowSiteShieldOffRestore = false,
  }) {
    try {
      if (raw.length > maxPlaintextChars) return null;
      final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      final m = jsonDecode(raw);
      if (m is! Map) return null;
      final v = m['version'];
      if (m['format'] != format || v is! num || v < minVersion || v > version) {
        return null;
      }
      final exportedAt = m['exportedAt'];
      if (exportedAt is! num || !exportedAt.isFinite || exportedAt < 0) {
        return null;
      }

      List<Map<String, dynamic>>? section(String key) {
        if (!m.containsKey(key)) return null;
        final list = m[key];
        if (list is! List) return const [];
        return list
            .whereType<Map>()
            .take(6000)
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }

      final bookmarks = section('bookmarks');
      final history = section('history');
      final dials = section('speedDials');
      final groups = section('tabGroups');
      final reading = section('readingList');
      final shieldRaw = m['siteShieldOff'];
      final settingsRaw = m['settings'];
      final vaultRaw = m['vault'];
      final vaultBlob = vaultRaw is Map && isVaultBlob(vaultRaw['blob'])
          ? vaultRaw['blob'] as String
          : null;
      final vaultCountRaw = vaultRaw is Map ? vaultRaw['count'] : null;
      final vaultCount =
          vaultBlob != null &&
              vaultCountRaw is num &&
              vaultCountRaw > 0 &&
              vaultCountRaw <= maxVaultEntries
          ? vaultCountRaw.toInt()
          : 0;

      return BackupData(
        exportedAt: exportedAt.toInt(),
        bookmarks: bookmarks == null
            ? null
            : _sanitiseBookmarks(bookmarks, now),
        history: history == null ? null : _sanitiseHistory(history, now),
        speedDials: dials == null ? null : _sanitiseDials(dials),
        tabGroups: groups == null ? null : _sanitiseGroups(groups),
        readingList: reading == null
            ? null
            : _sanitiseReading(reading, includeArticleBodies: true),
        siteShieldOff: shieldRaw == null
            ? null
            : allowSiteShieldOffRestore
            ? _sanitiseShieldOff(
                shieldRaw is List
                    ? shieldRaw.whereType<String>().toList()
                    : const [],
              )
            : const <String>[],
        settings: settingsRaw is Map
            ? sanitiseSettings(Map<String, dynamic>.from(settingsRaw))
            : null,
        vaultBlob: vaultCount > 0 ? vaultBlob : null,
        vaultCount: vaultCount,
      );
    } catch (_) {
      return null;
    }
  }
}

class BackupBuild {
  final String json;
  final bool fits;
  final int articleBodiesDropped;
  final int historyDropped;
  const BackupBuild({
    required this.json,
    required this.fits,
    this.articleBodiesDropped = 0,
    this.historyDropped = 0,
  });
}

/// A validated backup, ready for preview. Null section = not in file.
class BackupData {
  final int exportedAt;
  final List<Map<String, dynamic>>? bookmarks;
  final List<Map<String, dynamic>>? history;
  final List<Map<String, dynamic>>? speedDials;
  final List<Map<String, dynamic>>? tabGroups;
  final List<Map<String, dynamic>>? readingList;
  final List<String>? siteShieldOff;
  final Map<String, dynamic>? settings;

  /// Inner-encrypted logins section (separate/opt-in), if present.
  final String? vaultBlob;
  final int vaultCount;

  const BackupData({
    required this.exportedAt,
    this.bookmarks,
    this.history,
    this.speedDials,
    this.tabGroups,
    this.readingList,
    this.siteShieldOff,
    this.settings,
    this.vaultBlob,
    this.vaultCount = 0,
  });

  bool get isEmpty =>
      (bookmarks?.isEmpty ?? true) &&
      (history?.isEmpty ?? true) &&
      (speedDials?.isEmpty ?? true) &&
      (tabGroups?.isEmpty ?? true) &&
      (readingList?.isEmpty ?? true) &&
      (siteShieldOff?.isEmpty ?? true) &&
      (settings?.isEmpty ?? true) &&
      vaultBlob == null;
}

/// What the user chose in the restore preview.
class BackupSelection {
  final bool bookmarks;
  final bool history;
  final bool historyReplace;
  final bool speedDials;
  final bool tabGroups;
  final bool readingList;
  final bool siteShieldOff;
  final bool settings;
  final bool vault;

  const BackupSelection({
    this.bookmarks = true,
    this.history = true,
    this.historyReplace = false,
    this.speedDials = true,
    this.tabGroups = true,
    this.readingList = true,
    this.siteShieldOff = true,
    this.settings = true,
    this.vault = false,
  });
}
