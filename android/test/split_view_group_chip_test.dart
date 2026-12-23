import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/tab_group.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/gecko_engine.dart';
import 'package:oxide_browser/state/split_view.dart';
import 'package:oxide_browser/widgets/group_chip.dart';
import 'package:oxide_browser/widgets/overflow_menu_sheet.dart';
import 'package:oxide_browser/widgets/split_view_panes.dart';

TabModel _tab(
  String id, {
  TabKind kind = TabKind.standard,
  String url = 'https://example.com/',
  String? groupId,
}) => TabModel(
  id: id,
  title: 'Tab $id',
  url: url,
  displayHost: 'example.com',
  kind: kind,
  groupId: groupId,
);

void main() {
  group('split view state', () {
    final tabs = [_tab('a'), _tab('b'), _tab('c')];
    const split = SplitViewState(primaryId: 'a', secondaryId: 'b', ratio: 0.4);

    test('reconcile keeps the pair while the primary is active', () {
      expect(reconcileSplit(split, tabs, 'a'), split);
    });

    test('picking the secondary swaps the panes and mirrors the ratio', () {
      final swapped = reconcileSplit(split, tabs, 'b')!;
      expect(swapped.primaryId, 'b');
      expect(swapped.secondaryId, 'a');
      expect(swapped.ratio, closeTo(0.6, 0.001));
    });

    test('leaving the pair, closing a pane, or a new-tab pane ends split', () {
      expect(reconcileSplit(split, tabs, 'c'), isNull);
      expect(reconcileSplit(split, [_tab('a')], 'a'), isNull);
      expect(
        reconcileSplit(split, [
          _tab('a'),
          _tab('b', url: 'oxide://newtab'),
        ], 'a'),
        isNull,
      );
      expect(reconcileSplit(split, tabs, null), isNull);
    });

    test('panes never mix kinds (no standard/private or Tor sharing)', () {
      expect(
        reconcileSplit(split, [
          _tab('a'),
          _tab('b', kind: TabKind.privateTab),
        ], 'a'),
        isNull,
      );
      final candidates = splitCandidates([
        _tab('a'),
        _tab('b'),
        _tab('p', kind: TabKind.privateTab),
        _tab('n', url: 'oxide://newtab'),
      ], _tab('a'));
      expect(candidates.map((t) => t.id), ['b']);
    });

    test('notifier opens, clamps the ratio, and closes', () {
      final notifier = SplitViewNotifier();
      notifier.open('a', 'a');
      expect(notifier.state.active, isFalse);
      notifier.open('a', 'b');
      expect(notifier.state.active, isTrue);
      notifier.setRatio(0.95);
      expect(notifier.state.ratio, kSplitMaxRatio);
      notifier.setRatio(0.01);
      expect(notifier.state.ratio, kSplitMinRatio);
      notifier.close();
      expect(notifier.state.active, isFalse);
      expect(notifier.state.ratio, kSplitMinRatio);
    });
  });

  group('group chip', () {
    const group = TabGroup(id: 'g1', name: 'Research', colorValue: 0xFF3B82F6);

    test('groupOfTab resolves standard tabs only', () {
      expect(groupOfTab(_tab('a', groupId: 'g1'), [group]), group);
      expect(groupOfTab(_tab('a'), [group]), isNull);
      expect(groupOfTab(_tab('a', groupId: 'gone'), [group]), isNull);
      expect(
        groupOfTab(_tab('a', kind: TabKind.privateTab, groupId: 'g1'), [group]),
        isNull,
      );
      expect(
        groupMemberCount('g1', [
          _tab('a', groupId: 'g1'),
          _tab('b', groupId: 'g1'),
          _tab('c'),
        ]),
        2,
      );
    });

    testWidgets('chip shows name and count and taps through', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GroupChip(
              group: group,
              memberCount: 3,
              onTap: () => tapped = true,
            ),
          ),
        ),
      );
      expect(find.text('Research'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('group-chip')));
      expect(tapped, isTrue);
    });
  });

  group('split panes widget', () {
    Widget panes({
      required double width,
      required VoidCallback onFocus,
      required VoidCallback onClose,
      required ValueChanged<double> onRatio,
    }) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: width,
          height: 600,
          child: SplitViewPanes(
            primaryTab: _tab('a'),
            secondaryTab: _tab('b'),
            primary: const ColoredBox(
              key: ValueKey('primary-pane'),
              color: Colors.red,
            ),
            secondary: const ColoredBox(
              key: ValueKey('secondary-pane'),
              color: Colors.blue,
            ),
            ratio: 0.5,
            onRatioChanged: onRatio,
            onFocusSecondary: onFocus,
            onCloseSplit: onClose,
          ),
        ),
      ),
    );

    testWidgets('wide screens go side by side, narrow ones stack', (
      tester,
    ) async {
      await tester.pumpWidget(
        panes(width: 900, onFocus: () {}, onClose: () {}, onRatio: (_) {}),
      );
      final widePrimary = tester.getTopLeft(
        find.byKey(const ValueKey('primary-pane')),
      );
      final wideSecondary = tester.getTopLeft(
        find.byKey(const ValueKey('secondary-pane')),
      );
      expect(wideSecondary.dx, greaterThan(widePrimary.dx));
      expect(wideSecondary.dy, widePrimary.dy);

      await tester.pumpWidget(
        panes(width: 400, onFocus: () {}, onClose: () {}, onRatio: (_) {}),
      );
      final narrowPrimary = tester.getTopLeft(
        find.byKey(const ValueKey('primary-pane')),
      );
      final narrowSecondary = tester.getTopLeft(
        find.byKey(const ValueKey('secondary-pane')),
      );
      expect(narrowSecondary.dy, greaterThan(narrowPrimary.dy));
    });

    testWidgets('secondary header focuses, close ends split, divider drags', (
      tester,
    ) async {
      var focused = false;
      var closed = false;
      double? ratio;
      await tester.pumpWidget(
        panes(
          width: 900,
          onFocus: () => focused = true,
          onClose: () => closed = true,
          onRatio: (r) => ratio = r,
        ),
      );
      await tester.tap(find.text('Tab b'));
      expect(focused, isTrue);
      await tester.tap(find.bySemanticsLabel('Close split view'));
      expect(closed, isTrue);
      await tester.drag(
        find.byKey(const ValueKey('split-divider')),
        const Offset(90, 0),
      );
      expect(ratio, isNotNull);
      expect(ratio!, greaterThan(0.5));
    });
  });

  group('overflow menu split row', () {
    Widget menu({required bool isSplit, VoidCallback? onSplit}) => MaterialApp(
      home: Scaffold(
        body: OverflowMenuSheet(
          onOpenSettings: () {},
          onNewTab: () {},
          onNewPrivateTab: () {},
          onOpenBookmarks: () {},
          onOpenHistory: () {},
          onOpenDownloads: () {},
          onFindInPage: () {},
          onToggleReader: () {},
          onSplitView: onSplit,
          isSplitView: isSplit,
          onToggleDesktop: () {},
          onOpenShields: () {},
          onForward: () {},
          onBookmark: () {},
          onSaveOffline: () {},
          onShareClean: () {},
        ),
      ),
    );

    testWidgets('row appears only when wired, and labels the close action', (
      tester,
    ) async {
      await tester.pumpWidget(menu(isSplit: false));
      expect(find.text('Split view'), findsNothing);
      var tapped = false;
      await tester.pumpWidget(
        menu(isSplit: false, onSplit: () => tapped = true),
      );
      expect(find.text('Split view'), findsOneWidget);
      // Menu rows stagger in and are IgnorePointer while still invisible
      // (t < 0.05), so a tap on the first frame misses the row entirely.
      // Let the entrance animation finish, as a real tap would land after
      // the row is on screen, then tap it.
      await tester.pumpAndSettle();
      await tester.tap(find.text('Split view'));
      expect(tapped, isTrue);
      await tester.pumpWidget(menu(isSplit: true, onSplit: () {}));
      expect(find.text('Close split view'), findsOneWidget);
    });
  });

  group('native pane channel', () {
    test('activate carries the pane; clearSecondary is its own call', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final calls = <MethodCall>[];
      const channel = MethodChannel('org.oxide.browser/gecko');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return 'shown';
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      await GeckoPageChannel.activate('tab-b', pane: 'secondary');
      await GeckoPageChannel.activate('tab-a');
      await GeckoPageChannel.clearSecondary();
      expect(calls.map((c) => c.method), [
        'activate',
        'activate',
        'clearSecondary',
      ]);
      expect((calls[0].arguments as Map)['pane'], 'secondary');
      expect((calls[1].arguments as Map)['pane'], 'primary');
    });

    test('Kotlin hosts a second surface and keeps both panes shown', () {
      final bridge = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
      ).readAsStringSync();
      final tabs = File(
        'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
      ).readAsStringSync();
      final engine = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      ).readAsStringSync();
      expect(bridge, contains('secondarySurface'));
      expect(bridge, contains('"clearSecondary"'));
      expect(bridge, contains('activateSecondary'));
      expect(tabs, contains('fun isShown'));
      expect(tabs, contains('!isShown(it.id)'));
      // A session moving between panes detaches from the other surface first.
      expect(engine, contains('other.show(null)'));
      expect(engine, contains('setFocused(focused)'));
    });

    test('compact list rows drag to group; simplified keeps the sheet', () {
      final grid = File('lib/screens/tab_grid_screen.dart').readAsStringSync();
      expect(grid, contains('_draggableListRow'));
      expect(grid, contains("'Add to Group' : 'Drop to Group'"));
      expect(grid, contains('simple && !_selecting'));
    });
  });
}
