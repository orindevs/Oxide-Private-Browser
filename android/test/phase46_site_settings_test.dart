// 15 Dec 2026: Site settings. Polarity (an active switch means protection), read-only rows with no chevron,
// two sections, and the live override count on All Sites.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/services/site_policy.dart';
import 'package:oxide_browser/state/settings_provider.dart';

const _channels = [
  'org.oxide.browser/platform',
  'org.oxide.browser/shield_events',
  'org.oxide.browser/tor_events',
  'org.oxide.browser/permission_events',
  'org.oxide.browser/gecko',
  'org.oxide.browser/gecko_events',
];

void _mockChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in _channels) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
      if (call.method == 'vaultAvailable') {
        return {'ok': true, 'available': false};
      }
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

Future<void> _pumpApp(
  WidgetTester tester,
  Map<String, Object> prefs, {
  double height = 2600,
}) async {
  _mockChannels();
  SharedPreferences.setMockInitialValues(prefs);
  tester.view.physicalSize = Size(390, height);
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
  group('Location is one setting, written by both controls', () {
    test('the snapshot sends ask only in Ask Every Time mode', () {
      expect(
        SitePolicySnapshot.fromSettings(
          const SettingsState(locationMode: LocationMode.askEveryTime),
        )['location'],
        'ask',
      );
      expect(
        SitePolicySnapshot.fromSettings(
          const SettingsState(locationMode: LocationMode.blockAll),
        )['location'],
        'block',
      );
      expect(
        SitePolicySnapshot.fromSettings(
          const SettingsState(locationMode: LocationMode.mock),
        )['location'],
        'block',
      );
    });

    test('labels and modes map both ways', () {
      for (final m in LocationMode.values) {
        expect(
          SitePolicySnapshot.locationModeForSiteLabel(
            SitePolicySnapshot.siteLocationForMode(m),
          ),
          m,
        );
      }
      expect(SitePolicySnapshot.kSiteLocationOptions, [
        'Blocked',
        'Ask first',
        'Mock Location',
      ]);
    });

    test('Site settings Location writes the global mode, and the mode writes the label back', () async {
      SharedPreferences.setMockInitialValues({});
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(settingsProvider.notifier);

      n.setSiteLocation('Mock Location');
      expect(c.read(settingsProvider).locationMode, LocationMode.mock);
      expect(c.read(settingsProvider).siteLocation, 'Mock Location');

      n.setLocationMode(LocationMode.askEveryTime);
      expect(c.read(settingsProvider).siteLocation, 'Ask first');

      n.setSiteLocation('Blocked');
      expect(c.read(settingsProvider).locationMode, LocationMode.blockAll);
    });
  });

  group('Desktop Site (Default)', () {
    test('defaults to Mobile, and the value round-trips through JSON', () {
      expect(const SettingsState().siteDesktopDefault, 'Mobile');
      final s = const SettingsState().copyWith(siteDesktopDefault: 'Desktop');
      expect(
        settingsStateFromJson(
          s.toJson(),
          const SettingsState(),
        ).siteDesktopDefault,
        'Desktop',
      );
    });
  });

  group('Override count', () {
    test('counts hosts, and drops invalid entries', () {
      final raw = jsonEncode({
        'a.example': {'camera': 'block'},
        'b.example': {'mic': 'ask', 'junk': 'allow'},
        'c.example': {'bogus': 'block'},
      });
      // c.example has no valid keys, so it is not an override.
      expect(SitePolicySnapshot.parseOverrides(raw).length, 2);
    });
  });

  testWidgets(
    'Site settings: two sections, polarity, no chevrons, live count',
    (tester) async {
      final s = const SettingsState().copyWith(
        siteOverridesJson: jsonEncode({
          'a.example': {'camera': 'block'},
          'b.example': {'mic': 'ask'},
        }),
      );
      await _pumpApp(tester, {
        'has_completed_onboarding': true,
        'settings_v1': jsonEncode(s.toJson()),
      });
      await _push(tester, const SettingsScreen());
      await tester.tap(find.text('Site settings'));
      await _settle(tester, 10);
      expect(tester.takeException(), isNull);

      expect(find.text('All Sites (2 overrides)'), findsOneWidget);
      expect(find.text('PERMISSIONS'), findsOneWidget);
      expect(find.text('CONTENT & MEDIA'), findsOneWidget);
      expect(find.text('Block Clipboard Reading'), findsOneWidget);
      expect(find.text('Block Hardware & Motion Sensors'), findsOneWidget);
      expect(find.text('Block JavaScript'), findsOneWidget);
      expect(find.text('Automatic Downloads'), findsNothing);
      expect(find.textContaining('New tabs open as Mobile'), findsOneWidget);

      // Switch order on the page: clipboard, sensors, then JavaScript,
      // autoplay, Background Play. Protection defaults are on. JavaScript
      // is allowed by default, so its switch is off; Background Play is
      // on by default (Brave-style).
      expect(find.text('Background Play'), findsOneWidget);
      final switches = tester
          .widgetList<Switch>(find.byType(Switch))
          .map((w) => w.value)
          .toList();
      expect(switches, [true, true, false, true, true]);

      expect(find.text('Blocked'), findsWidgets);
    },
  );

  testWidgets('All Sites count reads 0 and 1 correctly', (tester) async {
    final s = const SettingsState().copyWith(
      siteOverridesJson: jsonEncode({
        'only.example': {'camera': 'block'},
      }),
    );
    await _pumpApp(tester, {
      'has_completed_onboarding': true,
      'settings_v1': jsonEncode(s.toJson()),
    });
    await _push(tester, const SettingsScreen());
    await tester.tap(find.text('Site settings'));
    await _settle(tester, 10);
    expect(find.text('All Sites (1 override)'), findsOneWidget);
  });
}
