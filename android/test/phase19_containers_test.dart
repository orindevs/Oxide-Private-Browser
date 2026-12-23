import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/platform_service.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/widgets/floating_nav_dock.dart';

const _platform = MethodChannel('org.oxide.browser/platform');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('container names (19.1)', () {
    test('five empty slots by default', () {
      const s = SettingsState();
      expect(s.containerNames, equals(['', '', '', '', '']));
    });

    test('names are trimmed and cut to the maximum length', () {
      expect(cleanContainerName('  Work  '), 'Work');
      expect(cleanContainerName('a' * 30), 'a' * kContainerNameMax);
      expect(cleanContainerName('   '), '');
    });

    test('a saved list round-trips through JSON', () {
      const base = SettingsState();
      final s = base.copyWith(containerNames: ['Work', '', 'Bank', '', 'Shop']);
      final back = settingsStateFromJson(s.toJson(), base);
      expect(back.containerNames, equals(['Work', '', 'Bank', '', 'Shop']));
    });

    test('loading pads short lists, keeps five, and cleans each name', () {
      const base = SettingsState();
      final short = settingsStateFromJson({'containerNames': ['  Work  ']}, base);
      expect(short.containerNames, equals(['Work', '', '', '', '']));

      final long = settingsStateFromJson({
        'containerNames': ['A', 'B', 'C', 'D', 'E', 'F'],
      }, base);
      expect(long.containerNames, equals(['A', 'B', 'C', 'D', 'E']));

      final bad = settingsStateFromJson({'containerNames': 'nope'}, base);
      expect(bad.containerNames, equals(base.containerNames));
    });

    test('setContainerName changes one slot, ignores bad slots, and clears on empty', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final notifier = c.read(settingsProvider.notifier);

      notifier.setContainerName(1, '  Bank  ');
      expect(c.read(settingsProvider).containerNames, equals(['', 'Bank', '', '', '']));

      notifier.setContainerName(9, 'Nope');
      notifier.setContainerName(-1, 'Nope');
      expect(c.read(settingsProvider).containerNames, equals(['', 'Bank', '', '', '']));

      notifier.setContainerName(1, '');
      expect(c.read(settingsProvider).containerNames, equals(['', '', '', '', '']));
    });
  });

  group('tab container slot (19.2)', () {
    test('a standard tab can hold a slot; private and onion tabs cannot', () {
      expect(TabModel.newTab(id: 'a', kind: TabKind.standard, containerSlot: 2).containerSlot, 2);
      expect(TabModel.newTab(id: 'b', kind: TabKind.privateTab, containerSlot: 2).containerSlot, isNull);
      expect(TabModel.newTab(id: 'c', kind: TabKind.onion, containerSlot: 2).containerSlot, isNull);
    });

    test('copyWith can clear the slot', () {
      final t = TabModel.newTab(id: 'a', kind: TabKind.standard, containerSlot: 3);
      expect(t.copyWith(clearContainer: true).containerSlot, isNull);
      expect(t.copyWith().containerSlot, 3);
    });
  });

  group('browser provider containers (19.2)', () {
    test('createTab puts a standard tab in the container, never a private or onion tab', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);

      final std = n.createTab(kind: TabKind.standard, containerSlot: 1);
      final priv = n.createTab(kind: TabKind.privateTab, containerSlot: 1);
      final onion = n.createTab(kind: TabKind.onion, containerSlot: 0);

      TabModel tabOf(String id) => n.state.tabs.firstWhere((t) => t.id == id);
      expect(tabOf(std).containerSlot, 1);
      expect(tabOf(priv).containerSlot, isNull);
      expect(tabOf(onion).containerSlot, isNull);
    });

    test('a tab keeps its container when it navigates', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final id = n.createTab(kind: TabKind.standard, containerSlot: 4);
      n.navigateTab(id, 'https://example.com/login');
      final tab = n.state.tabs.firstWhere((t) => t.id == id);
      expect(tab.url, startsWith('https://example.com'));
      expect(tab.containerSlot, 4);
    });

    test('going home keeps a tab in its container', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final id = n.createTab(kind: TabKind.standard, containerSlot: 3);
      n.navigateTab(id, 'https://example.com/');
      n.goHomeActive();
      final tab = n.state.tabs.firstWhere((t) => t.id == id);
      expect(tab.url, 'oxide://newtab');
      expect(tab.containerSlot, 3);
    });

    test('closeContainerTabs closes only that container', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      final a = n.createTab(kind: TabKind.standard, containerSlot: 0);
      final b = n.createTab(kind: TabKind.standard, containerSlot: 1);
      final c = n.createTab(kind: TabKind.standard, containerSlot: 1);
      final plain = n.createTab(kind: TabKind.standard);

      n.closeContainerTabs(1);

      final ids = n.state.tabs.map((t) => t.id).toSet();
      expect(ids.contains(b), isFalse);
      expect(ids.contains(c), isFalse);
      expect(ids.contains(a), isTrue);
      expect(ids.contains(plain), isTrue);
    });
  });

  group('platform call (19.3)', () {
    test('clearContainer sends the slot and reads the result', () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platform, (call) async {
        calls.add(call);
        return {'ok': true, 'errors': <String>[]};
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platform, null));

      final res = await PlatformService.instance.clearContainer(2);
      expect(res['ok'], isTrue);
      expect(calls.single.method, 'clearContainer');
      expect((calls.single.arguments as Map)['slot'], 2);
    });
  });

  group('native wiring (19.4)', () {
    final dir = 'android/app/src/main/kotlin/org/oxide/browser';

    test('the context id is fixed per slot and cleared with the session-context call (one-argument overload)', () {
      final src = File('$dir/GeckoEngine.kt').readAsStringSync();
      expect(src, contains('"oxide-container-\$slot"'));
      expect(src, contains('clearDataForSessionContext(id)'));
      expect(src, contains('const val CONTAINER_SLOTS = 5'));
    });

    test('a Tor tab ignores the container id', () {
      final src = File('$dir/GeckoEngine.kt').readAsStringSync();
      final torAt = src.indexOf('internal val session = if (ownContextId != null)');
      final containerAt = src.indexOf('} else if (containerId != null)', torAt);
      expect(torAt, greaterThan(0));
      expect(containerAt, greaterThan(torAt), reason: 'container branch must come after the Tor branch');
    });

    test('the page bridge reads the slot and the native method exists', () {
      final bridge = File('$dir/GeckoPageBridge.kt').readAsStringSync();
      expect(bridge, contains('call.argument<Number>("containerSlot")'));
      // Profile isolation: the context id now folds in the profile too,
      // and Tor/private tabs still get no container/profile context.
      expect(bridge, contains('if (isTor || isPrivate) {'));
      expect(bridge, contains('GeckoEngine.profileContextId('));
      expect(bridge, contains('slot.takeIf { it >= 0 }'));
      final main = File('$dir/MainActivity.kt').readAsStringSync();
      expect(main, contains('"clearContainer" ->'));
      expect(main, contains('GeckoEngine.clearContainer(\n                    applicationContext,'));
    });
  });

  group('new-tab picker (19.5)', () {
    testWidgets('with no names, the + button makes a plain new tab', (tester) async {
      var plain = 0;
      var named = <int>[];
      await tester.pumpWidget(_dockHost(
        names: const ['', '', '', '', ''],
        onNewTab: () => plain++,
        onContainer: named.add,
      ));
      await tester.tap(_plusButton());
      await tester.pump();
      expect(plain, 1);
      expect(named, isEmpty);
    });

    testWidgets('with names, a tap still opens a plain new tab straight away (14 Dec 2026)', (tester) async {
      var plain = 0;
      final named = <int>[];
      await tester.pumpWidget(_dockHost(
        names: const ['Work', '', 'Bank', '', ''],
        onNewTab: () => plain++,
        onContainer: named.add,
      ));
      await tester.tap(_plusButton());
      await tester.pump();
      expect(plain, 1);
      expect(named, isEmpty);
      expect(find.text('Bank'), findsNothing);
    });

    testWidgets('with names, a long-press menu lists the containers and picks one', (tester) async {
      var plain = 0;
      final named = <int>[];
      await tester.pumpWidget(_dockHost(
        names: const ['Work', '', 'Bank', '', ''],
        onNewTab: () => plain++,
        onContainer: named.add,
      ));
      await tester.longPress(_plusButton());
      await tester.pumpAndSettle();
      expect(find.text('New tab in Work'), findsOneWidget);
      expect(find.text('New tab in Bank'), findsOneWidget);

      await tester.tap(find.text('New tab in Bank'));
      await tester.pumpAndSettle();
      expect(named, equals([2]));
      expect(plain, 0);
    });
  });
}

/// The dock's + button, found by its key.
Finder _plusButton() => find.byKey(const ValueKey('dock-new-tab')); // 17 Dec 2026: [ 1 ] also has a long-press now.

Widget _dockHost({
  required List<String> names,
  required VoidCallback onNewTab,
  required ValueChanged<int> onContainer,
}) {
  return ProviderScope(
    child: MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: FloatingNavDock(
            tabCount: 1,
            onSearch: () {},
            onNewTab: onNewTab,
            onNewPrivateTab: () {},
            onNewOnionTab: () {},
            onTabs: () {},
            onBurn: () {},
            onMore: () {},
            containerNames: names,
            onNewContainerTab: onContainer,
          ),
        ),
      ),
    ),
  );
}
