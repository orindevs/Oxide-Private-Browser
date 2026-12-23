// 16 Dec 2026: About Oxide Browser cleanup (phase 52). One version badge, a primary default-browser
// button, four single-line engine specs, a copy-icon diagnostics row, and the attributions moved to
// the Open-Source Licenses sub-screen.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/screens/settings_screen.dart';

const _channels = [
  'org.oxide.browser/platform',
  'org.oxide.browser/shield_events',
  'org.oxide.browser/tor_events',
  'org.oxide.browser/permission_events',
  'org.oxide.browser/gecko',
  'org.oxide.browser/gecko_events',
];

final List<MethodCall> _platformCalls = [];

void _mockChannels() {
  _platformCalls.clear();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in _channels) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
      if (name == 'org.oxide.browser/platform') _platformCalls.add(call);
      if (call.method == 'vaultAvailable') {
        return {'ok': true, 'available': false};
      }
      if (call.method == 'getPlatformInfo') {
        return {'ok': true, 'geckoVersion': '162.0.20261204170453'};
      }
      if (call.method == 'getShieldStats') {
        return {'ok': true, 'rulesLoaded': 4321};
      }
      if (call.method == 'openDefaultAppsSettings') return {'ok': true};
      return <String, Object?>{
        'ok': false,
        'available': false,
        'status': 'off',
      };
    });
  }
  messenger.setMockStreamHandler(
    const EventChannel('org.oxide.browser/addon_events'),
    MockStreamHandler.inline(onListen: (args, events) {}, onCancel: (args) {}),
  );
}

Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _pumpApp(WidgetTester tester) async {
  _mockChannels();
  SharedPreferences.setMockInitialValues({'has_completed_onboarding': true});
  tester.view.physicalSize = const Size(390, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(const ProviderScope(child: OxideApp()));
  await _settle(tester);
}

Future<void> _push(WidgetTester tester, Widget page) async {
  final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
  nav.push(MaterialPageRoute(builder: (_) => page));
  await tester.pump();
  await _settle(tester, 10);
}

void main() {
  group('source', () {
    late String settings;
    late String platform;
    late String mainActivity;
    setUpAll(() {
      settings = File('lib/screens/settings_screen.dart').readAsStringSync();
      platform = File('lib/services/platform_service.dart').readAsStringSync();
      mainActivity = File(
        'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
      ).readAsStringSync();
    });

    test('the removed rows and duplicate licence card are gone', () {
      for (final gone in [
        'App version',
        "_infoRow('Build'",
        'Native Shield Filter Engine',
        'Rule count',
        'Tor Onion client status',
        'Licence and attribution',
        'Zero-PII diagnostic info copied.',
        'Copy Zero-PII Diagnostic Info',
        'Engine and specs',
        "_infoRow('GeckoView Engine'",
      ]) {
        expect(settings.contains(gone), isFalse, reason: gone);
      }
    });

    test('the new copy and wiring are present', () {
      expect(settings.contains("'Set as Default Browser'"), isTrue);
      expect(settings.contains("'v1.2.0 · Build 12'"), isTrue);
      expect(settings.contains("GroupLabel('Protection')"), isTrue);
      // The Mozilla GeckoView attribution stays in Open-Source Licenses.
      expect(settings.contains("'Mozilla GeckoView'"), isTrue);
      expect(
        settings.contains("_infoRow('App License', 'GNU GPL-3.0')"),
        isTrue,
      );
    });

    test('the default-apps channel is wired on both sides', () {
      // dart format wrapped the arrow body onto its own line.
      expect(
        platform,
        contains(
          RegExp(
            r"openDefaultAppsSettings\(\) =>\s*_invoke\('openDefaultAppsSettings'\)",
          ),
        ),
      );
      expect(mainActivity.contains('"openDefaultAppsSettings" ->'), isTrue);
      expect(
        mainActivity.contains('Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS'),
        isTrue,
      );
    });
  });

  group('screen', () {
    testWidgets('hero, default button, and protection rows', (
      tester,
    ) async {
      await _pumpApp(tester);
      await _push(tester, const SettingsScreen());
      await tester.tap(find.text('About Oxide Browser').first);
      await _settle(tester, 10);
      expect(tester.takeException(), isNull);

      expect(find.text('Oxide Browser'), findsOneWidget);
      expect(find.text('v1.2.0 · Build 12'), findsOneWidget);
      expect(find.text('Set as Default Browser'), findsOneWidget);

      expect(find.text('PROTECTION'), findsOneWidget);
      expect(find.text('GeckoView Engine'), findsNothing);
      expect(find.text('Ad & Tracker Shield'), findsOneWidget);
      expect(find.text('uBlock Origin 1.77.4 · 4321 rules'), findsOneWidget);
      expect(find.text('Tor'), findsOneWidget);
      expect(find.text('Off'), findsOneWidget);
      expect(find.text('App License'), findsOneWidget);
      expect(find.text('GNU GPL-3.0'), findsOneWidget);

      expect(find.text('Licence and attribution'), findsNothing);
      expect(find.text('App version'), findsNothing);
    });

    testWidgets('default button calls the native default-apps channel', (
      tester,
    ) async {
      await _pumpApp(tester);
      await _push(tester, const SettingsScreen());
      await tester.tap(find.text('About Oxide Browser').first);
      await _settle(tester, 10);

      await tester.tap(find.text('Set as Default Browser'));
      await _settle(tester, 4);
      expect(
        _platformCalls.any((c) => c.method == 'openDefaultAppsSettings'),
        isTrue,
      );
    });

    testWidgets(
      'licences sub-screen lists the six attributions, left-aligned',
      (tester) async {
        await _pumpApp(tester);
        await _push(tester, const SettingsScreen());
        await tester.tap(find.text('About Oxide Browser').first);
        await _settle(tester, 10);
        await tester.tap(find.text('Open-Source Licenses'));
        await _settle(tester, 10);

        for (final name in [
          'Oxide Browser',
          'Mozilla GeckoView',
          'Tor Project',
          'uBlock Origin 1.77.4',
          'EasyList and EasyPrivacy',
          'Google Sans Flex',
        ]) {
          expect(find.text(name), findsOneWidget, reason: name);
        }
        final title = tester.getTopLeft(find.text('Mozilla GeckoView'));
        final card = tester.getTopLeft(find.text('Tor Project'));
        expect(
          (title.dx - card.dx).abs() < 1,
          isTrue,
          reason: 'GeckoView dx=${title.dx} Tor dx=${card.dx}',
        );
      },
    );

  });
}
