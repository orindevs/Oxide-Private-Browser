import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/notes_screen.dart';
import 'package:oxide_browser/screens/profiles_screen.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/notes_store.dart';
import 'package:oxide_browser/services/profiles.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Profiles.debugResetCache();
    // Encrypted stores consult the native cipher; in tests it is
    // unavailable, so legacy plaintext fallback applies.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('org.oxide.browser/platform'),
          (_) async => <String, dynamic>{'ok': false},
        );
  });

  group('profiles', () {
    test('default profile is implicit and uses unprefixed keys', () async {
      final all = await Profiles.list();
      expect(all.length, 1);
      expect(all.single.id, Profiles.defaultId);
      expect((await Profiles.active()).id, Profiles.defaultId);
      expect(Profiles.keyFor('bookmarks_v1'), 'bookmarks_v1');
      expect(
        Profiles.keyFor('bookmarks_v1', profileId: Profiles.defaultId),
        'bookmarks_v1',
      );
      expect(
        Profiles.keyFor('bookmarks_v1', profileId: 'pabc'),
        'profile_pabc__bookmarks_v1',
      );
      // A malformed id can never escape into a key.
      expect(
        Profiles.keyFor('bookmarks_v1', profileId: '../x'),
        'bookmarks_v1',
      );
    });

    test('create, rename, switch persists, delete wipes namespace', () async {
      final work = await Profiles.create(' Work ');
      expect(work, isNotNull);
      expect(work!.name, 'Work');
      // Duplicate names (any case) and empty names are refused.
      expect(await Profiles.create('work'), isNull);
      expect(await Profiles.create('  '), isNull);

      expect(await Profiles.rename(work.id, 'Job'), isTrue);
      expect(
        (await Profiles.list()).map((p) => p.name),
        containsAll(['Default', 'Job']),
      );

      expect(await Profiles.switchTo(work.id), isTrue);
      expect(Profiles.cachedActiveId, work.id);
      expect(await Profiles.activeId(), work.id);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('profiles_active_v1'), work.id);

      // Seed namespace data, then delete: everything prefixed is erased,
      // the active profile falls back to default.
      await prefs.setString(
        Profiles.keyFor('notes_v1', profileId: work.id),
        '[]',
      );
      await prefs.setString(
        '${Profiles.keyFor('bookmarks_v1', profileId: work.id)}_bak',
        '[]',
      );
      expect(await Profiles.delete(work.id), isTrue);
      expect(await Profiles.activeId(), Profiles.defaultId);
      expect(
        prefs.containsKey(Profiles.keyFor('notes_v1', profileId: work.id)),
        isFalse,
      );
      expect(
        prefs.containsKey(
          '${Profiles.keyFor('bookmarks_v1', profileId: work.id)}_bak',
        ),
        isFalse,
      );
      expect((await Profiles.list()).length, 1);
    });

    test('default profile cannot be deleted; cap is enforced', () async {
      expect(await Profiles.delete(Profiles.defaultId), isFalse);
      for (var i = 1; i < Profiles.maxProfiles; i++) {
        expect(await Profiles.create('P$i'), isNotNull);
      }
      expect(await Profiles.create('One too many'), isNull);
      expect((await Profiles.list()).length, Profiles.maxProfiles);
    });

    test('persisted active id for a missing profile falls back', () async {
      SharedPreferences.setMockInitialValues({'profiles_active_v1': 'pghost'});
      Profiles.debugResetCache();
      expect(await Profiles.activeId(), Profiles.defaultId);
      expect(Profiles.cachedActiveId, Profiles.defaultId);
    });

    test('existing default data is untouched by a second profile', () async {
      SharedPreferences.setMockInitialValues({
        'bookmarks_v1': jsonEncode([
          {'url': 'https://old.example/', 'title': 'Old', 'at': 1},
        ]),
        'history_v1': jsonEncode([
          {'url': 'https://old.example/', 'title': 'Old', 'at': 1},
        ]),
      });
      Profiles.debugResetCache();
      expect((await DataStore.bookmarks()).length, 1);

      final other = await Profiles.create('Other');
      await Profiles.switchTo(other!.id);
      // The other profile starts empty; the original keys are intact.
      expect(await DataStore.bookmarks(), isEmpty);
      expect(await DataStore.history(), isEmpty);
      await DataStore.addBookmark(url: 'https://new.example/', title: 'New');
      await DataStore.addHistory(
        url: 'https://new.example/',
        title: 'New',
        isPrivate: false,
        burnOnExit: false,
      );

      await Profiles.switchTo(Profiles.defaultId);
      final bookmarks = await DataStore.bookmarks();
      expect(bookmarks.single['url'], 'https://old.example/');
      expect((await DataStore.history()).single['url'], 'https://old.example/');

      await Profiles.switchTo(other.id);
      expect(
        (await DataStore.bookmarks()).single['url'],
        'https://new.example/',
      );
      expect((await DataStore.history()).single['url'], 'https://new.example/');
    });
  });

  group('notes', () {
    test('CRUD, pin ordering and tokenised search', () async {
      final a = await NotesStore.create(title: 'Shopping', body: 'Oat milk');
      final b = await NotesStore.create(
        body: 'Clipped recipe text',
        sourceUrl: 'https://recipes.example/pie',
        sourceTitle: 'Pie',
        sourceKind: TabKind.standard,
      );
      expect(a, isNotNull);
      expect(b, isNotNull);
      expect(b!.host, 'recipes.example');

      var notes = await NotesStore.list();
      expect(notes.length, 2);

      expect(await NotesStore.setPinned(a!.id, true), isTrue);
      notes = await NotesStore.list();
      expect(notes.first.id, a.id);
      expect(notes.first.pinned, isTrue);

      expect(await NotesStore.update(b.id, title: 'Pie recipe'), isTrue);
      notes = await NotesStore.list(query: 'pie recipes');
      expect(notes.single.id, b.id);
      expect(await NotesStore.list(query: 'milk pie'), isEmpty);

      expect(await NotesStore.delete(a.id), isTrue);
      expect((await NotesStore.list()).single.id, b.id);
      expect(await NotesStore.delete(a.id), isFalse);
    });

    test('standard tabs only: private/onion clippings refused', () async {
      expect(
        await NotesStore.clip(
          text: 'secret',
          sourceUrl: 'https://example.com/',
          sourceTitle: 'Example',
          sourceKind: TabKind.privateTab,
        ),
        isNull,
      );
      expect(
        await NotesStore.clip(
          text: 'secret',
          sourceUrl: 'https://example.com/',
          sourceTitle: 'Example',
          sourceKind: TabKind.onion,
        ),
        isNull,
      );
      // Onion / non-web sources are refused even without a tab kind.
      expect(
        await NotesStore.create(body: 'x', sourceUrl: 'https://abc.onion/page'),
        isNull,
      );
      expect(
        await NotesStore.create(body: 'x', sourceUrl: 'oxide://newtab'),
        isNull,
      );
      expect(await NotesStore.list(), isEmpty);

      final ok = await NotesStore.clip(
        text: 'hello',
        sourceUrl: 'https://example.com/page',
        sourceTitle: 'Example',
        sourceKind: TabKind.standard,
      );
      expect(ok, isNotNull);
      expect((await NotesStore.list()).length, 1);
    });

    test('caps truncate text; empty notes refused', () async {
      expect(await NotesStore.create(title: ' ', body: ' '), isNull);
      final note = await NotesStore.create(
        title: 't' * (NotesStore.maxTitleChars + 50),
        body: 'b' * (NotesStore.maxBodyChars + 50),
      );
      expect(note!.title.length, NotesStore.maxTitleChars);
      expect(note.body.length, NotesStore.maxBodyChars);
    });

    test('notes are isolated per profile', () async {
      await NotesStore.create(title: 'Default note');
      final other = await Profiles.create('Other');
      await Profiles.switchTo(other!.id);
      expect(await NotesStore.list(), isEmpty);
      await NotesStore.create(title: 'Other note');
      expect((await NotesStore.list()).single.title, 'Other note');

      await Profiles.switchTo(Profiles.defaultId);
      expect((await NotesStore.list()).single.title, 'Default note');
      // Explicit profile id reads the other namespace without switching.
      expect(
        (await NotesStore.list(profileId: other.id)).single.title,
        'Other note',
      );
    });

    test('corrupt stored notes are not overwritten by a create', () async {
      SharedPreferences.setMockInitialValues({'notes_v1': '{bad json'});
      Profiles.debugResetCache();
      expect(await NotesStore.create(title: 'New'), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('notes_v1'), '{bad json');
      // Clear is the explicit escape hatch and removes the backup too.
      expect(await NotesStore.clear(), isTrue);
      expect(await NotesStore.create(title: 'New'), isNotNull);
    });

    test('tryFromJson drops a hostile source but keeps the text', () {
      final note = OxideNote.tryFromJson({
        'id': 'n1',
        'title': 'Kept',
        'body': 'text',
        'sourceUrl': 'https://abc.onion/',
        'sourceTitle': 'Onion',
        'at': '123',
      });
      expect(note, isNotNull);
      expect(note!.sourceUrl, isNull);
      expect(note.title, 'Kept');
      expect(note.createdAt, 123);
    });
  });

  group('screens', () {
    testWidgets('notes screen shows empty state, then a saved note', (
      tester,
    ) async {
      await tester.pumpWidget(const MaterialApp(home: NotesScreen()));
      await tester.pumpAndSettle();
      expect(find.text('No notes yet'), findsOneWidget);
      expect(find.text('New note'), findsOneWidget);

      await NotesStore.create(title: 'Groceries', body: 'Eggs');
      // Unmount first: re-pumping the same widget type reuses its State
      // and would not reload, unlike a fresh navigation push.
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pumpWidget(const MaterialApp(home: NotesScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Groceries'), findsOneWidget);
      expect(find.text('No notes yet'), findsNothing);
    });

    testWidgets('profiles screen lists default and honesty note', (
      tester,
    ) async {
      await Profiles.create('Work');
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: ProfilesScreen())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Default'), findsOneWidget);
      expect(find.text('Work'), findsOneWidget);
      expect(find.text('New profile'), findsOneWidget);
      expect(find.textContaining('website cookies and logins'), findsOneWidget);
    });
  });
}
