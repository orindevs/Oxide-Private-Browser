import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/omnibox_resolver.dart';
import 'package:oxide_browser/services/opensearch_discovery.dart';

// 15 Dec 2026: search engine round. SearXNG preset and Configure Instance, Google and Kagi presets,
// Private and Tor engines kept apart with a .onion fallback, one-tap search row, OpenSearch discovery.
void main() {
  group('SearXNG address rules', () {
    test('the preset is priv.au with a %s search template', () {
      expect(kSearxngPresetUrl, 'https://priv.au/search?q=%s');
      expect(searchHostOf(kSearxngPresetUrl), 'priv.au');
    });

    test('a base address gets /search?q=%s appended', () {
      expect(
        searxngTemplateFrom('https://searx.example.org'),
        'https://searx.example.org/search?q=%s',
      );
      expect(
        searxngTemplateFrom('https://searx.example.org/'),
        'https://searx.example.org/search?q=%s',
      );
      expect(
        searxngTemplateFrom('https://searx.example.org/search'),
        'https://searx.example.org/search?q=%s',
      );
    });

    test('a full template with one %s is kept as typed', () {
      expect(
        searxngTemplateFrom('https://searx.example.org/search?q=%s'),
        'https://searx.example.org/search?q=%s',
      );
    });

    test('anything else is refused', () {
      expect(searxngTemplateFrom(''), isNull);
      expect(searxngTemplateFrom('searx.example.org'), isNull);
      expect(searxngTemplateFrom('http://searx.example.org'), isNull);
      expect(searxngTemplateFrom('https://searx.example.org/?a=1'), isNull);
      expect(searxngTemplateFrom('https://searx.example.org/#x'), isNull);
      expect(
        searxngTemplateFrom('https://searx.example.org/?q=%s&x=%s'),
        isNull,
      );
    });

    test('every curated public instance is an https base address', () {
      expect(kSearxngCurated, isNotEmpty);
      for (final base in kSearxngCurated) {
        expect(searxngTemplateFrom(base), isNotNull, reason: base);
      }
    });
  });

  group('engine list', () {
    test('Google and Kagi are built-in presets, SearXNG is listed', () {
      final ids = kSearchEngines.map((e) => e.id).toSet();
      expect(
        ids,
        containsAll([
          SearchEngineId.google,
          SearchEngineId.kagi,
          SearchEngineId.searxng,
        ]),
      );
      expect(ids.contains(SearchEngineId.ddgOnion), isFalse);
      expect(ids.contains(SearchEngineId.wikipedia), isFalse);
    });
  });

  group('private and Tor routing', () {
    test(
      'defaults: private tabs use DuckDuckGo, Tor tabs use DuckDuckGo Onion',
      () {
        const s = SettingsState();
        expect(
          s.searchEngineForTab(isOnion: false, isPrivate: true).id,
          SearchEngineId.duckduckgo,
        );
        expect(
          s.searchEngineForTab(isOnion: true, isPrivate: true).id,
          SearchEngineId.ddgOnion,
        );
        expect(
          s.searchEngineForTab(isOnion: false, isPrivate: false).id,
          SearchEngineId.duckduckgo,
        );
      },
    );

    test(
      'an onion engine picked for private tabs falls back to HTTPS DuckDuckGo',
      () {
        const s = SettingsState(privateEngine: SearchEngineId.ddgOnion);
        final e = s.privateSearchEngine;
        expect(e.templateUrl.contains('.onion'), isFalse);
        expect(e.templateUrl.startsWith('https://duckduckgo.com'), isTrue);
      },
    );

    test('a Tor engine picked for Tor tabs is kept separate from the private engine', () {
      const s = SettingsState(
        privateEngine: SearchEngineId.startpage,
        torEngine: SearchEngineId.ddgOnion,
      );
      expect(
        s.searchEngineForTab(isOnion: false, isPrivate: true).id,
        SearchEngineId.startpage,
      );
      expect(
        s.searchEngineForTab(isOnion: true, isPrivate: true).id,
        SearchEngineId.ddgOnion,
      );
    });

    test(
      'the resolver sends a .onion template outside Tor to HTTPS DuckDuckGo',
      () {
        final url = OmniboxResolver.resolve(
          'cats',
          engine: kDdgOnionEngine,
          onion: false,
        ).url;
        expect(url, 'https://duckduckgo.com/?q=cats');
      },
    );

    test('the resolver uses the .onion template inside Tor', () {
      final url = OmniboxResolver.resolve(
        'cats',
        engine: kDdgOnionEngine,
        onion: true,
      ).url;
      expect(url.contains('.onion/?q=cats'), isTrue);
    });

    test('a SearXNG search resolves to the instance template', () {
      const s = SettingsState();
      final url = OmniboxResolver.resolve(
        'cats',
        engine: s.engineFor(SearchEngineId.searxng),
      ).url;
      expect(url, 'https://priv.au/search?q=cats');
    });

    test('a SearXNG instance from settings is used once configured', () {
      const s = SettingsState(searxngUrl: 'https://searx.example.org');
      final url = OmniboxResolver.resolve(
        'a b',
        engine: s.engineFor(SearchEngineId.searxng),
      ).url;
      expect(url, 'https://searx.example.org/search?q=a+b');
    });
  });

  group('OpenSearch parsing', () {
    final base = Uri.parse('https://example.org/opensearch.xml');

    String xml(String urls, {String name = 'Example'}) =>
        '''
<?xml version="1.0" encoding="UTF-8"?>
<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
  <ShortName>$name</ShortName>
  $urls
</OpenSearchDescription>''';

    test('an HTML GET template with optional parameters is read', () {
      final e = OpenSearchDiscovery.parse(
        xml(
          '<Url type="text/html" method="GET" template="https://example.org/search?q={searchTerms}&amp;lang={language?}"/>',
        ),
        base,
      );
      expect(e, isNotNull);
      expect(e!.name, 'Example');
      expect(e.template, 'https://example.org/search?q=%s');
    });

    test('a relative template resolves against the description address', () {
      final e = OpenSearchDiscovery.parse(
        xml('<Url type="text/html" template="/find?q={searchTerms}"/>'),
        base,
      );
      expect(e?.template, 'https://example.org/find?q=%s');
    });

    test('suggestion-only, POST and http templates are refused', () {
      expect(
        OpenSearchDiscovery.parse(
          xml(
            '<Url type="application/x-suggestions+json" template="https://example.org/s?q={searchTerms}"/>',
          ),
          base,
        ),
        isNull,
      );
      expect(
        OpenSearchDiscovery.parse(
          xml(
            '<Url type="text/html" method="POST" template="https://example.org/s?q={searchTerms}"/>',
          ),
          base,
        ),
        isNull,
      );
      expect(
        OpenSearchDiscovery.parse(
          xml(
            '<Url type="text/html" template="http://example.org/s?q={searchTerms}"/>',
          ),
          base,
        ),
        isNull,
      );
    });

    test('a required parameter we cannot fill is refused', () {
      expect(
        OpenSearchDiscovery.parse(
          xml(
            '<Url type="text/html" template="https://example.org/s?q={searchTerms}&amp;key={apiKey}"/>',
          ),
          base,
        ),
        isNull,
      );
    });

    test(
      'a name is cut to 32 characters and falls back to the host when empty',
      () {
        final long = 'N' * 40;
        final e = OpenSearchDiscovery.parse(
          xml(
            '<Url type="text/html" template="https://example.org/s?q={searchTerms}"/>',
            name: long,
          ),
          base,
        );
        expect(e!.name.length, 32);
        final blank = OpenSearchDiscovery.parse(
          xml(
            '<Url type="text/html" template="https://example.org/s?q={searchTerms}"/>',
            name: '',
          ),
          base,
        );
        expect(blank!.name, 'example.org');
      },
    );
  });

  group('OpenSearch site list', () {
    setUp(OpenSearchDiscovery.clear);

    test(
      'records https descriptions from web pages, newest first, one per host',
      () {
        OpenSearchDiscovery.record(
          pageUrl: 'https://a.example.org/x',
          descriptionUrl: 'https://a.example.org/opensearch.xml',
        );
        OpenSearchDiscovery.record(
          pageUrl: 'https://b.example.org/',
          descriptionUrl: 'https://b.example.org/os.xml',
        );
        OpenSearchDiscovery.record(
          pageUrl: 'https://a.example.org/other',
          descriptionUrl: 'https://a.example.org/opensearch.xml',
        );
        final hosts = OpenSearchDiscovery.sites.value
            .map((s) => s.host)
            .toList();
        expect(hosts, ['a.example.org', 'b.example.org']);
      },
    );

    test('ignores onion pages, http descriptions and non-web pages', () {
      OpenSearchDiscovery.record(
        pageUrl: 'https://hidden.onion/',
        descriptionUrl: 'https://hidden.onion/os.xml',
      );
      OpenSearchDiscovery.record(
        pageUrl: 'https://c.example.org/',
        descriptionUrl: 'http://c.example.org/os.xml',
      );
      OpenSearchDiscovery.record(
        pageUrl: 'file:///tmp/x',
        descriptionUrl: 'https://c.example.org/os.xml',
      );
      expect(OpenSearchDiscovery.sites.value, isEmpty);
    });

    test('forget removes one host, clear empties the list', () {
      OpenSearchDiscovery.record(
        pageUrl: 'https://a.example.org/',
        descriptionUrl: 'https://a.example.org/os.xml',
      );
      OpenSearchDiscovery.record(
        pageUrl: 'https://b.example.org/',
        descriptionUrl: 'https://b.example.org/os.xml',
      );
      OpenSearchDiscovery.forget('a.example.org');
      expect(OpenSearchDiscovery.sites.value.map((s) => s.host), [
        'b.example.org',
      ]);
      OpenSearchDiscovery.clear();
      expect(OpenSearchDiscovery.sites.value, isEmpty);
    });

    test('the list is capped at 20 sites', () {
      for (var i = 0; i < 25; i++) {
        OpenSearchDiscovery.record(
          pageUrl: 'https://site$i.example.org/',
          descriptionUrl: 'https://site$i.example.org/os.xml',
        );
      }
      expect(
        OpenSearchDiscovery.sites.value.length,
        OpenSearchDiscovery.maxSites,
      );
      expect(OpenSearchDiscovery.sites.value.first.host, 'site24.example.org');
    });
  });
}
