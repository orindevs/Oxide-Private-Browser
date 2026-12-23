// 15 Dec 2026: Privacy & Security renders the new sections, and the Spoofed location screen opens.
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
  double height = 844,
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
  testWidgets(
    'Privacy & Security shows the new sections in Mock Location mode',
    (tester) async {
      final mock = const SettingsState().copyWith(
        locationMode: LocationMode.mock,
        mockPlace: 'tokyo',
        mockLatitude: 35.6762,
        mockLongitude: 139.6503,
        mockTimezone: 'Asia/Tokyo',
        mockJitterKm: 2,
      );
      // A tall surface builds the whole Privacy list at once, so every row can be found without scrolling.
      await _pumpApp(tester, {
        'has_completed_onboarding': true,
        'settings_v1': jsonEncode(mock.toJson()),
      }, height: 2600);
      await _push(tester, const SettingsScreen());
      await tester.tap(find.text('Privacy & Security'));
      await _settle(tester, 10);
      expect(tester.takeException(), isNull);

      for (final text in [
        'HTTPS-ONLY MODE', // group labels are upper-cased
        'LOCATION & SENSOR PRIVACY',
        'Block All',
        'Ask Every Time',
        'Fake location',
        'Fake location',
        'Block Motion & Orientation Sensors',
        'ONION ROUTING (TOR NETWORK)',
        'Tor Routing Mode',
        'Clear Browsing Data',
        'Auto-Clear Data on Exit',
      ]) {
        expect(find.text(text), findsWidgets, reason: text);
      }
      expect(find.text('Activation Mode'), findsNothing);
      expect(find.text('Tokyo, Japan · 35.676, 139.650 · ±2 km'), findsOneWidget);

      await tester.tap(find.text('Fake location').last);
      await _settle(tester, 10);
      expect(tester.takeException(), isNull);
      expect(
        find.textContaining('PLACE ·'),
        findsOneWidget,
      ); // group labels are upper-cased
      expect(find.text('Search city or country'), findsOneWidget);
      expect(find.text('Tokyo, Japan'), findsWidgets);
      await tester.enterText(find.byType(TextField).first, 'Dubai');
      await _settle(tester, 4);
      expect(find.text('Dubai, United Arab Emirates'), findsOneWidget);
      await tester.tap(find.text('Dubai, United Arab Emirates'));
      await _settle(tester, 4);
      expect(tester.takeException(), isNull);
      expect(find.text('Random offset'), findsOneWidget);
      expect(find.text('Save custom location'), findsNothing);

      await tester.tap(find.text('Custom coordinates'));
      await _settle(tester, 6);
      expect(tester.takeException(), isNull);
      expect(find.text('Save custom location'), findsOneWidget);
    },
  );
}
