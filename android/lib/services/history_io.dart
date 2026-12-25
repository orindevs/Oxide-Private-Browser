import 'dart:convert';

/// History import from another browser's export file. Pure Dart.
///
/// Browsers have no built-in history file export, so the formats read
/// here are the ones that actually exist:
/// - Google Takeout `BrowserHistory.json`
///   (`{"Browser History": [{title, url, time_usec}]}`) — Chrome/Brave.
/// - A plain JSON list (or `{history|items|entries: [...]}`) of
///   `{url, title, at|time|timestamp|lastVisitTime|visitTime|date}`,
///   as history-export extensions write.
/// - CSV with a header row naming a `url` column (plus optional
///   `title` and a visit-time column), as those extensions also write.
///
/// Only http/https addresses are kept. Onion addresses, embedded
/// credentials and non-web schemes are dropped and counted in
/// [HistoryImport.skipped] — imported history lands in the standard
/// profile only, never in private or Tor tabs. Rows are de-duplicated
/// by address, newest visit winning, newest first, capped at
/// [maxImport] (the history store's own limit).
class HistoryImport {
  final List<Map<String, dynamic>> rows;
  final int skipped;
  final int duplicates;

  /// `takeout`, `json` or `csv`.
  final String format;

  const HistoryImport({
    required this.rows,
    required this.skipped,
    required this.duplicates,
    required this.format,
  });

  String get formatLabel => switch (format) {
    'takeout' => 'Google Takeout',
    'csv' => 'CSV',
    _ => 'JSON',
  };
}

class HistoryIo {
  HistoryIo._();

  static const int maxImport = 2000;

  /// Parses [text]; null when no known layout matches at all.
  static HistoryImport? parse(String text, {int? now}) {
    final stamp = now ?? DateTime.now().millisecondsSinceEpoch;
    final trimmed = text.trimLeft().replaceFirst('\uFEFF', '');
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      return _parseJson(trimmed, stamp);
    }
    return _parseCsv(text, stamp);
  }

  static HistoryImport? _parseJson(String text, int stamp) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return null;
    }
    var format = 'json';
    Object? list = decoded;
    if (decoded is Map) {
      if (decoded['Browser History'] is List) {
        format = 'takeout';
        list = decoded['Browser History'];
      } else {
        for (final key in const ['history', 'items', 'entries', 'visits']) {
          if (decoded[key] is List) {
            list = decoded[key];
            break;
          }
        }
      }
    }
    if (list is! List) return null;
    final raw = <Map<String, dynamic>>[];
    var skipped = 0;
    for (final e in list) {
      if (e is! Map) {
        skipped++;
        continue;
      }
      final row = _row(
        url: '${e['url'] ?? e['uri'] ?? ''}',
        title: '${e['title'] ?? e['name'] ?? ''}',
        at: _timeValue(
          e['time_usec'] ??
              e['at'] ??
              e['lastVisitTime'] ??
              e['visitTime'] ??
              e['timestamp'] ??
              e['time'] ??
              e['date'],
          stamp,
          micros: e['time_usec'] != null,
        ),
      );
      if (row == null) {
        skipped++;
      } else {
        raw.add(row);
      }
    }
    return _finish(raw, skipped, format);
  }

  static HistoryImport? _parseCsv(String text, int stamp) {
    final rows = _csvRows(text);
    if (rows.isEmpty) return null;
    final head = rows.first.map((c) => c.trim().toLowerCase()).toList();
    final urlCol = head.indexWhere(
      (h) => h == 'url' || h == 'uri' || h == 'address',
    );
    if (urlCol < 0) return null;
    final titleCol = head.indexWhere((h) => h == 'title' || h == 'name');
    final timeCol = head.indexWhere(
      (h) =>
          h.contains('visit') ||
          h == 'time' ||
          h == 'date' ||
          h == 'timestamp' ||
          h == 'at',
    );
    final raw = <Map<String, dynamic>>[];
    var skipped = 0;
    for (final r in rows.skip(1)) {
      if (r.length == 1 && r[0].trim().isEmpty) continue;
      String cell(int col) => col >= 0 && col < r.length ? r[col] : '';
      final row = _row(
        url: cell(urlCol),
        title: cell(titleCol),
        at: _timeValue(cell(timeCol), stamp),
      );
      if (row == null) {
        skipped++;
      } else {
        raw.add(row);
      }
    }
    return _finish(raw, skipped, 'csv');
  }

  static HistoryImport _finish(
    List<Map<String, dynamic>> raw,
    int skipped,
    String format,
  ) {
    final byUrl = <String, Map<String, dynamic>>{};
    var duplicates = 0;
    for (final row in raw) {
      final url = row['url'] as String;
      final existing = byUrl[url];
      if (existing == null) {
        byUrl[url] = row;
      } else {
        duplicates++;
        if ((row['at'] as int) > (existing['at'] as int)) byUrl[url] = row;
      }
    }
    final rows = byUrl.values.toList()
      ..sort((a, b) => (b['at'] as int).compareTo(a['at'] as int));
    return HistoryImport(
      rows: rows.take(maxImport).toList(),
      skipped: skipped,
      duplicates: duplicates,
      format: format,
    );
  }

  static Map<String, dynamic>? _row({
    required String url,
    required String title,
    required int at,
  }) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.host.toLowerCase().endsWith('.onion') ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    final cleanTitle = title.trim();
    return {
      'url': uri.toString(),
      'title': cleanTitle.isEmpty ? uri.host : cleanTitle,
      'at': at,
    };
  }

  /// A visit time from an untrusted file: ISO text, or a number in
  /// seconds / milliseconds / microseconds (Unix or Chrome's 1601
  /// epoch), told apart by magnitude. Anything unusable, in the
  /// future, or before 2000 falls back to [stamp] (import time) so a
  /// bad clock in the file cannot pin rows to the top forever.
  static int _timeValue(Object? v, int stamp, {bool micros = false}) {
    int? ms;
    if (v is num) {
      ms = _epochToMs(v.toDouble(), micros: micros);
    } else if (v is String && v.trim().isNotEmpty) {
      final n = double.tryParse(v.trim());
      ms = n != null
          ? _epochToMs(n, micros: micros)
          : DateTime.tryParse(v.trim())?.millisecondsSinceEpoch;
    }
    if (ms == null || ms < 946684800000 || ms > stamp + 86400000) {
      return stamp;
    }
    return ms;
  }

  static int _epochToMs(double v, {required bool micros}) {
    if (micros) return (v / 1000).round();
    // Chrome epoch microseconds (since 1601) are ~1.3e16 today.
    if (v > 1e15) return ((v - 11644473600000000) / 1000).round();
    if (v > 1e14) return (v / 1000).round(); // Unix microseconds
    if (v > 1e11) return v.round(); // Unix milliseconds
    return (v * 1000).round(); // Unix seconds
  }

  /// RFC 4180 style rows; an unterminated quote just ends the file
  /// (history rows are best-effort, unlike password CSVs).
  static List<List<String>> _csvRows(String text) {
    final src = text.startsWith('\uFEFF') ? text.substring(1) : text;
    final rows = <List<String>>[];
    var row = <String>[];
    final field = StringBuffer();
    var inQuotes = false;
    var i = 0;
    while (i < src.length) {
      final c = src[i];
      if (inQuotes) {
        if (c == '"') {
          if (i + 1 < src.length && src[i + 1] == '"') {
            field.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field.write(c);
        }
      } else if (c == '"' && field.isEmpty) {
        inQuotes = true;
      } else if (c == ',') {
        row.add(field.toString());
        field.clear();
      } else if (c == '\r' || c == '\n') {
        row.add(field.toString());
        field.clear();
        rows.add(row);
        row = <String>[];
        if (c == '\r' && i + 1 < src.length && src[i + 1] == '\n') i++;
      } else {
        field.write(c);
      }
      i++;
    }
    if (field.isNotEmpty || row.isNotEmpty) {
      row.add(field.toString());
      rows.add(row);
    }
    return rows;
  }
}
