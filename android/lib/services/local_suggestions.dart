/// On-device omnibox suggestions from history, bookmarks and speed dials.
/// Pure Dart, no I/O: callers load the local lists once per omnibox focus
/// and rank per keystroke. Nothing here touches the network, and callers
/// must never show these in private/onion tabs (standard-tab history must
/// not leak into a private tab's UI).
library;

import 'host_classification.dart';

enum LocalSuggestionKind { bookmark, speedDial, history }

class LocalSuggestion {
  const LocalSuggestion({
    required this.title,
    required this.url,
    required this.kind,
  });

  final String title;
  final String url;
  final LocalSuggestionKind kind;

  String get host => Uri.tryParse(url)?.host ?? '';
}

class LocalSuggestions {
  LocalSuggestions._();

  static const int maxResults = 6;

  /// Ranks [history]/[bookmarks]/[dials] rows (DataStore map shape:
  /// `{url, title, at?}`) against [query]. Case-insensitive substring match
  /// on title, host and URL. Bookmarks outrank speed dials, which outrank
  /// history; prefix-of-host/title matches boost; recency breaks ties.
  /// Deduped by URL, capped at [maxResults]. Only http(s) URLs with a
  /// non-onion host are ever returned, defensively.
  static List<LocalSuggestion> rank(
    String query, {
    required List<Map<String, dynamic>> history,
    required List<Map<String, dynamic>> bookmarks,
    required List<Map<String, dynamic>> dials,
  }) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];

    final scored = <({LocalSuggestion s, int score, int at})>[];
    void consider(
      List<Map<String, dynamic>> rows,
      LocalSuggestionKind kind,
      int base,
    ) {
      for (final row in rows) {
        final url = row['url'];
        if (url is! String || url.isEmpty) continue;
        final uri = Uri.tryParse(url);
        if (uri == null ||
            (uri.scheme != 'http' && uri.scheme != 'https') ||
            uri.host.isEmpty ||
            isOnionHost(uri.host) ||
            uri.userInfo.isNotEmpty) {
          continue;
        }
        final title = row['title'] is String ? row['title'] as String : '';
        final host = uri.host.toLowerCase();
        final titleLower = title.toLowerCase();
        final urlLower = url.toLowerCase();
        if (!titleLower.contains(q) &&
            !host.contains(q) &&
            !urlLower.contains(q)) {
          continue;
        }
        var score = base;
        if (host.startsWith(q) || host.startsWith('www.$q')) score += 40;
        if (titleLower.startsWith(q)) score += 30;
        if (host.contains(q)) score += 10;
        final at = row['at'] is num ? (row['at'] as num).toInt() : 0;
        scored.add((
          s: LocalSuggestion(
            title: title.isEmpty ? host : title,
            url: url,
            kind: kind,
          ),
          score: score,
          at: at,
        ));
      }
    }

    consider(bookmarks, LocalSuggestionKind.bookmark, 300);
    consider(dials, LocalSuggestionKind.speedDial, 200);
    consider(history, LocalSuggestionKind.history, 100);

    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return b.at.compareTo(a.at);
    });

    final seen = <String>{};
    final out = <LocalSuggestion>[];
    for (final e in scored) {
      if (!seen.add(e.s.url)) continue;
      out.add(e.s);
      if (out.length >= maxResults) break;
    }
    return out;
  }
}
