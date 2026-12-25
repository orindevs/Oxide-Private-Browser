// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

// Phase-2 encrypted stores (reading list, session tabs, notes,
// shield exceptions, string-list stores) and the three password
// providers (Oxide vault / Bitwarden fetch-on-tap / external autofill).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/services/bitwarden_client.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/local_store_crypto.dart';
import 'package:oxide_browser/services/notes_store.dart';
import 'package:oxide_browser/services/profiles.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeCipher implements LocalStoreCipher {
  bool available = true;
  @override
  Future<String?> encrypt(String keyName, String plaintext) async {
    if (!available) return null;
    final body = base64Url.encode(utf8.encode(plaintext).reversed.toList());
    return 'oxe1.${base64Url.encode(utf8.encode(keyName))}.$body';
  }

  @override
  Future<String?> decrypt(String keyName, String envelope) async {
    if (!available) return null;
    final parts = envelope.split('.');
    if (parts.length != 3 || parts[0] != 'oxe1') return null;
    try {
      if (utf8.decode(base64Url.decode(parts[1])) != keyName) return null;
      return utf8.decode(base64Url.decode(parts[2]).reversed.toList());
    } catch (_) {
      return null;
    }
  }

  @override
  Future<LocalCryptoStatus> status() async => available
      ? const LocalCryptoStatus(available: true, hardwareBacked: true)
      : LocalCryptoStatus.unavailable;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeCipher cipher;
  setUp(() {
    cipher = FakeCipher();
    LocalStoreCrypto.cipherForTest = cipher;
    Profiles.debugResetCache();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('org.oxide.browser/gecko'),
          (_) async => null,
        );
  });
  tearDown(() => LocalStoreCrypto.cipherForTest = null);

  Future<String?> raw(String key) async =>
      (await SharedPreferences.getInstance()).getString(key);

  test('phase-2 keys are protected, scalars are not', () {
    for (final k in [
      'reading_list_v1',
      'session_tabs_v1',
      'notes_v1',
      'profile_x__notes_v1_bak',
      'site_shield_off_v1',
      'userscripts_v1',
      'favicon_cache_v1',
      'private_speed_dials_v1',
    ]) {
      expect(LocalStoreCrypto.isProtectedKey(k), isTrue, reason: k);
    }
    expect(LocalStoreCrypto.isProtectedKey('burn_on_exit'), isFalse);
  });

  test('session tabs and reading list write envelopes', () async {
    await DataStore.saveSessionTabs([
      {'url': 'https://example.com/', 'title': 'Example'},
    ], burnOnExit: false);
    expect(await raw('session_tabs_v1'), startsWith('oxe1.'));
    final restored = await DataStore.sessionTabs();
    expect(restored.tabs.single['url'], 'https://example.com/');
  });

  test('shield exceptions migrate from legacy string list', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'site_shield_off_v1': <String>['example.com'],
    });
    expect(await DataStore.siteShieldOff(), {'example.com'});
    await DataStore.saveSiteShieldOff({'example.com', 'news.site'});
    expect(await raw('site_shield_off_v1'), startsWith('oxe1.'));
    expect(await DataStore.siteShieldOff(), {'example.com', 'news.site'});
  });

  test('notes write envelopes incl. backup, and read back', () async {
    final note = await NotesStore.create(title: 'Secret note', body: 'body');
    expect(note, isNotNull);
    expect(await raw('notes_v1'), startsWith('oxe1.'));
    await NotesStore.create(title: 'Second', body: 'more');
    expect(await raw('notes_v1_bak'), startsWith('oxe1.'));
    final list = await NotesStore.list();
    expect(list.map((n) => n.title), containsAll(['Secret note', 'Second']));
  });

  test('launch migration encrypts legacy plaintext stores', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'reading_list_v1': '[{"url":"https://example.com/"}]',
      'notes_v1': '[{"id":"1","title":"t","body":"b"}]',
      'rss_feeds_v1': <String>['https://example.com/feed'],
    });
    final result = await DataStore.migrateProtectedStores();
    expect(result.pending, 0);
    expect(await raw('reading_list_v1'), startsWith('oxe1.'));
    expect(await raw('notes_v1'), startsWith('oxe1.'));
    expect(await raw('rss_feeds_v1'), startsWith('oxe1.'));
  });

  test('encrypted key never downgrades when cipher fails', () async {
    final prefs = await SharedPreferences.getInstance();
    expect(
      await LocalStoreCrypto.writePlain(prefs, 'notes_v1', '[{"id":"1"}]'),
      isTrue,
    );
    cipher.available = false;
    expect(
      await LocalStoreCrypto.writePlain(prefs, 'notes_v1', '[{"id":"2"}]'),
      isFalse,
    );
    cipher.available = true;
    expect(await LocalStoreCrypto.readPlain(prefs, 'notes_v1'), '[{"id":"1"}]');
  });

  test('password provider defaults to Oxide vault and round-trips', () {
    const s = SettingsState();
    expect(s.passwordProvider, 'Oxide vault');
    final changed = s.copyWith(
      passwordProvider: 'Bitwarden',
      bitwardenServer: 'https://vault.example.org',
      bitwardenEmail: 'a@example.org',
    );
    final back = settingsStateFromJson(changed.toJson(), const SettingsState());
    expect(back.passwordProvider, 'Bitwarden');
    expect(back.bitwardenServer, 'https://vault.example.org');
    expect(back.bitwardenEmail, 'a@example.org');
  });

  test('bitwarden bases: cloud split, self-host paths', () {
    expect(
      BitwardenClient.basesFor(BitwardenClient.cloudUs).identity,
      'https://identity.bitwarden.com',
    );
    expect(
      BitwardenClient.basesFor(BitwardenClient.cloudEu).api,
      'https://api.bitwarden.eu',
    );
    final self = BitwardenClient.basesFor('https://vault.example.org/');
    expect(self.identity, 'https://vault.example.org/identity');
    expect(self.api, 'https://vault.example.org/api');
    expect(BitwardenClient.isValidServer('https://vault.example.org'), isTrue);
    expect(BitwardenClient.isValidServer('http://vault.example.org'), isFalse);
  });

  testWidgets('golden: password provider choices', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: SettingsScreen())),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Passwords & Autofill').first);
    await tester.pumpAndSettle();
    expect(find.text('Oxide vault'), findsOneWidget);
    expect(find.text('Bitwarden'), findsOneWidget);
    expect(find.text('External autofill'), findsOneWidget);
    await tester.tap(find.text('Bitwarden'));
    await tester.pumpAndSettle();
    expect(find.text('Server'), findsOneWidget);
    expect(find.text('Account email'), findsOneWidget);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/password_providers.png'),
    );
  });
}
