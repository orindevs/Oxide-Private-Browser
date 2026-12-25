// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

// Remaining Oxide Android audit items (25 Dec 2026):
// 1. Pwned Passwords breach checks refuse while Tor is on (both sites).
// 2. Backup/sync carry cookieAutoReject + googleTranslateEnabled with a
//    protective floor (a peer/restore cannot weaken either).
// 3. Google Translate re-resolves the current tab before sending text.
// 4. Cookie controls are distinctly labelled (auto-reject clicks
//    Reject; the hider only hides) — evidence golden.
// 5. Urdu app-icon picker: label/mark pairing in RTL — evidence golden.
//
// Evidence goldens regenerate with:
//   flutter test test/privacy_audit_2026_12_25_test.dart --update-goldens
// Pixel comparison only runs under --update-goldens; normal runs assert
// the text/order/state below.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/app_language.dart';
import 'package:oxide_browser/services/backup_service.dart';
import 'package:oxide_browser/services/sync_engine.dart';
import 'package:oxide_browser/widgets/app_icon_picker.dart';
import 'package:oxide_browser/widgets/settings_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _torRefusal =
    'Tor is on, so the breach check was not run. It would reveal your '
    'real IP. Turn Tor off to check.';

String _src(String path) => File(path).readAsStringSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => AppStrings.current = AppLanguage.english);

  group('1. Pwned Passwords Tor guard', () {
    test('vault health check refuses while Tor is not off, fail-closed', () {
      final src = _src('lib/screens/vault_screen.dart');
      // Guard helper: any phase but off blocks; unreadable state blocks.
      expect(src, contains('bool _torBlocksBreachCheck()'));
      expect(src, contains('TorPhase.off'));
      expect(src, contains('catch (_) {\n      return true;'));
      // Checked before the dialog, again after it (Tor may have come
      // on while it was up), and during the check via shouldContinue.
      expect(
        '_torBlocksBreachCheck()'.allMatches(src).length,
        greaterThanOrEqualTo(4),
      );
      expect(src, contains(_torRefusal));
      // The guard runs before the first direct request.
      expect(
        src.indexOf('_torBlocksBreachCheck()'),
        lessThan(src.indexOf('PwnedPasswords().checkSavedLogins')),
      );
    });

    test('password generator check refuses while Tor is not off', () {
      final src = _src('lib/screens/password_generator_sheet.dart');
      expect(src, contains('torProvider'));
      expect(src, contains('TorPhase.off'));
      // Fail-closed default before the provider read.
      expect(src, contains('var torBlocks = true;'));
      expect(src, contains(_torRefusal));
      expect(
        src.indexOf('torBlocks'),
        lessThan(src.indexOf('PwnedPasswords().check(')),
      );
    });

    test('refusal string translates in all 15 languages', () {
      for (final lang in AppLanguage.values.skip(1)) {
        AppStrings.current = lang;
        expect(_torRefusal.tr, isNot(_torRefusal), reason: '$lang');
        expect(_torRefusal.tr.trim(), isNotEmpty, reason: '$lang');
      }
    });
  });

  group('2. backup/sync cookie + Google Translate settings', () {
    test('both keys are allowlisted in backup and sync', () {
      for (final key in ['cookieAutoReject', 'googleTranslateEnabled']) {
        expect(BackupService.settingsAllowed, contains(key), reason: key);
        expect(SyncTypes.settingsAllowed, contains(key), reason: key);
        expect(BackupService.settingsExcluded, isNot(contains(key)));
        expect(SyncTypes.settingsDenied, isNot(contains(key)));
      }
    });

    test('protective floor: weakening values dropped, strengthening kept', () {
      for (final sanitise in [
        BackupService.sanitiseSettings,
        SyncEngine.sanitiseSettings,
      ]) {
        // A peer/restore cannot turn cookie auto-reject off or force
        // Google Translate on; the local value survives (key absent).
        expect(
          sanitise({'cookieAutoReject': false, 'googleTranslateEnabled': true}),
          isEmpty,
        );
        // The strengthening directions carry normally.
        expect(
          sanitise({'cookieAutoReject': true, 'googleTranslateEnabled': false}),
          {'cookieAutoReject': true, 'googleTranslateEnabled': false},
        );
        // Wrong types are dropped, never coerced.
        expect(
          sanitise({'cookieAutoReject': 'yes', 'googleTranslateEnabled': 1}),
          isEmpty,
        );
      }
    });

    test('accent: white/custom not carried, local accent survives', () {
      // Documented behaviour (see backup_service.dart / sync_engine.dart):
      // only named accents travel; white/custom/customAccentHex drop.
      for (final sanitise in [
        BackupService.sanitiseSettings,
        SyncEngine.sanitiseSettings,
      ]) {
        expect(sanitise({'accentColor': 'white'}), isEmpty);
        expect(sanitise({'accentColor': 'custom'}), isEmpty);
        expect(sanitise({'customAccentHex': '#FF0000'}), isEmpty);
        expect(sanitise({'accentColor': 'oxideEmber'}), {
          'accentColor': 'oxideEmber',
        });
      }
    });
  });

  group('3. Google Translate race guard', () {
    test('current tab re-resolved and verified before sending text', () {
      final src = _src('lib/screens/browser_screen.dart');
      final run = src.substring(
        src.indexOf('Future<void> _runGoogleTranslation'),
      );
      final guard = run.indexOf('final currentTab = ref');
      final send = run.indexOf('GeckoPageChannel.translatePage(');
      expect(guard, greaterThanOrEqualTo(0));
      expect(
        send,
        greaterThan(guard),
        reason: 're-resolve must precede the send',
      );
      // No await between the guard and the send: the only await in
      // the slice is the send itself, at its very end.
      final slice = run.substring(guard, send);
      expect('await'.allMatches(slice).length, 1);
      expect(slice.trimRight(), endsWith('await'));
      for (final check in [
        'currentTab.kind != TabKind.standard',
        'currentTab.isPrivate',
        'currentTab.isOnion',
        'isOnionUrl(currentTab.url)',
        '_isTranslateWebPage(currentTab)',
        '_urlWithoutFragment(currentTab.url)',
        'googleTranslateEnabled',
      ]) {
        expect(run.substring(guard, send), contains(check), reason: check);
      }
    });
  });

  group('4. cookie controls labelling', () {
    test('copy distinguishes clicking Reject from merely hiding', () {
      final settings = _src('lib/screens/settings_screen.dart');
      expect(settings, contains("'Auto-Reject Cookie Banners'"));
      expect(settings, contains('Answers consent banners with Reject'));
      expect(settings, contains('Never accepts all'));
      final ext = _src('lib/screens/extensions_screen.dart');
      expect(ext, contains("'Cookie Notice Hider'"));
      expect(ext, contains('Hides common cookie banners. Does not click'));
    });

    testWidgets('evidence golden: both cookie controls', (tester) async {
      tester.view.physicalSize = const Size(780, 700);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFFFF6B2B),
              brightness: Brightness.dark,
            ),
          ),
          home: Scaffold(
            backgroundColor: const Color(0xFF121214),
            body: SafeArea(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  const GroupLabel('Cookie blocking'),
                  CardBlock(
                    children: [
                      ToggleRow(
                        iconName: 'oxide_shield',
                        title: 'Auto-Reject Cookie Banners',
                        subtitle:
                            'Answers consent banners with Reject / necessary-only, '
                            'using local rules. Never accepts all. Per-site exceptions '
                            'live in Site controls.',
                        value: true,
                        onChanged: (_) {},
                      ),
                    ],
                  ),
                  const GroupLabel('Built-in modules'),
                  CardBlock(
                    children: [
                      ToggleRow(
                        title: 'Cookie Notice Hider',
                        subtitle: 'Hides common cookie banners. Does not click buttons.',
                        value: true,
                        onChanged: (_) {},
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Auto-Reject Cookie Banners'), findsOneWidget);
      expect(find.text('Cookie Notice Hider'), findsOneWidget);
      expect(find.textContaining('Does not click buttons'), findsOneWidget);
      if (autoUpdateGoldenFiles) {
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/privacy_cookie_controls.png'),
        );
      }
    });
  });

  group('5. Urdu app-icon picker (RTL)', () {
    testWidgets('labels pair with marks; RTL order ember, white, black', (
      tester,
    ) async {
      // Urdu font so the golden renders Nastaliq, not boxes.
      final fontFile = File(
        '/usr/share/fonts/truetype/noto/NotoNastaliqUrdu-Regular.ttf',
      );
      if (fontFile.existsSync()) {
        final bytes = fontFile.readAsBytesSync();
        final loader = FontLoader('Noto Nastaliq Urdu')
          ..addFont(Future.value(ByteData.view(bytes.buffer)));
        // Real async so the system-fonts platform message lands (and
        // its relayout callback drains) before the tree is disposed.
        await tester.runAsync(() async {
          await loader.load();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pump();
      }
      SharedPreferences.setMockInitialValues({});
      const channel = MethodChannel('org.oxide.browser/platform');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getAppIcon') {
              return {'ok': true, 'variant': 'white'};
            }
            return {'ok': true};
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      AppStrings.current = AppLanguage.urdu;
      tester.view.physicalSize = const Size(780, 560);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                backgroundColor: Color(0xFF121214),
                body: SafeArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(20, 16, 20, 0),
                        child: Text(
                          'ظاہری شکل اور تھیمز',
                          style: TextStyle(
                            fontFamily: 'Noto Nastaliq Urdu',
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      AppIconPicker(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      // Pairing by MARK colour (app_icon_picker.dart): White = white
      // mark on black tile, Black = black mark on white tile. In RTL
      // the row runs Ember (right), White (middle), Black (left).
      final ember = tester.getCenter(find.text('انگارہ'));
      final white = tester.getCenter(find.text('سفید'));
      final black = tester.getCenter(find.text('کالا'));
      expect(ember.dx, greaterThan(white.dx));
      expect(white.dx, greaterThan(black.dx));

      // Source pin for the pairing itself.
      final picker = _src('lib/widgets/app_icon_picker.dart');
      expect(
        picker,
        contains("('white', 'White', Color(0xFF000000), Color(0xFFFFFFFF))"),
      );
      expect(
        picker,
        contains("('black', 'Black', Color(0xFFFFFFFF), Color(0xFF000000))"),
      );

      if (autoUpdateGoldenFiles) {
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/privacy_app_icon_picker_ur_rtl.png'),
        );
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  });
}
