import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/omnibox_resolver.dart';
import 'package:oxide_browser/services/request_policy.dart';
import 'package:oxide_browser/services/vault_store.dart';
import 'package:oxide_browser/state/browser_provider.dart';

void main() {
  group('settings JSON', () {
    test('round-trips every field of the default SettingsState', () {
      const base = SettingsState();
      final json = base.toJson();
      final back = settingsStateFromJson(json, base);
      expect(back.toJson(), equals(json));
    });

    test('unknown keys are ignored and missing keys keep the base value', () {
      const base = SettingsState();
      final back = settingsStateFromJson({'noSuchField': 1}, base);
      expect(back.toJson(), equals(base.toJson()));
    });
  });

  group('omnibox resolver', () {
    test('empty input goes to the new tab page', () {
      expect(OmniboxResolver.resolve('   ').url, 'oxide://newtab');
    });

    test('oxide:// pages pass through unchanged', () {
      expect(OmniboxResolver.resolve('oxide://settings').url, 'oxide://settings');
    });

    test('a full https URL is kept as-is and is not a search', () {
      final r = OmniboxResolver.resolve('https://example.com/a?b=1');
      expect(r.url, 'https://example.com/a?b=1');
      expect(r.isSearch, isFalse);
    });

    test('plain words become a search', () {
      expect(OmniboxResolver.resolve('how to bake bread').isSearch, isTrue);
    });
  });

  group('request policy', () {
    test('strips tracking parameters and sends GPC/DNT headers by default', () {
      const policy = RequestPolicy();
      final p = policy.prepare('https://example.com/page?id=7&fbclid=abc&utm_source=x');
      expect(p.uri.queryParameters.containsKey('fbclid'), isFalse);
      expect(p.uri.queryParameters['id'], '7');
      expect(p.changed, isTrue);
      expect(p.headers['Sec-GPC'], '1');
      expect(p.headers['DNT'], '1');
    });

    test('leaves a clean URL untouched', () {
      const policy = RequestPolicy();
      final p = policy.prepare('https://example.com/docs?lang=en');
      expect(p.uri.toString(), 'https://example.com/docs?lang=en');
      expect(p.changed, isFalse);
    });
  });

  group('vault entry', () {
    test('JSON round-trip keeps every field', () {
      const e = VaultEntry(id: 'a1', site: 'example.com', username: 'me', password: 'pw', updatedAt: 42);
      final back = VaultEntry.fromJson(e.toJson());
      expect(back.id, 'a1');
      expect(back.site, 'example.com');
      expect(back.username, 'me');
      expect(back.password, 'pw');
      expect(back.updatedAt, 42);
    });
  });

  group('fresh browser state', () {
    test('starts with one real new tab and no invented statistics', () {
      final st = BrowserNotifier().state;
      expect(st.tabs.length, 1);
      expect(st.tabs.first.blockedCount, 0);
      expect(st.recentBlockedEvents, isEmpty);
      expect(st.totalTrackersBlocked, 0);
      expect(st.totalAdsBlocked, 0);
      expect(st.totalHttpsUpgraded, 0);
    });
  });
}
