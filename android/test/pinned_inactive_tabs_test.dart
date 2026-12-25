import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/tab_grid_screen.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';

TabModel _tab(
  String id, {
  TabKind kind = TabKind.standard,
  bool isPinned = false,
  DateTime? lastActiveAt,
  String url = 'https://example.com/',
}) {
  return TabModel(
    id: id,
    title: 'Tab $id',
    url: url,
    displayHost: 'example.com',
    kind: kind,
    isPinned: isPinned,
    lastActiveAt: lastActiveAt,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'burn_on_exit': false,
    });
  });

  group('TabModel.isInactive', () {
    final now = DateTime(2026, 12, 19, 12);

    test('standard, not active, not pinned, unused 21+ days is inactive', () {
      final old = _tab(
        'a',
        lastActiveAt: now.subtract(const Duration(days: 21)),
      );
      expect(old.isInactive(now: now, isActive: false), isTrue);
      final older = _tab(
        'b',
        lastActiveAt: now.subtract(const Duration(days: 30)),
      );
      expect(older.isInactive(now: now, isActive: false), isTrue);
    });

    test('recent, active, pinned, private, onion and unstamped are not', () {
      final recent = _tab(
        'a',
        lastActiveAt: now.subtract(const Duration(days: 20, hours: 23)),
      );
      expect(recent.isInactive(now: now, isActive: false), isFalse);

      final old = now.subtract(const Duration(days: 30));
      expect(
        _tab('b', lastActiveAt: old).isInactive(now: now, isActive: true),
        isFalse,
      );
      expect(
        _tab(
          'c',
          isPinned: true,
          lastActiveAt: old,
        ).isInactive(now: now, isActive: false),
        isFalse,
      );
      expect(
        _tab(
          'd',
          kind: TabKind.privateTab,
          lastActiveAt: old,
        ).isInactive(now: now, isActive: false),
        isFalse,
      );
      expect(
        _tab(
          'e',
          kind: TabKind.onion,
          lastActiveAt: old,
        ).isInactive(now: now, isActive: false),
        isFalse,
      );
      expect(_tab('f').isInactive(now: now, isActive: false), isFalse);
    });

    test('isPinned defaults false and copyWith flips only the pin', () {
      final t = _tab('a');
      expect(t.isPinned, isFalse);
      final pinned = t.copyWith(isPinned: true);
      expect(pinned.isPinned, isTrue);
      expect(pinned.url, t.url);
      expect(pinned.copyWith(title: 'x').isPinned, isTrue);
    });
  });

  group('togglePin', () {
    test('pins and unpins a standard tab', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final id = n.createTab(url: 'https://example.com/');
      expect(n.togglePin(id), isTrue);
      expect(n.state.tabs.singleWhere((t) => t.id == id).isPinned, isTrue);
      expect(n.state.pinnedTabs.map((t) => t.id), [id]);
      expect(n.togglePin(id), isTrue);
      expect(n.state.tabs.singleWhere((t) => t.id == id).isPinned, isFalse);
      expect(n.state.pinnedTabs, isEmpty);
    });

    test('refuses private, onion and unknown tabs', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final priv = n.createTab(kind: TabKind.privateTab);
      final onion = n.createTab(kind: TabKind.onion);
      expect(n.togglePin(priv), isFalse);
      expect(n.togglePin(onion), isFalse);
      expect(n.togglePin('nope'), isFalse);
      expect(n.state.tabs.every((t) => !t.isPinned), isTrue);
    });

    test('pin survives navigation and going home', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final id = n.createTab(url: 'https://example.com/');
      n.togglePin(id);
      n.navigateTab(id, 'https://wikipedia.org/');
      expect(n.state.tabs.singleWhere((t) => t.id == id).isPinned, isTrue);
      n.selectTab(id);
      n.goHomeActive();
      expect(n.state.tabs.singleWhere((t) => t.id == id).isPinned, isTrue);
    });
  });

  group('pinned tabs and auto-close', () {
    test('closeInactiveTabs never closes a pinned tab', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      n.autoCloseTabs = AutoCloseTabs.after1Day;
      final pinned = n.createTab(url: 'https://example.com/pinned');
      n.togglePin(pinned);
      final stale = n.createTab(url: 'https://example.com/stale');
      n.createTab(); // in front, protected as the active tab

      n.closeInactiveTabs(now: DateTime.now().add(const Duration(days: 2)));

      final ids = n.state.tabs.map((t) => t.id).toSet();
      expect(ids.contains(pinned), isTrue);
      expect(ids.contains(stale), isFalse);
    });
  });

  group('inactive section state', () {
    test('inactiveTabs excludes active, pinned, recent and private', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final now = DateTime.now();
      final old = now.subtract(const Duration(days: 22));
      n.restoreTab(_tab('old', lastActiveAt: old), 1);
      n.restoreTab(_tab('old-pinned', isPinned: true, lastActiveAt: old), 2);
      n.restoreTab(
        _tab('recent', lastActiveAt: now.subtract(const Duration(days: 1))),
        3,
      );
      n.restoreTab(
        _tab('old-private', kind: TabKind.privateTab, lastActiveAt: old),
        4,
      );

      expect(n.state.inactiveTabs(now: now).map((t) => t.id), ['old']);
    });

    test('closeAllInactiveTabs closes only the inactive tabs', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final now = DateTime.now();
      final old = now.subtract(const Duration(days: 23));
      n.restoreTab(_tab('old1', lastActiveAt: old), 1);
      n.restoreTab(_tab('old2', lastActiveAt: old), 2);
      n.restoreTab(_tab('old-pinned', isPinned: true, lastActiveAt: old), 3);
      final activeId = n.state.activeStandardTabId;

      final closed = n.closeAllInactiveTabs(now: now);

      expect(closed.toSet(), {'old1', 'old2'});
      final ids = n.state.tabs.map((t) => t.id).toSet();
      expect(ids.contains('old-pinned'), isTrue);
      expect(ids.contains(activeId), isTrue);
      // Bulk close does not flood Recently Closed.
      expect(n.state.recentlyClosed, isEmpty);
    });

    test('closeAllInactiveTabs honours onlyIds (search-filtered section)', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final now = DateTime.now();
      final old = now.subtract(const Duration(days: 23));
      n.restoreTab(_tab('old1', lastActiveAt: old), 1);
      n.restoreTab(_tab('old2', lastActiveAt: old), 2);

      final closed = n.closeAllInactiveTabs(now: now, onlyIds: ['old1']);

      expect(closed, ['old1']);
      expect(n.state.tabs.any((t) => t.id == 'old2'), isTrue);
    });
  });

  group('session persist/restore', () {
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 150));

    test('pin and lastActiveAt are written to the saved session', () async {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      await settle(); // startup loads finish; burnOnExit read as false
      final id = n.createTab(url: 'https://example.com/pinned');
      n.togglePin(id);
      await settle();

      final saved = await DataStore.sessionTabs();
      final entry = saved.tabs.singleWhere(
        (t) => t['url'] == 'https://example.com/pinned',
      );
      expect(entry['pinned'], isTrue);
      expect(entry['lastActiveAt'], isA<int>());
    });

    test('restore brings back the pin and the inactive age', () async {
      final oldMs = DateTime.now()
          .subtract(const Duration(days: 24))
          .millisecondsSinceEpoch;
      await DataStore.saveSessionTabs([
        {
          'url': 'https://example.com/old',
          'title': 'Old',
          'lastActiveAt': oldMs,
        },
        {
          'url': 'https://example.com/kept',
          'title': 'Kept',
          'pinned': true,
          'lastActiveAt': oldMs,
          'active': true,
        },
        // Corrupt values are ignored, not fatal to the tab.
        {
          'url': 'https://example.com/bad',
          'title': 'Bad',
          'pinned': 'yes',
          'lastActiveAt': -5,
        },
      ], burnOnExit: false);

      final n = BrowserNotifier();
      addTearDown(n.dispose);
      await settle();

      final byUrl = {for (final t in n.state.standardTabs) t.url: t};
      expect(byUrl.keys, contains('https://example.com/old'));
      expect(byUrl['https://example.com/kept']!.isPinned, isTrue);
      expect(byUrl['https://example.com/bad']!.isPinned, isFalse);
      // The old unpinned tab is inactive at once; the pinned one is not,
      // and neither is the active tab.
      expect(
        n.state.inactiveTabs().map((t) => t.url),
        contains('https://example.com/old'),
      );
      expect(
        n.state.inactiveTabs().map((t) => t.url),
        isNot(contains('https://example.com/kept')),
      );
    });
  });

  group('tab grid UI', () {
    Future<BrowserNotifier> pumpGrid(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      // ProviderScope owns (and disposes) the overridden notifiers.
      final notifier = BrowserNotifier();
      final now = DateTime.now();
      final old = now.subtract(const Duration(days: 22));
      notifier.restoreTab(
        _tab('old', lastActiveAt: old, url: 'https://old.example/'),
        1,
      );
      notifier.restoreTab(
        _tab(
          'kept',
          isPinned: true,
          lastActiveAt: old,
          url: 'https://kept.example/',
        ),
        2,
      );
      final settings = SettingsNotifier()..setTabLayout(TabLayout.grid2);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            browserProvider.overrideWith((ref) => notifier),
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
      return notifier;
    }

    testWidgets('shows Inactive section, pin indicator, and closes all', (
      tester,
    ) async {
      final notifier = await pumpGrid(tester);

      expect(
        find.byKey(const ValueKey('inactive-tabs-section')),
        findsOneWidget,
      );
      expect(find.text('Inactive (1)'), findsOneWidget);
      // Inactive items card at the top plus the section header action.
      expect(find.byKey(const ValueKey('inactive-items-card')), findsOneWidget);
      expect(find.text('(1) inactive items'), findsOneWidget);
      expect(find.text('Close all inactive'), findsWidgets);
      // The pinned old tab stays in the main grid with its Pinned pill.
      expect(find.text('Pinned'), findsOneWidget);
      expect(find.byKey(const ValueKey('pin_kept')), findsOneWidget);
      expect(find.byKey(const ValueKey('pin_old')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('close-all-inactive')));
      await tester.pump(const Duration(milliseconds: 300));

      final ids = notifier.state.tabs.map((t) => t.id).toSet();
      expect(ids.contains('old'), isFalse);
      expect(ids.contains('kept'), isTrue);
      expect(find.text('Inactive (1)'), findsNothing);
      // Let the Undo toast expire so no timer is left pending.
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('pin button toggles the pin', (tester) async {
      final notifier = await pumpGrid(tester);

      await tester.tap(find.byKey(const ValueKey('pin_old')));
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        notifier.state.tabs.singleWhere((t) => t.id == 'old').isPinned,
        isTrue,
      );
      // Pinning the only inactive tab empties the section.
      expect(find.byKey(const ValueKey('inactive-tabs-section')), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
