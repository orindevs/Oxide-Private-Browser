import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_group.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/page_context.dart';
import 'package:oxide_browser/services/profiles.dart';
import 'package:oxide_browser/services/spaces.dart';
import 'package:oxide_browser/widgets/peek_preview.dart';
import 'package:oxide_browser/widgets/spaces_switcher.dart';
import 'package:shared_preferences/shared_preferences.dart';

TabModel _tab(
  String id, {
  TabKind kind = TabKind.standard,
  String? groupId,
  int? containerSlot,
  String? spaceId,
}) => TabModel(
  id: id,
  title: id,
  url: 'https://example.com/$id',
  displayHost: 'example.com',
  kind: kind,
  groupId: groupId,
  containerSlot: containerSlot,
  spaceId: spaceId,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Profiles.debugResetCache();
    Spaces.debugReset();
  });

  group('spaces store', () {
    test('create persists bindings, delete removes only the binding', () async {
      final work = await Profiles.create('Work');
      final space = await Spaces.create(
        name: ' Job ',
        profileId: work!.id,
        groupId: 'g1',
        containerSlot: 2,
        colorValue: Spaces.colors[2],
      );
      expect(space, isNotNull);
      expect(space!.name, 'Job');
      expect(space.accent, AccentColorSetting.cobaltBlue);

      final listed = await Spaces.list();
      expect(listed.single.profileId, work.id);
      expect(listed.single.groupId, 'g1');
      expect(listed.single.containerSlot, 2);

      // Duplicate names, unknown profiles and bad slots are refused.
      expect(
        await Spaces.create(name: 'job', profileId: Profiles.defaultId),
        isNull,
      );
      expect(await Spaces.create(name: 'X', profileId: 'nope'), isNull);
      expect(
        await Spaces.create(
          name: 'Y',
          profileId: Profiles.defaultId,
          containerSlot: 99,
        ),
        isNull,
      );

      await Spaces.setActive(space.id);
      expect(await Spaces.activeId(), space.id);
      expect(await Spaces.delete(space.id), isTrue);
      expect(await Spaces.list(), isEmpty);
      expect(await Spaces.activeId(), isNull);
      // The profile itself is untouched by deleting its Space.
      expect((await Profiles.list()).length, 2);
    });

    test(
      'effective derives one Space per profile until one is created',
      () async {
        final work = await Profiles.create('Work');
        final profiles = await Profiles.list();
        final derived = Spaces.effective(const [], profiles);
        expect(derived.length, 2);
        expect(derived.every((s) => s.isDerived), isTrue);
        expect(derived.last.profileId, work!.id);
        // Derived Spaces cannot be deleted (they are not stored).
        expect(await Spaces.delete(derived.last.id), isFalse);

        final real = await Spaces.create(
          name: 'Only',
          profileId: Profiles.defaultId,
        );
        expect(Spaces.effective([real!], profiles).single.id, real.id);
      },
    );

    test('resolveActive prefers persisted, then profile, then first', () {
      const a = OxideSpace(
        id: 'a',
        name: 'A',
        profileId: 'default',
        colorValue: 0xFFFF6B2B,
        createdAt: 0,
      );
      const b = OxideSpace(
        id: 'b',
        name: 'B',
        profileId: 'p1',
        colorValue: 0xFF3B82F6,
        createdAt: 1,
      );
      expect(
        Spaces.resolveActive(
          [a, b],
          persistedId: 'b',
          activeProfileId: 'default',
        )?.id,
        'b',
      );
      expect(
        Spaces.resolveActive(
          [a, b],
          persistedId: 'gone',
          activeProfileId: 'p1',
        )?.id,
        'b',
      );
      expect(Spaces.resolveActive([a, b], activeProfileId: 'zzz')?.id, 'a');
      expect(Spaces.resolveActive([], activeProfileId: 'default'), isNull);
    });

    test('neighbour wraps for swipe switching', () {
      const spaces = [
        OxideSpace(
          id: 'a',
          name: 'A',
          profileId: 'default',
          colorValue: 0xFFFF6B2B,
          createdAt: 0,
        ),
        OxideSpace(
          id: 'b',
          name: 'B',
          profileId: 'default',
          colorValue: 0xFF3B82F6,
          createdAt: 1,
        ),
      ];
      expect(Spaces.neighbour(spaces, 'a', forward: true)?.id, 'b');
      expect(Spaces.neighbour(spaces, 'b', forward: true)?.id, 'a');
      expect(Spaces.neighbour(spaces, 'a', forward: false)?.id, 'b');
      expect(Spaces.neighbour([spaces.first], 'a', forward: true), isNull);
    });

    test('focusTabFor prefers group+container, never private/onion', () {
      const space = OxideSpace(
        id: 's',
        name: 'S',
        profileId: 'default',
        groupId: 'g1',
        containerSlot: 1,
        colorValue: 0xFFFF6B2B,
        createdAt: 0,
      );
      final tabs = [
        _tab(
          'priv',
          kind: TabKind.privateTab,
          groupId: 'g1',
          containerSlot: 1,
          spaceId: 's',
        ),
        _tab('group', groupId: 'g1', spaceId: 's'),
        _tab('both', groupId: 'g1', containerSlot: 1, spaceId: 's'),
        // Another Space's matching tab is never a candidate.
        _tab('other', groupId: 'g1', containerSlot: 1, spaceId: 'elsewhere'),
      ];
      expect(Spaces.focusTabFor(space, tabs)?.id, 'both');
      expect(Spaces.focusTabFor(space, tabs.take(2).toList())?.id, 'group');
      expect(
        Spaces.focusTabFor(space, [
          _tab('c', containerSlot: 1, spaceId: 's'),
        ])?.id,
        'c',
      );
      expect(
        Spaces.focusTabFor(space, [_tab('x', spaceId: 'elsewhere')]),
        isNull,
      );
      // No group/container binding: the Space's own tab is focused,
      // another Space's tab is not.
      const bare = OxideSpace(
        id: 'bare',
        name: 'Bare',
        profileId: 'default',
        colorValue: 0xFFFF6B2B,
        createdAt: 0,
      );
      expect(Spaces.focusTabFor(bare, tabs), isNull);
      expect(
        Spaces.focusTabFor(bare, [_tab('mine', spaceId: 'bare')])?.id,
        'mine',
      );
    });

    test('corrupt stored list refuses writes instead of overwriting', () async {
      SharedPreferences.setMockInitialValues({'spaces_v1': 'not json'});
      expect(await Spaces.list(), isEmpty);
      expect(
        await Spaces.create(name: 'A', profileId: Profiles.defaultId),
        isNull,
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('spaces_v1'), 'not json');
    });
  });

  group('peek rules', () {
    const url = 'https://example.com/a?utm_source=x&id=3';

    test('same-kind open for every source kind', () {
      for (final kind in TabKind.values) {
        expect(peekOpenKind(kind), kind);
      }
    });

    test('standard gets the Chrome list, Oxide-mapped', () {
      expect(peekActionsFor(TabKind.standard, url), [
        PeekAction.open,
        PeekAction.openNewTab,
        PeekAction.openInSplit,
        PeekAction.openPrivateTab,
        PeekAction.openTorTab,
        PeekAction.openContainer,
        PeekAction.save,
        PeekAction.copyClean,
        PeekAction.downloadLink,
        PeekAction.shareLink,
      ]);
    });

    test('private/onion: no Save, no downgrade rows', () {
      expect(peekActionsFor(TabKind.privateTab, url), [
        PeekAction.open,
        PeekAction.openNewTab,
        PeekAction.openInSplit,
        PeekAction.openTorTab,
        PeekAction.copyClean,
        PeekAction.shareLink,
      ]);
      expect(peekActionsFor(TabKind.onion, url), [
        PeekAction.open,
        PeekAction.openNewTab,
        PeekAction.openInSplit,
        PeekAction.copyClean,
        PeekAction.downloadLink,
        PeekAction.shareLink,
      ]);
      // An .onion link is not saveable even from a standard tab.
      expect(
        peekActionsFor(TabKind.standard, 'https://abc.onion/'),
        isNot(contains(PeekAction.save)),
      );
    });

    test('non-web links get no peek', () {
      expect(peekActionsFor(TabKind.standard, 'mailto:a@b.c'), isEmpty);
      expect(peekActionsFor(TabKind.standard, 'javascript:alert(1)'), isEmpty);
      expect(peekActionsFor(TabKind.standard, ''), isEmpty);
    });

    test('data derives title/domain/shield locally, url cleaned', () {
      final data = PeekPreviewData.fromTarget(
        const PageContextTarget(linkUrl: url, title: '  Example A '),
        source: TabKind.onion,
        shieldOffHosts: const {'example.com'},
      );
      expect(data.title, 'Example A');
      expect(data.domain, 'example.com');
      expect(data.cleanUrl, 'https://example.com/a?id=3');
      expect(data.isSecure, isTrue);
      expect(data.shieldsOn, isFalse);
      expect(data.shieldLabel, 'Shields off for this site');
      expect(data.kindLabel, 'Tor · stays in Tor');

      // No reported title: the domain stands in, shields default on.
      final bare = PeekPreviewData.fromTarget(
        const PageContextTarget(linkUrl: 'http://news.example.org/x'),
        source: TabKind.standard,
      );
      expect(bare.title, 'news.example.org');
      expect(bare.shieldsOn, isTrue);
      expect(bare.isSecure, isFalse);
      expect(bare.kindLabel, '');
    });
  });

  group('widgets', () {
    testWidgets('peek card shows title/domain/shield and reports actions', (
      tester,
    ) async {
      PeekAction? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PeekPreviewCard(
              data: PeekPreviewData.fromTarget(
                const PageContextTarget(
                  linkUrl: 'https://example.com/a?utm_source=x',
                  title: 'Example A',
                ),
                source: TabKind.privateTab,
              ),
              onAction: (a, slot) => picked = a,
            ),
          ),
        ),
      );
      expect(find.text('Example A'), findsOneWidget);
      expect(find.text('example.com · Secure'), findsOneWidget);
      expect(find.text('Shields on for this site'), findsOneWidget);
      expect(find.text('Private · stays private'), findsOneWidget);
      expect(find.text('Open in Private'), findsOneWidget);
      expect(find.text('Open in split'), findsOneWidget);
      expect(find.text('Save to Reading List'), findsNothing);
      expect(find.text('Copy clean link'), findsOneWidget);

      await tester.tap(find.text('Open in split'));
      expect(picked, PeekAction.openInSplit);
    });

    testWidgets('spaces strip swipes to the next Space and taps open sheet', (
      tester,
    ) async {
      const spaces = [
        OxideSpace(
          id: 'a',
          name: 'Personal',
          profileId: 'default',
          colorValue: 0xFFFF6B2B,
          createdAt: 0,
        ),
        OxideSpace(
          id: 'b',
          name: 'Work',
          profileId: 'p1',
          colorValue: 0xFF3B82F6,
          createdAt: 1,
        ),
      ];
      OxideSpace? switched;
      var sheetOpened = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SpacesStrip(
              spaces: spaces,
              activeId: 'a',
              onSwitch: (s) => switched = s,
              onOpenSheet: () => sheetOpened = true,
            ),
          ),
        ),
      );
      expect(find.text('Personal'), findsOneWidget);
      await tester.fling(find.byType(SpacesStrip), const Offset(-300, 0), 1200);
      await tester.pump();
      expect(switched?.id, 'b');

      await tester.tap(find.text('Personal'));
      expect(sheetOpened, isTrue);
    });

    testWidgets('spaces sheet lists bindings and creates via dialog', (
      tester,
    ) async {
      const space = OxideSpace(
        id: 'a',
        name: 'Personal',
        profileId: 'default',
        colorValue: 0xFFFF6B2B,
        createdAt: 0,
      );
      SpaceDraft? draft;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showSpacesSheet(
                  context,
                  spaces: const [space],
                  activeId: 'a',
                  bindingLabel: (_) => 'Default profile',
                  onSwitch: (_) {},
                  onCreate: (d) async {
                    draft = d;
                    return true;
                  },
                  onDelete: (_) async => true,
                  profiles: const [
                    OxideProfile(id: 'default', name: 'Default', createdAt: 0),
                  ],
                  groups: const [
                    TabGroup(id: 'g1', name: 'Reading', colorValue: 0xFFFF6B2B),
                  ],
                  containerNames: const ['Work', '', '', '', ''],
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Spaces'), findsOneWidget);
      expect(find.text('Personal'), findsOneWidget);
      expect(find.text('Default profile'), findsOneWidget);
      expect(find.textContaining('website cookies and logins'), findsOneWidget);

      await tester.tap(find.text('New Space'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Job');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(draft?.name, 'Job');
      expect(draft?.profileId, 'default');
    });
  });
}
