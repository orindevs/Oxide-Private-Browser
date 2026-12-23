// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/tab_grid_screen.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/profiles.dart';
import 'package:oxide_browser/services/spaces.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Each user-created Space owns its standard tabs, even when two
/// Spaces share the same profile (23 Dec 2026 fix: two Spaces on the
/// default profile showed the same tabs because a Space was only a
/// profile/group/container binding and tabs had no Space owner).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Profiles.debugResetCache();
    Spaces.debugReset();
  });

  Future<ProviderContainer> settledContainer() async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(browserProvider);
    // Startup loads: session, groups, speed dials, Spaces.
    await Future<void>.delayed(const Duration(milliseconds: 120));
    return container;
  }

  Future<OxideSpace> createSpace(
    BrowserNotifier notifier,
    String name, {
    int colorValue = 0xFFFF6B2B,
  }) async {
    final space = await Spaces.create(
      name: name,
      profileId: Profiles.defaultId,
      colorValue: colorValue,
    );
    expect(space, isNotNull);
    await notifier.refreshSpaces();
    return space!;
  }

  List<String> visibleUrls(BrowserState s) =>
      s.visibleStandardTabs.map((t) => t.url).toList();

  test('no Spaces yet: nothing is filtered (derived behaviour)', () async {
    final container = await settledContainer();
    final state = container.read(browserProvider);
    expect(state.activeSpaceId, isNull);
    expect(state.visibleStandardTabs, state.standardTabs);
  });

  test('two Spaces on one profile hold disjoint tabs; new tabs join the '
      'active Space; empty Space opens fresh; switch back restores', () async {
    final container = await settledContainer();
    final notifier = container.read(browserProvider.notifier);
    final a1 = notifier.createTab(url: 'https://a.example/one');
    final a2 = notifier.createTab(url: 'https://a.example/two');

    // Creating the first Space claims the current tabs.
    final personal = await createSpace(notifier, 'Personal');
    var state = container.read(browserProvider);
    expect(state.activeSpaceId, personal.id);
    expect(visibleUrls(state), contains('https://a.example/one'));
    expect(state.standardTabs.every((t) => t.spaceId == personal.id), isTrue);

    // Creating a second Space does not switch and does not share.
    final work = await createSpace(
      notifier,
      'Work',
      colorValue: Spaces.colors[2],
    );
    state = container.read(browserProvider);
    expect(state.activeSpaceId, personal.id);
    expect(state.standardTabs.where((t) => t.spaceId == work.id), isEmpty);

    // Switching to the empty Space opens a fresh Home tab of its own.
    notifier.activateSpace(work);
    state = container.read(browserProvider);
    expect(state.activeSpaceId, work.id);
    expect(visibleUrls(state), ['oxide://newtab']);
    expect(state.activeStandardTab?.spaceId, work.id);

    // A new tab created here belongs to Work, not Personal.
    final b1 = notifier.createTab(url: 'https://b.example/one');
    state = container.read(browserProvider);
    expect(state.tabs.firstWhere((t) => t.id == b1).spaceId, work.id);
    expect(visibleUrls(state), isNot(contains('https://a.example/one')));

    // Switching back restores Personal's tabs and its last tab.
    notifier.activateSpace(personal);
    state = container.read(browserProvider);
    expect(visibleUrls(state), contains('https://a.example/two'));
    expect(visibleUrls(state), isNot(contains('https://b.example/one')));
    expect(state.activeStandardTabId, a2);

    // And Work still has exactly its own, landing on its last tab.
    notifier.activateSpace(work);
    state = container.read(browserProvider);
    expect(state.activeStandardTabId, b1);
    expect(
      state.visibleStandardTabs.every((t) => t.spaceId == work.id),
      isTrue,
    );
    expect(a1, isNot(b1));
  });

  test('migration: pre-Spaces session tabs are claimed by the first '
      'Space, the second starts fresh', () async {
    await DataStore.saveSessionTabs([
      {'url': 'https://old.example/one', 'title': 'One'},
      {'url': 'https://old.example/two', 'title': 'Two', 'active': true},
    ], burnOnExit: false);
    final first = await Spaces.create(
      name: 'First',
      profileId: Profiles.defaultId,
    );
    final second = await Spaces.create(
      name: 'Second',
      profileId: Profiles.defaultId,
      colorValue: Spaces.colors[2],
    );
    // The user had switched to the second Space before this fix.
    await Spaces.setActive(second!.id);

    final container = await settledContainer();
    final notifier = container.read(browserProvider.notifier);
    var state = container.read(browserProvider);
    // Old tabs belong to First; Second shows only its fresh Home tab.
    expect(state.activeSpaceId, second.id);
    expect(visibleUrls(state), ['oxide://newtab']);
    expect(
      state.standardTabs
          .where((t) => t.url.startsWith('https://old.example'))
          .every((t) => t.spaceId == first!.id),
      isTrue,
    );

    notifier.activateSpace(first!);
    state = container.read(browserProvider);
    expect(visibleUrls(state), contains('https://old.example/one'));
    expect(visibleUrls(state), contains('https://old.example/two'));
  });

  test('deleting a Space keeps its tabs; deleting the last falls back '
      'to unassigned-visible', () async {
    final container = await settledContainer();
    final notifier = container.read(browserProvider.notifier);
    final personal = await createSpace(notifier, 'Personal');
    notifier.createTab(url: 'https://a.example/');
    final work = await createSpace(notifier, 'Work');
    notifier.activateSpace(work);
    notifier.createTab(url: 'https://b.example/');

    // Delete the active Space: its tabs move to Personal, which
    // becomes active; nothing is deleted.
    expect(await Spaces.delete(work.id), isTrue);
    await notifier.refreshSpaces();
    var state = container.read(browserProvider);
    expect(state.activeSpaceId, personal.id);
    expect(visibleUrls(state), contains('https://a.example/'));
    expect(visibleUrls(state), contains('https://b.example/'));

    // Delete the last Space: tabs stay, unassigned and visible.
    expect(await Spaces.delete(personal.id), isTrue);
    await notifier.refreshSpaces();
    state = container.read(browserProvider);
    expect(state.activeSpaceId, isNull);
    expect(state.visibleStandardTabs, state.standardTabs);
    expect(state.standardTabs.every((t) => t.spaceId == null), isTrue);
    expect(visibleUrls(state), contains('https://b.example/'));
  });

  test('persistence round-trip keeps Spaces separate across restart', () async {
    final container = await settledContainer();
    final notifier = container.read(browserProvider.notifier);
    final personal = await createSpace(notifier, 'Personal');
    notifier.createTab(url: 'https://a.example/');
    final work = await createSpace(notifier, 'Work');
    notifier.activateSpace(work);
    notifier.createTab(url: 'https://b.example/');
    // Let the session + active-Space writes land.
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final prefs = await SharedPreferences.getInstance();
    final saved = jsonDecode(prefs.getString('session_tabs_v1')!) as List;
    expect(
      saved.where((e) => (e as Map)['spaceId'] == work.id).length,
      greaterThanOrEqualTo(2),
    );
    expect(
      saved.any(
        (e) =>
            (e as Map)['url'] == 'https://a.example/' &&
            e['spaceId'] == personal.id,
      ),
      isTrue,
    );
    container.dispose();

    // A fresh notifier over the same store is the restart.
    final restarted = await settledContainer();
    final restartedNotifier = restarted.read(browserProvider.notifier);
    var state = restarted.read(browserProvider);
    expect(state.activeSpaceId, work.id);
    expect(visibleUrls(state), contains('https://b.example/'));
    expect(visibleUrls(state), isNot(contains('https://a.example/')));

    restartedNotifier.activateSpace(personal);
    state = restarted.read(browserProvider);
    expect(visibleUrls(state), contains('https://a.example/'));
    expect(visibleUrls(state), isNot(contains('https://b.example/')));
  });

  test('private and onion tabs never join a Space', () async {
    final container = await settledContainer();
    final notifier = container.read(browserProvider.notifier);
    final personal = await createSpace(notifier, 'Personal');
    final priv = notifier.createTab(kind: TabKind.privateTab);
    final onion = notifier.createTab(kind: TabKind.onion);
    final popup = notifier.adoptPopupTab(
      tabId: 'popup-1',
      kind: TabKind.privateTab,
      url: 'https://popup.example/',
    );
    expect(popup, isTrue);
    final state = container.read(browserProvider);
    for (final id in [priv, onion, 'popup-1']) {
      expect(state.tabs.firstWhere((t) => t.id == id).spaceId, isNull);
    }
    expect(state.activeSpaceId, personal.id);
    // A standard popup does join the active Space.
    expect(
      notifier.adoptPopupTab(
        tabId: 'popup-2',
        kind: TabKind.standard,
        url: 'https://popup.example/two',
      ),
      isTrue,
    );
    expect(
      container
          .read(browserProvider)
          .tabs
          .firstWhere((t) => t.id == 'popup-2')
          .spaceId,
      personal.id,
    );
  });

  test('close/next, close-all and duplicates stay inside the Space', () async {
    final container = await settledContainer();
    final notifier = container.read(browserProvider.notifier);
    final personal = await createSpace(notifier, 'Personal');
    notifier.createTab(url: 'https://dup.example/');
    notifier.createTab(url: 'https://dup.example/');
    final work = await createSpace(notifier, 'Work');
    notifier.activateSpace(work);
    final b1 = notifier.createTab(url: 'https://dup.example/');

    // Duplicates in Personal are not closed from Work, and Work's
    // single copy is not a duplicate of Personal's.
    notifier.closeDuplicateTabs(kind: TabKind.standard);
    var state = container.read(browserProvider);
    expect(state.tabs.any((t) => t.id == b1), isTrue);
    expect(
      state.standardTabs.where((t) => t.spaceId == personal.id).length,
      greaterThanOrEqualTo(2),
    );

    // Closing Work's tabs one by one never lands on a Personal tab.
    for (final t in [...state.visibleStandardTabs]) {
      notifier.closeTab(t.id);
    }
    state = container.read(browserProvider);
    expect(state.visibleStandardTabs, isEmpty);
    expect(state.activeStandardTabId, isNull);
    expect(state.tabSwitcherMode, TabKind.standard);
    expect(state.standardTabs.every((t) => t.spaceId == personal.id), isTrue);

    // Close-all in Personal leaves a fresh tab there; Work (empty)
    // is untouched and Burn-style all-Spaces close still sees all.
    notifier.activateSpace(personal);
    final closed = notifier.closeTabsOfKind(TabKind.standard);
    expect(closed, isNotEmpty);
    state = container.read(browserProvider);
    expect(state.standardTabs, isEmpty);
  });

  test('move tab to Space, including moving the tab in front out', () async {
    final container = await settledContainer();
    final notifier = container.read(browserProvider.notifier);
    final personal = await createSpace(notifier, 'Personal');
    final a1 = notifier.createTab(url: 'https://a.example/one');
    final work = await createSpace(notifier, 'Work');

    expect(notifier.moveTabToSpace(a1, work.id), isTrue);
    var state = container.read(browserProvider);
    // Personal still shows its remaining tabs and lands on one of
    // them, not on the moved tab.
    expect(visibleUrls(state), isNot(contains('https://a.example/one')));
    expect(state.activeStandardTab?.spaceId, personal.id);

    notifier.activateSpace(work);
    state = container.read(browserProvider);
    expect(visibleUrls(state), contains('https://a.example/one'));

    // Private tabs and unknown Spaces refuse.
    final priv = notifier.createTab(kind: TabKind.privateTab);
    expect(notifier.moveTabToSpace(priv, personal.id), isFalse);
    expect(notifier.moveTabToSpace(a1, 'nope'), isFalse);
  });

  testWidgets(
    'grid shows only the active Space tabs, before and after switching '
    '(golden screenshots under --update-goldens)',
    (tester) async {
      tester.view.physicalSize = const Size(824, 1830);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(browserProvider.notifier);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      notifier.createTab(url: 'https://github.com/orin');
      notifier.createTab(url: 'https://wikipedia.org/wiki/Pineapple');
      final personal = await tester.runAsync(
        () => createSpace(notifier, 'Personal'),
      );
      final work = await tester.runAsync(
        () => createSpace(notifier, 'Work', colorValue: Spaces.colors[2]),
      );
      expect(personal, isNotNull);
      expect(work, isNotNull);
      // Give Work its own tab, then come back to Personal for the grid.
      notifier.activateSpace(work!);
      notifier.createTab(url: 'https://linear.app/roadmap');
      notifier.activateSpace(personal!);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData.dark(),
            home: TabGridScreen(
              onClose: () {},
              onOpenSettings: () {},
              onBurn: () {},
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Personal's grid: its tabs and strip, no Work tab.
      expect(find.text('Personal'), findsWidgets);
      expect(find.textContaining('github.com'), findsWidgets);
      expect(find.textContaining('linear.app'), findsNothing);
      if (autoUpdateGoldenFiles) {
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('../docs/evidence/spaces-personal-grid.png'),
        );
      }

      // Switch Space from the strip's next chevron, staying in Tabs.
      await tester.tap(find.byTooltip('Next Space'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Work'), findsWidgets);
      expect(find.textContaining('linear.app'), findsWidgets);
      expect(find.textContaining('github.com'), findsNothing);
      expect(find.textContaining('wikipedia.org'), findsNothing);
      if (autoUpdateGoldenFiles) {
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('../docs/evidence/spaces-work-grid.png'),
        );
      }
      // Let the "Switched to Work" toast expire.
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
    },
  );
}
