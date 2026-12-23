import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/settings_model.dart';
import 'platform_service.dart';

/// Search suggestions (extended). Off by default.
/// Each query is sent to the suggestion endpoint of the engine the tab searches with, so the Settings
/// toggle warns about keystroke leaks. Endpoints tried live from the build sandbox on:
/// DuckDuckGo, Brave, Google, Kagi, Qwant and Wikipedia answered with suggestions. SearXNG uses its
/// instance's /autocompleter (documented format; the sandbox got a bot challenge, so it is not live-checked).
/// Startpage (empty body), Ecosia (503) and Mojeek (404) had no working endpoint, so they show none.
/// Onion tabs never call this. With Tor on, only the [fixedEndpoints] go through Tor, and the native side
/// allows exactly the same list (SuggestionFetcher.kt). A SearXNG instance is user-chosen, so it gets no
/// suggestions under Tor.
class SearchSuggestions {
  SearchSuggestions._();

  /// Host -> path of every fixed endpoint. SuggestionFetcher.kt must hold the same pairs (a test checks it).
  static const Map<String, String> fixedEndpoints = {
    'duckduckgo.com': '/ac/',
    'search.brave.com': '/api/suggest',
    'suggestqueries.google.com': '/complete/search',
    'kagi.com': '/api/autosuggest',
    'api.qwant.com': '/v3/suggest',
    'en.wikipedia.org': '/w/api.php',
  };

  static const String _searxngSearchSuffix = '/search?q=%s';

  /// Largest suggestion reply read or parsed. Suggestions are a handful of short strings;
  /// anything bigger is a broken or hostile endpoint, not a longer list.
  static const int _maxBytes = 64 * 1024;

  /// True when the engine has a suggestion endpoint. (A SearXNG instance with a non-standard template has none.)
  static bool supports(SearchEngine engine) => endpointFor(engine, 'x') != null;

  /// The suggestion request for [query], or null when the engine has none or the query is empty.
  static Uri? endpointFor(SearchEngine engine, String query) {
    final q = query.trim();
    if (q.isEmpty) return null;
    switch (engine.id) {
      case SearchEngineId.duckduckgo:
        return Uri.https('duckduckgo.com', '/ac/', {'q': q, 'type': 'list'});
      case SearchEngineId.brave:
        return Uri.https('search.brave.com', '/api/suggest', {'q': q});
      case SearchEngineId.google:
        return Uri.https('suggestqueries.google.com', '/complete/search', {
          'client': 'firefox',
          'q': q,
        });
      case SearchEngineId.kagi:
        return Uri.https('kagi.com', '/api/autosuggest', {'q': q});
      case SearchEngineId.qwant:
        return Uri.https('api.qwant.com', '/v3/suggest', {
          'q': q,
          'locale': 'en_US',
          'version': '2.1',
          'offset': '0',
        });
      case SearchEngineId.wikipedia:
        return Uri.https('en.wikipedia.org', '/w/api.php', {
          'action': 'opensearch',
          'search': q,
          'limit': '8',
          'namespace': '0',
          'format': 'json',
        });
      case SearchEngineId.searxng:
        return _searxngEndpoint(engine.templateUrl, q);
      default:
        return null;
    }
  }

  static Uri? _searxngEndpoint(String template, String q) {
    if (!template.endsWith(_searxngSearchSuffix)) return null;
    final base = template.substring(
      0,
      template.length - _searxngSearchSuffix.length,
    );
    final uri = Uri.tryParse(
      '$base/autocompleter?q=${Uri.encodeQueryComponent(q)}',
    );
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
    return uri;
  }

  /// True when the request may go through Tor: a fixed endpoint, never a user-chosen SearXNG host.
  static bool torAllowed(SearchEngine engine) {
    final uri = endpointFor(engine, 'x');
    if (uri == null) return false;
    return fixedEndpoints[uri.host] == uri.path;
  }

  /// Suggestions for the search box. When Tor is on, the request goes through Tor's
  /// proxy in native code. Dart's own client cannot use that proxy, so it is never used then.
  /// If Tor is not ready, or the endpoint is not a fixed one, there are no suggestions (fail closed).
  static Future<List<String>> fetchFor(
    SearchEngine engine,
    String query, {
    required bool viaTor,
    int max = 6,
  }) async {
    if (!viaTor) return fetch(engine, query, max: max);
    final uri = endpointFor(engine, query);
    if (uri == null || !torAllowed(engine)) return const [];
    try {
      final r = await PlatformService.instance.fetchSuggestions(
        uri.toString(),
        viaTor: true,
      );
      if (r['ok'] != true) return const [];
      return parseFor(
        engine,
        (r['body'] as String?) ?? '',
        query: query,
        max: max,
      );
    } catch (_) {
      return const [];
    }
  }

  /// Returns up to [max] suggestions. Never throws. Any failure gives an empty list.
  static Future<List<String>> fetch(
    SearchEngine engine,
    String query, {
    int max = 6,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final uri = endpointFor(engine, query);
    if (uri == null || uri.scheme != 'https') return const [];
    // One deadline for connect, headers and body, and a bounded body: the query is keystrokes,
    // so redirects are never followed off the https endpoint it was sent to.
    final deadline = DateTime.now().add(timeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) throw TimeoutException('suggestions fetch');
      return left;
    }

    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(uri).timeout(remaining());
      req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 14)',
      );
      final res = await req.close().timeout(remaining());
      if (res.statusCode != 200) {
        return const [];
      }
      if (res.contentLength > _maxBytes) return const [];
      final builder = BytesBuilder(copy: false);
      await for (final chunk in res.timeout(remaining())) {
        remaining();
        builder.add(chunk);
        if (builder.length > _maxBytes) return const [];
      }
      final body = utf8.decode(builder.takeBytes(), allowMalformed: true);
      return parseFor(engine, body, query: query, max: max);
    } catch (_) {
      return const [];
    } finally {
      client.close(force: true);
    }
  }

  /// Picks the reader for the engine's reply shape. Qwant replies with its own object; the rest use the list shape.
  static List<String> parseFor(
    SearchEngine engine,
    String body, {
    required String query,
    int max = 6,
  }) {
    // Also bounds the Tor path, whose body arrives from native code.
    if (body.length > _maxBytes) return const [];
    if (engine.id == SearchEngineId.qwant) {
      return parseQwant(body, query: query, max: max);
    }
    return parse(body, query: query, max: max);
  }

  /// Reads the OpenSearch-style shape `["query", ["s1", "s2"]]` (DuckDuckGo, Brave, Google, Kagi, Wikipedia, SearXNG).
  static List<String> parse(String body, {required String query, int max = 6}) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! List || decoded.length < 2 || decoded[1] is! List) {
        return const [];
      }
      return _clean(decoded[1] as List, query: query, max: max);
    } catch (_) {
      return const [];
    }
  }

  /// Reads Qwant's `{"status":"success","data":{"items":[{"value":"..."}]}}`.
  static List<String> parseQwant(
    String body, {
    required String query,
    int max = 6,
  }) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return const [];
      final data = decoded['data'];
      if (data is! Map || data['items'] is! List) return const [];
      final values = <Object?>[
        for (final item in data['items'] as List)
          if (item is Map) item['value'],
      ];
      return _clean(values, query: query, max: max);
    } catch (_) {
      return const [];
    }
  }

  /// Keeps non-empty strings, drops the typed text and duplicates, and caps the count.
  static List<String> _clean(
    List<Object?> items, {
    required String query,
    int max = 6,
  }) {
    final typed = query.trim().toLowerCase();
    final out = <String>[];
    for (final item in items) {
      if (item is! String) continue;
      final s = item.trim();
      if (s.isEmpty ||
          s.length > 512 ||
          s.toLowerCase() == typed ||
          out.contains(s)) {
        continue;
      }
      out.add(s);
      if (out.length >= max) break;
    }
    return out;
  }
}
