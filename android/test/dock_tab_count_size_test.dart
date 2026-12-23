import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/widgets/floating_nav_dock.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';

Widget _dock({int tabCount = 1, VoidCallback? onTabs, double textScale = 1}) {
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: FloatingNavDock(
            tabCount: tabCount,
            onSearch: () {},
            onNewTab: () {},
            onNewPrivateTab: () {},
            onNewOnionTab: () {},
            onTabs: onTabs ?? () {},
            onBurn: () {},
            onMore: () {},
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('tab-count square is small, tap target stays 44dp', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(_dock(onTabs: () => taps++));
    await tester.pumpAndSettle();

    final badge = find.byKey(const ValueKey('dock-tab-count-1'));
    expect(badge, findsOneWidget);
    // Visual square matches the smaller 21dp dock icons, not the old
    // slot-filling box from a device screenshot.
    expect(tester.getSize(badge), const Size(20, 20));

    // Icons shrank too (balanced smaller dock).
    final icons = tester.widgetList<OxideIcon>(find.byType(OxideIcon));
    expect(icons.every((i) => i.size == 21), isTrue);

    // Semantics + tap target: the labelled node is at least 44x44.
    final semantics = tester.getSemantics(
      find.bySemanticsLabel('Tabs, 1 open'),
    );
    expect(semantics.rect.width, greaterThanOrEqualTo(44));
    expect(semantics.rect.height, greaterThanOrEqualTo(44));

    // Tapping near the slot edge (outside the 20dp square) still hits.
    final center = tester.getCenter(badge);
    await tester.tapAt(center + const Offset(18, 18));
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('3-digit count and 2x font grow instead of clipping', (
    tester,
  ) async {
    await tester.pumpWidget(_dock(tabCount: 123));
    await tester.pumpAndSettle();
    final badge = find.byKey(const ValueKey('dock-tab-count-123'));
    expect(tester.getSize(badge).width, greaterThan(20));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(_dock(tabCount: 9, textScale: 2));
    await tester.pumpAndSettle();
    final big = find.byKey(const ValueKey('dock-tab-count-9'));
    expect(tester.getSize(big).height, greaterThan(20));
    expect(tester.takeException(), isNull);
  });

  testWidgets('dock golden: smaller balanced dock', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          backgroundColor: const Color(0xFF0B0B0D),
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 390,
              child: FloatingNavDock(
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
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(FloatingNavDock),
      matchesGoldenFile('goldens/dock_smaller.png'),
    );
  });
}
