// UX smoothness batch B: scroll/chrome clip-only sync, press feedback
// <100 ms, tab snapshot freshness, haptic detents/vocabulary, TalkBack
// semantics, glass contrast (muted banned), 2x font + RTL, predictive
// back for sheets/dialogs.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/thumbnail_store.dart';
import 'package:oxide_browser/services/webview_manager.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/theme/oxide_haptics.dart';
import 'package:oxide_browser/theme/oxide_motion.dart';
import 'package:oxide_browser/theme/oxide_palette.dart';
import 'package:oxide_browser/widgets/chrome_scroll_link.dart';
import 'package:oxide_browser/widgets/floating_nav_dock.dart';
import 'package:oxide_browser/widgets/oxide_glass.dart';
import 'package:oxide_browser/widgets/oxide_pressable.dart';
import 'package:oxide_browser/widgets/predictive_back_dismiss.dart';

class _FakeManager extends WebViewManager {
  _FakeManager(this._reply);
  final Future<Map<String, dynamic>?> Function(String tabId) _reply;
  int calls = 0;

  @override
  Future<Map<String, dynamic>?> snapshot(String tabId) {
    calls++;
    return _reply(tabId);
  }
}

TabModel _tab(String id, String url, {TabKind kind = TabKind.standard}) =>
    TabModel(id: id, url: url, title: 'T', displayHost: 'example.com', kind: kind);

void main() {
  setUp(() {
    OxideMotion.apply(AnimationSpeed.full, osReduce: false);
    ThumbnailStore.clearAll();
  });
  tearDown(() {
    OxideMotion.apply(AnimationSpeed.full, osReduce: false);
    OxideGlass.apply(GlassStyle.subtle);
    applyAppearance(
      ThemeModeSetting.oledDark,
      AccentColorSetting.oxideEmber,
      systemDark: true,
    );
  });

  group('scroll/chrome sync: clip-only, no Gecko resize', () {
    test('max height constant across the slide; only the clip moves', () {
      final maxes = <int>{};
      for (final f in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        final i = dynamicToolbarInsets(
          autoHide: true,
          clearanceDp: 86,
          shownFraction: f,
          devicePixelRatio: 2.625,
        );
        maxes.add(i.maxHeightPx);
        expect(i.bottomClipPx, inInclusiveRange(-i.maxHeightPx, 0));
      }
      expect(maxes, hasLength(1), reason: 'GeckoView must not relayout');
    });

    test('clip endpoints exact, mid-slide quantized to 4px steps', () {
      int clip(double f) => dynamicToolbarInsets(
        autoHide: true,
        clearanceDp: 86,
        shownFraction: f,
        devicePixelRatio: 2.625,
      ).bottomClipPx;
      expect(clip(0), -(86 * 2.625).round());
      expect(clip(1), 0);
      for (final f in [0.1, 0.3, 0.53, 0.77, 0.91]) {
        expect(clip(f) % 4, 0, reason: 'fraction $f');
      }
    });

    test('a delta crossing the hide threshold hides by the excess only', () {
      final link = ChromeScrollLink();
      // From offset 0 a 60dp flick lands at offset 60: only 60-24=36dp
      // past the threshold may hide the chrome (36/72 = half).
      expect(link.apply(offset: 60, delta: 60), closeTo(0.5, 1e-9));
    });

    test('browser screen top spacer does not resize with chrome value', () {
      final src = File('lib/screens/browser_screen.dart').readAsStringSync();
      expect(
        src.contains('52 * v'),
        isFalse,
        reason: 'spacer height tracking v resizes GeckoView per frame',
      );
    });
  });

  group('tab snapshot freshness', () {
    test('navigation drops the stored preview immediately', () async {
      final manager = _FakeManager(
        (id) async => {
          'ok': true,
          'tabId': id,
          'bytes': Uint8List.fromList([1, 2, 3]),
        },
      );
      ThumbnailStore.noteAddress('t1', 'https://a.example/');
      await ThumbnailStore.capture(manager, _tab('t1', 'https://a.example/'));
      expect(ThumbnailStore.has('t1'), isTrue);
      expect(ThumbnailStore.isFresh('t1'), isTrue);

      ThumbnailStore.noteAddress('t1', 'https://b.example/');
      expect(
        ThumbnailStore.has('t1'),
        isFalse,
        reason: 'previous page must not show under the new title',
      );
      expect(ThumbnailStore.capturedAt('t1'), isNull);
    });

    test('stale tab model cannot capture the live page', () async {
      final manager = _FakeManager(
        (id) async => {
          'ok': true,
          'tabId': id,
          'bytes': Uint8List.fromList([9]),
        },
      );
      ThumbnailStore.noteAddress('t1', 'https://new.example/');
      await ThumbnailStore.capture(manager, _tab('t1', 'https://old.example/'));
      expect(manager.calls, 0);
      expect(ThumbnailStore.has('t1'), isFalse);
    });

    test('capture asked during a stale burst still captures new page', () async {
      final gate = Completer<void>();
      var first = true;
      final manager = _FakeManager((id) async {
        if (first) {
          first = false;
          await gate.future;
        }
        return {
          'ok': true,
          'tabId': id,
          'bytes': Uint8List.fromList([7]),
        };
      });
      ThumbnailStore.noteAddress('t1', 'https://a.example/');
      final a = ThumbnailStore.capture(manager, _tab('t1', 'https://a.example/'));
      ThumbnailStore.noteAddress('t1', 'https://b.example/');
      final b = ThumbnailStore.capture(manager, _tab('t1', 'https://b.example/'));
      gate.complete();
      await Future.wait([a, b]);
      expect(ThumbnailStore.bytesFor('t1'), [7]);
      expect(ThumbnailStore.isFresh('t1'), isTrue);
    });

    test('isFresh honours max age', () async {
      final manager = _FakeManager(
        (id) async => {
          'ok': true,
          'tabId': id,
          'bytes': Uint8List.fromList([1]),
        },
      );
      await ThumbnailStore.capture(manager, _tab('t1', 'https://a.example/'));
      final at = ThumbnailStore.capturedAt('t1')!;
      expect(
        ThumbnailStore.isFresh(
          't1',
          now: at.add(const Duration(minutes: 11)),
        ),
        isFalse,
      );
    });
  });

  group('haptic detents and vocabulary', () {
    test('DetentTracker ticks on bucket change, not on arm', () {
      final d = DetentTracker(step: 10);
      expect(d.update(0), isFalse);
      expect(d.update(9), isFalse);
      expect(d.update(10), isTrue);
      expect(d.update(19), isFalse);
      expect(d.update(9), isTrue, reason: 'scrubbing back re-ticks');
      d.reset();
      expect(d.update(50), isFalse);
    });

    test('ThresholdDetent ticks crossing either way', () {
      final d = ThresholdDetent(100);
      expect(d.update(0), isFalse);
      expect(d.update(99), isFalse);
      expect(d.update(100), isTrue);
      expect(d.update(150), isFalse);
      expect(d.update(50), isTrue);
    });

    testWidgets('vocabulary maps to distinct platform haptics', (
      tester,
    ) async {
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') {
            calls.add('${call.arguments}');
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      OxideHaptics.tick();
      OxideHaptics.commit();
      OxideHaptics.heavy();
      await tester.pump();
      expect(calls.toSet(), hasLength(3));
    });
  });

  group('press feedback <100ms + TalkBack', () {
    test('press duration inside the perception budget', () {
      expect(
        OxidePressable.pressDuration,
        lessThan(const Duration(milliseconds: 100)),
      );
    });

    testWidgets('dips on pointer-down, before tap completes', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OxidePressable(
              semanticLabel: 'Dial',
              onTap: () => taps++,
              child: const SizedBox(width: 80, height: 80),
            ),
          ),
        ),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(OxidePressable)),
      );
      await tester.pump(OxidePressable.pressDuration);
      final scale = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
      expect(scale.scale, lessThan(1.0));
      expect(taps, 0, reason: 'feedback precedes the committed tap');
      await gesture.up();
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('one labelled button node; child semantics excluded', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OxidePressable(
              semanticLabel: 'Open example.com',
              onTap: () {},
              child: const Text('example.com'),
            ),
          ),
        ),
      );
      expect(find.bySemanticsLabel('Open example.com'), findsOneWidget);
      expect(find.bySemanticsLabel('example.com'), findsNothing);
      handle.dispose();
    });

    testWidgets('dock buttons are labelled for TalkBack', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FloatingNavDock(
              tabCount: 3,
              onSearch: () {},
              onNewTab: () {},
              onNewPrivateTab: () {},
              onNewOnionTab: () {},
              containerNames: const [],
              onNewContainerTab: (_) {},
              onCloseCurrentTab: () {},
              onCloseAllTabs: () {},
              onTabs: () {},
              onBurn: () {},
              onMore: () {},
            ),
          ),
        ),
      );
      for (final label in ['Search', 'New tab', 'Burn', 'Tabs, 3 open', 'Menu']) {
        expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      }
      handle.dispose();
    });
  });

  group('glass contrast: muted banned', () {
    test('primary/secondary/accent AA over worst-case pages, muted is not', () {
      for (final backdrop in [Colors.white, Colors.black]) {
        for (final style in [GlassStyle.subtle, GlassStyle.vivid]) {
          final surface = OxideGlass.surfaceOver(
            backdrop,
            style,
            overWeb: true,
          );
          expect(
            OxideGlass.contrastRatio(OxideGlass.onGlassPrimary, surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            OxideGlass.contrastRatio(OxideGlass.onGlassSecondary, surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            OxideGlass.contrastRatio(OxideGlass.onGlassAccent, surface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            OxideGlass.contrastRatio(OxideColors.textMuted, surface),
            lessThan(4.5),
            reason: 'muted must stay banned on glass',
          );
        }
      }
    });

    test('light palette on-glass tokens stay AA too', () {
      applyAppearance(
        ThemeModeSetting.system,
        AccentColorSetting.oxideEmber,
        systemDark: false,
      );
      for (final backdrop in [Colors.white, Colors.black]) {
        final surface = OxideGlass.surfaceOver(
          backdrop,
          GlassStyle.subtle,
          overWeb: true,
        );
        expect(
          OxideGlass.contrastRatio(OxideGlass.onGlassPrimary, surface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          OxideGlass.contrastRatio(OxideGlass.onGlassSecondary, surface),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          OxideGlass.contrastRatio(OxideGlass.onGlassAccent, surface),
          greaterThanOrEqualTo(4.5),
        );
      }
    });
  });

  group('2x font + RTL', () {
    testWidgets('dock survives 2x font in RTL without overflow', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              textScaler: TextScaler.linear(2),
            ),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: FloatingNavDock(
                    tabCount: 12,
                    onSearch: () {},
                    onNewTab: () {},
                    onNewPrivateTab: () {},
                    onNewOnionTab: () {},
                    containerNames: const [],
                    onNewContainerTab: (_) {},
                    onCloseCurrentTab: () {},
                    onCloseAllTabs: () {},
                    onTabs: () {},
                    onBurn: () {},
                    onMore: () {},
                        ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      // RTL: first dock slot (Search) sits on the right.
      final searchX = tester.getCenter(find.bySemanticsLabel('Search')).dx;
      final menuX = tester.getCenter(find.bySemanticsLabel('Menu')).dx;
      expect(searchX, greaterThan(menuX));
      await expectLater(
        find.byType(FloatingNavDock),
        matchesGoldenFile('goldens/ux_batch_b_dock_rtl_2x.png'),
      );
    });
  });

  group('predictive back for sheets/dialogs', () {
    testWidgets('wrapper previews then pops on commit', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  builder: (_) => const PredictiveBackDismiss(
                    child: SizedBox(height: 200, child: Text('Sheet body')),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Sheet body'), findsOneWidget);

      final state = tester.state(find.byType(PredictiveBackDismiss));
      final observer = state as WidgetsBindingObserver;
      // PredictiveBackEvent has no public constructor (private in the SDK);
      // fromMap is the public way to build one, as the platform channel does.
      // touchOffset must be present and non-zero or isButtonEvent is true.
      final claimed = observer.handleStartBackGesture(
        PredictiveBackEvent.fromMap(const {
          'touchOffset': [10.0, 100.0],
          'progress': 0.5,
          'swipeEdge': 0, // SwipeEdge.left
        }),
      );
      expect(claimed, isTrue);
      await tester.pump();
      expect(find.byType(Transform), findsWidgets);
      observer.handleCommitBackGesture();
      await tester.pumpAndSettle();
      expect(find.text('Sheet body'), findsNothing);
    });

    testWidgets('disabled wrapper does not claim the gesture', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: PredictiveBackDismiss(enabled: false, child: Text('x')),
          ),
        ),
      );
      final observer =
          tester.state(find.byType(PredictiveBackDismiss))
              as WidgetsBindingObserver;
      expect(
        observer.handleStartBackGesture(
          PredictiveBackEvent.fromMap(const {
            'touchOffset': [10.0, 100.0],
            'progress': 0.5,
            'swipeEdge': 0, // SwipeEdge.left
          }),
        ),
        isFalse,
      );
    });
  });
}
