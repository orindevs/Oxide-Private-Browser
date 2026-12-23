import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/widgets/floating_nav_dock.dart';
import 'package:oxide_browser/widgets/load_error_card.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';

/// Bottom dock (14 Dec 2026): Search, New Tab, Fire (centre), Tab Counter, Menu, evenly spaced.
/// Error card (14 Dec 2026): an in-app "Open in Tor Tab" instead of an external browser.

Widget _dock({
  required VoidCallback onBurn,
  List<String> names = const ['', '', '', '', ''],
}) {
  return ProviderScope(
    child: MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: FloatingNavDock(
            tabCount: 1,
            onSearch: () {},
            onNewTab: () {},
            onNewPrivateTab: () {},
            onNewOnionTab: () {},
            onTabs: () {},
            onBurn: onBurn,
            onMore: () {},
            containerNames: names,
            onNewContainerTab: (_) {},
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('bottom dock order and centring', () {
    testWidgets('five slots, Fire is the centre one and sits dead centre', (
      tester,
    ) async {
      await tester.pumpWidget(_dock(onBurn: () {}));
      await tester.pumpAndSettle();

      final burn = tester.getCenter(find.bySemanticsLabel('Burn'));
      final search = tester.getCenter(
        find.byWidgetPredicate((w) => w is OxideIcon && w.name == 'search'),
      );
      final plus = tester.getCenter(
        find.byWidgetPredicate((w) => w is OxideIcon && w.name == 'plus'),
      );
      final menu = tester.getCenter(
        find.byWidgetPredicate((w) => w is OxideIcon && w.name == 'more_vert'),
      );
      final pill = tester.getRect(find.byType(FloatingNavDock));

      // Order, left to right: Search, New Tab, Fire, Tab Counter, Menu.
      expect(search.dx < plus.dx, isTrue);
      expect(plus.dx < burn.dx, isTrue);
      expect(burn.dx < menu.dx, isTrue);

      // Fire is centred in the pill, and the outer slots are symmetric around it.
      expect((burn.dx - pill.center.dx).abs(), lessThan(1.0));
      expect(
        ((search.dx - burn.dx) + (menu.dx - burn.dx)).abs(),
        lessThan(1.0),
      );
    });

    testWidgets('a tap on Fire calls onBurn', (tester) async {
      var burned = 0;
      await tester.pumpWidget(_dock(onBurn: () => burned++));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Burn'));
      // Fire plays a 350 ms ember wipe from the button, then calls onBurn (14 Dec 2026).
      await tester.pumpAndSettle();
      expect(burned, 1);
    });

    testWidgets(
      'the Fire button is the burnt-orange rounded square (#F05A24)',
      (tester) async {
        await tester.pumpWidget(_dock(onBurn: () {}));
        await tester.pumpAndSettle();
        final box = tester.widget<Container>(
          find
              .descendant(
                of: find.bySemanticsLabel('Burn'),
                matching: find.byType(Container),
              )
              .first,
        );
        final deco = box.decoration as BoxDecoration;
        expect(deco.color, const Color(0xFFF05A24));
      },
    );
  });

  group('load error card', () {
    testWidgets('offers Open in Tor Tab and no external browser button', (
      tester,
    ) async {
      var torTapped = 0;
      var retried = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LoadErrorCard(
              message: 'The site did not respond.',
              url: 'https://blocked.example/',
              onRetry: () => retried++,
              onOpenTorTab: () => torTapped++,
            ),
          ),
        ),
      );
      expect(
        find.text(
          "This site can't be reached or may be restricted on this network",
        ),
        findsOneWidget,
      );
      expect(find.text('Open in phone browser'), findsNothing);
      await tester.tap(find.text('Open in Tor Tab'));
      await tester.pump();
      await tester.tap(find.text('Try again'));
      await tester.pump();
      expect(torTapped, 1);
      expect(retried, 1);
    });

    testWidgets(
      'no Tor button when the callback is null (for example on a Tor tab)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LoadErrorCard(
                message: 'x',
                url: 'https://a.example/',
                onRetry: () {},
              ),
            ),
          ),
        );
        expect(find.text('Open in Tor Tab'), findsNothing);
      },
    );
  });

  group('docked bar and auto-hide slide (21 Dec 2026)', () {
    Widget dockedHost({
      DockStyle style = DockStyle.docked,
      double bottomInset = 20,
      bool compact = false,
      Widget? header,
      VoidCallback? onNewTab,
    }) {
      return ProviderScope(
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(padding: EdgeInsets.only(bottom: bottomInset)),
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: FloatingNavDock(
                  style: style,
                  compact: compact,
                  header: header,
                  tabCount: 1,
                  onSearch: () {},
                  onNewTab: onNewTab ?? () {},
                  onNewPrivateTab: () {},
                  onNewOnionTab: () {},
                  onTabs: () {},
                  onBurn: () {},
                  onMore: () {},
                ),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets(
      'docked is edge-to-edge, flush with the bottom, and absorbs the bottom inset',
      (tester) async {
        await tester.pumpWidget(dockedHost(bottomInset: 20));
        await tester.pumpAndSettle();
        final bar = tester.getRect(find.byKey(const ValueKey('dock-docked')));
        final screen = tester.getRect(find.byType(Scaffold));
        expect(bar.left, screen.left);
        expect(bar.right, screen.right);
        expect(bar.bottom, screen.bottom);
        // 1 px top divider + 54 dp row + 20 dp inset inside the background.
        expect(
          bar.height,
          1 + FloatingNavDock.dockedRowHeight(compact: false) + 20,
        );
      },
    );

    testWidgets('compact docked row is 44 dp', (tester) async {
      await tester.pumpWidget(dockedHost(bottomInset: 0, compact: true));
      await tester.pumpAndSettle();
      final bar = tester.getRect(find.byKey(const ValueKey('dock-docked')));
      expect(bar.height, 1 + 44);
      expect(FloatingNavDock.dockedRowHeight(compact: true), 44);
    });

    testWidgets(
      'the Bottom address-bar row stacks above the buttons inside the docked bar',
      (tester) async {
        await tester.pumpWidget(
          dockedHost(
            bottomInset: 0,
            header: const SizedBox(key: ValueKey('dock-header'), height: 50),
          ),
        );
        await tester.pumpAndSettle();
        final bar = tester.getRect(find.byKey(const ValueKey('dock-docked')));
        final header = tester.getRect(
          find.byKey(const ValueKey('dock-header')),
        );
        expect(header.top, bar.top + 1);
        expect(
          bar.height,
          1 +
              FloatingNavDock.dockedHeaderHeight +
              FloatingNavDock.dockedRowHeight(compact: false),
        );
      },
    );

    testWidgets(
      'the docked buttons keep their callbacks (New Tab still fires)',
      (tester) async {
        var tapped = 0;
        await tester.pumpWidget(dockedHost(onNewTab: () => tapped++));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('dock-new-tab')));
        await tester.pump();
        expect(tapped, 1);
      },
    );

    testWidgets('auto-hide slide moves the bar fully off-screen when hidden', (
      tester,
    ) async {
      // Screen is 800x600 by default. The clearance is taller than the bar, so a full slide clears the edge.
      const clearance = 60.0;
      Widget host(double v) => ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: DockAutoHideSlide(
                    active: true,
                    offset: clearance * (1.0 - v),
                    opacity: v,
                    child: FloatingNavDock(
                      style: DockStyle.docked,
                      tabCount: 1,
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
              ],
            ),
          ),
        ),
      );

      await tester.pumpWidget(host(0.0));
      await tester.pumpAndSettle();
      final screenBottom = tester.getRect(find.byType(Scaffold)).bottom;
      final hidden = tester.getRect(find.byKey(const ValueKey('dock-docked')));
      expect(
        hidden.top,
        greaterThanOrEqualTo(screenBottom),
        reason: 'hidden bar must sit below the screen edge',
      );
      final opacity = tester.widget<Opacity>(
        find
            .descendant(
              of: find.byType(DockAutoHideSlide),
              matching: find.byType(Opacity),
            )
            .first,
      );
      expect(opacity.opacity, 0.0);

      await tester.pumpWidget(host(1.0));
      await tester.pumpAndSettle();
      final shown = tester.getRect(find.byKey(const ValueKey('dock-docked')));
      expect(
        shown.bottom,
        screenBottom,
        reason: 'shown bar is flush with the bottom',
      );
      expect(shown.top, lessThan(screenBottom));
    });

    testWidgets(
      'outside auto-hide the slide returns the child with no transform',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: DockAutoHideSlide(
                active: false,
                offset: 50,
                opacity: 0,
                child: Text('dock-child'),
              ),
            ),
          ),
        );
        expect(find.text('dock-child'), findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('dock-child'),
            matching: find.byType(Transform),
          ),
          findsNothing,
        );
        expect(
          find.ancestor(
            of: find.text('dock-child'),
            matching: find.byType(Opacity),
          ),
          findsNothing,
        );
      },
    );

    test(
      'browser_screen has no scale or opacity shrink on the auto-hide dock',
      () {
        final src = File('lib/screens/browser_screen.dart').readAsStringSync();
        expect(
          src.contains('0.85 + 0.15'),
          isFalse,
          reason: 'scale shrink was removed',
        );
        expect(
          src.contains('0.75 + 0.25'),
          isFalse,
          reason: 'opacity shrink was removed',
        );
        expect(src.contains('DockAutoHideSlide('), isTrue);
        // Clearance is reserved inside GeckoView (dynamic toolbar), not
        // by a layout spacer, so the page fills behind the dock and the
        // hidden top bar leaves no black strip.
        expect(src.contains('SizedBox(height: barClearance)'), isFalse);
        expect(
          src.contains('hideChrome ? 0 : barClearance'),
          isTrue,
          reason: 'static and docked bars reserve clearance in every address-bar position',
        );
        expect(src.contains('style: settings.dockStyle'), isTrue);
      },
    );
  });
}
