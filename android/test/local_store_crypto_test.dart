// Phase-1 encrypted local store (history/bookmarks/settings).
// Dart unit tests with a fake cipher standing in for the native
// Keystore key: the envelope format, AAD key binding and failure
// modes mirror LocalStoreCrypto.kt, but this is not a device test —
// StrongBox/TEE behaviour needs a real phone.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/local_store_crypto.dart';
import 'package:oxide_browser/services/profiles.dart';
import 'package:oxide_browser/state/settings_provider.dart';

/// Reversible fake: `oxe1.<b64 key name>.<b64 reversed plaintext>`.
/// Decrypt refuses a mismatched key name, like GCM AAD does.
class FakeCipher implements LocalStoreCipher {
  bool encryptFails = false;
  bool decryptFails = false;
  bool available = true;

  @override
  Future<String?> encrypt(String keyName, String plaintext) async {
    if (!available || encryptFails) return null;
    final body = base64Url.encode(utf8.encode(plaintext).reversed.toList());
    return 'oxe1.${base64Url.encode(utf8.encode(keyName))}.$body';
  }

  @override
  Future<String?> decrypt(String keyName, String envelope) async {
    if (!available || decryptFails) return null;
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
      ? const LocalCryptoStatus(
          available: true,
          hardwareBacked: true,
          strongBox: true,
          securityLevel: 'strongbox',
        )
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
  });
  tearDown(() => LocalStoreCrypto.cipherForTest = null);

  Future<String?> raw(String key) async =>
      (await SharedPreferences.getInstance()).getString(key);

  test('protected keys: profile prefixes and _bak copies only', () {
    expect(LocalStoreCrypto.isProtectedKey('history_v1'), isTrue);
    expect(LocalStoreCrypto.isProtectedKey('bookmarks_v1_bak'), isTrue);
    expect(
      LocalStoreCrypto.isProtectedKey('profile_pabc__settings_v1'),
      isTrue,
    );
    expect(LocalStoreCrypto.isProtectedKey('reading_list_v1'), isTrue);
    expect(LocalStoreCrypto.isProtectedKey('session_tabs_v1'), isTrue);
    expect(LocalStoreCrypto.isProtectedKey('burn_on_exit'), isFalse);
  });

  test('legacy history/bookmarks + backups migrate to envelopes', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'history_v1': '[{"url":"https://secret.example/","title":"S","at":1}]',
      'history_v1_bak': '[{"url":"https://older.example/","title":"O","at":0}]',
      'bookmarks_v1': '[{"url":"https://marked.example/","title":"M","at":2}]',
    });
    final result = await DataStore.migrateProtectedStores();
    expect(result.migrated, 3);
    expect(result.pending, 0);
    for (final key in ['history_v1', 'history_v1_bak', 'bookmarks_v1']) {
      expect(await raw(key), startsWith('oxe1.'), reason: key);
      expect(await raw(key), isNot(contains('example')), reason: key);
    }
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('oxe_migrated__history_v1'), isTrue);
    expect(
      (await DataStore.history()).single['url'],
      'https://secret.example/',
    );
    expect(
      (await DataStore.bookmarks()).single['url'],
      'https://marked.example/',
    );
    // Idempotent: a second run migrates nothing.
    final again = await DataStore.migrateProtectedStores();
    expect(again.migrated, 0);
    expect(again.pending, 0);
  });

  test('new history/bookmark writes and their backups are envelopes', () async {
    await DataStore.addHistory(
      url: 'https://one.example/',
      title: 'One',
      isPrivate: false,
      burnOnExit: false,
    );
    await DataStore.addHistory(
      url: 'https://two.example/',
      title: 'Two',
      isPrivate: false,
      burnOnExit: false,
    );
    await DataStore.addBookmark(url: 'https://b.example/', title: 'B');
    expect(await raw('history_v1'), startsWith('oxe1.'));
    expect(await raw('history_v1'), isNot(contains('two.example')));
    expect(await raw('history_v1_bak'), startsWith('oxe1.'));
    expect(await raw('history_v1_bak'), isNot(contains('one.example')));
    expect(await raw('bookmarks_v1'), startsWith('oxe1.'));
    expect((await DataStore.history()).length, 2);
  });

  test(
    'crypto unavailable: legacy plaintext kept, migration pending',
    () async {
      cipher.available = false;
      SharedPreferences.setMockInitialValues(<String, Object>{
        'history_v1': '[{"url":"https://keep.example/","title":"K","at":1}]',
      });
      final result = await DataStore.migrateProtectedStores();
      expect(result.migrated, 0);
      expect(result.pending, 1);
      expect(await raw('history_v1'), contains('keep.example'));
      // Writes still work in legacy mode rather than losing data.
      final ok = await DataStore.addHistory(
        url: 'https://new.example/',
        title: 'N',
        isPrivate: false,
        burnOnExit: false,
      );
      expect(ok, isTrue);
      expect((await DataStore.history()).length, 2);
      // And migration completes once crypto returns.
      cipher.available = true;
      final retry = await DataStore.migrateProtectedStores();
      expect(retry.pending, 0);
      expect(await raw('history_v1'), startsWith('oxe1.'));
      expect(await raw('history_v1_bak'), startsWith('oxe1.'));
    },
  );

  test('once encrypted, a failed encryption refuses the write', () async {
    await DataStore.addHistory(
      url: 'https://one.example/',
      title: 'One',
      isPrivate: false,
      burnOnExit: false,
    );
    final before = await raw('history_v1');
    cipher.encryptFails = true; // decrypt still works
    final ok = await DataStore.addHistory(
      url: 'https://two.example/',
      title: 'Two',
      isPrivate: false,
      burnOnExit: false,
    );
    expect(ok, isFalse);
    expect(await raw('history_v1'), before); // no plaintext downgrade
    cipher.encryptFails = false;
    expect((await DataStore.history()).length, 1);
  });

  test(
    'undecryptable envelope is never overwritten; clear still works',
    () async {
      await DataStore.addBookmark(url: 'https://b.example/', title: 'B');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('bookmarks_v1', 'oxe1.tampered.payload');
      await prefs.remove('bookmarks_v1_bak');
      expect(await DataStore.bookmarks(), isEmpty);
      final ok = await DataStore.addBookmark(
        url: 'https://c.example/',
        title: 'C',
      );
      expect(ok, isFalse);
      expect(await raw('bookmarks_v1'), 'oxe1.tampered.payload');
      await DataStore.clearAll();
      expect(await raw('bookmarks_v1'), startsWith('oxe1.'));
      expect(await DataStore.bookmarks(), isEmpty);
    },
  );

  test('plaintext under a migrated key is treated as corrupt', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'history_v1': '[{"url":"https://planted.example/","title":"P","at":1}]',
      'oxe_migrated__history_v1': true,
    });
    expect(await DataStore.history(), isEmpty);
    final ok = await DataStore.addHistory(
      url: 'https://new.example/',
      title: 'N',
      isPrivate: false,
      burnOnExit: false,
    );
    expect(ok, isFalse);
    expect(await raw('history_v1'), contains('planted.example'));
  });

  test('an envelope copied under another key does not decrypt (AAD)', () async {
    await DataStore.addHistory(
      url: 'https://one.example/',
      title: 'One',
      isPrivate: false,
      burnOnExit: false,
    );
    final envelope = await raw('history_v1');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('bookmarks_v1', envelope!);
    expect(await DataStore.bookmarks(), isEmpty);
    expect((await DataStore.history()).length, 1);
  });

  test('corrupt plaintext is left alone by migration', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'history_v1': '{not json',
    });
    final result = await DataStore.migrateProtectedStores();
    expect(result.pending, 1);
    expect(await raw('history_v1'), '{not json');
  });

  test('legacy settings load, migrate, and persist as envelopes', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'settings_v1': jsonEncode(
        const SettingsState().copyWith(showTopSites: false).toJson(),
      ),
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(settingsProvider);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(container.read(settingsProvider).showTopSites, isFalse);
    final notifier = container.read(settingsProvider.notifier);
    await notifier.flushWrites();
    expect(await raw('settings_v1'), startsWith('oxe1.'));
    expect(await raw('settings_v1'), isNot(contains('showTopSites')));

    notifier.setShowTopSites(true);
    await notifier.flushWrites();
    expect(await raw('settings_v1'), startsWith('oxe1.'));
    final plain = await cipher.decrypt(
      'settings_v1',
      (await raw('settings_v1'))!,
    );
    expect(plain, contains('"showTopSites":true'));
  });

  test('damaged settings envelope freezes persistence', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'settings_v1': 'oxe1.tampered.payload',
      'oxe_migrated__settings_v1': true,
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(settingsProvider);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final notifier = container.read(settingsProvider.notifier);
    notifier.setShowTopSites(false);
    await notifier.flushWrites();
    // Defaults in memory must never overwrite the stored document.
    expect(await raw('settings_v1'), 'oxe1.tampered.payload');
  });

  testWidgets('on-device encryption status row golden', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'history_v1': 'oxe1.fake.envelope',
      'bookmarks_v1': 'oxe1.fake.envelope',
      'settings_v1': 'oxe1.fake.envelope',
    });
    tester.view.physicalSize = const Size(1080, 700);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(fontFamily: 'GoogleSansFlex'),
        home: const Scaffold(
          backgroundColor: Color(0xFF121214),
          body: Padding(
            padding: EdgeInsets.all(16),
            child: LocalEncryptionRow(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('On-device encryption'), findsOneWidget);
    expect(find.textContaining('secure element (StrongBox)'), findsOneWidget);
    expect(find.text('Secure storage active'), findsOneWidget);
    await expectLater(
      find.byType(LocalEncryptionRow),
      matchesGoldenFile('goldens/local_encryption_status.png'),
    );
  });

  test('status summary never overclaims hardware', () {
    expect(
      const LocalCryptoStatus(
        available: true,
        securityLevel: 'software',
      ).summary,
      contains('does not offer a hardware-backed key'),
    );
    expect(LocalCryptoStatus.unavailable.summary, contains('unavailable'));
  });
}
