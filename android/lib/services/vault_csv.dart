import 'dart:convert';

import 'login_capture.dart';
import 'vault_store.dart';

/// Result of reading a plain CSV from another manager.
class VaultCsvImport {
  /// `oxide`, `browser` or `bitwarden`.
  final String format;
  final List<({String site, String username, String password})> rows;
  final int skipped;

  /// Rows dropped because the same site+username appeared again later
  /// in the file (the later row wins, as it would on apply).
  final int duplicates;

  const VaultCsvImport({
    required this.format,
    required this.rows,
    required this.skipped,
    this.duplicates = 0,
  });

  /// Name shown to the user for the detected layout.
  String get formatLabel => switch (format) {
    'bitwarden' => 'Bitwarden',
    'browser' => 'Chrome, Brave or Firefox',
    _ => 'Oxide',
  };
}

/// CSV for login export and import. The CSV is never written to disk unencrypted:
/// the export screen encrypts it first (VaultTransfer.kt). Pure Dart, unit-tested.
class VaultCsv {
  VaultCsv._();

  static const String header = 'site,username,password';
  static const int maxRows = 5000;

  static String encode(List<VaultEntry> entries) {
    final buf = StringBuffer()
      ..write(header)
      ..write('\r\n');
    for (final e in entries) {
      buf
        ..write(_field(e.site))
        ..write(',')
        ..write(_field(e.username))
        ..write(',')
        ..write(_field(e.password))
        ..write('\r\n');
    }
    return buf.toString();
  }

  /// Spreadsheet formula leaders. A field starting with one of these
  /// (after optional whitespace, which spreadsheets trim) can execute
  /// as a formula when the decrypted export is opened in Excel/Sheets.
  static final RegExp _formulaLeader = RegExp(r'^[\s]*[=+\-@\t\r]');

  /// True when [v] would be read as a formula, or already carries the
  /// protective apostrophe [encode] adds (so decoding stays exact).
  static bool _needsFormulaGuard(String v) =>
      _formulaLeader.hasMatch(v) ||
      (v.startsWith("'") && _formulaLeader.hasMatch(v.substring(1)));

  /// Removes the one protective apostrophe [encode] added. Only ever
  /// applied to Oxide-format rows, never to another manager's export.
  static String _stripFormulaGuard(String v) =>
      v.startsWith("'") && _needsFormulaGuard(v.substring(1))
      ? v.substring(1)
      : v;

  static String _field(String raw) {
    // Neutralise formula injection with a leading apostrophe, the
    // spreadsheet convention for "treat as text". _stripFormulaGuard
    // removes exactly this prefix on Oxide import, so a password that
    // genuinely starts with `=` (or `'=`) round-trips unchanged.
    final v = _needsFormulaGuard(raw) ? "'$raw" : raw;
    if (!v.contains(',') &&
        !v.contains('"') &&
        !v.contains('\n') &&
        !v.contains('\r')) {
      return v;
    }
    return '"${v.replaceAll('"', '""')}"';
  }

  /// Parses an export. Rows without a usable site or a password are skipped, and
  /// sites are normalised to origin keys so an imported login can match
  /// a page; a canonical legacy bare-host site stays legacy (see [LoginCapture]).
  /// Throws [FormatException] when the header is wrong, a row has the wrong
  /// number of fields, or there are too many rows.
  static List<({String site, String username, String password})> decode(
    String text,
  ) {
    final rows = _parse(text);
    if (rows.isEmpty) throw const FormatException('empty');
    final head = rows.first.map((c) => c.trim().toLowerCase()).toList();
    if (head.length != 3 ||
        head[0] != 'site' ||
        head[1] != 'username' ||
        head[2] != 'password') {
      throw const FormatException('header');
    }
    final body = rows
        .skip(1)
        .where((r) => !(r.length == 1 && r[0].isEmpty))
        .toList();
    if (body.length > maxRows) throw const FormatException('too_many');
    final out = <({String site, String username, String password})>[];
    for (final r in body) {
      if (r.length != 3) throw const FormatException('fields');
      final rawSite = _stripFormulaGuard(r[0].trim());
      final password = _stripFormulaGuard(r[2]);
      if (rawSite.isEmpty || password.isEmpty) continue;
      final site = LoginCapture.isLegacySiteKey(rawSite)
          ? rawSite
          : LoginCapture.originFromInput(rawSite);
      if (site == null) continue;
      out.add((
        site: site,
        username: _stripFormulaGuard(r[1].trim()),
        password: password,
      ));
    }
    return out;
  }

  /// Reads a plain CSV from another password manager. Three layouts are understood:
  /// - `oxide`: site,username,password (our own export header, without encryption)
  /// - `browser`: url,username,password, optionally with name first (Chrome, Brave, Firefox)
  /// - `bitwarden`: login_uri,login_username,login_password, optionally with a type column
  /// Rows that are not logins (no URL, no password, Bitwarden notes or cards) are counted in
  /// [skipped] and never imported. Throws [FormatException] when no layout matches.
  static VaultCsvImport decodeImport(String text) {
    final src = text.startsWith('\uFEFF') ? text.substring(1) : text;
    // Bitwarden's JSON export ({items: [{type: 1, login: {...}}]}).
    // Firefox's logins.json holds encrypted fields and cannot be read;
    // it falls through to the CSV header check and is refused plainly.
    if (src.trimLeft().startsWith('{')) return _decodeBitwardenJson(src);
    final rows = _parse(src);
    if (rows.isEmpty) throw const FormatException('empty');
    final head = rows.first.map((c) => c.trim().toLowerCase()).toList();
    int col(String name) => head.indexOf(name);

    final String format;
    final int siteCol;
    final int userCol;
    final int passCol;
    final int typeCol;
    if (head.length == 3 &&
        head[0] == 'site' &&
        head[1] == 'username' &&
        head[2] == 'password') {
      format = 'oxide';
      siteCol = 0;
      userCol = 1;
      passCol = 2;
      typeCol = -1;
    } else if (col('login_uri') >= 0 &&
        col('login_username') >= 0 &&
        col('login_password') >= 0) {
      format = 'bitwarden';
      siteCol = col('login_uri');
      userCol = col('login_username');
      passCol = col('login_password');
      typeCol = col('type');
    } else if (col('url') >= 0 &&
        col('username') >= 0 &&
        col('password') >= 0) {
      format = 'browser';
      siteCol = col('url');
      userCol = col('username');
      passCol = col('password');
      typeCol = -1;
    } else {
      throw const FormatException('header');
    }

    final body = rows
        .skip(1)
        .where((r) => !(r.length == 1 && r[0].isEmpty))
        .toList();
    if (body.length > maxRows) throw const FormatException('too_many');
    final out = <({String site, String username, String password})>[];
    var skipped = 0;
    for (final r in body) {
      if (siteCol >= r.length || userCol >= r.length || passCol >= r.length) {
        skipped++;
        continue;
      }
      if (typeCol >= 0 && typeCol < r.length) {
        final type = r[typeCol].trim().toLowerCase();
        if (type.isNotEmpty && type != 'login') {
          skipped++;
          continue;
        }
      }
      final password = format == 'oxide'
          ? _stripFormulaGuard(r[passCol])
          : r[passCol];
      if (password.isEmpty) {
        skipped++;
        continue;
      }
      // Bitwarden can hold several URIs in one cell, one per line.
      // Every line is tried, not just the first: an unusable first URI (an
      // android:// app link, say) must not discard a login whose later URI is
      // a web address, and each distinct usable site gets its own row so the
      // login fills on every site the user listed for it. Sites are origin
      // keys; an http URI is upgraded to its https origin,
      // never imported as fillable on plain http. An Oxide export's legacy
      // bare-host site stays legacy.
      final sites = <String>{};
      for (final line in r[siteCol].split(RegExp(r'[\r\n]'))) {
        final rawSite = format == 'oxide'
            ? _stripFormulaGuard(line.trim())
            : line.trim();
        if (rawSite.isEmpty) continue;
        final site =
            (format == 'oxide' && LoginCapture.isLegacySiteKey(rawSite))
            ? rawSite
            : LoginCapture.originFromInput(rawSite);
        if (site != null) sites.add(site);
      }
      if (sites.isEmpty) {
        skipped++;
        continue;
      }
      for (final site in sites) {
        out.add((
          site: site,
          username: format == 'oxide'
              ? _stripFormulaGuard(r[userCol].trim())
              : r[userCol].trim(),
          password: password,
        ));
        if (out.length > maxRows) throw const FormatException('too_many');
      }
    }
    return _deduped(format, out, skipped);
  }

  /// Same site+username twice in one file: the later row wins and the
  /// earlier counts as a duplicate, so the preview count is the count
  /// that will actually be applied.
  static VaultCsvImport _deduped(
    String format,
    List<({String site, String username, String password})> rows,
    int skipped,
  ) {
    final byKey = <String, ({String site, String username, String password})>{};
    var duplicates = 0;
    for (final r in rows) {
      final key = '${r.site}\n${r.username}';
      if (byKey.containsKey(key)) duplicates++;
      byKey[key] = r;
    }
    return VaultCsvImport(
      format: format,
      rows: byKey.values.toList(),
      skipped: skipped,
      duplicates: duplicates,
    );
  }

  static VaultCsvImport _decodeBitwardenJson(String text) {
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const FormatException('header');
    }
    final items = decoded is Map ? decoded['items'] : null;
    if (items is! List) throw const FormatException('header');
    if (items.length > maxRows) throw const FormatException('too_many');
    final out = <({String site, String username, String password})>[];
    var skipped = 0;
    for (final item in items) {
      if (item is! Map || item['type'] != 1 || item['login'] is! Map) {
        skipped++;
        continue;
      }
      final login = item['login'] as Map;
      final password = '${login['password'] ?? ''}';
      if (password.isEmpty) {
        skipped++;
        continue;
      }
      final sites = <String>{};
      final uris = login['uris'];
      if (uris is List) {
        for (final u in uris) {
          if (u is Map) {
            final site = LoginCapture.originFromInput('${u['uri'] ?? ''}');
            if (site != null) sites.add(site);
          }
        }
      }
      if (sites.isEmpty) {
        skipped++;
        continue;
      }
      for (final site in sites) {
        out.add((
          site: site,
          username: '${login['username'] ?? ''}'.trim(),
          password: password,
        ));
        if (out.length > maxRows) throw const FormatException('too_many');
      }
    }
    return _deduped('bitwarden', out, skipped);
  }

  /// RFC 4180 style: quoted fields may hold commas, line breaks and doubled quotes.
  static List<List<String>> _parse(String text) {
    final rows = <List<String>>[];
    var row = <String>[];
    final field = StringBuffer();
    var inQuotes = false;
    var i = 0;
    while (i < text.length) {
      final c = text[i];
      if (inQuotes) {
        if (c == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            field.write('"');
            i += 2;
            continue;
          }
          inQuotes = false;
        } else {
          field.write(c);
        }
      } else if (c == '"') {
        if (field.isNotEmpty) throw const FormatException('quote');
        inQuotes = true;
      } else if (c == ',') {
        row.add(field.toString());
        field.clear();
      } else if (c == '\r' || c == '\n') {
        row.add(field.toString());
        field.clear();
        rows.add(row);
        row = <String>[];
        if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      } else {
        field.write(c);
      }
      i++;
    }
    if (inQuotes) throw const FormatException('unterminated');
    if (field.isNotEmpty || row.isNotEmpty) {
      row.add(field.toString());
      rows.add(row);
    }
    return rows;
  }
}
