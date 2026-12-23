import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/screens/onboarding_screen.dart';

import 'support/onboarding_addon_mock.dart';

/// Phase 22: the four onboarding pages fit the screen. No page needs scrolling on a phone
/// (checked on a normal and a small phone), and no layout overflow is reported.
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
}

Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  // Phone sizes in logical pixels, with a 24 px status bar and a 24 px navigation bar. 360x800 is
  // the shape of the owner's phone (its screenshots are 713 x 1568). 390x844 is a common tall phone.
  for (final size in const [Size(360, 800), Size(390, 844)]) {
    testWidgets(
      'onboarding pages fit ${size.width.toInt()}x${size.height.toInt()} without scrolling',
      (tester) async {
        _mockChannels();
        mockAddonInstallsOk();
        mockAmoLookupOk();
        addTearDown(() => HttpOverrides.global = null);
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetPadding);
        await tester.pumpWidget(const ProviderScope(child: OxideApp()));
        await _settle(tester, 10);
        expect(find.byType(OnboardingScreen), findsOneWidget);

        for (var page = 0; page < 4; page++) {
          // Overflow errors are reported as framework exceptions in tests.
          expect(
            tester.takeException(),
            isNull,
            reason: 'overflow on page ${page + 1}',
          );
          final scrollables = tester
              .widgetList<Scrollable>(
                find.descendant(
                  of: find.byType(OnboardingScreen),
                  matching: find.byType(Scrollable),
                ),
              )
              .where((s) => s.axis == Axis.vertical);
          for (final s in scrollables) {
            // PageView keeps neighbouring pages built off-screen; only the
            // visible page must fit without scrolling.
            final rect = tester.getRect(find.byWidget(s));
            if (rect.center.dx < 0 || rect.center.dx > size.width) continue;
            final state = tester.state<ScrollableState>(find.byWidget(s));
            expect(
              state.position.maxScrollExtent,
              lessThanOrEqualTo(0.5),
              reason:
                  'page ${page + 1} needs to scroll at ${size.width.toInt()}x${size.height.toInt()}',
            );
          }
          final next = find.text(page == 0 ? 'Get Started' : 'Continue');
          if (next.evaluate().isEmpty) {
            // The last step has its own actions in place of Continue.
            expect(page, 3, reason: 'only step 4 has no Continue');
            expect(find.text('Set as Default Browser'), findsOneWidget);
            expect(find.text('Open Home'), findsOneWidget);
            break;
          }
          await tester.tap(next);
          await _settle(tester, 12);
        }
      },
    );
  }
}
