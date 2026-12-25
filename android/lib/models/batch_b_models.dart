// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

/// Models: archived tabs and local page archives.
/// Both are standard-tab only, local-only records. Private/onion URLs are
/// refused here (not just hidden in the UI), so no caller can persist a
/// private or onion visit by mistake.

/// True for an onion host, however it is written: any case, with or
/// without trailing dots (`name.onion.` is the same onion name and must
/// never slip into a standard-tab store or a direct lookup).
bool isOnionHost(String host) {
  var h = host.trim().toLowerCase();
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  return h == 'onion' || h.endsWith('.onion');
}

/// True when [url] points at an onion host (see [isOnionHost]).
bool isOnionAddress(String url) {
  final uri = Uri.tryParse(url.trim());
  return uri != null && isOnionHost(uri.host);
}

bool isArchivableUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  if (uri.host.isEmpty || isOnionHost(uri.host)) {
    return false;
  }
  return true;
}

/// Tokenised tab search: every whitespace-separated token must match the
/// title, URL or host (case-insensitive). An empty query matches all.
bool tabSearchMatches({
  required String title,
  required String url,
  required String host,
  required String query,
}) {
  final tokens = query
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty);
  final haystack =
      '${title.toLowerCase()}\n${url.toLowerCase()}\n'
      '${host.toLowerCase()}';
  return tokens.every(haystack.contains);
}

/// A standard tab the user archived: closed, but kept locally to restore.
class ArchivedTab {
  const ArchivedTab({
    required this.url,
    required this.title,
    required this.archivedAt,
    this.containerSlot,
  });

  final String url;
  final String title;
  final int archivedAt;
  final int? containerSlot;

  String get host => Uri.tryParse(url)?.host ?? '';

  bool matches(String query) =>
      tabSearchMatches(title: title, url: url, host: host, query: query);

  Map<String, dynamic> toJson() => {
    'url': url,
    'title': title,
    'at': archivedAt,
    if (containerSlot != null) 'slot': containerSlot,
  };

  static ArchivedTab? tryFromJson(Map<String, dynamic> e) {
    final url = '${e['url'] ?? ''}'.trim();
    if (!isArchivableUrl(url)) return null;
    int atOf(Object? v) =>
        v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? 0 : 0);
    final slot = e['slot'];
    return ArchivedTab(
      url: url,
      title: '${e['title'] ?? ''}'.trim(),
      archivedAt: atOf(e['at']),
      containerSlot: slot is num && slot.toInt() >= 0 && slot.toInt() < 5
          ? slot.toInt()
          : null,
    );
  }
}

/// A page saved locally as text + sanitised HTML. The HTML is never
/// rendered in a web view (that would re-run the page and re-contact
/// trackers); it is shown as text and can be exported to a file.
class PageArchive {
  const PageArchive({
    required this.id,
    required this.url,
    required this.title,
    required this.savedAt,
    required this.text,
    required this.html,
  });

  final String id;
  final String url;
  final String title;
  final int savedAt;
  final String text;
  final String html;

  static const int maxTextChars = 120000;
  static const int maxHtmlChars = 300000;

  String get host => Uri.tryParse(url)?.host ?? '';

  String get excerpt {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= 160 ? flat : '${flat.substring(0, 160)}…';
  }

  bool matches(String query) =>
      tabSearchMatches(title: title, url: url, host: host, query: query) ||
      text.toLowerCase().contains(query.trim().toLowerCase());

  static String cap(String s, int n) => s.length <= n ? s : s.substring(0, n);

  Map<String, dynamic> toJson() => {
    'id': id,
    'url': url,
    'title': title,
    'at': savedAt,
    'text': cap(text, maxTextChars),
    'html': cap(html, maxHtmlChars),
  };

  static PageArchive? tryFromJson(Map<String, dynamic> e) {
    final url = '${e['url'] ?? ''}'.trim();
    if (!isArchivableUrl(url)) return null;
    final text = e['text'] is String ? e['text'] as String : '';
    final html = e['html'] is String ? e['html'] as String : '';
    if (text.isEmpty && html.isEmpty) return null;
    int atOf(Object? v) =>
        v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? 0 : 0);
    final at = atOf(e['at']);
    return PageArchive(
      id: '${e['id'] ?? ''}'.isEmpty ? '$at-$url' : '${e['id']}',
      url: url,
      title: '${e['title'] ?? ''}'.trim(),
      savedAt: at,
      text: cap(text, maxTextChars),
      html: cap(html, maxHtmlChars),
    );
  }
}
