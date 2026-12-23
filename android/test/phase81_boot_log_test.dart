// BOOT_DEBUG (temporary, 21 Dec 2026): tests for lib/services/boot_log.dart. Pure Dart: the channel is not mocked here,
// so the calls take the "channel not ready" path (MissingPluginException is caught and never escapes).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/boot_log.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/widgets/error_recovery_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('bootScrub', () {
    test('removes full URLs and about: URLs', () {
      final out = bootScrub(
        'loading https://example.com/private?q=1 and about:blank now',
      );
      expect(out, isNot(contains('example.com')));
      expect(out, isNot(contains('private?q=1')));
      expect(out, isNot(contains('about:blank')));
      expect(out, contains('<url>'));
    });

    test('removes host-like tokens', () {
      final out = bootScrub('tor relay node.example.org failed');
      expect(out, isNot(contains('node.example.org')));
      expect(out, contains('<host>'));
    });

    test('caps the length and collapses whitespace', () {
      final out = bootScrub('a   b\n\tc ${'x' * 500}', max: 20);
      expect(out.length, lessThanOrEqualTo(23)); // 20 characters plus "..."
      expect(out, startsWith('a b c'));
    });
  });

  group('bootScrubFrame', () {
    test('keeps file names in stack frames', () {
      final out = bootScrubFrame(
        '#0 _BrowserShellState.initState (package:oxide_browser/screens/browser_shell.dart:70:5)',
      );
      expect(out, contains('browser_shell.dart:70:5'));
    });

    test('still removes URLs from frames', () {
      final out = bootScrubFrame(
        'at https://secret.example/path main.dart:1:1',
      );
      expect(out, isNot(contains('secret.example')));
      expect(out, contains('main.dart:1:1'));
    });
  });

  test('bootLog never throws when the channel is not ready', () async {
    bootLog('test line', tag: 'test');
    bootLog('second line with https://x.example', tag: 'test');
    bootFirstFrame();
    bootLogError(
      StateError('boom https://a.example'),
      StackTrace.current,
      where: 'test',
    );
    await Future<void>.delayed(Duration.zero);
    // No channel is mocked, so the lines stay queued (bounded) instead of
    // throwing or vanishing: the queue is non-empty and within its cap.
    expect(bootPendingCountForTest, greaterThan(0));
    expect(bootPendingCountForTest, lessThanOrEqualTo(50));
  });

  test('bootLog keeps the pending queue bounded', () {
    for (var i = 0; i < 200; i++) {
      bootLog('line $i', tag: 'test');
    }
    // The channel is not ready in tests, so nothing drains. The queue must stay at its cap.
    expect(bootPendingCountForTest, lessThanOrEqualTo(50));
    expect(bootPendingCountForTest, greaterThan(0));
  });

  group('boot fixes (21 Dec 2026)', () {
    test(
      'settingsReady is false until the saved settings are read, then true',
      () async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'onboarding_done': true,
        });
        final notifier = SettingsNotifier();
        expect(settingsReady.value, isFalse);
        for (var i = 0; i < 50 && !settingsReady.value; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(settingsReady.value, isTrue);
        notifier.dispose();
      },
    );

    testWidgets('the error panel is dark red, not near-black', (tester) async {
      final details = FlutterErrorDetails(
        exception: StateError('test failure'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ErrorRecoveryPanel(
            details: details,
            onReload: () {},
            key: const ValueKey('panel'),
          ),
        ),
      );
      final material = tester.widget<Material>(
        find
            .descendant(
              of: find.byKey(const ValueKey('panel')),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(material.color, const Color(0xFF2A0B0B));
    });
  });
}
