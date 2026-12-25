// Transitions pass (15 Dec 2026): the in-stack tab-group card, the opaque swipe backing, the swipe handoff
// cover, and the Kotlin cover on every session swap.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/widgets/in_stack_card_overlay.dart';
import 'package:oxide_browser/widgets/tab_swipe_transition.dart';

String _collapsed(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

void main() {
  group('in-stack tab-group card', () {
    testWidgets(
      'opens as a transparent modal route and closes before running its action (OX-079)',
      (tester) async {
        var routesPushed = 0;
        var actionRan = false;
        late BuildContext host;
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [_CountingObserver(() => routesPushed++)],
            home: Builder(
              builder: (context) {
                host = context;
                return const Scaffold(body: Text('grid'));
              },
            ),
          ),
        );
        final routesBefore = routesPushed;
        final dismiss = InStackCardOverlay.show(
          host,
          (context, close) => Center(
            child: Container(
              key: const ValueKey('card'),
              width: 200,
              height: 120,
              color: const Color(0xFF1E1E1E),
              child: TextButton(
                onPressed: () => close(() => actionRan = true),
                child: const Text('act'),
              ),
            ),
          ),
        );
        await tester.pump();
        // OX-079: a transparent modal route, so Android Back dismisses the card,
        // and show() returns a dismiss callback for the owning screen.
        expect(
          routesPushed,
          routesBefore + 1,
          reason: 'the card is a modal route',
        );
        expect(dismiss, isA<VoidCallback>());
        expect(find.byKey(const ValueKey('card')), findsOneWidget);
        // The scrim is #CC000000.
        expect(
          tester
              .widgetList<ColoredBox>(find.byType(ColoredBox))
              .any((b) => b.color == const Color(0xCC000000)),
          isTrue,
        );
        // 0.94 to 1.0 over 180 ms: fully open once the animation has run.
        await tester.pump(const Duration(milliseconds: 180));
        final scale = tester.widget<ScaleTransition>(
          find
              .ancestor(
                of: find.byKey(const ValueKey('card')),
                matching: find.byType(ScaleTransition),
              )
              .first,
        );
        expect(scale.scale.value, closeTo(1.0, 1e-6));

        await tester.tap(find.text('act'));
        await tester
            .pump(); // reverse animation starts; the action waits for it
        expect(actionRan, isFalse);
        await tester.pumpAndSettle();
        expect(actionRan, isTrue);
        expect(find.byKey(const ValueKey('card')), findsNothing);
      },
    );
  });

  group('swipe transition', () {
    // OX-094: the backing follows the palette token (bgCanvas) instead of a
    // fixed-dark #121212, so light-palette text stays readable on it.
    testWidgets('an opaque palette backing sits behind the sliding snapshots', (
      tester,
    ) async {
      final key = GlobalKey<TabSwipeTransitionState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(children: [TabSwipeTransition(key: key, dx: 0)]),
        ),
      );
      key.currentState!.begin(
        direction: 1,
        outgoing: null,
        incoming: null,
        incomingTitle: 'next',
      );
      await tester.pump();
      final backing = tester
          .widgetList<ColoredBox>(find.byType(ColoredBox))
          .where((b) => b.color == OxideColors.bgCanvas);
      expect(backing, isNotEmpty);
      // The backing must stay fully opaque so the raw surface never shows
      // through while the session swaps underneath.
      expect(OxideColors.bgCanvas.a, 1.0);
    });
  });

  group('source pins for the native and shell changes', () {
    test('the session swap is covered natively until first paint (20 Dec 2026 second round; was removed 18 Dec 2026)', () {
      final s = _collapsed(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      );
      expect(
        s,
        contains('coverUntilFirstPaint(android.graphics.Color.TRANSPARENT)'),
      );
      expect(s, contains('view.setSession(page.session)'));
    });

    test('the swipe commit swaps at settle start and crossfades the overlay into the live page (19 Dec 2026 animation P0; was a handoff cover + fixed hide timer)', () {
      final screen = _collapsed('lib/screens/browser_screen.dart');
      expect(screen, contains('crossfadeReveal: true'));
      expect(screen, contains('selectTab(neighbour.id)'));
      expect(screen, isNot(contains('_swipeHideTimer')));
      // The handoff cover machinery stays for activate-time fading.
      expect(screen, contains('_endHandoff'));
      expect(screen, contains('Duration(milliseconds: 50)'));
    });

    test('Home is covered by the last page snapshot, and the swipe handoff reaches the shell', () {
      final shell = _collapsed('lib/screens/browser_shell.dart');
      expect(shell, contains('final homeCover = showHome'));
      expect(shell, contains('handoffCover: handoffCover'));
      expect(
        shell,
        contains(
          // dart format re-wrapped the unawaited capture; pin it whole.
          'unawaited(ThumbnailStore.capture(ref.read(webViewManagerProvider), tab));',
        ),
      );
      final screen = _collapsed('lib/screens/browser_screen.dart');
      expect(screen, contains('_captureForHome(); goHomeActiveTab(ref);'));
    });

    test('the tab-group card opens a separate Chrome-style group page', () {
      final grid = File('lib/screens/tab_grid_screen.dart').readAsStringSync();
      final a = grid.indexOf('void _showGroupPage(TabGroup g)');
      final b = grid.indexOf('/// Long-press on a standard tab:');
      expect(a, greaterThan(0));
      expect(b, greaterThan(a));
      final seg = grid.substring(a, b);
      expect(seg, contains('_TabGroupScreen('));
      expect(seg, isNot(contains('showModalBottomSheet')));
      expect(seg, isNot(contains('InStackCardOverlay')));
      // The overlay host keeps a Material ancestor so its text never
      // gets Flutter's yellow double-underline missing-Material style.
      final overlay = File('lib/widgets/in_stack_card_overlay.dart')
          .readAsStringSync();
      expect(overlay, contains('Material('));
      expect(overlay, contains('MaterialType.transparency'));
    });
  });
}

class _CountingObserver extends NavigatorObserver {
  _CountingObserver(this.onPush);
  final VoidCallback onPush;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => onPush();
}
