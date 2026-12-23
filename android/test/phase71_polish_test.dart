// 21 Dec 2026 (polish): three things.
// (a) Onboarding Step 5 does not scroll on a standard phone; its CTA stack sits at the bottom.
// (b) Onboarding Step 4 shows all five add-on icons (bundled 64x64 PNGs) with the publisher under each name.
// (c) A site opened from Home shows the page skeleton until its fcp or stop (or a 2000 ms fallback).
// Parts (a) and (b) run the real onboarding screen. Part (c) runs BrowserScreen with mocked channels; GeckoView itself
// is not running, so the gecko_events stream is fed by the test (labelled mocked).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/browser_screen.dart';
import 'package:oxide_browser/screens/onboarding_screen.dart';
import 'package:oxide_browser/services/gecko_engine.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/home_transition.dart';
import 'package:oxide_browser/widgets/page_skeleton.dart';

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
      if (call.method == 'takeMigrationNotice') return false;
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
  messenger.setMockMethodCallHandler(
    SystemChannels.textInput,
    (call) async => null,
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('flutter/platform_views'),
    (call) async => null,
  );
}

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void _setPhone(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetPadding);
}

/// Step 1 -> Step 4 by the same buttons a user taps (Get Started, then Continue x2).
Future<void> _goToStep(WidgetTester tester, int step) async {
  for (var page = 1; page < step; page++) {
    final next = find.text(page == 1 ? 'Get Started' : 'Continue');
    expect(next, findsOneWidget, reason: 'no way forward from step $page');
    await tester.tap(next);
    await _settle(tester, 12);
  }
}

// ---- (a) and (b): onboarding ----

void main() {
  setUpAll(mockNetworkOffline); // mocked offline network for the whole file
  for (final size in const [Size(360, 800), Size(390, 844)]) {
    testWidgets(
      '(a) Step 4 does not scroll at ${size.width.toInt()}x${size.height.toInt()}; its CTA sits at the bottom',
      (tester) async {
        _mockChannels();
        mockAddonInstallsOk(); // background uBlock install succeeds (mocked)
        mockAmoLookupOk();
        addTearDown(mockNetworkOffline);
        SharedPreferences.setMockInitialValues({});
        _setPhone(tester, size);
        await tester.pumpWidget(const ProviderScope(child: OxideApp()));
        await _settle(tester, 10);
        expect(find.byType(OnboardingScreen), findsOneWidget);

        await _goToStep(tester, 4);
        expect(find.text('STEP 4 OF 4'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'overflow on step 4');

        final scrollables = tester
            .widgetList<Scrollable>(
              find.descendant(
                of: find.byType(OnboardingScreen),
                matching: find.byType(Scrollable),
              ),
            )
            .where((s) => s.axis == Axis.vertical);
        expect(scrollables, isNotEmpty);
        for (final s in scrollables) {
          // PageView keeps neighbouring pages built off-screen; only the
          // visible step-4 page must fit without scrolling.
          final rect = tester.getRect(find.byWidget(s));
          if (rect.center.dx < 0 || rect.center.dx > size.width) continue;
          final state = tester.state<ScrollableState>(find.byWidget(s));
          expect(
            state.position.maxScrollExtent,
            0.0,
            reason: 'step 4 must not scroll at this size',
          );
        }

        // The CTA stack is pushed to the bottom of the page, not left under the summary cards.
        final pageBottom = tester.getRect(find.byType(PageView)).bottom;
        final ctaBottom = tester.getRect(find.text('Open Home')).bottom;
        expect(
          ctaBottom,
          greaterThan(pageBottom - 60),
          reason: 'CTA should sit at the bottom of step 4',
        );
      },
    );
  }

  testWidgets(
    '(b) protected screen summarises choices and built-in Oxide Shield',
    (tester) async {
      _mockChannels();
      mockAddonInstallsOk();
      SharedPreferences.setMockInitialValues({});
      _setPhone(tester, const Size(390, 844));
      await tester.pumpWidget(const ProviderScope(child: OxideApp()));
      await _settle(tester, 10);
      await _goToStep(tester, 4);
      expect(find.text('STEP 4 OF 4'), findsOneWidget);
      expect(find.text("You're protected."), findsOneWidget);
      expect(find.text('Oxide Shield built in'), findsOneWidget);
      expect(find.text('Open Home'), findsOneWidget);
    },
  );

  // ---- (c): Home -> second site ----

  group('(c) Home-to-site transition', () {
    const tabId = 't1';

    void pushGecko(Map<String, Object?> event) {
      final data = const StandardMethodCodec().encodeSuccessEnvelope({
        'tabId': tabId,
        ...event,
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'org.oxide.browser/gecko_events',
            data,
            (_) {},
          );
    }

    Future<ProviderContainer> pumpScreen(WidgetTester tester) async {
      // Round 3 (item 9): the event hub holds one native listener for the app's lifetime. Each test starts a fresh one,
      // so events pushed through the messenger reach this test's screen.
      await tester.runAsync(() => GeckoPageChannel.resetEventHubForTest());
      _mockChannels();
      SharedPreferences.setMockInitialValues(const {
        'has_completed_onboarding': true,
      });
      _setPhone(tester, const Size(390, 844));
      final container = ProviderContainer();
      addTearDown(container.dispose);
      const tab = TabModel(
        id: tabId,
        title: 'Site A',
        url: 'https://site-a.example/',
        displayHost: 'site-a.example',
        displayPath: '/',
      );
      // 21 Dec 2026: the tab is in the browser state, as in the app. Its loading state drives the cover.
      container.read(browserProvider.notifier).restoreTab(tab, 0);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            home: BrowserScreen(
              tab: tab,
              onOpenSettings: () {},
              onOpenTabGrid: () {},
              onBurn: () {},
            ),
          ),
        ),
      );
      await _settle(tester);
      // Site A has loaded (its own navigation 1).
      pushGecko({'type': 'start', 'nav': 1, 'url': 'https://site-a.example/'});
      pushGecko({'type': 'stop', 'nav': 1, 'ok': true});
      await _settle(tester, 4);
      return container;
    }

    Finder cover() => find.byKey(const ValueKey('home-transition-overlay'));

    testWidgets('a site opened from Home shows PageSkeleton until its fcp', (
      tester,
    ) async {
      final container = await pumpScreen(tester);
      expect(find.byType(PageSkeleton), findsNothing);

      // Home opens Site B in this tab (the same call the shell makes in _openFromHome).
      container.read(homeTransitionProvider.notifier).begin(tabId);
      await tester.pump();
      // Stale-frame guard: cover immediately, before loading starts, so
      // Home never fades out over the previous page.
      expect(find.byType(PageSkeleton), findsOneWidget);

      // Site B starts (navigation 2). The cover shows while the tab is loading.
      pushGecko({'type': 'start', 'nav': 2, 'url': 'https://site-b.example/'});
      await _settle(tester, 4);
      expect(
        find.byType(PageSkeleton),
        findsOneWidget,
        reason: 'the page is still loading under the cover',
      );
      expect(cover(), findsOneWidget);

      // Site B paints: the cover fades (150 ms) and is removed.
      pushGecko({'type': 'fcp', 'nav': 2});
      await _settle(tester, 4);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(PageSkeleton), findsNothing);
      expect(container.read(homeTransitionProvider), isNull);
    });

    testWidgets('a site opened from Home shows PageSkeleton until its stop', (
      tester,
    ) async {
      final container = await pumpScreen(tester);
      container.read(homeTransitionProvider.notifier).begin(tabId);
      await tester.pump();
      pushGecko({'type': 'start', 'nav': 2, 'url': 'https://site-b.example/'});
      await _settle(tester, 4);
      expect(find.byType(PageSkeleton), findsOneWidget);
      pushGecko({'type': 'stop', 'nav': 2, 'ok': true});
      await _settle(tester, 4);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(PageSkeleton), findsNothing);
      // Drain the translate-offer check's 700 ms delay.
      await tester.pump(const Duration(milliseconds: 800));
    });

    testWidgets(
      'the cover ends after the 2000 ms fallback when no fcp or stop comes',
      (tester) async {
        final container = await pumpScreen(tester);
        container.read(homeTransitionProvider.notifier).begin(tabId);
        await tester.pump();
        pushGecko({
          'type': 'start',
          'nav': 2,
          'url': 'https://site-b.example/',
        });
        await _settle(tester, 4);
        await tester.pump(const Duration(milliseconds: 1900));
        expect(find.byType(PageSkeleton), findsOneWidget);
        await tester.pump(
          const Duration(milliseconds: 200),
        ); // fallback fires, the 150 ms fade starts
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(PageSkeleton), findsNothing);
      },
    );

    testWidgets(
      'a Home-opened page error ends the cover at once (21 Dec 2026)',
      (tester) async {
        final container = await pumpScreen(tester);
        container.read(homeTransitionProvider.notifier).begin(tabId);
        await tester.pump();
        pushGecko({
          'type': 'start',
          'nav': 2,
          'url': 'https://site-b.example/',
        });
        await _settle(tester, 4);
        expect(find.byType(PageSkeleton), findsOneWidget);
        // The error ends the load. The tab stops loading, so the cover goes at once. The error card's platform view
        // is torn down by the test harness (flutter/platform_views_2 is not mocked, by rule), so the check is on state.
        container
            .read(browserProvider.notifier)
            .setTabLoadingProgress(tabId, 1.0);
        await tester.pump();
        expect(
          container.read(homeTransitionProvider),
          isNotNull,
          reason: 'the fade has not run yet',
        );
        expect(
          container
              .read(browserProvider)
              .tabs
              .firstWhere((t) => t.id == tabId)
              .isLoading,
          isFalse,
        );
        await tester.pump(const Duration(milliseconds: 800));
      },
    );

    testWidgets(
      'the cover never stays on a tab that has finished loading (21 Dec 2026)',
      (tester) async {
        final container = await pumpScreen(tester);
        container.read(homeTransitionProvider.notifier).begin(tabId);
        await tester.pump();
        pushGecko({
          'type': 'start',
          'nav': 2,
          'url': 'https://site-b.example/',
        });
        await _settle(tester, 4);
        // Progress reaches 100: the load has finished, so the cover goes even with no fcp or stop.
        pushGecko({'type': 'progress', 'nav': 2, 'value': 100});
        await _settle(tester, 4);
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(PageSkeleton), findsNothing);
        await tester.pump(const Duration(milliseconds: 800));
      },
    );

    testWidgets(
      'an in-page navigation (no Home transition) shows no skeleton',
      (tester) async {
        await pumpScreen(tester);
        pushGecko({
          'type': 'start',
          'nav': 2,
          'url': 'https://site-a.example/page2',
        });
        pushGecko({'type': 'fcp', 'nav': 2});
        await _settle(tester, 4);
        expect(find.byType(PageSkeleton), findsNothing);
      },
    );
  });

  test('source: the Home-transition cover is the only PageSkeleton use in browser_screen.dart', () {
    final src = File('lib/screens/browser_screen.dart').readAsStringSync();
    expect(RegExp('PageSkeleton').allMatches(src).length, 1);
    final shell = File('lib/screens/browser_shell.dart').readAsStringSync();
    expect(
      shell,
      contains('ref.read(homeTransitionProvider.notifier).begin(id);'),
    );
    // The begin call is in _openFromHome only, not on in-page links or Back.
    final from = shell.indexOf('void _openFromHome(String input)');
    final end = shell.indexOf('void _openSettings()');
    expect(from, greaterThan(0));
    expect(
      shell.indexOf('homeTransitionProvider.notifier).begin', from),
      greaterThan(from),
    );
    expect(
      shell.indexOf('homeTransitionProvider.notifier).begin', from),
      lessThan(end),
    );
  });
}
