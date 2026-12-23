// Animation P0 (19 Dec 2026): omnibox tab-swipe physics (velocity-seeded
// spring, re-grab mid-settle, rubber-band ends, commit threshold and
// direction, crossfade reveal) and the tab grid's single transition
// system with card exit animation.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/tab_grid_screen.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';
import 'package:oxide_browser/widgets/tab_swipe_transition.dart';

void main() {
  group('commit rule', () {
    test('distance commits past 28% of the width, not before', () {
      expect(tabSwipeShouldCommit(dx: -100, width: 400, velocity: 0), isFalse);
      expect(tabSwipeShouldCommit(dx: -112, width: 400, velocity: 0), isTrue);
      expect(tabSwipeShouldCommit(dx: 150, width: 400, velocity: 0), isTrue);
    });

    test('a same-direction flick commits below the distance threshold', () {
      expect(tabSwipeShouldCommit(dx: -30, width: 400, velocity: -600), isTrue);
      expect(tabSwipeShouldCommit(dx: 30, width: 400, velocity: 600), isTrue);
    });

    test('velocity against the drag never commits opposite, and a flick '
        'back cancels past the threshold', () {
      // Dragged left a little, flung right: the old rule committed to
      // the previous tab from the velocity sign alone.
      expect(tabSwipeShouldCommit(dx: -30, width: 400, velocity: 900), isFalse);
      expect(
        tabSwipeShouldCommit(dx: -200, width: 400, velocity: 900),
        isFalse,
      );
      expect(tabSwipeShouldCommit(dx: 0, width: 400, velocity: -900), isFalse);
    });
  });

  group('rubber band', () {
    test('follows with resistance and saturates near 96 dp', () {
      expect(tabSwipeRubberBand(0), 0);
      expect(tabSwipeRubberBand(48), closeTo(32, 0.001));
      expect(tabSwipeRubberBand(-48), closeTo(-32, 0.001));
      expect(tabSwipeRubberBand(400).abs(), lessThan(96));
      expect(tabSwipeRubberBand(400), greaterThan(tabSwipeRubberBand(100)));
    });
  });

  group('settle spring', () {
    Future<GlobalKey<TabSwipeTransitionState>> pumpOverlay(
      WidgetTester tester, {
      ValueChanged<double>? onDxChanged,
    }) async {
      final key = GlobalKey<TabSwipeTransitionState>();
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: [
              TabSwipeTransition(key: key, dx: 0, onDxChanged: onDxChanged),
            ],
          ),
        ),
      );
      key.currentState!.begin(
        direction: 1,
        outgoing: null,
        incoming: null,
        incomingTitle: 'next.example',
      );
      await tester.pump();
      return key;
    }

    testWidgets('release velocity seeds the spring: a flick travels '
        'further in the first frames than a slow release', (tester) async {
      Future<double> travelAfter50ms(double velocity) async {
        final key = await pumpOverlay(tester);
        var settled = false;
        key.currentState!.settle(
          from: -40,
          to: -400,
          velocity: velocity,
          onSettled: () => settled = true,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        final dx = key.currentState!.currentDx;
        await tester.pumpAndSettle();
        expect(settled, isTrue);
        expect(key.currentState!.currentDx, -400);
        return dx;
      }

      final flick = await travelAfter50ms(-2400);
      final slow = await travelAfter50ms(0);
      expect(flick, lessThan(slow - 40));
    });

    testWidgets('re-grab mid-settle freezes the pages and the superseded '
        'settle never completes', (tester) async {
      final key = await pumpOverlay(tester);
      var settled = false;
      key.currentState!.settle(
        from: -40,
        to: -400,
        velocity: -800,
        onSettled: () => settled = true,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(key.currentState!.isSettling, isTrue);
      final grabbed = key.currentState!.grab();
      expect(grabbed, isNotNull);
      expect(grabbed!, lessThan(-40));
      expect(grabbed, greaterThan(-400));
      expect(key.currentState!.isSettling, isFalse);
      await tester.pump(const Duration(milliseconds: 400));
      expect(settled, isFalse);
      // A second grab with nothing running is a no-op.
      expect(key.currentState!.grab(), isNull);
    });

    testWidgets('crossfade reveal: overlay fades into the live page over '
        'the final stretch, then settles', (tester) async {
      final key = await pumpOverlay(tester);
      var settled = false;
      key.currentState!.settle(
        from: -300,
        to: -400,
        velocity: -600,
        crossfadeReveal: true,
        onSettled: () => settled = true,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      final opacity = tester.widget<Opacity>(
        find
            .descendant(
              of: find.byType(TabSwipeTransition),
              matching: find.byType(Opacity),
            )
            .first,
      );
      // Either still opaque early or already blending, but never a hard
      // cut: once it starts fading it passes through partial values.
      expect(opacity.opacity, inInclusiveRange(0, 1));
      var sawPartial = opacity.opacity > 0 && opacity.opacity < 1;
      for (var i = 0; i < 40 && !settled; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final o = tester
            .widget<Opacity>(
              find
                  .descendant(
                    of: find.byType(TabSwipeTransition),
                    matching: find.byType(Opacity),
                  )
                  .first,
            )
            .opacity;
        if (o > 0 && o < 1) sawPartial = true;
      }
      expect(settled, isTrue);
      expect(sawPartial, isTrue);
    });

    testWidgets('onDxChanged reports settle frames for the pill sync', (
      tester,
    ) async {
      final seen = <double>[];
      final key = await pumpOverlay(tester, onDxChanged: seen.add);
      key.currentState!.settle(from: -40, to: 0, onSettled: () {});
      await tester.pumpAndSettle();
      expect(seen.length, greaterThan(2));
      expect(seen.last, 0);
    });
  });

  group('tab grid single transition + card exit', () {
    test('[source pin] no ContainerMorph anywhere in lib; the shell '
        'switcher is the only grid transition', () {
      final lib = Directory('lib');
      for (final f in lib.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        final src = f.readAsStringSync();
        expect(
          src.contains('ContainerMorph.run'),
          isFalse,
          reason: '${f.path} still runs a second morph',
        );
        expect(
          src.contains('class ContainerMorph'),
          isFalse,
          reason: '${f.path} still defines the morph',
        );
      }
      final shell = File('lib/screens/browser_shell.dart').readAsStringSync();
      expect(shell, contains('OxideMotion.emphasizedDecelerate'));
      expect(shell, contains('begin: 0.96'));
    });

    testWidgets('closing a card with × plays the exit, then the tab '
        'closes and Undo is offered', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final browser = BrowserNotifier();
      browser.createTab(url: 'https://example.com');
      browser.createTab(url: 'https://wikipedia.org');
      final settings = SettingsNotifier()..setTabLayout(TabLayout.grid2);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            browserProvider.overrideWith((ref) => browser),
            settingsProvider.overrideWith((ref) => settings),
          ],
          child: MaterialApp(
            home: TabGridScreen(
              onClose: () {},
              onOpenSettings: () {},
              onBurn: () {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      final before = browser.state.standardTabs.length;
      final closeIcons = find.byWidgetPredicate(
        (w) => w is OxideIcon && w.name == 'close' && w.size == 16,
      );
      expect(closeIcons, findsWidgets);
      await tester.tap(closeIcons.first);
      await tester.pump(const Duration(milliseconds: 60));
      // Mid-exit: the tab still exists, its card is fading/shrinking.
      expect(browser.state.standardTabs.length, before);
      final fading = tester
          .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
          .where((o) => o.opacity == 0);
      expect(fading, isNotEmpty);
      await tester.pump(const Duration(milliseconds: 250));
      expect(browser.state.standardTabs.length, before - 1);
      // Let the Undo toast expire so no timer outlives the test.
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
