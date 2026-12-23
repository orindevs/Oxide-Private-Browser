// Drag-to-group lift/auto-scroll, reduce-motion bypasses, font scaling and
// RTL for the tab grid and common widgets.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/brand/oxide_mark.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/tab_grid_screen.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/theme/oxide_motion.dart';
import 'package:oxide_browser/theme/oxide_text_scaling.dart';
import 'package:oxide_browser/widgets/appearance_widgets.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';
import 'package:oxide_browser/widgets/reflow_grid.dart';
import 'package:oxide_browser/widgets/settings_kit.dart';
import 'package:oxide_browser/widgets/smooth_progress_bar.dart';

void main() {
  setUp(() => OxideMotion.apply(AnimationSpeed.full, osReduce: false));
  tearDown(() => OxideMotion.apply(AnimationSpeed.full, osReduce: false));

  group('tab grid drag auto-scroll velocity', () {
    test('zero in the middle, ramps to max at the edges', () {
      double v(double y) => tabGridAutoScrollVelocity(
        pointerY: y,
        viewportTop: 100,
        viewportBottom: 700,
      );
      expect(v(400), 0);
      expect(v(172), 0); // exactly at the edge band boundary
      expect(v(628), 0);
      expect(v(100), -900); // top edge: full speed up
      expect(v(700), 900); // bottom edge: full speed down
      expect(v(136), closeTo(-450, 1)); // halfway into the top band
      expect(v(664), closeTo(450, 1));
      // Past the viewport (finger over the dock) still scrolls, clamped.
      expect(v(760), 900);
      expect(v(40), -900);
    });
  });

  group('drag lift + haptics wiring (source pins)', () {
    final src = File('lib/screens/tab_grid_screen.dart').readAsStringSync();

    test(
      'feedback lifts with scale and shadow, still under reduced motion',
      () {
        expect(src, contains('class _DragLiftFeedback'));
        expect(src, contains('scale: 0.97 + 0.08 * t'));
        expect(src, contains('blurRadius: 24'));
        expect(src, contains('begin: reduced ? 1 : 0'));
      },
    );

    test('haptics on pickup, hover-group and drop', () {
      // Pickup.
      expect(src, contains('HapticFeedback.mediumImpact()'));
      // Entering the group zone.
      expect(
        src,
        contains("if (zone == 'center') HapticFeedback.selectionClick();"),
      );
      // Drop on a tab and on a group.
      expect(src, contains('void _dropOnTab'));
      expect(src, contains('void _dropOnGroup'));
      final drops = RegExp(r'HapticFeedback\.selectionClick\(\);')
          .allMatches(src)
          .length;
      expect(drops, greaterThanOrEqualTo(3));
    });

    test('auto-scroll is wired to drag updates and the grid controller', () {
      expect(src, contains('onDragUpdate: (d) => _onDragPointer'));
      expect(src, contains('controller: _gridScroll'));
      expect(src, contains('tabGridAutoScrollVelocity('));
    });
  });

  group('reduce-motion bypasses', () {
    testWidgets('appearance segments settle instantly when reduced', (
      tester,
    ) async {
      OxideMotion.apply(AnimationSpeed.reduced);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ThemeModeSegments(
              value: ThemeModeSetting.oledDark,
              onChanged: (_) {},
            ),
          ),
        ),
      );
      final containers = tester.widgetList<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      expect(containers, isNotEmpty);
      for (final c in containers) {
        expect(c.duration, Duration.zero);
      }
    });

    testWidgets('OS disableAnimations counts even without the app setting', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: ThemeModeSegments(
                value: ThemeModeSetting.oledDark,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      for (final c in tester.widgetList<AnimatedContainer>(
        find.byType(AnimatedContainer),
      )) {
        expect(c.duration, Duration.zero);
      }
    });

    testWidgets('progress bar has no indeterminate sweep when reduced', (
      tester,
    ) async {
      OxideMotion.apply(AnimationSpeed.reduced);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SmoothProgressBar(
              isLoading: true,
              progress: 0.02,
              color: Colors.orange,
            ),
          ),
        ),
      );
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, isNotNull);
    });

    testWidgets('animated mark is still and completes when reduced', (
      tester,
    ) async {
      OxideMotion.apply(AnimationSpeed.reduced);
      var completed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: OxideMarkAnimated(onCompleted: () => completed = true),
        ),
      );
      await tester.pump();
      expect(completed, isTrue);
      final mark = tester.widget<OxideMark>(find.byType(OxideMark));
      expect(mark.split, 1);
    });

    test('no raw animation durations left in touched common widgets', () {
      for (final path in [
        'lib/widgets/appearance_widgets.dart',
        'lib/widgets/oxide_toast.dart',
        'lib/widgets/shield_popover.dart',
        'lib/widgets/smooth_progress_bar.dart',
        'lib/widgets/settings_kit.dart',
        'lib/widgets/reflow_grid.dart',
      ]) {
        final src = File(path).readAsStringSync();
        expect(
          RegExp(r'duration: (const )?Duration\(').hasMatch(src),
          isFalse,
          reason: '$path still bypasses OxideMotion',
        );
        expect(src, isNot(contains('duration: kAppearanceSettle,')));
        expect(src, isNot(contains('duration: OxideToast._fade,')));
      }
    });
  });

  group('font scaling', () {
    testWidgets('clamp honours up to 2x and floors at 0.85x', (tester) async {
      Future<double> scaleInside(double outer) async {
        late double inner;
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(outer)),
              child: Builder(
                builder: (context) => OxideTextScaling.clamped(
                  context,
                  Builder(
                    builder: (context) {
                      inner = OxideTextScaling.scaleOf(context);
                      return const SizedBox();
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        return inner;
      }

      expect(await scaleInside(1.5), closeTo(1.5, 0.01));
      expect(await scaleInside(2.0), closeTo(2.0, 0.01));
      expect(await scaleInside(3.0), closeTo(2.0, 0.01));
      expect(await scaleInside(0.5), closeTo(0.85, 0.01));
    });

    testWidgets('settings kit rows survive 2x text without overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: SubScreen(
            title: 'A fairly long settings screen title',
            subtitle: 'Subtitle text that wraps at large font sizes',
            children: [
              CardBlock(
                children: [
                  ToggleRow(
                    title: 'Reduce motion and other animations',
                    subtitle: 'Stops transitions across the whole browser',
                    value: true,
                    onChanged: (_) {},
                    iconName: 'a11y',
                  ),
                  ActionRow(
                    title: 'Appearance and themes',
                    subtitle: 'OLED Matte, Oxide Ember accent colour',
                    iconName: 'palette',
                    onTap: () {},
                  ),
                  const StatusRow(
                    title: 'Sync',
                    subtitle: 'Local Wi-Fi only, no account needed',
                    iconName: 'sync',
                    status: 'Not paired with any device yet',
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('RTL', () {
    testWidgets('directional icons mirror, others do not', (tester) async {
      Future<bool> flipped(String name, TextDirection dir) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(textDirection: dir, child: OxideIcon(name)),
          ),
        );
        final transforms = find.descendant(
          of: find.byType(OxideIcon),
          matching: find.byType(Transform),
        );
        if (transforms.evaluate().isEmpty) return false;
        final t = tester.widget<Transform>(transforms.first);
        return t.transform.storage[0] == -1;
      }

      expect(await flipped('back', TextDirection.rtl), isTrue);
      expect(await flipped('chevron_right', TextDirection.rtl), isTrue);
      expect(await flipped('forward', TextDirection.rtl), isTrue);
      expect(await flipped('home', TextDirection.rtl), isFalse);
      expect(await flipped('back', TextDirection.ltr), isFalse);
    });

    testWidgets('reflow grid starts at the right in RTL', (tester) async {
      Future<(double, double)> positions(TextDirection dir) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: dir,
              child: SizedBox(
                width: 400,
                height: 600,
                child: ReflowGrid(
                  itemIds: const ['a', 'b'],
                  itemBuilder: (i) => ColoredBox(
                    key: ValueKey('cell$i'),
                    color: Colors.grey,
                    child: Text('$i'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        return (
          tester.getTopLeft(find.byKey(const ValueKey('cell0'))).dx,
          tester.getTopLeft(find.byKey(const ValueKey('cell1'))).dx,
        );
      }

      final ltr = await positions(TextDirection.ltr);
      expect(ltr.$1, lessThan(ltr.$2));
      final rtl = await positions(TextDirection.rtl);
      expect(rtl.$1, greaterThan(rtl.$2));
    });

    testWidgets('settings rows put the chevron at the end in RTL', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: ActionRow(title: 'Appearance', onTap: () {}),
            ),
          ),
        ),
      );
      final title = tester.getTopLeft(find.text('Appearance')).dx;
      final chevron = tester.getTopLeft(find.byType(OxideIcon)).dx;
      expect(chevron, lessThan(title));
    });
  });

  group('tab grid at large font / RTL', () {
    Future<void> pumpGrid(
      WidgetTester tester, {
      required double textScale,
      required TextDirection dir,
    }) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final browser = BrowserNotifier();
      for (var i = 0; i < 8; i++) {
        browser.createTab(url: 'https://example$i.com/some/long/path');
      }
      final settings = SettingsNotifier()..setTabLayout(TabLayout.grid2);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            browserProvider.overrideWith((ref) => browser),
            settingsProvider.overrideWith((ref) => settings),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: Directionality(textDirection: dir, child: child!),
            ),
            home: TabGridScreen(
              onClose: () {},
              onOpenSettings: () {},
              onBurn: () {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('2x font, LTR: no overflow', (tester) async {
      await pumpGrid(tester, textScale: 2, dir: TextDirection.ltr);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Tabs ('), findsOneWidget);
    });

    testWidgets('drag pickup/hover haptics and edge auto-scroll', (
      tester,
    ) async {
      final haptics = <Object?>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'HapticFeedback.vibrate') {
              haptics.add(call.arguments);
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      SharedPreferences.setMockInitialValues(<String, Object>{});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final browser = BrowserNotifier();
      for (var i = 0; i < 20; i++) {
        browser.createTab(url: 'https://example$i.com');
      }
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

      final cards = find.byType(LongPressDraggable<String>);
      expect(cards, findsWidgets);
      final firstCentre = tester.getCenter(cards.first);
      final secondCentre = tester.getCenter(cards.at(1));

      final gesture = await tester.startGesture(firstCentre);
      // Long-press delay (350 ms) elapses: pickup.
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        haptics.where((h) => '$h'.contains('mediumImpact')),
        isNotEmpty,
        reason: 'pickup haptic: $haptics',
      );

      // Hover the neighbouring card's centre: group-zone tick.
      haptics.clear();
      await gesture.moveTo(secondCentre);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        haptics.where((h) => '$h'.contains('selectionClick')),
        isNotEmpty,
        reason: 'hover-group haptic: $haptics',
      );

      // Hold at the bottom edge: the grid auto-scrolls under the drag.
      final beforeY = tester.getTopLeft(cards.first).dy;
      await gesture.moveTo(const Offset(195, 820));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final afterY = tester.getTopLeft(cards.first).dy;
      expect(
        afterY,
        lessThan(beforeY - 50),
        reason: 'grid scrolled while dragging at the edge',
      );

      await gesture.up();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    });

    testWidgets('3x font (clamped), RTL: no overflow', (tester) async {
      await pumpGrid(tester, textScale: 3, dir: TextDirection.rtl);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Tabs ('), findsOneWidget);
    });
  });
}
