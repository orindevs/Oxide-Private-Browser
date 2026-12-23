import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/screens/reader_view.dart';
import 'package:oxide_browser/services/bookmark_io.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/request_policy.dart';

void main() {
  group('Clean Share (4.3)', () {
    test('removes tracking parameters, keeps the rest, and counts them', () {
      final r = RequestPolicy.cleanForShare('https://ex.com/a?id=7&utm_source=x&fbclid=abc&q=hello#top');
      expect(r.url, 'https://ex.com/a?id=7&q=hello#top');
      expect(r.removed, 2);
    });

    test('drops the whole query when only tracking parameters were present', () {
      final r = RequestPolicy.cleanForShare('https://ex.com/post?utm_medium=email&gclid=1');
      expect(r.url, 'https://ex.com/post');
      expect(r.removed, 2);
    });

    test('extra names apply to sharing only (si)', () {
      final plain = RequestPolicy.cleanForShare('https://video.example/watch?v=1&si=zz');
      expect(plain.removed, 0);
      final shared = RequestPolicy.cleanForShare('https://video.example/watch?v=1&si=zz', extraParams: const {'si'});
      expect(shared.url, 'https://video.example/watch?v=1');
      expect(shared.removed, 1);
    });

    test('a clean link comes back unchanged', () {
      final r = RequestPolicy.cleanForShare('  https://ex.com/a?b=1  ');
      expect(r.url, 'https://ex.com/a?b=1');
      expect(r.removed, 0);
    });

    test('non-URL text is returned as is', () {
      expect(RequestPolicy.cleanForShare('not a url').url, 'not a url');
    });
  });

  group('Bookmark import and export (4.7)', () {
    final items = <Map<String, dynamic>>[
      {'url': 'https://a.example/x', 'title': 'Tom & "Jerry"', 'folder': 'Work', 'tags': ['news', 'Dev'], 'at': 1700000000000},
      {'url': 'https://b.example/', 'title': 'Loose', 'folder': '', 'tags': <String>[], 'at': 1700000100000},
    ];

    test('JSON round-trips folders, tags and titles', () {
      final text = BookmarkIo.exportJson(items, now: DateTime.utc(2026, 12, 12));
      final back = BookmarkIo.parse(text);
      expect(back.length, 2);
      expect(back[0]['url'], 'https://a.example/x');
      expect(back[0]['title'], 'Tom & "Jerry"');
      expect(back[0]['folder'], 'Work');
      expect(back[0]['tags'], ['news', 'dev']);
      expect(back[1]['folder'], '');
    });

    test('HTML export is Netscape format and parses back', () {
      final html = BookmarkIo.exportHtml(items);
      expect(html, contains('<!DOCTYPE NETSCAPE-Bookmark-file-1>'));
      expect(html, contains('<H3>Work</H3>'));
      expect(html, contains('Tom &amp; &quot;Jerry&quot;'));
      final back = BookmarkIo.parse(html);
      final byUrl = {for (final b in back) b['url']: b};
      expect(byUrl.keys.toSet(), {'https://a.example/x', 'https://b.example/'});
      expect(byUrl['https://a.example/x']!['folder'], 'Work');
      expect(byUrl['https://a.example/x']!['title'], 'Tom & "Jerry"');
      expect(byUrl['https://a.example/x']!['tags'], ['news', 'dev']);
      expect(byUrl['https://b.example/']!['folder'], '');
    });

    test('parses a browser export with nested folders and entity-encoded titles', () {
      const html = '''
<DL><p>
  <DT><H3>Reading</H3>
  <DL><p>
    <DT><A HREF="https://news.example/a?x=1&amp;y=2" ADD_DATE="1700000000">Story &amp; more</A>
    <DT><H3>Deep</H3>
    <DL><p>
      <DT><A HREF="https://deep.example/" TAGS="one, two">Deep one</A>
    </DL><p>
  </DL><p>
  <DT><A HREF="http://plain.example/">Plain</A>
</DL><p>
''';
      final back = BookmarkIo.parse(html, now: 42);
      expect(back.length, 3);
      expect(back[0]['url'], 'https://news.example/a?x=1&y=2');
      expect(back[0]['title'], 'Story & more');
      expect(back[0]['folder'], 'Reading');
      expect(back[0]['at'], 1700000000000);
      expect(back[1]['folder'], 'Deep');
      expect(back[1]['tags'], ['one', 'two']);
      expect(back[2]['folder'], '');
      expect(back[2]['at'], 42);
    });

    test('drops non-web URLs and duplicates', () {
      const text = '{"bookmarks":[{"url":"javascript:alert(1)","title":"x"},'
          '{"url":"intent://x#Intent;end","title":"y"},'
          '{"url":"https://ok.example/","title":"ok"},'
          '{"url":"https://ok.example/","title":"again"}]}';
      final back = BookmarkIo.parse(text);
      expect(back.map((b) => b['url']).toList(), ['https://ok.example/']);
    });

    test('garbage input gives an empty list', () {
      expect(BookmarkIo.parse('just some text'), isEmpty);
      expect(BookmarkIo.parse('{not json'), isEmpty);
    });

    test('tags are lowercased, trimmed, unique', () {
      expect(BookmarkIo.normaliseTags([' News ', 'news', '', 'Dev']), ['news', 'dev']);
    });
  });

  group('Bookmark store (4.2 folders, 4.6 tags)', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('folder and tags can be set after saving, and merge skips known URLs', () async {
      await DataStore.addBookmark(url: 'https://a.example/', title: 'A');
      await DataStore.updateBookmarkMeta('https://a.example/', folder: ' Work ', tags: const ['x']);
      var all = await DataStore.bookmarks();
      expect(all.single['folder'], 'Work');
      expect(all.single['tags'], ['x']);

      final added = await DataStore.mergeBookmarks([
        {'url': 'https://a.example/', 'title': 'Other', 'folder': 'Elsewhere', 'tags': <String>[]},
        {'url': 'https://b.example/', 'title': 'B', 'folder': 'Imported', 'tags': ['y'], 'at': 5},
      ]);
      expect(added, 1);
      all = await DataStore.bookmarks();
      expect(all.length, 2);
      final a = all.firstWhere((e) => e['url'] == 'https://a.example/');
      expect(a['folder'], 'Work', reason: 'existing folder is kept on merge');
      final b = all.firstWhere((e) => e['url'] == 'https://b.example/');
      expect(b['folder'], 'Imported');
      expect(b['tags'], ['y']);
    });

    test('bookmarks saved before folders existed still load', () async {
      SharedPreferences.setMockInitialValues({
        'bookmarks_v1': '[{"url":"https://old.example/","title":"Old","at":1}]',
      });
      final all = await DataStore.bookmarks();
      expect(all.single['url'], 'https://old.example/');
      expect(all.single['folder'], isNull);
    });
  });

  group('Reader Mode (4.11, 4.12)', () {
    test('parses extracted blocks and keeps only known kinds', () {
      final a = ReaderArticle.fromJson(
        '{"ok":true,"title":"Hello","byline":"Ann","host":"news.example",'
        '"blocks":[{"t":"h","x":"Intro"},{"t":"p","x":"Body text."},{"t":"weird","x":"Still text"},{"t":"p","x":"  "}]}',
      );
      expect(a, isNotNull);
      expect(a!.title, 'Hello');
      expect(a.byline, 'Ann');
      expect(a.host, 'news.example');
      expect(a.blocks.map((b) => b.kind).toList(), ['h', 'p', 'p']);
      expect(a.blocks.last.text, 'Still text');
    });

    test('no blocks, or bad JSON, gives null (fallback message)', () {
      expect(ReaderArticle.fromJson('{"ok":false,"blocks":[]}'), isNull);
      expect(ReaderArticle.fromJson('not json'), isNull);
      expect(ReaderArticle.fromJson('[1,2]'), isNull);
    });

    test('preferences default to 18 px dark and persist', () async {
      SharedPreferences.setMockInitialValues({});
      final d = await ReaderPrefs.load();
      expect(d.fontSize, 18);
      expect(d.theme, ReaderTheme.dark);

      await const ReaderPrefs(fontSize: 22, theme: ReaderTheme.sepia).save();
      final back = await ReaderPrefs.load();
      expect(back.fontSize, 22);
      expect(back.theme, ReaderTheme.sepia);
    });

    test('saved font size is clamped to the allowed range', () async {
      SharedPreferences.setMockInitialValues({'reader_font_size_v1': 99.0, 'reader_theme_v1': 'nonsense'});
      final p = await ReaderPrefs.load();
      expect(p.fontSize, ReaderPrefs.maxSize);
      expect(p.theme, ReaderTheme.dark);
    });
  });
}
