import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/search_suggestions.dart';

// 15 Dec 2026: suggestions for every engine that has a working endpoint, the Tor allowlist, the
// Qwant reply shape, the curated SearXNG instances, and the onboarding engine list.
SearchEngine _engine(SearchEngineId id) => const SettingsState().engineFor(id);

void main() {
  group('endpoints per engine', () {
    test('engines with an endpoint, and the host each one uses', () {
      const hosts = {
        SearchEngineId.duckduckgo: 'duckduckgo.com',
        SearchEngineId.google: 'suggestqueries.google.com',
        SearchEngineId.kagi: 'kagi.com',
        SearchEngineId.qwant: 'api.qwant.com',
        SearchEngineId.wikipedia: 'en.wikipedia.org',
        SearchEngineId.searxng: 'priv.au',
      };
      for (final e in hosts.entries) {
        final uri = SearchSuggestions.endpointFor(_engine(e.key), 'oxide tor');
        expect(uri, isNotNull, reason: '${e.key}');
        expect(uri!.host, e.value, reason: '${e.key}');
        expect(uri.scheme, 'https', reason: '${e.key}');
      }
    });

    test('the query is encoded once, in every endpoint', () {
      for (final id in [
        SearchEngineId.duckduckgo,
        SearchEngineId.google,
        SearchEngineId.kagi,
        SearchEngineId.qwant,
        SearchEngineId.wikipedia,
        SearchEngineId.searxng,
      ]) {
        final uri = SearchSuggestions.endpointFor(_engine(id), 'a b&c');
        expect(uri, isNotNull, reason: '$id');
        expect(
          uri!.toString().contains('a+b') || uri.toString().contains('a%20b'),
          isTrue,
          reason: '$id',
        );
        expect(uri.toString().contains('&c'), isFalse, reason: '$id leaked &');
      }
    });

    test('engines with no working endpoint give none', () {
      expect(
        SearchSuggestions.supports(_engine(SearchEngineId.startpage)),
        isFalse,
      );
      expect(
        SearchSuggestions.supports(_engine(SearchEngineId.ecosia)),
        isFalse,
      );
      expect(
        SearchSuggestions.supports(_engine(SearchEngineId.mojeek)),
        isFalse,
      );
      expect(SearchSuggestions.supports(kDdgOnionEngine), isFalse);
    });

    test('SearXNG asks its own instance, and a custom template with no /search?q=%s is refused', () {
      final own = SearchSuggestions.endpointFor(
        const SearchEngine(
          id: SearchEngineId.searxng,
          name: 'S',
          subtitle: '',
          templateUrl: 'https://searx.example.org/search?q=%s',
        ),
        'cats',
      );
      expect(own?.toString(), 'https://searx.example.org/autocompleter?q=cats');
      final odd = SearchSuggestions.endpointFor(
        const SearchEngine(
          id: SearchEngineId.searxng,
          name: 'S',
          subtitle: '',
          templateUrl: 'https://searx.example.org/find?x=%s',
        ),
        'cats',
      );
      expect(odd, isNull);
    });

    test('a custom engine never gets suggestions', () {
      const e = SearchEngine(
        id: SearchEngineId.custom,
        name: 'C',
        subtitle: '',
        templateUrl: 'https://c.example/?q=%s',
      );
      expect(SearchSuggestions.supports(e), isFalse);
    });
  });

  group('Tor allowlist', () {
    test(
      'only the fixed endpoints may go through Tor; a SearXNG instance may not',
      () {
        for (final id in [
          SearchEngineId.duckduckgo,
          SearchEngineId.google,
          SearchEngineId.kagi,
          SearchEngineId.qwant,
          SearchEngineId.wikipedia,
        ]) {
          expect(
            SearchSuggestions.torAllowed(_engine(id)),
            isTrue,
            reason: '$id',
          );
        }
        expect(
          SearchSuggestions.torAllowed(_engine(SearchEngineId.searxng)),
          isFalse,
        );
        expect(
          SearchSuggestions.torAllowed(_engine(SearchEngineId.startpage)),
          isFalse,
        );
      },
    );

    test(
      'the Dart list matches the native allowlist in SuggestionFetcher.kt',
      () {
        final kt = File(
          'android/app/src/main/kotlin/org/oxide/browser/SuggestionFetcher.kt',
        ).readAsStringSync();
        final pairs = RegExp(r'"([a-z.]+)" to "(/[^"]*)"')
            .allMatches(kt)
            .map((m) => '${m.group(1)} ${m.group(2)}')
            .toSet();
        final dart = SearchSuggestions.fixedEndpoints.entries
            .map((e) => '${e.key} ${e.value}')
            .toSet();
        expect(pairs, dart);
      },
    );

    test('a request outside Tor-allowed hosts gets no reply under Tor, without a platform call', () async {
      final list = await SearchSuggestions.fetchFor(
        const SearchEngine(
          id: SearchEngineId.searxng,
          name: 'S',
          subtitle: '',
          templateUrl: 'https://searx.example.org/search?q=%s',
        ),
        'cats',
        viaTor: true,
      );
      expect(list, isEmpty);
    });
  });

  group('reply shapes', () {
    test(
      'the list shape serves DuckDuckGo, Google, Kagi, Wikipedia and SearXNG',
      () {
        const body = '["oxide",["oxide browser","oxide tor"]]';
        for (final id in [
          SearchEngineId.duckduckgo,
          SearchEngineId.google,
          SearchEngineId.kagi,
          SearchEngineId.wikipedia,
          SearchEngineId.searxng,
        ]) {
          expect(
            SearchSuggestions.parseFor(_engine(id), body, query: 'oxide'),
            ['oxide browser', 'oxide tor'],
            reason: '$id',
          );
        }
      },
    );

    test('Google also returns extra arrays; only the second is read', () {
      const body =
          '["oxide",["oxide browser"],[],{"google:suggestsubtypes":[[512]]}]';
      expect(
        SearchSuggestions.parseFor(
          _engine(SearchEngineId.google),
          body,
          query: 'oxide',
        ),
        ['oxide browser'],
      );
    });

    test('Qwant reads data.items[].value', () {
      const body =
          '{"status":"success","data":{"items":[{"value":"oxide brown","suggestType":0},{"value":"oxide","suggestType":0},{"suggestType":0}],"special":[]}}';
      expect(
        SearchSuggestions.parseFor(
          _engine(SearchEngineId.qwant),
          body,
          query: 'oxide',
        ),
        ['oxide brown'],
      );
    });

    test('bad bodies give an empty list for every shape', () {
      for (final body in [
        '',
        'not json',
        '{"status":"error"}',
        '["q",5]',
        '{"data":{"items":"no"}}',
        '<!doctype html>',
      ]) {
        expect(
          SearchSuggestions.parseFor(
            _engine(SearchEngineId.qwant),
            body,
            query: 'q',
          ),
          isEmpty,
          reason: body,
        );
        expect(
          SearchSuggestions.parseFor(
            _engine(SearchEngineId.google),
            body,
            query: 'q',
          ),
          isEmpty,
          reason: body,
        );
      }
    });
  });

  group('curated SearXNG instances', () {
    test('only searx.tiekoetter.com, the one instance with a SearXNG privacy policy, all https', () {
      expect(kSearxngCurated, ['https://searx.tiekoetter.com']);
      for (final base in kSearxngCurated) {
        expect(base.startsWith('https://'), isTrue, reason: base);
      }
    });
  });

  group('onboarding engine list', () {
    test('onboarding offers a curated engine set with no scrolling; the rest live in Settings', () {
      final src = File('lib/screens/onboarding_screen.dart').readAsStringSync();
      expect(src.contains('ListView.separated'), isFalse);
      expect(src.contains("'More engines in Settings.'"), isTrue);
      for (final id in [
        'duckduckgo',
        'startpage',
        'qwant',
        'mojeek',
        'ecosia',
      ]) {
        expect(src.contains('SearchEngineId.$id'), isTrue, reason: id);
      }
      // Every standard engine still exists for Settings to offer.
      expect(
        kSearchEngines.map((e) => e.id),
        containsAll([
          SearchEngineId.duckduckgo,
          SearchEngineId.startpage,
          SearchEngineId.qwant,
          SearchEngineId.google,
          SearchEngineId.kagi,
          SearchEngineId.searxng,
        ]),
      );
    });
  });
}
