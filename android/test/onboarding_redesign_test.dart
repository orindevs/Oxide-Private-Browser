import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/onboarding_screen.dart';
import 'package:oxide_browser/state/settings_provider.dart';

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
  for (final name in const [
    'org.oxide.browser/addon_events',
    'org.oxide.browser/shield_events',
    'org.oxide.browser/tor_events',
    'org.oxide.browser/permission_events',
    'org.oxide.browser/gecko_events',
  ]) {
    messenger.setMockStreamHandler(
      EventChannel(name),
      MockStreamHandler.inline(
        onListen: (args, events) {},
        onCancel: (args) {},
      ),
    );
  }
}

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<ProviderContainer> _pump(WidgetTester tester) async {
  _mockChannels();
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetPadding);
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const OxideApp()),
  );
  await _settle(tester, 10);
  expect(find.byType(OnboardingScreen), findsOneWidget);
  return container;
}

void main() {
  setUpAll(mockNetworkOffline);
  tearDownAll(() => mockNetworkOffline());

  testWidgets('four screens: welcome, shield, make yours, protected', (
    tester,
  ) async {
    mockAddonInstallsOk();
    final container = await _pump(tester);
    expect(find.text('STEP 1 OF 4'), findsOneWidget);
    expect(find.text('No account  ·  No tracking  ·  No AI'), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-skip')), findsOneWidget);

    await tester.tap(find.text('Get Started'));
    await _settle(tester, 12);
    expect(find.text('Choose your shield'), findsOneWidget);
    expect(find.text('Standard'), findsOneWidget);
    expect(find.text('Strict'), findsOneWidget);

    // Strict applies immediately.
    await tester.tap(find.text('Strict'));
    await _settle(tester, 4);
    var s = container.read(settingsProvider);
    expect(s.shieldLevel, ShieldLevel.aggressive);
    expect(s.httpsMode, HttpsMode.strict);
    expect(s.antiFingerprinting, isTrue);
    expect(s.fingerprintStrict, isTrue);
    expect(s.cookieAutoReject, isTrue);

    await tester.tap(find.text('Continue'));
    await _settle(tester, 12);
    expect(find.text('Make it yours'), findsOneWidget);

    await tester.tap(find.text('Startpage'));
    await tester.tap(find.text('Vivid'));
    await _settle(tester, 4);
    s = container.read(settingsProvider);
    expect(s.defaultEngine, SearchEngineId.startpage);
    expect(s.glassStyle, GlassStyle.vivid);

    await tester.tap(find.text('Continue'));
    await _settle(tester, 12);
    expect(find.text('STEP 4 OF 4'), findsOneWidget);
    expect(find.text("You're protected."), findsOneWidget);
    expect(find.text('Search with Startpage'), findsOneWidget);
    expect(find.text('Strict shield'), findsOneWidget);
    expect(find.text('Oxide Shield built in'), findsOneWidget);
    expect(find.text('Background audio controls'), findsOneWidget);
    expect(find.text('Open Home'), findsOneWidget);
    expect(find.byKey(const ValueKey('onboarding-skip')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('swipe moves between screens', (tester) async {
    mockAddonInstallsOk();
    await _pump(tester);
    await tester.fling(find.byType(PageView), const Offset(-300, 0), 800);
    await _settle(tester, 14);
    expect(find.text('Choose your shield'), findsOneWidget);
    await tester.fling(find.byType(PageView), const Offset(300, 0), 800);
    await _settle(tester, 14);
    expect(find.text('STEP 1 OF 4'), findsOneWidget);
  });

  testWidgets('skip finishes onboarding with current choices', (tester) async {
    mockAddonInstallsOk();
    final container = await _pump(tester);
    await tester.tap(find.text('Get Started'));
    await _settle(tester, 12);
    await tester.tap(find.text('Standard'));
    await _settle(tester, 4);
    await tester.tap(find.byKey(const ValueKey('onboarding-skip')));
    await _settle(tester, 14);
    expect(find.byType(OnboardingScreen), findsNothing);
    final s = container.read(settingsProvider);
    expect(s.hasCompletedOnboarding, isTrue);
    expect(s.shieldLevel, ShieldLevel.standard);
    expect(s.httpsMode, HttpsMode.balanced);
  });

  testWidgets(
    'uBlock default install never blocks onboarding; finish asks notifications once',
    (tester) async {
      // Any add-on install call from Dart during onboarding is a failure:
      // uBlock is default-on, but native installs it in the background after
      // onboarding/Home, never as a blocking onboarding step.
      var installCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('org.oxide.browser/addons'),
            (call) async {
              if (call.method == 'installUblock' || call.method == 'install') {
                installCalls++;
              }
              return <String, Object?>{'ok': true};
            },
          );
      final container = await _pump(tester);
      await tester.tap(find.text('Get Started'));
      await _settle(tester, 12);
      await tester.tap(find.text('Continue'));
      await _settle(tester, 12);
      await tester.tap(find.text('Continue'));
      await _settle(tester, 12);
      expect(find.text("You're protected."), findsOneWidget);
      expect(find.text('Oxide Shield built in'), findsOneWidget);
      expect(installCalls, 0);
      await tester.tap(find.text('Open Home'));
      await _settle(tester, 14);
      expect(find.byType(OnboardingScreen), findsNothing);
      expect(container.read(settingsProvider).hasCompletedOnboarding, isTrue);
      expect(
        container.read(settingsProvider).notificationPermissionAsked,
        isTrue,
      );
      expect(installCalls, 0);
    },
  );

  testWidgets('TalkBack labels and reduced motion', (tester) async {
    mockAddonInstallsOk();
    _mockChannels();
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      const ProviderScope(
        child: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: OxideApp(),
        ),
      ),
    );
    await _settle(tester, 10);
    final handle = tester.ensureSemantics();
    expect(find.bySemanticsLabel('Step 1 of 4'), findsOneWidget);
    await tester.tap(find.text('Get Started'));
    await _settle(tester, 12);
    expect(
      find.bySemanticsLabel(RegExp('Strict shield, Maximum protection')),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel(RegExp('Demo: .* trackers')), findsOneWidget);
    handle.dispose();
    expect(tester.takeException(), isNull);
  });
}
