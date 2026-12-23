import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/tab_group.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/state/browser_provider.dart';

/// Lets the notifier finish reading groups from the mocked preferences.
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

Future<BrowserNotifier> _notifier({
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final n = BrowserNotifier();
  await _settle();
  return n;
}

void main() {
  group('Tab group model (13.1)', () {
    test('names are trimmed, cleaned, shortened, and never empty', () {
      expect(sanitizeGroupName('  Work   stuff  '), 'Work stuff');
      expect(sanitizeGroupName('a\u0007b\nc'), 'a b c');
      expect(sanitizeGroupName('   '), 'Group');
      expect(sanitizeGroupName('x' * 60).length, kMaxGroupNameLength);
    });

    test('a group survives a JSON round trip with its saved addresses', () {
      final g = TabGroup(
        id: 'g1',
        name: 'Research',
        colorValue: kTabGroupColors[2],
        collapsed: true,
        saved: [
          SavedGroupTab(
            url: 'https://a.example/x',
            title: 'A',
            savedAt: DateTime.fromMillisecondsSinceEpoch(5),
          ),
        ],
      );
      final back = TabGroup.tryFromJson(jsonDecode(jsonEncode(g.toJson())))!;
      expect(back.id, 'g1');
      expect(back.name, 'Research');
      expect(back.colorValue, kTabGroupColors[2]);
      expect(back.collapsed, isTrue);
      expect(back.saved.single.url, 'https://a.example/x');
      expect(back.saved.single.savedAt.millisecondsSinceEpoch, 5);
    });

    test('damaged group data is dropped or repaired, never trusted', () {
      expect(TabGroup.tryFromJson({'name': 'no id'}), isNull);
      final g = TabGroup.tryFromJson({
        'id': 'g',
        'name': '',
        'color': 123456,
        'saved': [
          {'url': 'javascript:alert(1)', 'title': 'bad'},
          {'url': 'file:///etc/passwd', 'title': 'bad'},
          {'url': 'https://ok.example/', 'title': 'ok', 'at': 1},
          'not a map',
        ],
      })!;
      expect(g.name, 'Group');
      expect(g.colorValue, kTabGroupColors.first);
      expect(g.saved.map((s) => s.url), ['https://ok.example/']);
    });

    test('a collapsed group hides its members, nothing else', () {
      final tabs = [
        TabModel(
          id: 'a',
          title: 'a',
          url: 'https://a.example/',
          displayHost: 'a.example',
          groupId: 'g1',
        ),
        TabModel(
          id: 'b',
          title: 'b',
          url: 'https://b.example/',
          displayHost: 'b.example',
        ),
        TabModel(
          id: 'c',
          title: 'c',
          url: 'https://c.example/',
          displayHost: 'c.example',
          groupId: 'g2',
        ),
      ];
      const open = TabGroup(id: 'g1', name: 'One', colorValue: 0xFFFF6B2B);
      const shut = TabGroup(
        id: 'g2',
        name: 'Two',
        colorValue: 0xFF22C55E,
        collapsed: true,
      );
      expect(visibleTabs(tabs, [open, shut]).map((t) => t.id), ['a', 'b']);
    });
  });

  group('Tab group actions (13.1)', () {
    test('create, rename, recolour, and collapse a group', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final id = n.createGroup('  Trip  ', kTabGroupColors[1])!;
      expect(n.state.groups.single.name, 'Trip');
      n.updateGroup(id, name: 'Holiday', colorValue: kTabGroupColors[3]);
      expect(n.state.groups.single.name, 'Holiday');
      expect(n.state.groups.single.colorValue, kTabGroupColors[3]);
      n.toggleGroupCollapsed(id);
      expect(n.state.groups.single.collapsed, isTrue);
      n.toggleGroupCollapsed(id);
      expect(n.state.groups.single.collapsed, isFalse);
    });

    test('at most 10 groups', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      for (var i = 0; i < kMaxTabGroups; i++) {
        expect(n.createGroup('g$i', kTabGroupColors[0]), isNotNull);
      }
      expect(n.createGroup('one too many', kTabGroupColors[0]), isNull);
      expect(n.state.groups.length, kMaxTabGroups);
    });

    test(
      'standard tabs can join and leave a group; private and onion tabs cannot',
      () async {
        final n = await _notifier();
        addTearDown(n.dispose);
        final gid = n.createGroup('Work', kTabGroupColors[0])!;
        final std = n.createTab(url: 'https://work.example/');
        final priv = n.createTab(
          kind: TabKind.privateTab,
          url: 'https://secret.example/',
        );
        final onion = n.createTab(
          kind: TabKind.onion,
          url: 'http://abcdefghij.onion/',
        );

        expect(n.moveTabToGroup(std, gid), isTrue);
        expect(n.state.tabs.firstWhere((t) => t.id == std).groupId, gid);
        expect(n.moveTabToGroup(priv, gid), isFalse);
        expect(n.moveTabToGroup(onion, gid), isFalse);
        expect(n.state.tabs.firstWhere((t) => t.id == priv).groupId, isNull);
        expect(n.moveTabToGroup(std, 'no-such-group'), isFalse);

        expect(n.moveTabToGroup(std, null), isTrue);
        expect(n.state.tabs.firstWhere((t) => t.id == std).groupId, isNull);
      },
    );

    test('closing a grouped tab takes it out of the group', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final gid = n.createGroup('Temp', kTabGroupColors[0])!;
      final id = n.createTab(url: 'https://temp.example/');
      n.moveTabToGroup(id, gid);
      n.closeTab(id);
      expect(n.state.tabs.any((t) => t.id == id), isFalse);
      expect(n.state.groups.single.id, gid);
    });

    test(
      'deleting a group keeps its open tabs and drops its saved addresses',
      () async {
        final n = await _notifier();
        addTearDown(n.dispose);
        final gid = n.createGroup('Gone', kTabGroupColors[0])!;
        final id = n.createTab(url: 'https://keep.example/');
        n.moveTabToGroup(id, gid);
        n.deleteGroup(gid);
        expect(n.state.groups, isEmpty);
        expect(n.state.tabs.any((t) => t.id == id), isTrue);
        expect(n.state.tabs.firstWhere((t) => t.id == id).groupId, isNull);
      },
    );

    test('reopening a saved address makes a live tab in the group and removes it from the saved list', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final n = await _notifier(
        prefs: {
          'tab_groups_v1': jsonEncode([
            {
              'id': 'g9',
              'name': 'Reading',
              'color': kTabGroupColors[0],
              'collapsed': false,
              'saved': [
                {'url': 'https://one.example/', 'title': 'One', 'at': now},
                {'url': 'https://two.example/', 'title': 'Two', 'at': now},
              ],
            },
          ]),
        },
      );
      addTearDown(n.dispose);
      expect(n.state.groups.single.saved.length, 2);

      n.openSavedGroupTab('g9', 1);
      final live = n.state.tabs.where((t) => t.groupId == 'g9').toList();
      expect(live.single.url, 'https://two.example/');
      expect(n.state.groups.single.saved.map((s) => s.url), [
        'https://one.example/',
      ]);
    });
  });

  group('Saving and restoring groups (13.1)', () {
    test('groups and their open addresses come back after a restart', () async {
      SharedPreferences.setMockInitialValues({});
      final first = BrowserNotifier();
      final gid = first.createGroup('Keep me', kTabGroupColors[2])!;
      final id = first.createTab(url: 'https://keep.example/page');
      first.moveTabToGroup(id, gid);
      await _settle();
      first.dispose();

      final second = BrowserNotifier();
      addTearDown(second.dispose);
      await _settle();
      expect(second.state.groups.single.name, 'Keep me');
      // The open tab itself is restored into its group; it is not also kept
      // as a saved (closed) group address.
      expect(second.state.groups.single.saved, isEmpty);
      final restored = second.state.tabs.where(
        (t) => t.url == 'https://keep.example/page',
      );
      expect(restored.single.groupId, second.state.groups.single.id);
    });

    test(
      'with Burn Session on Exit on, nothing is kept and nothing is restored',
      () async {
        SharedPreferences.setMockInitialValues({
          'burn_on_exit': true,
          'tab_groups_v1': jsonEncode([
            {
              'id': 'old',
              'name': 'Old',
              'color': kTabGroupColors[0],
              'collapsed': false,
              'saved': [],
            },
          ]),
        });
        final n = BrowserNotifier();
        addTearDown(n.dispose);
        await _settle();
        expect(n.state.groups, isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('tab_groups_v1'), isNull);
      },
    );

    test('burn session wipes groups in memory and on disk', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final gid = n.createGroup('Burn me', kTabGroupColors[0])!;
      n.moveTabToGroup(n.createTab(url: 'https://burn.example/'), gid);
      await n.burnSession();
      expect(n.state.groups, isEmpty);
      await _settle();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('tab_groups_v1'), isNull);
    });

    test('forgetting saved addresses by time keeps the older ones', () async {
      final now = DateTime.now();
      final old = now.subtract(const Duration(days: 3)).millisecondsSinceEpoch;
      final recent = now
          .subtract(const Duration(minutes: 5))
          .millisecondsSinceEpoch;
      final n = await _notifier(
        prefs: {
          'tab_groups_v1': jsonEncode([
            {
              'id': 'g',
              'name': 'G',
              'color': kTabGroupColors[0],
              'collapsed': false,
              'saved': [
                {'url': 'https://old.example/', 'title': 'old', 'at': old},
                {'url': 'https://new.example/', 'title': 'new', 'at': recent},
              ],
            },
          ]),
        },
      );
      addTearDown(n.dispose);
      n.forgetSavedGroupTabs(since: now.subtract(const Duration(hours: 1)));
      expect(n.state.groups.single.saved.map((s) => s.url), [
        'https://old.example/',
      ]);
      await _settle();
      final stored = jsonDecode(
        (await SharedPreferences.getInstance()).getString('tab_groups_v1')!,
      ) as List;
      expect((stored.single['saved'] as List).map((s) => s['url']), [
        'https://old.example/',
      ]);
    });

    test(
      'forgetting everything keeps the group but empties its addresses',
      () async {
        final n = await _notifier(
          prefs: {
            'tab_groups_v1': jsonEncode([
              {
                'id': 'g',
                'name': 'G',
                'color': kTabGroupColors[0],
                'collapsed': false,
                'saved': [
                  {'url': 'https://x.example/', 'title': 'x', 'at': 1},
                ],
              },
            ]),
          },
        );
        addTearDown(n.dispose);
        n.forgetSavedGroupTabs();
        expect(n.state.groups.single.saved, isEmpty);
        expect(n.state.groups.single.name, 'G');
      },
    );
  });
}
