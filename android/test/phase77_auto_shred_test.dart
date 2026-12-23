// Phase 77 (21 Dec 2026): Block Local Network Access and Auto-Shred Sites.
// Pure logic tests (no native GeckoView): settings defaults and JSON, list entries, and the shred decision.
// Native behaviour (Gecko LNA, clearDataFromBaseDomain) is NOT run here. It needs a device.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/auto_shred.dart';

void main() {
  group('defaults', () {
    test('both features are off and the shred list is empty after install', () {
      const s = SettingsState();
      expect(s.blockLocalNetworkAccess, isFalse);
      expect(s.autoShredDomains, isEmpty);
    });

    test('both fields survive a JSON round trip', () {
      const base = SettingsState();
      final on = base.copyWith(
        blockLocalNetworkAccess: true,
        autoShredDomains: const ['example.com', 'news.org'],
      );
      final back = settingsStateFromJson(on.toJson(), base);
      expect(back.blockLocalNetworkAccess, isTrue);
      expect(back.autoShredDomains, ['example.com', 'news.org']);
    });
  });

  group('autoShredEntry', () {
    test('normalises a typed address to a host without www', () {
      expect(autoShredEntry('https://www.Example.com/path?q=1'), 'example.com');
      expect(autoShredEntry('example.com'), 'example.com');
    });

    test('rejects text that is not a web address', () {
      expect(autoShredEntry(''), isNull);
      expect(autoShredEntry('not a site'), isNull);
    });
  });

  group('autoShredDomainFor', () {
    test('a base-domain entry covers its sub-domains', () {
      expect(
        autoShredDomainFor('news.example.com', ['example.com']),
        'example.com',
      );
      expect(autoShredDomainFor('example.com', ['example.com']), 'example.com');
    });

    test(
      'does not match a different site that only ends with the same letters',
      () {
        expect(autoShredDomainFor('notexample.com', ['example.com']), isNull);
      },
    );

    test('empty host matches nothing', () {
      expect(autoShredDomainFor('', ['example.com']), isNull);
    });
  });

  group('autoShredTarget', () {
    test('nothing is shredded while the list is empty', () {
      expect(
        autoShredTarget(
          closedHost: 'example.com',
          domains: const [],
          openHosts: const [],
        ),
        isNull,
      );
    });

    test('a listed site whose last tab closed is shredded', () {
      expect(
        autoShredTarget(
          closedHost: 'news.example.com',
          domains: const ['example.com'],
          openHosts: const ['other.org'],
        ),
        'example.com',
      );
    });

    test('an open tab on the same base domain blocks the shred', () {
      expect(
        autoShredTarget(
          closedHost: 'news.example.com',
          domains: const ['example.com'],
          openHosts: const ['example.com'],
        ),
        isNull,
      );
    });

    test('an unlisted site is never shredded', () {
      expect(
        autoShredTarget(
          closedHost: 'other.org',
          domains: const ['example.com'],
          openHosts: const [],
        ),
        isNull,
      );
    });
  });

  group('wiring (source pins, positive only)', () {
    test('the native channel name matches on both sides of the bridge', () {
      final dart = File('lib/services/platform_service.dart')
          .readAsStringSync();
      final kt = File(
        'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
      ).readAsStringSync();
      expect(dart, contains("_invoke('clearSiteData'"));
      expect(kt, contains('"clearSiteData" ->'));
    });

    test('auto-shred clears cookies, storage and caches, not permissions', () {
      final ge = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      ).readAsStringSync();
      // Round 3 (item 5): the clear reports through a callback. The body runs to the next function.
      final start = ge.indexOf('fun clearSiteData(domain: String, report:');
      expect(start, greaterThan(0));
      final end = ge.indexOf('\n    fun ', start + 10);
      expect(end, greaterThan(start));
      final body = ge.substring(start, end);
      expect(body, contains('COOKIE_FLAG or DOM_STORAGE_FLAG or CACHE_FLAGS'));
      expect(body, isNot(contains('PERMISSIONS')));
    });

    test('local network access reaches Gecko through the runtime settings', () {
      final ge = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      ).readAsStringSync();
      expect(ge, contains('rt.settings.setLnaEnabled(blockLocalNetwork)'));
      expect(ge, contains('rt.settings.setLnaBlocking(blockLocalNetwork)'));
    });

    test('standard tabs shred after the Undo window; sensitive tabs shred at once (OX-009)', () {
      final wp = File('lib/state/webview_provider.dart').readAsStringSync();
      // OX-009: private/onion/container tabs are never held live for Undo;
      // the session is disposed and the shred runs immediately.
      expect(
        wp,
        contains(
          'final sensitive = t.isPrivate || t.isOnion || t.containerSlot != null;',
        ),
      );
      expect(
        wp,
        contains(
          'manager.disposeTab(t.id);\n        ThumbnailStore.remove(t.id);\n        _autoShredAfterClose(ref, closedHost: host, heldHosts: heldHosts);',
        ),
      );
      // Standard tabs keep the Undo hold: shred only in the releaseLater
      // callback, after the thumbnail and held-host entry are dropped.
      expect(
        wp,
        contains(
          'manager.releaseLater(\n        t.id,\n        then: () {\n          ThumbnailStore.remove(t.id);\n          heldHosts.remove(t.id);\n          _autoShredAfterClose(ref, closedHost: host, heldHosts: heldHosts);',
        ),
      );
    });
  });
}
