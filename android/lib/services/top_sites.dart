/// Local Top Sites: frecency-ranked hosts from on-device history only.
/// Never leaves the phone; private/onion history is never recorded, and
/// .onion/non-http rows are excluded defensively.
class TopSite {
  final String host;
  final String url;
  final String title;
  final int visits;
  const TopSite(this.host, this.url, this.title, this.visits);

  /// What the Home tile shows: the website/page name when history has a
  /// real title, otherwise the domain. Long titles are truncated with an
  /// ellipsis (the tile also ellipsizes to two lines).
  String get displayName {
    final name = _cleanTopSiteTitle(title);
    if (name.isEmpty || _titleLooksLikeAddress(name, host)) return host;
    const maxLength = 42;
    final runes = name.runes.toList();
    if (runes.length <= maxLength) return name;
    var shortened = String.fromCharCodes(runes.take(maxLength - 1)).trimRight();
    final lastSpace = shortened.lastIndexOf(' ');
    // Prefer a word boundary when one is reasonably close to the limit.
    if (lastSpace >= maxLength ~/ 2) {
      shortened = shortened.substring(0, lastSpace).trimRight();
    }
    return '$shortened…';
  }
}

String _cleanTopSiteTitle(String value) => value
    .replaceAll(RegExp(r'[\u0000-\u001F\u007F]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

bool _titleLooksLikeAddress(String title, String host) {
  final lower = title.toLowerCase();
  return lower == host ||
      lower == 'www.$host' ||
      lower.contains('://') ||
      lower.startsWith('www.');
}

List<TopSite> rankTopSites(
  List<Map<String, dynamic>> history, {
  int limit = 8,
  Set<String> excludeHosts = const {},
  int? nowMs,
}) {
  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final byHost =
      <
        String,
        ({
          double score,
          int visits,
          String url,
          String title,
          int titleAt,
          bool titleIsRoot,
          int at,
        })
      >{};
  for (final row in history) {
    final url = row['url']?.toString() ?? '';
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      continue;
    }
    var host = uri.host.toLowerCase();
    if (host.isEmpty || host.endsWith('.onion')) continue;
    if (host.startsWith('www.')) host = host.substring(4);
    if (excludeHosts.contains(host)) continue;
    final at = row['at'] is num ? (row['at'] as num).toInt() : 0;
    final ageDays = at <= 0 ? 365.0 : (now - at) / 86400000.0;
    // Recency decay: today=1, week~0.5, month~0.2.
    final weight = 1.0 / (1.0 + (ageDays < 0 ? 0 : ageDays) / 7.0);
    final prev = byHost[host];
    // Pick the name to show: a homepage title ("Wikipedia") beats a deep
    // page title ("Some article - Wikipedia"); within the same kind the
    // most recent title wins. Empty/address-like titles never replace a
    // real one, whatever order history rows arrive in.
    final candidate = _cleanTopSiteTitle(row['title']?.toString() ?? '');
    final candidateIsRoot = uri.path.isEmpty || uri.path == '/';
    var title = prev?.title ?? '';
    var titleAt = prev?.titleAt ?? -1;
    var titleIsRoot = prev?.titleIsRoot ?? false;
    if (candidate.isNotEmpty && !_titleLooksLikeAddress(candidate, host)) {
      final take =
          title.isEmpty ||
          (candidateIsRoot && !titleIsRoot) ||
          (candidateIsRoot == titleIsRoot && at >= titleAt);
      if (take) {
        title = candidate;
        titleAt = at;
        titleIsRoot = candidateIsRoot;
      }
    }
    byHost[host] = (
      score: (prev?.score ?? 0) + weight,
      visits: (prev?.visits ?? 0) + 1,
      url: (prev == null || at >= prev.at) ? 'https://$host/' : prev.url,
      title: title.isEmpty ? host : title,
      titleAt: titleAt,
      titleIsRoot: titleIsRoot,
      at: at > (prev?.at ?? 0) ? at : (prev?.at ?? 0),
    );
  }
  final entries = byHost.entries.toList()
    ..sort((a, b) {
      final s = b.value.score.compareTo(a.value.score);
      return s != 0 ? s : b.value.at.compareTo(a.value.at);
    });
  return entries
      .take(limit)
      .map((e) => TopSite(e.key, e.value.url, e.value.title, e.value.visits))
      .toList();
}
