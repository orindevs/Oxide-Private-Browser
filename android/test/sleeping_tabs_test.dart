// Sleeping tabs (25 Dec 2026): opt-in timer closes the native session
// of unused standard tabs; opening one wakes it and reloads. Pinned,
// Private, Tor, loading and in-front tabs never sleep.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/screens/tab_grid_screen.dart';
import 'package:oxide_browser/services/app_language.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/tab_hygiene.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';

TabModel _tab(
  String id, {
  TabKind kind = TabKind.standard,
  bool isPinned = false,
  bool isLoading = false,
  bool isSleeping = false,
  DateTime? lastActiveAt,
  String url = 'https://example.com/',
  String title = '',
}) {
  return TabModel(
    id: id,
    title: title.isEmpty ? 'Tab $id' : title,
    url: url,
    displayHost: Uri.tryParse(url)?.host ?? url,
    kind: kind,
    isPinned: isPinned,
    isLoading: isLoading,
    isSleeping: isSleeping,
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

  group('canSleepTab eligibility', () {
    test('a background standard web tab may sleep', () {
      expect(canSleepTab(_tab('a'), isActive: false), isTrue);
      expect(
        canSleepTab(_tab('a', url: 'http://example.com/x'), isActive: false),
        isTrue,
      );
    });

    test('active, pinned, private, onion, loading, asleep may not', () {
      expect(canSleepTab(_tab('a'), isActive: true), isFalse);
      expect(canSleepTab(_tab('a', isPinned: true), isActive: false), isFalse);
      expect(
        canSleepTab(_tab('a', kind: TabKind.privateTab), isActive: false),
        isFalse,
      );
      expect(
        canSleepTab(
          _tab('a', kind: TabKind.onion, url: 'https://example.onion/'),
          isActive: false,
        ),
        isFalse,
      );
      expect(canSleepTab(_tab('a', isLoading: true), isActive: false), isFalse);
      expect(
        canSleepTab(_tab('a', isSleeping: true), isActive: false),
        isFalse,
      );
    });

    test('new-tab, internal, blank and onion addresses may not', () {
      for (final url in [
        'oxide://newtab',
        'about:blank',
        'https://example.onion/',
        'file:///tmp/x.html',
        '',
      ]) {
        expect(
          canSleepTab(_tab('a', url: url), isActive: false),
          isFalse,
          reason: url,
        );
      }
    });
  });

  group('sleep timer mapping and due tabs', () {
    test('sleepAfterFor: off by default, then 30m/1h/6h/24h', () {
      expect(const SettingsState().sleepTabsAfter, SleepTabsAfter.never);
      expect(sleepAfterFor(SleepTabsAfter.never), isNull);
      expect(
        sleepAfterFor(SleepTabsAfter.after30Minutes),
        const Duration(minutes: 30),
      );
      expect(
        sleepAfterFor(SleepTabsAfter.after1Hour),
        const Duration(hours: 1),
      );
      expect(
        sleepAfterFor(SleepTabsAfter.after6Hours),
        const Duration(hours: 6),
      );
      expect(
        sleepAfterFor(SleepTabsAfter.after24Hours),
        const Duration(hours: 24),
      );
    });

    test('only unused-enough, stamped, background tabs are due', () {
      final now = DateTime(2026, 12, 25, 12);
      final tabs = [
        _tab('due', lastActiveAt: now.subtract(const Duration(minutes: 31))),
        _tab('fresh', lastActiveAt: now.subtract(const Duration(minutes: 29))),
        _tab('active', lastActiveAt: now.subtract(const Duration(days: 2))),
        _tab('split', lastActiveAt: now.subtract(const Duration(days: 2))),
        _tab(
          'pinned',
          isPinned: true,
          lastActiveAt: now.subtract(const Duration(days: 2)),
        ),
        _tab('unstamped'),
        _tab(
          'private',
          kind: TabKind.privateTab,
          lastActiveAt: now.subtract(const Duration(days: 2)),
        ),
      ];
      final due = sleepDueTabs(
        tabs,
        activeId: 'active',
        now: now,
        after: const Duration(minutes: 30),
        alsoVisibleIds: {'split'},
      );
      expect(due.map((t) => t.id), ['due']);
    });
  });

  group('settings persistence', () {
    test('sleepTabsAfter round-trips; unknown value falls back to off', () {
      const base = SettingsState();
      final on = settingsStateFromJson({'sleepTabsAfter': 'after6Hours'}, base);
      expect(on.sleepTabsAfter, SleepTabsAfter.after6Hours);
      expect(on.toJson()['sleepTabsAfter'], 'after6Hours');
      final bad = settingsStateFromJson({'sleepTabsAfter': 'whenever'}, base);
      expect(bad.sleepTabsAfter, SleepTabsAfter.never);
      final missing = settingsStateFromJson({}, base);
      expect(missing.sleepTabsAfter, SleepTabsAfter.never);
    });
  });

  group('BrowserNotifier sleep/wake', () {
    test('Sleep now / Wake, with refusals', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final bg = n.createTab(url: 'https://example.com/', activate: false);
      final front = n.state.activeStandardTabId!;

      expect(n.sleepTab(bg), isTrue);
      expect(n.state.tabs.singleWhere((t) => t.id == bg).isSleeping, isTrue);
      expect(n.sleepTab(bg), isFalse, reason: 'already asleep');
      expect(n.wakeTab(bg), isTrue);
      expect(n.state.tabs.singleWhere((t) => t.id == bg).isSleeping, isFalse);
      expect(n.wakeTab(bg), isFalse, reason: 'not asleep');

      // The tab in front and unknown tabs refuse.
      final frontWeb = n.createTab(url: 'https://front.example/');
      expect(n.sleepTab(frontWeb), isFalse);
      expect(n.sleepTab('nope'), isFalse);
      expect(n.wakeTab('nope'), isFalse);
      expect(front, isNot(frontWeb));

      // Private and onion refuse.
      final priv = n.createTab(
        kind: TabKind.privateTab,
        url: 'https://p.example/',
      );
      final onion = n.createTab(kind: TabKind.onion, url: 'https://o.onion/');
      n.selectTab(bg);
      expect(n.sleepTab(priv), isFalse);
      expect(n.sleepTab(onion), isFalse);
    });

    test('timer is off by default; on, it sleeps only due tabs', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final now = DateTime.now();
      n.restoreTab(
        _tab('old', lastActiveAt: now.subtract(const Duration(hours: 2))),
        1,
      );
      n.restoreTab(
        _tab('fresh', lastActiveAt: now.subtract(const Duration(minutes: 5))),
        2,
      );
      // Default off: nothing sleeps however old.
      expect(n.sleepTabsAfter, SleepTabsAfter.never);
      expect(n.sleepDueTabsNow(now: now), 0);
      expect(n.state.tabs.every((t) => !t.isSleeping), isTrue);

      n.sleepTabsAfter = SleepTabsAfter.after1Hour;
      expect(n.sleepDueTabsNow(now: now), 1);
      expect(n.state.tabs.singleWhere((t) => t.id == 'old').isSleeping, isTrue);
      expect(
        n.state.tabs.singleWhere((t) => t.id == 'fresh').isSleeping,
        isFalse,
      );
      // Second pass is a no-op.
      expect(n.sleepDueTabsNow(now: now), 0);
    });

    test('split secondary is never slept by the timer or Sleep now', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final now = DateTime.now();
      n.restoreTab(
        _tab('pane', lastActiveAt: now.subtract(const Duration(days: 1))),
        1,
      );
      n.alsoVisibleTabIds = {'pane'};
      n.sleepTabsAfter = SleepTabsAfter.after30Minutes;
      expect(n.sleepDueTabsNow(now: now), 0);
      expect(n.sleepTab('pane'), isFalse);
    });

    test('opening a sleeping tab wakes it; pinning wakes it too', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final bg = n.createTab(url: 'https://example.com/', activate: false);
      expect(n.sleepTab(bg), isTrue);
      n.selectTab(bg);
      expect(n.state.tabs.singleWhere((t) => t.id == bg).isSleeping, isFalse);
      expect(n.state.activeStandardTabId, bg);

      final bg2 = n.createTab(url: 'https://two.example/', activate: false);
      expect(n.sleepTab(bg2), isTrue);
      expect(n.togglePin(bg2), isTrue);
      final pinned = n.state.tabs.singleWhere((t) => t.id == bg2);
      expect(pinned.isPinned, isTrue);
      expect(pinned.isSleeping, isFalse);
    });

    test('closing the front tab wakes the sleeping neighbour', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final front = n.createTab(url: 'https://front.example/');
      final bg = n.createTab(url: 'https://bg.example/', activate: false);
      expect(n.sleepTab(bg), isTrue);
      n.closeTab(front, remember: false);
      // Neighbour selection lands on a remaining standard tab; if it is
      // the sleeping one it must be awake. Close until bg is in front.
      while (n.state.activeStandardTabId != bg &&
          n.state.activeStandardTabId != null) {
        n.closeTab(n.state.activeStandardTabId!, remember: false);
      }
      expect(n.state.activeStandardTabId, bg);
      expect(n.state.tabs.singleWhere((t) => t.id == bg).isSleeping, isFalse);
    });
  });

  group('session persist/restore', () {
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 150));

    test('sleeping flag is written to the saved session', () async {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      await settle();
      final bg = n.createTab(url: 'https://sleepy.example/', activate: false);
      expect(n.sleepTab(bg), isTrue);
      await settle();
      final saved = await DataStore.sessionTabs();
      final entry = saved.tabs.singleWhere(
        (t) => t['url'] == 'https://sleepy.example/',
      );
      expect(entry['sleeping'], isTrue);
    });

    test(
      'restored tabs start asleep; the front tab wakes; pinned wins',
      () async {
        await DataStore.saveSessionTabs([
          {
            'url': 'https://front.example/',
            'title': 'Front',
            'active': true,
            'sleeping': true,
          },
          {
            'url': 'https://sleepy.example/',
            'title': 'Sleepy',
            'sleeping': true,
          },
          {
            'url': 'https://pinned.example/',
            'title': 'Pinned',
            'pinned': true,
            'sleeping': true,
          },
          {'url': 'oxide://newtab', 'title': 'New Tab', 'sleeping': true},
          {'url': 'https://bad.example/', 'title': 'Bad', 'sleeping': 'yes'},
        ], burnOnExit: false);

        final n = BrowserNotifier();
        addTearDown(n.dispose);
        await settle();

        final byUrl = {for (final t in n.state.standardTabs) t.url: t};
        expect(byUrl['https://sleepy.example/']!.isSleeping, isTrue);
        expect(
          byUrl['https://front.example/']!.isSleeping,
          isFalse,
          reason: 'the tab shown at startup loads, so it is awake',
        );
        expect(
          n.state.activeStandardTabId,
          byUrl['https://front.example/']!.id,
        );
        expect(byUrl['https://pinned.example/']!.isSleeping, isFalse);
        expect(byUrl['https://bad.example/']!.isSleeping, isFalse);
        expect(
          n.state.standardTabs
              .where((t) => t.url == 'oxide://newtab')
              .every((t) => !t.isSleeping),
          isTrue,
        );
      },
    );
  });

  group('strings in every language', () {
    test('sleeping-tab strings resolve in all 15 non-English languages', () {
      const keys = [
        'Sleep Unused Tabs',
        'Off (Default) — unused tabs stay loaded',
        'After 30 Minutes — reloads when opened',
        'After 1 Hour — reloads when opened',
        'After 6 Hours — reloads when opened',
        'After 24 Hours — reloads when opened',
        'Sleeping — tap to reload',
        'Sleeping',
        'Sleep now',
        'Wake tab',
        'Tab sleeping. It will reload when opened.',
        'Tab awake. It will reload when opened.',
      ];
      addTearDown(() => AppStrings.current = AppLanguage.english);
      for (final lang in AppLanguage.values) {
        if (lang == AppLanguage.english) continue;
        AppStrings.current = lang;
        for (final key in keys) {
          expect(key.tr, isNot(key), reason: '${lang.name}: $key');
          expect(key.tr.trim(), isNotEmpty, reason: '${lang.name}: $key');
        }
      }
    });
  });

  group('tab grid UI', () {
    Future<BrowserNotifier> pumpGrid(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      final notifier = BrowserNotifier();
      notifier.restoreTab(
        _tab(
          'sleepy',
          title: 'Wikipedia — Sleeping Tab',
          url: 'https://en.wikipedia.org/wiki/Sleep',
          isSleeping: true,
          lastActiveAt: DateTime.now().subtract(const Duration(hours: 3)),
        ).copyWith(
          thumbColorA: const Color(0xFF3B4A6B),
          thumbColorB: const Color(0xFF1C2438),
        ),
        1,
      );
      notifier.restoreTab(
        _tab(
          'awake',
          title: 'Example Domain',
          url: 'https://example.com/',
          lastActiveAt: DateTime.now(),
        ).copyWith(
          thumbColorA: const Color(0xFF6B4A2F),
          thumbColorB: const Color(0xFF38281C),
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

    testWidgets('sleeping badge shows; tapping the card wakes the tab', (
      tester,
    ) async {
      final notifier = await pumpGrid(tester);
      expect(find.byKey(const ValueKey('sleeping-badge')), findsOneWidget);
      expect(find.text('Sleeping — tap to reload'), findsOneWidget);

      await tester.tap(find.text('Wikipedia — Sleeping Tab'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        notifier.state.tabs.singleWhere((t) => t.id == 'sleepy').isSleeping,
        isFalse,
      );
      expect(notifier.state.activeStandardTabId, 'sleepy');
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('golden: tab grid sleeping badge', (tester) async {
      await pumpGrid(tester);
      await expectLater(
        find.byType(TabGridScreen),
        matchesGoldenFile('goldens/sleeping_tabs_grid.png'),
      );
    });
  });

  group('settings UI', () {
    testWidgets('Sleep Unused Tabs row, picker writes the setting', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: TabsNavSettings())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sleep Unused Tabs'), findsOneWidget);
      expect(
        find.text('Off (Default) — unused tabs stay loaded'),
        findsOneWidget,
      );

      await tester.tap(find.text('Sleep Unused Tabs'));
      await tester.pumpAndSettle();
      expect(
        find.text('After 30 Minutes — reloads when opened'),
        findsOneWidget,
      );
      expect(find.text('After 24 Hours — reloads when opened'), findsOneWidget);

      await tester.tap(find.text('After 1 Hour — reloads when opened'));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(TabsNavSettings)),
      );
      expect(
        container.read(settingsProvider).sleepTabsAfter,
        SleepTabsAfter.after1Hour,
      );
      expect(find.text('After 1 Hour — reloads when opened'), findsOneWidget);
    });

    testWidgets('golden: Tabs & Navigation with sleep row', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: TabsNavSettings())),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(TabsNavSettings),
        matchesGoldenFile('goldens/sleeping_tabs_settings.png'),
      );
    });
  });
}
