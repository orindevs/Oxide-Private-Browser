import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/local_suggestions.dart';

void main() {
  group('LocalSuggestions.rank', () {
    test('empty query returns nothing', () {
      expect(
        LocalSuggestions.rank(
          '  ',
          history: [
            {'url': 'https://example.com/', 'title': 'Example', 'at': 1},
          ],
          bookmarks: const [],
          dials: const [],
        ),
        isEmpty,
      );
    });

    test('bookmark outranks dial outranks history', () {
      final r = LocalSuggestions.rank(
        'wiki',
        history: [
          {'url': 'https://en.wikipedia.org/', 'title': 'Wikipedia', 'at': 99},
        ],
        bookmarks: [
          {'url': 'https://wiki.example.org/', 'title': 'My Wiki', 'at': 1},
        ],
        dials: [
          {'url': 'https://wikinews.org/', 'title': 'Wikinews'},
        ],
      );
      expect(r.map((s) => s.kind), [
        LocalSuggestionKind.bookmark,
        LocalSuggestionKind.speedDial,
        LocalSuggestionKind.history,
      ]);
    });

    test('prefix host match boosts within kind, recency breaks ties', () {
      final r = LocalSuggestions.rank(
        'git',
        history: [
          {'url': 'https://example.com/git', 'title': 'Git notes', 'at': 100},
          {'url': 'https://github.com/', 'title': 'GitHub', 'at': 1},
          {'url': 'https://gitlab.com/', 'title': 'GitLab', 'at': 50},
        ],
        bookmarks: const [],
        dials: const [],
      );
      expect(r.first.host, 'gitlab.com');
      expect(r[1].host, 'github.com');
      expect(r.last.host, 'example.com');
    });

    test('dedupes by URL keeping highest-ranked kind', () {
      final r = LocalSuggestions.rank(
        'example',
        history: [
          {'url': 'https://example.com/', 'title': 'Example', 'at': 5},
        ],
        bookmarks: [
          {'url': 'https://example.com/', 'title': 'Example BM', 'at': 1},
        ],
        dials: const [],
      );
      expect(r, hasLength(1));
      expect(r.single.kind, LocalSuggestionKind.bookmark);
    });

    test('excludes onion and non-http(s) defensively', () {
      final r = LocalSuggestions.rank(
        'secret',
        history: [
          {'url': 'https://secret.onion/', 'title': 'Secret', 'at': 3},
          {'url': 'file:///secret', 'title': 'Secret file', 'at': 2},
          {'url': 'oxide://secret', 'title': 'Secret internal', 'at': 1},
        ],
        bookmarks: const [],
        dials: const [],
      );
      expect(r, isEmpty);
    });

    test('caps at maxResults and matches title substring', () {
      final r = LocalSuggestions.rank(
        'news',
        history: [
          for (var i = 0; i < 20; i++)
            {'url': 'https://site$i.example/', 'title': 'News $i', 'at': i},
        ],
        bookmarks: const [],
        dials: const [],
      );
      expect(r, hasLength(LocalSuggestions.maxResults));
    });
  });
}
