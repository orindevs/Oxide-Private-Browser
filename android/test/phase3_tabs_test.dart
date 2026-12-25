import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/tab_grid_screen.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/widgets/reflow_grid.dart';
import 'package:oxide_browser/widgets/swipe_dismiss.dart';

void main() {
  group('Auto-close inactive tabs (3.8)', () {
    test(
      'window mapping: Never disables, the others map to 1 / 7 / 30 days',
      () {
        expect(autoCloseWindow(AutoCloseTabs.never), isNull);
        expect(
          autoCloseWindow(AutoCloseTabs.after1Day),
          const Duration(days: 1),
        );
        expect(
          autoCloseWindow(AutoCloseTabs.after7Days),
          const Duration(days: 7),
        );
        expect(
          autoCloseWindow(AutoCloseTabs.after30Days),
          const Duration(days: 30),
        );
      },
    );

    test('Never closes nothing, however old the tabs are', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      // The default is now 3 months; this test is about Never.
      n.autoCloseTabs = AutoCloseTabs.never;
      n.createTab();
      n.closeInactiveTabs(now: DateTime.now().add(const Duration(days: 400)));
      expect(n.state.standardTabs.length, 2);
    });

    test(
      'closes stale standard tabs, keeps the one in front and all private tabs',
      () {
        final n = BrowserNotifier();
        addTearDown(n.dispose);
        n.autoCloseTabs = AutoCloseTabs.after1Day;
        final first = n.state.standardTabs.single.id;
        final second = n.createTab(); // now in front
        final priv = n.createTab(kind: TabKind.privateTab);

        // Two days later: the first tab is stale, the active one is protected.
        n.closeInactiveTabs(now: DateTime.now().add(const Duration(days: 2)));

        final ids = n.state.tabs.map((t) => t.id).toSet();
        expect(ids.contains(first), isFalse);
        expect(ids.contains(second), isTrue);
        expect(ids.contains(priv), isTrue);
        expect(n.state.activeStandardTabId, second);
      },
    );

    test('a tab used inside the window is kept', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      n.autoCloseTabs = AutoCloseTabs.after7Days;
      final first = n.state.standardTabs.single.id;
      n.createTab();
      n.closeInactiveTabs(now: DateTime.now().add(const Duration(days: 3)));
      expect(n.state.tabs.any((t) => t.id == first), isTrue);
    });

    test('selecting a tab restarts its inactivity clock', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      n.autoCloseTabs = AutoCloseTabs.after1Day;
      final first = n.state.standardTabs.single.id;
      n.createTab();
      n.selectTab(first); // back in front, so its clock is fresh
      n.closeInactiveTabs(now: DateTime.now().add(const Duration(hours: 2)));
      expect(n.state.tabs.any((t) => t.id == first), isTrue);
    });
  });

  group('Close duplicate tabs (3.7)', () {
    test('keeps the first tab for each address and kind, drops the rest', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final a = n.createTab(url: 'https://github.com/oxide');
      final b = n.createTab(url: 'https://github.com/oxide');
      final otherUrl = n.createTab(url: 'https://wikipedia.org');
      final privateSame = n.createTab(
        kind: TabKind.privateTab,
        url: 'https://github.com/oxide',
      );

      n.closeDuplicateTabs();

      final ids = n.state.tabs.map((t) => t.id).toSet();
      expect(ids.contains(a), isTrue);
      expect(ids.contains(b), isFalse);
      expect(ids.contains(otherUrl), isTrue);
      // A private tab with the same address is not a duplicate of a standard tab.
      expect(ids.contains(privateSame), isTrue);
    });
  });

  group('Swipe to dismiss with spring (3.5)', () {
    Widget host({required VoidCallback onDismissed}) {
      return MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            height: 100,
            child: SwipeDismiss(
              background: Container(color: Colors.green),
              secondaryBackground: Container(color: Colors.red),
              onDismissed: onDismissed,
              child: Container(key: const Key('card'), color: Colors.blue),
            ),
          ),
        ),
      );
    }

    testWidgets('a long swipe dismisses', (tester) async {
      var dismissed = false;
      await tester.pumpWidget(host(onDismissed: () => dismissed = true));
      await tester.drag(find.byKey(const Key('card')), const Offset(220, 0));
      await tester.pumpAndSettle();
      expect(dismissed, isTrue);
    });

    testWidgets('a short swipe springs back and does not dismiss', (
      tester,
    ) async {
      var dismissed = false;
      await tester.pumpWidget(host(onDismissed: () => dismissed = true));
      await tester.drag(find.byKey(const Key('card')), const Offset(40, 0));
      await tester.pumpAndSettle();
      expect(dismissed, isFalse);
      final transform = tester.widget<Transform>(
        find
            .ancestor(
              of: find.byKey(const Key('card')),
              matching: find.byType(Transform),
            )
            .first,
      );
      expect(transform.transform.getTranslation().x, closeTo(0, 0.5));
    });
  });

  group('Stack List layout (3.2)', () {
    Future<void> pumpGrid(WidgetTester tester, TabLayout layout) async {
      // 21 Dec 2026: settings are read at start-up. An empty in-memory store lets that read finish inside the test.
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final notifier = SettingsNotifier()..setTabLayout(layout);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [settingsProvider.overrideWith((ref) => notifier)],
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
    }

    testWidgets('Stack List shows a list and no grid', (tester) async {
      await pumpGrid(tester, TabLayout.compactList);
      expect(find.byType(ListView), findsOneWidget);
      expect(find.byType(GridView), findsNothing);
    });

    testWidgets('2-column grid is the default layout', (tester) async {
      await pumpGrid(tester, TabLayout.grid2);
      // The 2-column grid is a ReflowGrid, which glides cells into place (14 Dec 2026).
      expect(find.byType(ReflowGrid), findsOneWidget);
    });
  });
}
