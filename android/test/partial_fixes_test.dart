import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/load_error_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Partial-item fixes from the Phase 1, 4 and 5 backlog (1.5, 1.2).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1.5 per-site shield exceptions persist', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('empty when nothing was saved', () async {
      expect(await DataStore.siteShieldOff(), isEmpty);
    });

    test('a saved set comes back after a fresh read', () async {
      await DataStore.saveSiteShieldOff({'example.com', 'news.test'});
      expect(await DataStore.siteShieldOff(), {'example.com', 'news.test'});
    });

    test('removing a host and saving again drops it', () async {
      await DataStore.saveSiteShieldOff({'a.test', 'b.test'});
      await DataStore.saveSiteShieldOff({'b.test'});
      expect(await DataStore.siteShieldOff(), {'b.test'});
    });
  });

  group('1.11 load errors and site icons', () {
    test('network codes get plain wording', () {
      expect(loadErrorMessage(-2), contains('address could not be found'));
      expect(loadErrorMessage(-8), contains('did not respond'));
      expect(loadErrorMessage(-11), contains('certificate'));
    });

    test('unknown codes fall back to a generic message', () {
      expect(loadErrorMessage(-1), 'The page could not be loaded.');
    });

    test('onion tabs get the Tor message whatever the code', () {
      expect(loadErrorMessage(-2, onion: true), contains('Tor could not reach'));
    });

    test('a stored icon is kept and matched by host', () {
      final tab = TabModel.newTab(id: 't1');
      final withIcon = tab.copyWith(favicon: Uint8List.fromList([1, 2, 3]), faviconHost: 'example.com');
      expect(withIcon.favicon, isNotNull);
      expect(withIcon.faviconHost, 'example.com');
      expect(tab.favicon, isNull);
    });
  });

  group('1.13 desktop site layout', () {
    test('GeckoView desktop mode sets the desktop user agent and viewport (WebView script removed, 12.25)', () {
      final kt = File('android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt').readAsStringSync();
      expect(kt, contains('USER_AGENT_MODE_DESKTOP'));
      expect(kt, contains('VIEWPORT_MODE_DESKTOP'));
    });
  });

  group('4.4 Clean Share QR switch', () {
    test('on by default and saved in the settings file', () {
      final base = const SettingsState();
      expect(base.cleanShareQr, isTrue);
      expect(base.toJson()['cleanShareQr'], isTrue);
    });

    test('an off value loads back from the settings file', () {
      final loaded = settingsStateFromJson({'cleanShareQr': false}, const SettingsState());
      expect(loaded.cleanShareQr, isFalse);
    });

    test('copyWith changes only this switch', () {
      final base = const SettingsState();
      final off = base.copyWith(cleanShareQr: false);
      expect(off.cleanShareQr, isFalse);
      expect(off.pullToRefresh, base.pullToRefresh);
    });
  });
}
