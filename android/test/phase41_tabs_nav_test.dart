// Phase 41 (15 Dec 2026): Tabs & Navigation redesign.
// Three grouped sections with a leading icon on every row, the Card Stack layout, New Tab Opens,
// the gesture toggles, New Tor Tab for external links, and background long-press links.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/widgets/settings_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('settings model (15 Dec 2026)', () {
    test('defaults match the spec', () {
      const s = SettingsState();
      expect(s.tabLayout, TabLayout.grid2);
      expect(s.newTabOpens, NewTabOpens.speedDialHome);
      expect(s.swipeDownOpensTabGrid, isTrue);
      expect(s.edgeSwipeNavigation, isTrue);
      expect(s.openLinksInBackground, isFalse);
      expect(s.blockAppDeepLinkHijacking, isTrue);
      expect(s.externalLinkBehavior, ExternalLinkBehavior.newPrivateTab);
    });

    test('new enum values exist', () {
      expect(TabLayout.values, contains(TabLayout.cardStack));
      expect(
        ExternalLinkBehavior.values,
        contains(ExternalLinkBehavior.newTorTab),
      );
      expect(NewTabOpens.values, [
        NewTabOpens.speedDialHome,
        NewTabOpens.blankPage,
      ]);
    });

    test('the new choices round-trip through settings JSON', () {
      const base = SettingsState();
      final s = settingsStateFromJson({
        'tabLayout': 'cardStack',
        'newTabOpens': 'blankPage',
        'externalLinkBehavior': 'newTorTab',
        'swipeDownOpensTabGrid': false,
        'edgeSwipeNavigation': false,
        'openLinksInBackground': true,
      }, base);
      expect(s.tabLayout, TabLayout.cardStack);
      expect(s.newTabOpens, NewTabOpens.blankPage);
      expect(s.externalLinkBehavior, ExternalLinkBehavior.newTorTab);
      expect(s.swipeDownOpensTabGrid, isFalse);
      expect(s.edgeSwipeNavigation, isFalse);
      expect(s.openLinksInBackground, isTrue);
    });

    test('an unknown value falls back to the default', () {
      final s = settingsStateFromJson({
        'newTabOpens': 'nonsense',
      }, const SettingsState());
      expect(s.newTabOpens, NewTabOpens.speedDialHome);
    });
  });

  group('notifier: background tabs and New Tab Opens (15 Dec 2026)', () {
    test('a background tab is added without switching to it', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final first = n.createTab(
        kind: TabKind.standard,
        url: 'https://example.com/',
      );
      final activeBefore = n.state.activeStandardTabId;
      expect(activeBefore, first);

      final bg = n.createTab(
        kind: TabKind.standard,
        url: 'https://example.org/',
        activate: false,
      );
      expect(n.state.tabs.any((t) => t.id == bg), isTrue);
      expect(
        n.state.activeStandardTabId,
        activeBefore,
        reason: 'focus stays on the current tab',
      );
    });

    test('an active tab is still the default', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final id = n.createTab(
        kind: TabKind.standard,
        url: 'https://example.com/',
      );
      expect(n.state.activeStandardTabId, id);
    });

    test('bare new tab opens Speed Dial Home by default', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final id = n.createTab(kind: TabKind.standard);
      final tab = n.state.tabs.firstWhere((t) => t.id == id);
      expect(tab.url, 'oxide://newtab');
    });

    test('bare new tab opens a blank page when that is chosen', () {
      final n = BrowserNotifier()..newTabOpens = () => NewTabOpens.blankPage;
      addTearDown(n.dispose);
      final id = n.createTab(kind: TabKind.standard);
      final tab = n.state.tabs.firstWhere((t) => t.id == id);
      expect(tab.url, 'about:blank');
    });

    test('a link opened from a page is not changed by New Tab Opens', () {
      final n = BrowserNotifier()..newTabOpens = () => NewTabOpens.blankPage;
      addTearDown(n.dispose);
      final id = n.createTab(
        kind: TabKind.standard,
        url: 'https://example.com/',
      );
      final tab = n.state.tabs.firstWhere((t) => t.id == id);
      expect(tab.url, 'https://example.com/');
    });
  });

  group('Tabs & Navigation screen (15 Dec 2026)', () {
    Future<void> pumpScreen(WidgetTester tester) async {
      // Tall surface, so every row is built by the ListView and can be found.
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: TabsNavSettings())),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('three grouped section headers', (tester) async {
      await pumpScreen(tester);
      // GroupLabel upper-cases its text.
      expect(find.text('TAB MANAGEMENT'), findsOneWidget);
      expect(find.text('GESTURES'), findsOneWidget);
      expect(find.text('EXTERNAL LINKS & SHARING'), findsOneWidget);
    });

    testWidgets('every row has a leading icon', (tester) async {
      await pumpScreen(tester);
      final actions = tester
          .widgetList<ActionRow>(find.byType(ActionRow))
          .toList();
      final toggles = tester
          .widgetList<ToggleRow>(find.byType(ToggleRow))
          .toList();
      // 13: Move Unused Tabs to Inactive and Sleep Unused Tabs joined
      // Tab management after this test was written (Dec 2026).
      expect(actions.length + toggles.length, 13);
      for (final a in actions) {
        expect(a.iconName, isNotNull, reason: a.title);
      }
      for (final t in toggles) {
        expect(t.iconName, isNotNull, reason: t.title);
      }
    });

    testWidgets('the Block App Deep-Link row carries the Recommended badge', (
      tester,
    ) async {
      await pumpScreen(tester);
      expect(find.text('Recommended'), findsOneWidget);
      expect(find.text('Block App Deep-Link Hijacking'), findsOneWidget);
    });

    testWidgets('the new rows are present with their defaults', (tester) async {
      await pumpScreen(tester);
      expect(find.text('New Tab Opens'), findsOneWidget);
      expect(find.text('Speed Dial Home (Default)'), findsOneWidget);
      expect(find.text('Swipe Down URL Bar for Tab Grid'), findsOneWidget);
      expect(find.text('Edge Swipe Back / Forward'), findsOneWidget);
      expect(
        find.text('Open Long-Pressed Links in Background'),
        findsOneWidget,
      );
      expect(find.text('2-Column Grid (Default)'), findsOneWidget);
      // Auto-close default is 3 months (Chrome behaviour), not Never.
      expect(find.text('3 Months (Default)'), findsOneWidget);
      expect(find.text('New Private Tab (Default)'), findsOneWidget);
    });

    testWidgets('the edge swipe toggle writes to settings', (tester) async {
      await pumpScreen(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(TabsNavSettings)),
      );
      expect(container.read(settingsProvider).edgeSwipeNavigation, isTrue);

      await tester.tap(
        find.descendant(
          of: find.widgetWithText(ToggleRow, 'Edge Swipe Back / Forward'),
          matching: find.byType(Switch),
        ),
      );
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).edgeSwipeNavigation, isFalse);
    });
  });
}
