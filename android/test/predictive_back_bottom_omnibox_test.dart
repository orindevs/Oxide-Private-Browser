// Predictive back everywhere + bottom omnibox polish.
//
// Secondary screens already preview via OxidePageRoute/PredictiveBackPageTransitionsBuilder.
// The root shell (first route, PopScope canPop:false) never previewed: the
// shell now claims the predictive gesture while it is the current route and
// previews the layer Back will close. Bottom address bar already existed in
// Appearance; the gap was it editing blind under the keyboard.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/theme/oxide_motion.dart';
import 'package:oxide_browser/widgets/in_stack_card_overlay.dart';
import 'package:oxide_browser/widgets/predictive_back_preview.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  tearDown(() {
    rootBackPreview.value = null;
    OxideMotion.apply(AnimationSpeed.full, osReduce: false);
  });

  group('root Back resolution priority', () {
    RootBackAction resolve({
      bool locked = false,
      bool tabGridOpen = false,
      bool onWebPage = true,
      bool topLayerOpen = false,
      bool canGoBack = false,
    }) => resolveRootBackAction(
      locked: locked,
      tabGridOpen: tabGridOpen,
      onWebPage: onWebPage,
      topLayerOpen: topLayerOpen,
      canGoBack: canGoBack,
    );

    test('lock swallows Back above everything (OX-010)', () {
      expect(
        resolve(locked: true, tabGridOpen: true, canGoBack: true),
        RootBackAction.locked,
      );
    });

    test('tab grid closes before web history', () {
      expect(
        resolve(tabGridOpen: true, topLayerOpen: true, canGoBack: true),
        RootBackAction.closeTabGrid,
      );
    });

    test('Reader/find/omnibox layer closes before web history', () {
      expect(
        resolve(topLayerOpen: true, canGoBack: true),
        RootBackAction.closeTopLayer,
      );
    });

    test('web history, then Home, then background from Home', () {
      expect(resolve(canGoBack: true), RootBackAction.webBack);
      expect(resolve(), RootBackAction.goHome);
      expect(
        resolve(onWebPage: false, canGoBack: true),
        RootBackAction.background,
      );
    });
  });

  group('PredictiveBackPreview', () {
    Future<void> pumpPreview(
      WidgetTester tester, {
      bool shrink = true,
      bool fade = false,
    }) => tester.pumpWidget(
      MaterialApp(
        home: PredictiveBackPreview(
          actions: const {RootBackAction.webBack},
          shrink: shrink,
          fade: fade,
          child: const SizedBox(
            key: ValueKey('layer'),
            width: 200,
            height: 200,
          ),
        ),
      ),
    );

    testWidgets(
      'shrinks and drifts with gesture progress, restores on cancel',
      (tester) async {
        await pumpPreview(tester);
        expect(find.byType(Transform), findsNothing);

        rootBackPreview.value = const RootBackPreview(
          progress: 0.5,
          edge: SwipeEdge.left,
          action: RootBackAction.webBack,
        );
        await tester.pump();
        final transforms = tester
            .widgetList<Transform>(find.byType(Transform))
            .toList();
        expect(transforms, hasLength(2)); // translate + scale
        final scale = transforms
            .map((t) => t.transform.storage[0])
            .reduce((a, b) => a < b ? a : b);
        expect(scale, closeTo(0.965, 1e-6));

        // Cancel: progress returns to no gesture, layer is untouched again.
        rootBackPreview.value = null;
        await tester.pump();
        expect(find.byType(Transform), findsNothing);
      },
    );

    testWidgets('only the layer Back closes previews', (tester) async {
      await pumpPreview(tester);
      rootBackPreview.value = const RootBackPreview(
        progress: 0.8,
        edge: SwipeEdge.right,
        action: RootBackAction.closeTabGrid,
      );
      await tester.pump();
      expect(find.byType(Transform), findsNothing);
    });

    testWidgets('reduced motion renders the layer untouched', (tester) async {
      OxideMotion.apply(AnimationSpeed.reduced, osReduce: false);
      await pumpPreview(tester);
      rootBackPreview.value = const RootBackPreview(
        progress: 0.8,
        edge: SwipeEdge.left,
        action: RootBackAction.webBack,
      );
      await tester.pump();
      expect(find.byType(Transform), findsNothing);
    });
  });

  testWidgets('in-stack card Back plays the close animation', (tester) async {
    late BuildContext host;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            host = context;
            return const Scaffold(body: Text('grid'));
          },
        ),
      ),
    );
    InStackCardOverlay.show(
      host,
      (context, close) =>
          const SizedBox(key: ValueKey('card'), width: 200, height: 120),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('card')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();
    // Still present mid-exit, not vanished in one frame.
    expect(find.byKey(const ValueKey('card')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('card')), findsNothing);
  });

  group('shell wiring (source pins)', () {
    final shell = _read('lib/screens/browser_shell.dart');

    test(
      'gesture claimed only while shell route is current, not for buttons',
      () {
        expect(shell, contains('bool handleStartBackGesture'));
        expect(shell, contains('backEvent.isButtonEvent'));
        expect(shell, contains('_shellRoute?.isCurrent != true'));
      },
    );

    test('locked Back claims the gesture with no preview (OX-010)', () {
      expect(
        shell,
        contains(
          'if (action != RootBackAction.locked) {\n      rootBackPreview.value',
        ),
      );
      expect(
        shell,
        contains(
          'if (action == null || action == RootBackAction.locked) return;',
        ),
      );
    });

    test('commit and PopScope share one root Back handler', () {
      expect(shell, contains('void _handleRootBack()'));
      // PopScope delegates; web history still goes through GeckoView only
      // when canGoBack, Home still backgrounds.
      expect(
        shell,
        contains('if (didPop) return;\n        _handleRootBack();'),
      );
      expect(shell, contains('if (tab.canGoBack) {'));
      expect(shell, contains('moveToBackground()'));
    });
  });

  group('bottom omnibox (source pins)', () {
    final screen = _read('lib/screens/browser_screen.dart');
    final settings = _read('lib/screens/settings_screen.dart');

    test('Appearance keeps the compact Top/Bottom choice, no new row', () {
      expect(settings, contains("const GroupLabel('Address bar position')"));
      expect(settings, contains('AddressBarChoice('));
      expect(settings, contains('onChanged: n.setAddressBarPosition'));
    });

    test('bottom bar lifts above the keyboard only while editing', () {
      expect(
        screen,
        contains(
          'final bottomBarLift = (barAtBottom && _omniboxExpanded && !hideChrome)',
        ),
      );
      expect(screen, contains('MediaQuery.viewInsetsOf(context).bottom'));
      expect(screen, contains('bottom: barClearance + bottomBarLift'));
      expect(screen, contains('bottom: bottomBarLift'));
    });

    test('Back collapses an expanded omnibox before Reader/find/history', () {
      final close = screen.indexOf('bool _closeTopLayer()');
      final omnibox = screen.indexOf('if (_omniboxExpanded)', close);
      final reader = screen.indexOf('if (_readerMode)', close);
      expect(omnibox, greaterThan(close));
      expect(omnibox, lessThan(reader));
      expect(screen, contains('browserHasTopLayer = _hasTopLayer;'));
    });
  });
}
