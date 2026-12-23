import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/screens/tab_grid_screen.dart';
import 'package:oxide_browser/screens/history_screen.dart';
import 'package:oxide_browser/screens/downloads_screen.dart';
import 'package:oxide_browser/screens/vault_screen.dart';

import 'support/onboarding_addon_mock.dart';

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
  // The add-on prompt listener (browser_shell.dart) subscribes on start, like the real app.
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

Future<void> _pumpApp(WidgetTester tester, Map<String, Object> prefs) async {
  _mockChannels();
  // Returning user (coach marks seen) and a clock-free Home, so the
  // goldens do not depend on the time of day.
  SharedPreferences.setMockInitialValues({
    'coach_seen_home_v1': true,
    'coach_seen_downloads_v1': true,
    'coach_seen_reader_v1': true,
    'home_show_clock_v1': false,
    'home_show_greeting_v1': false,
    ...prefs,
  });
  tester.view.physicalSize = const Size(390, 844);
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
  setUpAll(
    mockNetworkOffline,
  ); // mocked offline network for the whole file (no real icon fetches)
  testWidgets('parity: onboarding 1-4', (tester) async {
    mockAddonInstallsOk(); // mocked: Step 4 installs succeed
    mockAmoLookupOk();
    addTearDown(mockNetworkOffline);
    await _pumpApp(tester, {});
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_onboarding1.png'),
    );

    await tester.tap(find.text('Get Started'));
    await _settle(tester, 12);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_onboarding2.png'),
    );

    await tester.tap(find.text('Continue'));
    await _settle(tester, 12);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_onboarding3.png'),
    );

    await tester.tap(find.text('Continue'));
    await _settle(tester, 12);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_onboarding4.png'),
    );
  });

  testWidgets('parity: home', (tester) async {
    await _pumpApp(tester, {'has_completed_onboarding': true});
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_home.png'),
    );
  });

  testWidgets('parity: telemetry sheet', (tester) async {
    await _pumpApp(tester, {'has_completed_onboarding': true});
    // The Shield stats card sits below the fold on the new Home.
    await tester.ensureVisible(find.textContaining('of data saved'));
    await _settle(tester, 4);
    await tester.tap(find.textContaining('of data saved'));
    await _settle(tester, 14);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_telemetry.png'),
    );
  });

  testWidgets('parity: overflow menu', (tester) async {
    await _pumpApp(tester, {'has_completed_onboarding': true});
    // The dock's last button (more_vert) sits at the bottom right of the 390x844 surface.
    await tester.tapAt(const Offset(344, 795));
    await _settle(tester, 14);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_menu.png'),
    );
  });

  testWidgets('parity: tab grid', (tester) async {
    await _pumpApp(tester, {'has_completed_onboarding': true});
    await _push(
      tester,
      TabGridScreen(onClose: () {}, onOpenSettings: () {}, onBurn: () {}),
    );
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_tabs.png'),
    );
  });

  testWidgets('parity: settings', (tester) async {
    await _pumpApp(tester, {'has_completed_onboarding': true});
    await _push(tester, const SettingsScreen());
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_settings.png'),
    );
  });

  testWidgets('parity: history', (tester) async {
    await _pumpApp(tester, {'has_completed_onboarding': true});
    await _push(tester, const HistoryBookmarksScreen());
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_history.png'),
    );
  });

  testWidgets('parity: downloads', (tester) async {
    await _pumpApp(tester, {'has_completed_onboarding': true});
    await _push(tester, const DownloadsScreen());
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_downloads.png'),
    );
  });

  testWidgets('parity: vault', (tester) async {
    await _pumpApp(tester, {'has_completed_onboarding': true});
    await _push(tester, const VaultScreen());
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/flutter_vault.png'),
    );
  });
}
