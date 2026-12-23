// Round 3 items 21, 22, 23, 27. Behaviour tests run with no GeckoView and no device.
// [Dart unit] marks widget-free behaviour. [source pin] marks text checks on the screen files.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/widgets/dialog_controllers.dart';

String _between(String src, String start, String end) {
  final a = src.indexOf(start);
  expect(a, isNonNegative, reason: 'missing $start');
  final b = src.indexOf(end, a + start.length);
  expect(b, greaterThan(a), reason: 'missing $end after $start');
  return src.substring(a, b);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('item 27: dialog controllers are disposed', () {
    testWidgets(
      '[Dart unit] disposeWhenDone disposes each controller after the route closes',
      (tester) async {
        final a = TextEditingController(text: 'one');
        final b = TextEditingController(text: 'two');
        final route = Completer<Object?>();
        disposeWhenDone(route.future, [a, b]);
        route.complete('closed');
        await tester.pump(); // the route future completes
        // OX-204: disposal waits out the exit animation (~400 ms), so the
        // controllers are still usable immediately after the pop.
        expect(a.text, 'one');
        expect(b.text, 'two');
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(); // the post-frame callback runs and disposes
        expect(
          () => a.addListener(() {}),
          throwsFlutterError,
          reason: 'a disposed controller is not usable',
        );
        expect(() => b.addListener(() {}), throwsFlutterError);
      },
    );

    test('[source pin] the dialog and sheet helpers hand their controllers to disposeWhenDone', () {
      for (final path in [
        'lib/screens/home_screen.dart',
        'lib/screens/settings_screen.dart',
        'lib/screens/vault_transfer.dart',
      ]) {
        final src = File(path).readAsStringSync();
        expect(
          src,
          contains("import '../widgets/dialog_controllers.dart';"),
          reason: path,
        );
        expect(src, contains('disposeWhenDone('), reason: path);
      }
    });
  });

  group('item 21: swipe handoff cover', () {
    final src = File('lib/screens/browser_screen.dart').readAsStringSync();

    test('[source pin] didUpdateWidget picks up a new handoff cover', () {
      final body = _between(src, '  void didUpdateWidget(', '\n  }\n');
      expect(body, contains('oldWidget.handoffCover'));
      expect(body, contains('_handoff = widget.handoffCover'));
    });

    // 19 Dec 2026 (animation P0): the fixed 150 ms hide timer is gone.
    // The session swaps at settle start under the overlay and the
    // overlay crossfades into the live page; nothing is timer-hidden.
    test('[source pin] no fixed hide timer; swap at settle start', () {
      expect(src, isNot(contains('_swipeHideTimer')));
      final end = _between(src, 'void _endSwipeSnapshots(', '\n  }\n');
      expect(end, contains('selectTab(neighbour.id)'));
      expect(end, contains('crossfadeReveal: true'));
      expect(end, contains('velocity: velocity'));
    });

    test('[source pin] dispose releases the swipe dx notifier', () {
      final dispose = _between(src, '  void dispose() {', '\n  }\n');
      expect(dispose, contains('_swipeDxNotifier.dispose()'));
    });
  });

  group('item 22: FLAG_SECURE applies at once', () {
    final src = File('lib/screens/browser_shell.dart').readAsStringSync();

    test('[source pin] the settings listener resyncs FLAG_SECURE on a change of blockScreenshotsPrivate', () {
      final listener = _between(
        src,
        'ref.listen<SettingsState>(settingsProvider, (prev, next) {',
        '\n    });',
      );
      expect(
        listener,
        contains(
          'prev?.blockScreenshotsPrivate != next.blockScreenshotsPrivate',
        ),
      );
      expect(listener, contains('_syncFlagSecure();'));
    });

    test('[source pin] _syncFlagSecure covers a private/onion tab and the grid, with the setting on (OX-074)', () {
      final body = _between(src, 'void _syncFlagSecure() {', '\n  }\n');
      expect(body, contains('browser.activeTab?.isPrivate'));
      expect(body, contains('_showTabGrid && browser.privateTabs.isNotEmpty'));
      expect(body, contains('blockScreenshotsPrivate'));
    });
  });

  group('item 23: Back closes the top layer first', () {
    final screen = File('lib/screens/browser_screen.dart').readAsStringSync();
    final shell = File('lib/screens/browser_shell.dart').readAsStringSync();

    test(
      '[source pin] _closeTopLayer closes Reader Mode first, then the find bar',
      () {
        final body = _between(screen, 'bool _closeTopLayer() {', '\n  }\n');
        final reader = body.indexOf('_readerMode');
        final find = body.indexOf('_showFindInPage');
        expect(reader, isNonNegative);
        expect(
          find,
          greaterThan(reader),
          reason: 'Reader is checked before the find bar',
        );
      },
    );

    test('[source pin] the screen registers and releases its close hook', () {
      expect(screen, contains('browserCloseTopLayer = _closeTopLayer;'));
      expect(
        screen,
        contains(
          'if (browserCloseTopLayer == _closeTopLayer) browserCloseTopLayer = null;',
        ),
      );
    });

    test('[source pin] PopScope calls the hook before the history step', () {
      // PopScope and a committed predictive gesture share _handleRootBack.
      expect(shell, contains('_handleRootBack();'));
      final pop = _between(shell, 'void _handleRootBack() {', '\n  }\n');
      final hook = pop.indexOf('browserCloseTopLayer?.call() == true');
      expect(hook, isNonNegative);
      expect(
        hook,
        lessThan(pop.indexOf('goBack')),
        reason: 'hook runs before the page history back step',
      );
    });
  });
}
