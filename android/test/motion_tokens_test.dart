import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/theme/oxide_motion.dart';
import 'package:oxide_browser/theme/oxide_route.dart';
import 'package:oxide_browser/widgets/chrome_scroll_link.dart';
import 'package:oxide_browser/widgets/floating_nav_dock.dart';
import 'package:oxide_browser/widgets/overflow_menu_sheet.dart';
import 'package:oxide_browser/widgets/smooth_progress_bar.dart';

void main() {
  setUp(() => OxideMotion.apply(AnimationSpeed.full, osReduce: false));
  tearDown(() => OxideMotion.apply(AnimationSpeed.full, osReduce: false));

  group('OxideMotion tokens', () {
    test('duration tokens at full speed', () {
      expect(OxideMotion.short, const Duration(milliseconds: 150));
      expect(OxideMotion.medium, const Duration(milliseconds: 300));
      expect(OxideMotion.large, const Duration(milliseconds: 400));
      expect(OxideMotion.exit, const Duration(milliseconds: 200));
    });

    test('tokens scale with Fast and vanish with Reduced', () {
      OxideMotion.apply(AnimationSpeed.fast);
      expect(OxideMotion.short, const Duration(milliseconds: 75));
      expect(OxideMotion.medium, const Duration(milliseconds: 150));
      expect(OxideMotion.large, const Duration(milliseconds: 200));
      OxideMotion.apply(AnimationSpeed.reduced);
      expect(OxideMotion.short, Duration.zero);
      expect(OxideMotion.medium, Duration.zero);
      expect(OxideMotion.large, Duration.zero);
      expect(OxideMotion.exit, Duration.zero);
    });

    test('emphasized and standard curves match Material 3', () {
      final decel = OxideMotion.emphasizedDecelerate as Cubic;
      expect((decel.a, decel.b, decel.c, decel.d), (0.05, 0.7, 0.1, 1.0));
      final accel = OxideMotion.emphasizedAccelerate as Cubic;
      expect((accel.a, accel.b, accel.c, accel.d), (0.3, 0.0, 0.8, 0.15));
      final standard = OxideMotion.standard as Cubic;
      expect(
        (standard.a, standard.b, standard.c, standard.d),
        (0.2, 0.0, 0.0, 1.0),
      );
      // Curves are monotonic and pinned at the ends.
      for (final curve in [
        OxideMotion.emphasizedDecelerate,
        OxideMotion.emphasizedAccelerate,
        OxideMotion.standard,
      ]) {
        expect(curve.transform(0), 0);
        expect(curve.transform(1), 1);
        expect(curve.transform(0.5), inInclusiveRange(0, 1));
      }
    });

    test('spring scales stiffness/damping for Fast, preserving ratio', () {
      final full = OxideMotion.spring(stiffness: 500, damping: 35);
      expect(full.stiffness, 500);
      expect(full.damping, 35);
      OxideMotion.apply(AnimationSpeed.fast);
      final fast = OxideMotion.spring(stiffness: 500, damping: 35);
      // Half the period: 4x stiffness, 2x damping, same damping ratio.
      expect(fast.stiffness, 2000);
      expect(fast.damping, 70);
    });
  });

  group('ChromeScrollLink (scroll-linked chrome hide)', () {
    test('tracks scroll delta proportionally', () {
      final link = ChromeScrollLink();
      expect(link.value, 1);
      // Half the travel distance hides the chrome halfway.
      expect(
        link.apply(offset: 200, delta: ChromeScrollLink.travel / 2),
        closeTo(0.5, 1e-9),
      );
      expect(link.visible, isFalse); // not majority-shown at exactly half
      // Scrolling back up brings it back, after the 14dp direction
      // hysteresis is crossed (only the excess moves the bars).
      expect(
        link.apply(offset: 164, delta: -ChromeScrollLink.travel / 4),
        closeTo(0.5 + 4 / ChromeScrollLink.travel, 1e-9),
      );
      expect(
        link.apply(offset: 146, delta: -ChromeScrollLink.travel / 4),
        closeTo(0.5 + 22 / ChromeScrollLink.travel, 1e-9),
      );
      expect(link.visible, isTrue);
    });

    test('jitter around a slow scroll does not shake the bars', () {
      final link = ChromeScrollLink();
      link.apply(offset: 300, delta: 36); // half hidden, direction down
      final before = link.value;
      // Alternating small deltas (Gecko scroll jitter) are absorbed.
      for (var i = 0; i < 20; i++) {
        link.apply(offset: 300, delta: i.isEven ? -3 : 3);
      }
      expect(link.value, closeTo(before, 0.05));
      // Sub-pixel deltas never move the bars.
      final settled = link.value;
      link.apply(offset: 300, delta: 0.3);
      link.apply(offset: 300, delta: -0.3);
      expect(link.value, settled);
    });

    test('clamps at fully shown/hidden', () {
      final link = ChromeScrollLink();
      expect(link.apply(offset: 1000, delta: 5000), 0);
      expect(link.settled, isTrue);
      expect(link.apply(offset: 100, delta: -5000), 1);
      expect(link.settled, isTrue);
    });

    test(
      'does not start hiding near the top, but always shows on the way up',
      () {
        final link = ChromeScrollLink();
        expect(link.apply(offset: 10, delta: 50), 1);
        link.reset(0.2);
        expect(link.apply(offset: 10, delta: -10), greaterThan(0.2));
      },
    );

    test('pinned page and top of page force the chrome shown', () {
      final link = ChromeScrollLink()..reset(0);
      expect(link.apply(offset: 500, delta: 50, pinned: true), 1);
      link.reset(0);
      expect(link.apply(offset: 0, delta: 50), 1);
    });

    test('snap target follows release velocity, else majority position', () {
      final link = ChromeScrollLink()..reset(0.7);
      expect(link.snapTarget(0), 1); // mostly shown, slow release
      expect(link.snapTarget(-2), 0); // fast downward fling hides anyway
      link.reset(0.3);
      expect(link.snapTarget(0), 0);
      expect(link.snapTarget(2), 1); // fast upward fling shows anyway
    });
  });

  group('OxidePageRoute (shared secondary-screen route)', () {
    test('durations come from the tokens', () {
      final route = OxidePageRoute<void>(builder: (_) => const SizedBox());
      expect(route.transitionDuration, OxideMotion.medium);
      expect(route.reverseTransitionDuration, OxideMotion.exit);
      OxideMotion.apply(AnimationSpeed.fast);
      expect(route.transitionDuration, const Duration(milliseconds: 150));
      expect(
        route.reverseTransitionDuration,
        const Duration(milliseconds: 100),
      );
    });

    testWidgets('pushes and pops a page', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {TargetPlatform.android: OxidePageTransitionsBuilder()},
            ),
          ),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                OxidePageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('Secondary')),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(OxideMotion.medium);
      await tester.pumpAndSettle();
      expect(find.text('Secondary'), findsOneWidget);
      Navigator.of(tester.element(find.text('Secondary'))).pop();
      await tester.pumpAndSettle();
      expect(find.text('Secondary'), findsNothing);
      expect(find.text('Open'), findsOneWidget);
    });
  });

  group('SmoothProgressBar', () {
    Widget bar({required bool loading, required double progress}) =>
        MaterialApp(
          home: Scaffold(
            body: SmoothProgressBar(
              isLoading: loading,
              progress: progress,
              color: Colors.orange,
            ),
          ),
        );

    double? shownValue(WidgetTester tester) => tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
        .value;

    testWidgets('indeterminate below 0.08, then tweens without jumping', (
      tester,
    ) async {
      await tester.pumpWidget(bar(loading: true, progress: 0.02));
      expect(shownValue(tester), isNull);
      await tester.pumpWidget(bar(loading: true, progress: 0.6));
      await tester.pump(const Duration(milliseconds: 50));
      final mid = shownValue(tester)!;
      // Part-way between the 0.08 hand-off and 0.6, not snapped to either.
      expect(mid, greaterThan(0.08));
      expect(mid, lessThan(0.6));
      await tester.pumpAndSettle();
      expect(shownValue(tester), closeTo(0.6, 1e-9));
    });

    testWidgets('never moves backwards within one load', (tester) async {
      await tester.pumpWidget(bar(loading: true, progress: 0.7));
      await tester.pumpAndSettle();
      expect(shownValue(tester), closeTo(0.7, 1e-9));
      // A redirect reports lower progress; the bar holds its place.
      await tester.pumpWidget(bar(loading: true, progress: 0.3));
      await tester.pumpAndSettle();
      expect(shownValue(tester), closeTo(0.7, 1e-9));
      // A new load resets the floor.
      await tester.pumpWidget(bar(loading: false, progress: 1));
      await tester.pumpAndSettle();
      await tester.pumpWidget(bar(loading: true, progress: 0.2));
      await tester.pumpAndSettle();
      expect(shownValue(tester), closeTo(0.2, 1e-9));
    });

    testWidgets('completes to full before fading out', (tester) async {
      await tester.pumpWidget(bar(loading: true, progress: 0.5));
      await tester.pumpAndSettle();
      await tester.pumpWidget(bar(loading: false, progress: 1));
      await tester.pump(const Duration(milliseconds: 100));
      final opacity = tester
          .widget<AnimatedOpacity>(find.byType(AnimatedOpacity))
          .opacity;
      expect(opacity, 0); // target is faded...
      // ...but mid-fade the bar is still visibly completing, not gone.
      final fade = tester.widget<FadeTransition>(
        find
            .ancestor(
              of: find.byType(LinearProgressIndicator),
              matching: find.byType(FadeTransition),
            )
            .first,
      );
      expect(fade.opacity.value, greaterThan(0.5));
      await tester.pumpAndSettle();
      expect(shownValue(tester), closeTo(1, 1e-9));
    });
  });

  group('Overflow menu anchor + stagger', () {
    Widget menu() => MaterialApp(
      home: Scaffold(
        body: OverflowMenuSheet(
          anchorRect: const Rect.fromLTWH(320, 740, 48, 48),
          bottomClearance: 90,
          onOpenSettings: () {},
          onNewTab: () {},
          onNewPrivateTab: () {},
          onOpenBookmarks: () {},
          onOpenHistory: () {},
          onOpenDownloads: () {},
          onFindInPage: () {},
          onToggleReader: () {},
          onToggleDesktop: () {},
          onOpenShields: () {},
          onForward: () {},
          onBookmark: () {},
          onSaveOffline: () {},
          onShareClean: () {},
        ),
      ),
    );

    double rowOpacity(WidgetTester tester, String label) => tester
        .widget<Opacity>(
          find
              .ancestor(of: find.text(label), matching: find.byType(Opacity))
              .first,
        )
        .opacity;

    testWidgets('grows from bottom-right, rows stagger from the anchor', (
      tester,
    ) async {
      await tester.pumpWidget(menu());
      final scale = tester.widget<ScaleTransition>(
        find.byType(ScaleTransition).first,
      );
      expect(scale.alignment, Alignment.bottomRight);
      await tester.pump(const Duration(milliseconds: 60));
      // Quick actions sit nearest the ⋮ button: already appearing.
      // Settings is the farthest row: still waiting its stagger turn.
      expect(rowOpacity(tester, 'Share'), greaterThan(0));
      expect(rowOpacity(tester, 'Settings'), 0);
      await tester.pumpAndSettle();
      expect(rowOpacity(tester, 'Settings'), 1);
      expect(rowOpacity(tester, 'Share'), 1);
    });

    testWidgets('reduced motion shows the menu at once', (tester) async {
      OxideMotion.apply(AnimationSpeed.reduced);
      await tester.pumpWidget(menu());
      await tester.pump();
      expect(rowOpacity(tester, 'Settings'), 1);
    });
  });

  group('Dock tab-count pop', () {
    Widget dock(int count) => MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: FloatingNavDock(
            tabCount: count,
            onSearch: () {},
            onNewTab: () {},
            onNewPrivateTab: () {},
            onNewOnionTab: () {},
            onTabs: () {},
            onBurn: () {},
            onMore: () {},
          ),
        ),
      ),
    );

    testWidgets('count change animates the badge, then settles', (
      tester,
    ) async {
      await tester.pumpWidget(dock(1));
      await tester.pumpAndSettle();
      expect(find.text('1'), findsOneWidget);
      await tester.pumpWidget(dock(2));
      await tester.pump(const Duration(milliseconds: 50));
      // Both badges are on screen mid-pop (outgoing fading, incoming scaling).
      expect(find.text('1'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('1'), findsNothing);
      expect(find.text('2'), findsOneWidget);
    });
  });
}
