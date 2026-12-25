// Autofill + passkey maturity (item 6): capture after cross-origin
// sign-in redirects, SPA capture, card/address fill formats, weak
// passwords, passkey explainer. No real secrets: test card only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/screens/vault_screen.dart';
import 'package:oxide_browser/services/app_language.dart';
import 'package:oxide_browser/services/app_language_extra.dart';
import 'package:oxide_browser/services/app_language_more.dart';
import 'package:oxide_browser/services/app_language_settings.dart';
import 'package:oxide_browser/services/login_capture.dart';
import 'package:oxide_browser/services/pwned_passwords.dart';
import 'package:oxide_browser/services/vault_store.dart';

void main() {
  group('capture origin binding', () {
    test('sign-in redirect to another origin still captures, keyed to '
        'the submitting origin', () {
      expect(
        LoginCapture.resolveSubmitSite(
          tabUrl: 'https://example.com/dashboard',
          origin: 'https://accounts.example.com',
          actionOrigin: 'https://accounts.example.com',
        ),
        'https://accounts.example.com',
      );
    });

    test('cross-origin form post and plain http are refused', () {
      expect(
        LoginCapture.resolveSubmitSite(
          tabUrl: 'https://example.com/',
          origin: 'https://example.com',
          actionOrigin: 'https://evil.example',
        ),
        isNull,
      );
      expect(
        LoginCapture.resolveSubmitSite(
          tabUrl: 'http://example.com/',
          origin: 'http://example.com',
          actionOrigin: 'http://example.com',
        ),
        isNull,
      );
    });
  });

  group('card and address fill fields', () {
    test('two-digit expiry year fills as YYYY and MM/YY', () {
      const card = VaultCard(
        id: 'c1',
        label: '',
        number: '4242 4242 4242 4242',
        holder: 'Test User',
        expiryMonth: '3',
        expiryYear: '30',
        cvv: '123',
        updatedAt: 0,
      );
      final f = card.fillFields();
      expect(f['cc-exp-month'], '03');
      expect(f['cc-exp-year'], '2030');
      expect(f['cc-exp'], '03/2030');
      expect(f['cc-exp-short'], '03/30');
      expect(f['cc-number'], '4242424242424242');
    });

    test('address splits name for given/family fields', () {
      const a = VaultAddress(
        id: 'a1',
        label: 'Home',
        name: 'Test User',
        street: '1 Example Street',
        city: 'Dubai',
        region: '',
        postalCode: '00000',
        country: 'AE',
        phone: '',
        email: '',
        updatedAt: 0,
      );
      final f = a.fillFields();
      expect(f['given-name'], 'Test');
      expect(f['family-name'], 'User');
      expect(f['address-line1'], '1 Example Street');
    });
  });

  group('password health', () {
    test('weak floor: short, single-class, repeated', () {
      expect(PwnedPasswords.isWeakPassword('abc123'), isTrue);
      expect(PwnedPasswords.isWeakPassword('alllowercaseletters'), isTrue);
      expect(PwnedPasswords.isWeakPassword('aaaaaaaaaaaaaa'), isTrue);
      expect(PwnedPasswords.isWeakPassword('Tr0ub4dor&3xtra'), isFalse);
      expect(PwnedPasswords.isWeakPassword(''), isFalse);
    });

    test('report counts weak separately from breaches', () async {
      final checker = PwnedPasswords(fetcher: (_) async => '');
      final report = await checker.checkSavedLogins(const [
        PasswordHealthEntry(id: '1', password: 'abc123'),
        PasswordHealthEntry(id: '2', password: 'Tr0ub4dor&3xtra'),
      ]);
      expect(report.weakCount, 1);
      expect(report.results['1']!.isWeak, isTrue);
      expect(report.results['2']!.isWeak, isFalse);
      expect(report.pwnedCount, 0);
    });
  });

  group('page script and native wiring (source pins)', () {
    final js = File('android/app/src/main/assets/oxide_logins/logins.js')
        .readAsStringSync();
    final kotlin = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();

    test('SPA capture: sign-in button click and formless Enter', () {
      expect(js, contains('SIGN_IN_TEXT'));
      expect(js, contains('captureFrom(btn.form, btn.form)'));
      expect(js, contains('ev.key !== "Enter"'));
      // One sign-in, one prompt (click + submit dedupe).
      expect(js, contains('lastCaptureKey'));
    });

    test('new-password preferred; confirm mismatch saves nothing', () {
      expect(js, contains('autocompleteOf(c) === "new-password"'));
      expect(js, contains('news[n].value !== pw.value'));
    });

    test('profile fill infers undeclared fields, handles selects', () {
      expect(js, contains('function inferToken'));
      expect(js, contains('function setSelect'));
      expect(js, contains('cc-exp-short'));
      // Guessed fields never overwrite typed text.
      expect(js, contains('if (!declared && el.value) continue;'));
    });

    test('native submit is sender-bound, not current-page-bound', () {
      final start = kotlin.indexOf('private fun onLoginSubmit');
      final segment = kotlin.substring(start, start + 2600);
      expect(segment, contains('senderOrigin == null'));
      expect(segment, isNot(contains('currentOrigin')));
      expect(kotlin, contains('"cc-exp-short"'));
    });
  });

  test('new passkey/autofill strings exist in all 15 languages', () {
    const keys = [
      'Active: {0}. The Oxide vault fills logins, cards and addresses itself.',
      'Passkeys are handled by Android and your chosen provider (for example Google Password Manager or another passkey app). Oxide never sees or stores your passkeys, and they are never in Oxide sync.',
      'When a website offers a passkey, Android shows the system prompt. Approve it with your fingerprint, face or PIN to sign in or create one.',
      'Some websites only allow passkeys in browsers they have approved. If a site says passkeys are not supported here, Oxide cannot override that list — sign in with your password instead, or create the passkey in an approved browser.',
    ];
    for (final k in keys) {
      expect(oxideSettingsStrings[k], hasLength(5), reason: k);
      expect(oxideExtraStrings[k], hasLength(5), reason: k);
      expect(oxideMoreStrings[k], hasLength(5), reason: k);
    }
    // Spot-check the runtime lookup path too.
    AppStrings.current = AppLanguage.urdu;
    addTearDown(() => AppStrings.current = AppLanguage.english);
    expect(keys.first.tr, isNot(keys.first));
  });

  group('screenshots', () {
    void mockVault(WidgetTester tester) {
      const channel = MethodChannel('org.oxide.browser/platform');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'vaultRead') {
              return {
                'ok': true,
                'json': jsonEncode({
                  'v': 2,
                  'logins': [
                    {
                      'id': 'l1',
                      'site': 'https://example.com',
                      'username': 'test@example.com',
                      'password': 'not-a-real-password',
                      'updatedAt': 1,
                    },
                  ],
                  'cards': [
                    {
                      'id': 'c1',
                      'label': 'Test card',
                      'number': '4242 4242 4242 4242',
                      'holder': 'Test User',
                      'expiryMonth': '12',
                      'expiryYear': '2030',
                      'cvv': '123',
                      'updatedAt': 1,
                    },
                  ],
                  'addresses': [
                    {
                      'id': 'a1',
                      'label': 'Home',
                      'name': 'Test User',
                      'street': '1 Example Street',
                      'city': 'Dubai',
                      'region': '',
                      'postalCode': '00000',
                      'country': 'AE',
                      'phone': '',
                      'email': '',
                      'updatedAt': 1,
                    },
                  ],
                }),
              };
            }
            return {'ok': true};
          });
      VaultStore.instance.idleLockDurationForTest = Duration.zero;
    }

    tearDown(() {
      VaultStore.instance.lock();
      VaultStore.instance.idleLockDurationForTest =
          VaultStore.defaultIdleLockDuration;
    });

    void phoneSize(WidgetTester tester) {
      tester.view.physicalSize = const Size(1080, 2900);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
    }

    testWidgets('vault with login, card, address golden', (tester) async {
      mockVault(tester);
      phoneSize(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(fontFamily: 'GoogleSansFlex'),
          home: const VaultScreen(),
        ),
      );
      await tester.tap(find.text('Unlock vault'));
      await tester.pumpAndSettle();
      // Card/address rows sit below the fold in the lazy list.
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -380));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('•••• 4242', skipOffstage: false),
        findsOneWidget,
      );
      await expectLater(
        find.byType(VaultScreen),
        matchesGoldenFile('goldens/autofill_vault.png'),
      );
      await tester.pumpWidget(const SizedBox());
    });
    testWidgets('passkey sheet golden', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(fontFamily: 'GoogleSansFlex'),
          home: const Scaffold(
            backgroundColor: Color(0xFF14100D),
            body: Align(
              alignment: Alignment.bottomCenter,
              child: PasskeyInfoSheet(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Passkeys'), findsOneWidget);
      await expectLater(
        find.byType(PasskeyInfoSheet),
        matchesGoldenFile('goldens/autofill_passkey_sheet.png'),
      );
    });
  });
}
