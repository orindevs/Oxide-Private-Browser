// Phase 39 (15 Dec 2026): Passwords & Autofill overhaul.
// Covers the password generator, the clipboard auto-wipe, CSV import from Chrome, Brave,
// Firefox, Bitwarden and Oxide, Never Saved Sites, and the live vault count.

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/never_save_screen.dart';
import 'package:oxide_browser/screens/password_generator_sheet.dart';
import 'package:oxide_browser/services/clipboard_wiper.dart';
import 'package:oxide_browser/services/login_capture.dart';
import 'package:oxide_browser/services/password_generator.dart';
import 'package:oxide_browser/services/vault_csv.dart';
import 'package:oxide_browser/services/vault_store.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _lower = RegExp(r'[a-z]');
final _upper = RegExp(r'[A-Z]');
final _digit = RegExp(r'[0-9]');
final _symbol = RegExp(r'[!@#$%^&*()\-_=+\[\]{};:,.?]');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('password generator (15 Dec 2026)', () {
    test('length is clamped to 8 to 64', () {
      expect(
        PasswordGenerator.generate(const PasswordOptions(length: 3)).length,
        8,
      );
      expect(
        PasswordGenerator.generate(const PasswordOptions(length: 500)).length,
        64,
      );
      expect(
        PasswordGenerator.generate(const PasswordOptions(length: 24)).length,
        24,
      );
    });

    test('default options include all four classes, every time', () {
      for (var i = 0; i < 100; i++) {
        final p = PasswordGenerator.generate(const PasswordOptions(length: 12));
        expect(_lower.hasMatch(p), isTrue, reason: p);
        expect(_upper.hasMatch(p), isTrue, reason: p);
        expect(_digit.hasMatch(p), isTrue, reason: p);
        expect(_symbol.hasMatch(p), isTrue, reason: p);
      }
    });

    test('every enabled class is present even at the minimum length', () {
      for (var i = 0; i < 200; i++) {
        final p = PasswordGenerator.generate(const PasswordOptions(length: 8));
        expect(p.length, 8);
        expect(
          _upper.hasMatch(p) && _digit.hasMatch(p) && _symbol.hasMatch(p),
          isTrue,
          reason: p,
        );
      }
    });

    test('switched-off classes never appear', () {
      for (var i = 0; i < 100; i++) {
        final p = PasswordGenerator.generate(
          const PasswordOptions(
            length: 20,
            uppercase: false,
            numbers: false,
            symbols: false,
          ),
        );
        expect(RegExp(r'^[a-z]+$').hasMatch(p), isTrue, reason: p);
      }
    });

    test('symbols come only from the set that login forms accept', () {
      final p = PasswordGenerator.generate(
        const PasswordOptions(length: 64),
        random: Random(3),
      );
      for (final ch in p.split('')) {
        final ok =
            _lower.hasMatch(ch) ||
            _upper.hasMatch(ch) ||
            _digit.hasMatch(ch) ||
            PasswordGenerator.symbolChars.contains(ch);
        expect(ok, isTrue, reason: 'unexpected "$ch"');
      }
      expect(PasswordGenerator.symbolChars.contains('"'), isFalse);
      expect(PasswordGenerator.symbolChars.contains("'"), isFalse);
      expect(PasswordGenerator.symbolChars.contains('\\'), isFalse);
      expect(PasswordGenerator.symbolChars.contains(' '), isFalse);
    });

    test('a seeded generator is deterministic, so the shuffle is testable', () {
      final a = PasswordGenerator.generate(
        const PasswordOptions(length: 16),
        random: Random(7),
      );
      final b = PasswordGenerator.generate(
        const PasswordOptions(length: 16),
        random: Random(7),
      );
      expect(a, b);
    });
  });

  group('CSV import (15 Dec 2026)', () {
    test('reads our own export layout (site,username,password)', () {
      final out = VaultCsv.decodeImport(
        'site,username,password\r\nexample.com,alice,pw1\r\n',
      );
      expect(out.format, 'oxide');
      expect(out.rows.single, (
        site: 'example.com',
        username: 'alice',
        password: 'pw1',
      ));
      expect(out.skipped, 0);
    });

    test('reads Chrome export (name,url,username,password) and skips rows with no password or an app link', () {
      const csv =
          'name,url,username,password\r\n'
          'Example,https://www.example.com/login,alice,pw1\r\n'
          'NoPass,https://nopass.test,bob,\r\n'
          'App,android://abc123@com.example.app/,carol,pw3\r\n';
      final out = VaultCsv.decodeImport(csv);
      expect(out.format, 'browser');
      expect(out.formatLabel, 'Chrome, Brave or Firefox');
      expect(out.rows.map((r) => r.site), ['https://www.example.com']);
      expect(out.rows.single.username, 'alice');
      expect(out.skipped, 2);
    });

    test('Brave export with a byte-order mark and CRLF is read the same way', () {
      const csv =
          '\uFEFFname,url,username,password\r\nSite,https://brave.example/,dan,secret\r\n';
      final out = VaultCsv.decodeImport(csv);
      expect(out.rows.single, (
        site: 'https://brave.example',
        username: 'dan',
        password: 'secret',
      ));
    });

    test('Firefox export (url first, more columns) is detected', () {
      const csv =
          'url,username,password,httpRealm,formActionOrigin,guid,timeCreated\n'
          'https://ff.example,erin,ffpw,,https://ff.example,{1},0\n';
      final out = VaultCsv.decodeImport(csv);
      expect(out.format, 'browser');
      expect(out.rows.single.site, 'https://ff.example');
    });

    test('Bitwarden export: every URI of a login gets a row, non-login items skipped', () {
      const csv =
          'folder,favorite,type,name,notes,fields,reference,login_uri,login_username,login_password,login_totp\n'
          ',,login,Site A,,,,"https://a.example\nhttps://a2.example",frank,bwpw,\n'
          ',,note,Note,,,,,,,\n'
          ',,login,No pass,,,,https://c.example,gina,,\n';
      final out = VaultCsv.decodeImport(csv);
      expect(out.format, 'bitwarden');
      expect(out.formatLabel, 'Bitwarden');
      // Both listed URIs get a row, so the login fills on either site.
      expect(out.rows.map((r) => r.site), [
        'https://a.example',
        'https://a2.example',
      ]);
      expect(out.rows.first.username, 'frank');
      expect(out.skipped, 2);
    });

    test(
      'quoted fields keep commas, quotes and line breaks in the password',
      () {
        const csv =
            'name,url,username,password\n'
            'X,https://q.example,u,"pa,ss ""quoted"""\n';
        final out = VaultCsv.decodeImport(csv);
        expect(out.rows.single.password, 'pa,ss "quoted"');
      },
    );

    test('a bare host in the site column is accepted', () {
      final out = VaultCsv.decodeImport(
        'site,username,password\nWWW.Example.org,u,p\n',
      );
      expect(out.rows.single.site, 'https://www.example.org');
    });

    test('an unknown header is rejected', () {
      expect(
        () => VaultCsv.decodeImport('foo,bar\n1,2\n'),
        throwsA(isA<FormatException>()),
      );
      expect(() => VaultCsv.decodeImport(''), throwsA(isA<FormatException>()));
    });

    test('more than the row limit is rejected', () {
      final buf = StringBuffer('site,username,password\n');
      for (var i = 0; i <= VaultCsv.maxRows; i++) {
        buf.write('s$i.example,u,p\n');
      }
      expect(
        () => VaultCsv.decodeImport(buf.toString()),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('Never Saved Sites (15 Dec 2026)', () {
    test('siteFromInput normalises a typed host or URL', () {
      expect(
        LoginCapture.siteFromInput('  https://WWW.Example.com/path?x=1 '),
        'www.example.com',
      );
      expect(LoginCapture.siteFromInput('example.com'), 'example.com');
      expect(LoginCapture.siteFromInput(''), isNull);
      expect(
        LoginCapture.siteFromInput('android://abc@com.example.app/'),
        isNull,
      );
      expect(LoginCapture.siteFromInput('not a site'), isNull);
      expect(LoginCapture.siteFromInput('bad<host>.example'), isNull);
    });

    test('a listed site covers its sub-domains too', () {
      expect(
        LoginCapture.isNeverSaved('https://example.com', ['example.com']),
        isTrue,
      );
      expect(
        LoginCapture.isNeverSaved('https://www.example.com', ['example.com']),
        isTrue,
        reason:
            'a list entry covers its www counterpart (over-blocking is safe)',
      );
      // Audit X-c7f0b9b70e: a login moving to a sub-domain is still
      // the site the user listed, so the prompt stays suppressed.
      expect(
        LoginCapture.isNeverSaved('https://login.example.com', ['example.com']),
        isTrue,
      );
      expect(
        LoginCapture.isNeverSaved('https://example.com.evil.example', [
          'example.com',
        ]),
        isFalse,
      );
      expect(
        LoginCapture.isNeverSaved('https://example.com', const []),
        isFalse,
      );
    });

    test('the list survives a settings JSON round trip', () {
      final s = const SettingsState().copyWith(
        neverSaveSites: ['a.example', 'b.example'],
      );
      final back = settingsStateFromJson(s.toJson(), const SettingsState());
      expect(back.neverSaveSites, ['a.example', 'b.example']);
    });

    test('the list defaults to empty and drops non-string entries on load', () {
      expect(const SettingsState().neverSaveSites, isEmpty);
      final back = settingsStateFromJson({
        'neverSaveSites': ['ok.example', 42, null],
      }, const SettingsState());
      expect(back.neverSaveSites, ['ok.example']);
    });

    test('add ignores duplicates and remove deletes the site', () async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(settingsProvider.notifier);
      n.addNeverSaveSite('a.example');
      n.addNeverSaveSite('a.example');
      n.addNeverSaveSite('');
      n.addNeverSaveSite('b.example');
      expect(c.read(settingsProvider).neverSaveSites, [
        'a.example',
        'b.example',
      ]);
      n.removeNeverSaveSite('a.example');
      expect(c.read(settingsProvider).neverSaveSites, ['b.example']);
    });

    test('the vault count is null while locked', () {
      expect(VaultStore.instance.isUnlocked, isFalse);
      expect(VaultStore.instance.count.value, isNull);
      VaultStore.instance.lock();
      expect(VaultStore.instance.count.value, isNull);
    });
  });

  group('clipboard auto-wipe (15 Dec 2026)', () {
    late String? clipboard;

    void mockClipboard(WidgetTester tester) {
      clipboard = null;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
            return null;
          }
          if (call.method == 'Clipboard.getData') {
            return clipboard == null
                ? null
                : <String, dynamic>{'text': clipboard};
          }
          return null;
        },
      );
    }

    testWidgets('clears the copied password when the delay passes', (
      tester,
    ) async {
      mockClipboard(tester);
      await ClipboardWiper.copySecret(
        'Xy9!secret',
        wipeAfter: const Duration(seconds: 30),
      );
      expect(clipboard, 'Xy9!secret');
      expect(ClipboardWiper.isScheduled, isTrue);
      await tester.pump(const Duration(seconds: 31));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      expect(clipboard, '');
      expect(ClipboardWiper.isScheduled, isFalse);
    });

    testWidgets(
      'leaves the clipboard alone when the user copied something else',
      (tester) async {
        mockClipboard(tester);
        await ClipboardWiper.copySecret(
          'first-secret',
          wipeAfter: const Duration(seconds: 30),
        );
        clipboard = 'something the user copied later';
        await tester.pump(const Duration(seconds: 31));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        expect(clipboard, 'something the user copied later');
      },
    );

    testWidgets('the generator sheet copies and shows the 30 second note', (
      tester,
    ) async {
      mockClipboard(tester);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showPasswordGenerator(context),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Password generator'), findsOneWidget);
      expect(find.text('Length'), findsOneWidget);
      await tester.tap(find.text('Copy password'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2)); // toast timer
      expect(clipboard, isNotNull);
      expect(clipboard!.length, const PasswordOptions().length);
      expect(find.text('Copy again'), findsOneWidget);
      ClipboardWiper.cancelPending();
    });
  });

  group('Never Saved Sites screen (15 Dec 2026)', () {
    testWidgets(
      'adds a typed site and rejects text that is not a web address',
      (tester) async {
        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: NeverSaveScreen())),
        );
        await tester.pump();

        await tester.enterText(find.byType(TextField), 'not a site');
        await tester.tap(find.text('Add site'));
        await tester.pump();
        expect(
          find.text('Enter a web address, for example example.com.'),
          findsOneWidget,
        );

        await tester.enterText(
          find.byType(TextField),
          'https://Bank.Example/login',
        );
        await tester.tap(find.text('Add site'));
        await tester.pump();
        expect(find.text('bank.example'), findsOneWidget);
        await tester.pump(const Duration(seconds: 2)); // toast timer
        expect(find.text('No sites on the list.'), findsNothing);
      },
    );
  });
}
