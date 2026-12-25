import 'dart:convert';

/// Bookmark import and export. Pure Dart so it is unit-tested without a device.
/// Formats:
/// - JSON: `{"format":"oxide-bookmarks","version":1,"bookmarks":[{url,title,folder,tags,at}]}`
/// - HTML: the Netscape bookmark format every major browser reads and writes.
/// - JSON trees: Firefox's bookmark backup (`children`/`uri`) and the
///   Chrome/Brave `Bookmarks` file (`roots`/`children`/`url`), folders kept.
/// Only http and https URLs are imported. Anything else (javascript, file, intent:) is dropped.
class BookmarkIo {
  BookmarkIo._();

  static const int maxImport = 5000;

  static String exportJson(List<Map<String, dynamic>> items, {DateTime? now}) {
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'oxide-bookmarks',
      'version': 1,
      'exported': (now ?? DateTime.now()).toUtc().toIso8601String(),
      'bookmarks': items.map(_normalise).toList(),
    });
  }

  static String exportHtml(List<Map<String, dynamic>> items) {
    final byFolder = <String, List<Map<String, dynamic>>>{};
    for (final raw in items) {
      final b = _normalise(raw);
      byFolder.putIfAbsent(b['folder'] as String, () => []).add(b);
    }
    final buf = StringBuffer()
      ..writeln('<!DOCTYPE NETSCAPE-Bookmark-file-1>')
      ..writeln('<!-- Exported by Oxide Browser. -->')
      ..writeln('<TITLE>Bookmarks</TITLE>')
      ..writeln('<H1>Bookmarks</H1>')
      ..writeln('<DL><p>');
    void writeItems(List<Map<String, dynamic>> list) {
      for (final b in list) {
        final at = ((b['at'] as num?)?.toInt() ?? 0) ~/ 1000;
        final tags = (b['tags'] as List).cast<String>();
        final tagAttr = tags.isEmpty ? '' : ' TAGS="${_esc(tags.join(','))}"';
        buf.writeln(
          '    <DT><A HREF="${_esc(b['url'] as String)}" ADD_DATE="$at"$tagAttr>${_esc(b['title'] as String)}</A>',
        );
      }
    }

    writeItems(byFolder.remove('') ?? const []);
    final folders = byFolder.keys.toList()..sort();
    for (final f in folders) {
      buf
        ..writeln('    <DT><H3>${_esc(f)}</H3>')
        ..writeln('    <DL><p>');
      writeItems(byFolder[f]!);
      buf.writeln('    </DL><p>');
    }
    buf.writeln('</DL><p>');
    return buf.toString();
  }

  /// Parses JSON (this app's format or a plain list) or Netscape HTML. Returns an empty list when nothing usable.
  static List<Map<String, dynamic>> parse(String text, {int? now}) {
    final trimmed = text.trimLeft();
    final stamp = now ?? DateTime.now().millisecondsSinceEpoch;
    final out = trimmed.startsWith('{') || trimmed.startsWith('[')
        ? _parseJson(trimmed, stamp)
        : _parseHtml(text, stamp);
    final seen = <String>{};
    final unique = <Map<String, dynamic>>[];
    for (final b in out) {
      if (seen.add(b['url'] as String)) unique.add(b);
      if (unique.length >= maxImport) break;
    }
    return unique;
  }

  static List<Map<String, dynamic>> _parseJson(String text, int stamp) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return [];
    }
    if (decoded is Map && decoded['roots'] is Map) {
      return _parseChromeTree(decoded['roots'] as Map, stamp);
    }
    if (decoded is Map && decoded['children'] is List) {
      final out = <Map<String, dynamic>>[];
      _walkFirefox(decoded, const [], stamp, out);
      return out;
    }
    final list = decoded is Map ? decoded['bookmarks'] : decoded;
    if (list is! List) return [];
    final out = <Map<String, dynamic>>[];
    for (final e in list) {
      if (e is! Map) continue;
      final b = _fromFields(
        url: '${e['url'] ?? ''}',
        title: '${e['title'] ?? ''}',
        folder: '${e['folder'] ?? ''}',
        tags: e['tags'] is List
            ? (e['tags'] as List).map((t) => '$t').toList()
            : const [],
        at: _atValue(e['at'], stamp),
      );
      if (b != null) out.add(b);
    }
    return out;
  }

  /// Firefox JSON backup: nested `children`; places carry `uri`,
  /// folders carry `title`. Root wrappers (menu/toolbar/unfiled/mobile)
  /// are not shown as folders. `dateAdded` is microseconds.
  static void _walkFirefox(
    Map node,
    List<String> folderPath,
    int stamp,
    List<Map<String, dynamic>> out,
  ) {
    final children = node['children'];
    if (children is! List) return;
    for (final child in children) {
      if (child is! Map) continue;
      final type = '${child['type'] ?? ''}';
      final uri = '${child['uri'] ?? ''}';
      if (uri.isNotEmpty && type != 'text/x-moz-place-container') {
        final micros = child['dateAdded'];
        final b = _fromFields(
          url: uri,
          title: '${child['title'] ?? ''}',
          folder: folderPath.join(' / '),
          tags: '${child['tags'] ?? ''}'.split(','),
          at: micros is num && micros > 0 ? micros ~/ 1000 : stamp,
        );
        if (b != null) out.add(b);
      } else if (child['children'] is List) {
        final title = '${child['title'] ?? ''}'.trim();
        final isRoot =
            child['root'] != null ||
            const {
              'menu',
              'toolbar',
              'unfiled',
              'mobile',
            }.contains('${child['guid'] ?? ''}');
        _walkFirefox(
          child,
          (title.isEmpty || isRoot) ? folderPath : [...folderPath, title],
          stamp,
          out,
        );
      }
    }
  }

  /// Chrome/Brave `Bookmarks` file: `roots.{bookmark_bar,other,synced}`
  /// trees of `{type: folder|url, name, url, children, date_added}`.
  /// `date_added` counts microseconds since 1601-01-01.
  static List<Map<String, dynamic>> _parseChromeTree(Map roots, int stamp) {
    final out = <Map<String, dynamic>>[];
    void walk(Map node, List<String> folderPath) {
      final children = node['children'];
      if (children is List) {
        for (final child in children) {
          if (child is! Map) continue;
          if ('${child['type'] ?? ''}' == 'folder') {
            final name = '${child['name'] ?? ''}'.trim();
            walk(child, name.isEmpty ? folderPath : [...folderPath, name]);
          } else {
            walk(child, folderPath);
          }
        }
        return;
      }
      final rawDate = int.tryParse('${node['date_added'] ?? ''}') ?? 0;
      // Chrome epoch (1601) microseconds -> Unix milliseconds.
      final at = rawDate > 11644473600000000
          ? (rawDate - 11644473600000000) ~/ 1000
          : stamp;
      final b = _fromFields(
        url: '${node['url'] ?? ''}',
        title: '${node['name'] ?? ''}',
        folder: folderPath.join(' / '),
        tags: const [],
        at: at,
      );
      if (b != null) out.add(b);
    }

    for (final key in const ['bookmark_bar', 'other', 'synced']) {
      final root = roots[key];
      if (root is Map) walk(root, const []);
    }
    return out;
  }

  static final _token = RegExp(
    r'<H3[^>]*>(.*?)</H3>|(<DL\b[^>]*>)|(</DL>)|<A\s([^>]*)>(.*?)</A>',
    caseSensitive: false,
    dotAll: true,
  );
  static final _attr = RegExp(
    r'''(\w+)\s*=\s*("([^"]*)"|'([^']*)'|([^\s>]+))''',
    caseSensitive: false,
  );

  static List<Map<String, dynamic>> _parseHtml(String text, int stamp) {
    final out = <Map<String, dynamic>>[];
    final stack =
        <String>[]; // folder names by nesting depth; '' for the root level
    var pendingFolder = '';
    for (final m in _token.allMatches(text)) {
      if (m.group(1) != null) {
        pendingFolder = _unesc(_stripTags(m.group(1)!)).trim();
      } else if (m.group(2) != null) {
        stack.add(pendingFolder);
        pendingFolder = '';
      } else if (m.group(3) != null) {
        if (stack.isNotEmpty) stack.removeLast();
      } else if (m.group(4) != null) {
        final attrs = <String, String>{};
        for (final a in _attr.allMatches(m.group(4)!)) {
          attrs[a.group(1)!.toLowerCase()] = _unesc(
            a.group(3) ?? a.group(4) ?? a.group(5) ?? '',
          );
        }
        final addDate = int.tryParse(attrs['add_date'] ?? '');
        final tags = (attrs['tags'] ?? '').split(',');
        final b = _fromFields(
          url: attrs['href'] ?? '',
          title: _unesc(_stripTags(m.group(5) ?? '')).trim(),
          folder: stack.lastWhere((f) => f.isNotEmpty, orElse: () => ''),
          tags: tags,
          at: addDate != null && addDate > 0 ? addDate * 1000 : stamp,
        );
        if (b != null) out.add(b);
      }
    }
    return out;
  }

  static Map<String, dynamic>? _fromFields({
    required String url,
    required String title,
    required String folder,
    required List<String> tags,
    required int at,
  }) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        // Onion addresses are never stored as bookmarks (Tor data
        // stays in Tor tabs; see DataStore.addHistory).
        uri.host.toLowerCase().endsWith('.onion') ||
        // Embedded credentials must never be stored, navigated to, or
        // re-exported (matching SyncEngine.isWebUrl).
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return {
      'url': uri.toString(),
      'title': title.isEmpty ? uri.host : title,
      'folder': folder.trim(),
      'tags': normaliseTags(tags),
      'at': at,
    };
  }

  /// Lowercase, trimmed, unique, non-empty. Keeps order of first appearance.
  static List<String> normaliseTags(Iterable<String> raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final t in raw) {
      final v = t.trim().toLowerCase();
      if (v.isNotEmpty && seen.add(v)) out.add(v);
    }
    return out;
  }

  static Map<String, dynamic> _normalise(Map<String, dynamic> raw) => {
    // Export never carries embedded credentials either: a stored row
    // that somehow holds userinfo is written without it.
    'url': _withoutUserInfo('${raw['url'] ?? ''}'),
    'title': '${raw['title'] ?? ''}',
    'folder': '${raw['folder'] ?? ''}',
    'tags': normaliseTags(
      raw['tags'] is List
          ? (raw['tags'] as List).map((t) => '$t')
          : const <String>[],
    ),
    'at': _atValue(raw['at'], 0),
  };

  /// An `at` value from an untrusted file or stored row: numbers and numeric strings are accepted, anything
  /// else falls back instead of throwing a TypeError that kills the whole import.
  static int _atValue(Object? v, int fallback) {
    if (v is num) return v.toInt();
    if (v is String) {
      return int.tryParse(v) ?? double.tryParse(v)?.toInt() ?? fallback;
    }
    return fallback;
  }

  static String _withoutUserInfo(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.userInfo.isEmpty) return url;
    return uri.replace(userInfo: '').toString();
  }

  static String _stripTags(String s) => s.replaceAll(RegExp(r'<[^>]*>'), '');

  static String _esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String _unesc(String s) => s
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&#x27;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');
}
