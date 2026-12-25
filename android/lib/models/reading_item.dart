import 'batch_b_models.dart';

/// One saved Reading List entry: URL + title first; extracted article
/// JSON attaches later when Reader extraction provides it.
class ReadingItem {
  const ReadingItem({
    required this.url,
    required this.title,
    required this.savedAt,
    this.readAt,
    this.articleJson,
  });

  final String url;
  final String title;
  final int savedAt;
  final int? readAt;
  final String? articleJson;

  bool get isRead => readAt != null;
  String get host => Uri.tryParse(url)?.host ?? '';

  static const int maxArticleChars = 120000;

  static bool isSaveableUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    if (uri.host.isEmpty || isOnionHost(uri.host)) return false;
    return true;
  }

  Map<String, dynamic> toJson() => {
    'url': url,
    'title': title,
    'at': savedAt,
    if (readAt != null) 'readAt': readAt,
    if (articleJson != null && articleJson!.length <= maxArticleChars)
      'article': articleJson,
  };

  static ReadingItem? tryFromJson(Map<String, dynamic> e) {
    final url = '${e['url'] ?? ''}'.trim();
    if (!isSaveableUrl(url)) return null;
    int atOf(Object? v) =>
        v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? 0 : 0);
    final article = e['article'];
    return ReadingItem(
      url: url,
      title: '${e['title'] ?? ''}'.trim(),
      savedAt: atOf(e['at']),
      readAt: e['readAt'] == null ? null : atOf(e['readAt']),
      articleJson: article is String && article.length <= maxArticleChars
          ? article
          : null,
    );
  }
}
