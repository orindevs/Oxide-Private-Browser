import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'local_store_crypto.dart';

/// File-only userscripts. Scripts come from a file the user picks. Oxide never downloads them.
/// Each script runs only on pages its @match / @include lines name, and never on private or onion tabs.
class Userscript {
  final String id;
  final String name;
  final String version;
  final List<String> matches;
  final List<String> includes;
  final List<String> excludes;
  final bool documentEnd;

  /// `@noframes`: run in the top frame only, never in iframes.
  final bool noframes;
  final String code;
  final bool enabled;

  const Userscript({
    required this.id,
    required this.name,
    required this.version,
    required this.matches,
    required this.includes,
    required this.excludes,
    required this.documentEnd,
    this.noframes = false,
    required this.code,
    this.enabled = true,
  });

  Userscript copyWith({bool? enabled}) => Userscript(
    id: id,
    name: name,
    version: version,
    matches: matches,
    includes: includes,
    excludes: excludes,
    documentEnd: documentEnd,
    noframes: noframes,
    code: code,
    enabled: enabled ?? this.enabled,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'matches': matches,
    'includes': includes,
    'excludes': excludes,
    'documentEnd': documentEnd,
    'noframes': noframes,
    'code': code,
    'enabled': enabled,
  };

  static Userscript? fromJson(Map<String, dynamic> j) {
    try {
      List<String> strings(String k) =>
          (j[k] as List? ?? const []).whereType<String>().toList();
      return Userscript(
        id: j['id'] as String,
        name: j['name'] as String,
        version: j['version'] as String? ?? '',
        matches: strings('matches'),
        includes: strings('includes'),
        excludes: strings('excludes'),
        documentEnd: j['documentEnd'] == true,
        noframes: j['noframes'] == true,
        code: j['code'] as String,
        enabled: j['enabled'] != false,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Parsed `// ==UserScript==` block. Throws [FormatException] with a short reason code.
class UserscriptHeader {
  final String name;
  final String version;
  final List<String> matches;
  final List<String> includes;
  final List<String> excludes;
  final bool documentEnd;
  final bool noframes;

  const UserscriptHeader({
    required this.name,
    required this.version,
    required this.matches,
    required this.includes,
    required this.excludes,
    required this.documentEnd,
    this.noframes = false,
  });

  static final RegExp _line = RegExp(r'^\s*//\s*@([A-Za-z-]+)\s*(.*)$');

  static UserscriptHeader parse(String code) {
    final start = code.indexOf('// ==UserScript==');
    final end = code.indexOf('// ==/UserScript==');
    if (start < 0 || end < 0 || end < start) {
      throw const FormatException('no_header');
    }
    String? name;
    var version = '';
    final matches = <String>[];
    final includes = <String>[];
    final excludes = <String>[];
    var documentEnd = false;
    var noframes = false;
    for (final raw in code.substring(start, end).split('\n')) {
      final m = _line.firstMatch(raw.trimRight());
      if (m == null) continue;
      final key = m.group(1)!.toLowerCase();
      final value = m.group(2)!.trim();
      switch (key) {
        case 'name':
          name = value;
        case 'version':
          version = value;
        case 'match':
          if (value.isNotEmpty) matches.add(value);
        case 'include':
          if (value.isNotEmpty) includes.add(value);
        case 'exclude':
        case 'exclude-match':
          if (value.isNotEmpty) excludes.add(value);
        case 'noframes':
          noframes = true;
        case 'run-at':
          documentEnd = value == 'document-end' || value == 'document-idle';
      }
    }
    if (name == null || name.isEmpty) throw const FormatException('no_name');
    if (matches.isEmpty && includes.isEmpty) {
      throw const FormatException('no_match');
    }
    return UserscriptHeader(
      name: name,
      version: version,
      matches: matches,
      includes: includes,
      excludes: excludes,
      documentEnd: documentEnd,
      noframes: noframes,
    );
  }
}

/// Turns @match / @include / @exclude patterns into regular-expression sources.
class UserscriptMatch {
  UserscriptMatch._();

  static const int maxBytes = 512 * 1024;
  static const int maxScripts = 20;

  static final RegExp _matchPattern = RegExp(
    r'^(\*|https?|file|ftp)://(\*|\*\.[^/*]+|[^/*]+)(/.*)$',
  );

  static String _escape(String s) => s.replaceAllMapped(
    RegExp(r'[\\.+?()|\[\]{}^$]'),
    (m) => '\\${m.group(0)}',
  );

  static String _glob(String s) {
    final b = StringBuffer();
    for (final ch in s.split('')) {
      b.write(ch == '*' ? '.*' : _escape(ch));
    }
    return b.toString();
  }

  /// `@match` pattern to a regular expression source. Null when the pattern is not valid.
  static String? fromMatch(String pattern) {
    if (pattern == '<all_urls>') return r'^https?://.*$';
    final m = _matchPattern.firstMatch(pattern);
    if (m == null) return null;
    final scheme = m.group(1)! == '*' ? 'https?' : _escape(m.group(1)!);
    var host = m.group(2)!;
    // A pattern may name a port (https://example.com:8443/*); without one, any
    // port matches, so a script for example.com also runs on example.com:8443.
    var portSrc = r'(?::\d+)?';
    final portAt = host.lastIndexOf(':');
    if (portAt > 0 && !host.endsWith(']')) {
      final port = host.substring(portAt + 1);
      if (!RegExp(r'^\d+$').hasMatch(port)) return null;
      host = host.substring(0, portAt);
      portSrc = ':$port';
    }
    final hostSrc = host == '*'
        ? '[^/:]+'
        : host.startsWith('*.')
        ? '(?:[^/]+\\.)?${_escape(host.substring(2))}'
        : _escape(host);
    return '^$scheme://$hostSrc$portSrc${_glob(m.group(3)!)}\$';
  }

  /// `@include` glob (only `*` is special). Null for /regex/ forms, which are not supported.
  static String? fromInclude(String glob) {
    if (glob.startsWith('/') && glob.endsWith('/') && glob.length > 1) {
      return null;
    }
    return '^${_glob(glob)}\$';
  }

  static List<String> sources(List<String> matches, List<String> includes) {
    final out = <String>[];
    for (final m in matches) {
      final s = fromMatch(m);
      if (s != null) out.add(s);
    }
    for (final i in includes) {
      final s = fromInclude(i);
      if (s != null) out.add(s);
    }
    return out;
  }

  /// `@exclude` / `@exclude-match` patterns. A value that is a valid `@match`
  /// pattern keeps match-pattern meaning; anything else is an include-style
  /// glob (`*example.com/private*`), which used to be dropped silently, so the
  /// script ran on the very pages it excluded. Unsupported /regex/ forms give
  /// a shorter list than the input; install refuses those (see below) rather
  /// than run the script unexcluded.
  static List<String> excludeSources(List<String> excludes) {
    final out = <String>[];
    for (final e in excludes) {
      final s = fromMatch(e) ?? fromInclude(e);
      if (s != null) out.add(s);
    }
    return out;
  }
}

/// One page-start script that runs every enabled userscript whose rules match the page.
/// Each script runs inside `new Function`, so a broken script only fails by itself.
class UserscriptBundle {
  UserscriptBundle._();

  static String build(List<Userscript> scripts) {
    final active = scripts.where((s) => s.enabled).toList();
    if (active.isEmpty) return '';
    final buf = StringBuffer()
      ..writeln('(function () {')
      ..writeln('  if (location.protocol.indexOf("http") !== 0) return;')
      ..writeln('  var url = location.href;')
      ..writeln('  function hit(list) {')
      ..writeln(
        '    for (var i = 0; i < list.length; i++) { if (new RegExp(list[i]).test(url)) return true; }',
      )
      ..writeln('    return false;')
      ..writeln('  }');
    for (final s in active) {
      final inc = UserscriptMatch.sources(s.matches, s.includes);
      if (inc.isEmpty) continue;
      final exc = UserscriptMatch.excludeSources(s.excludes);
      // A stored script whose exclude cannot be compiled (installed before
      // install refused those) does not run at all, rather than unexcluded.
      if (exc.length != s.excludes.length) continue;
      final run =
          'try { (new Function(${jsonEncode(s.code)}))(); } catch (e) { }';
      final frameGuard = s.noframes ? 'window.top === window && ' : '';
      buf
        ..writeln(
          '  if (${frameGuard}hit(${jsonEncode(inc)}) && !hit(${jsonEncode(exc)})) {',
        )
        ..writeln(
          s.documentEnd
              ? "    document.addEventListener('DOMContentLoaded', function () { $run });"
              : '    $run',
        )
        ..writeln('  }');
    }
    buf.writeln('})();');
    return buf.toString();
  }
}

/// Saved userscripts. The list is kept in memory so the page-start script can be built without waiting.
class UserscriptStore {
  UserscriptStore._();

  static const String _key = 'userscripts_v1';
  static List<Userscript> current = const [];

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = await LocalStoreCrypto.readPlain(prefs, _key);
    if (raw == null) {
      current = const [];
      return;
    }
    try {
      final list = jsonDecode(raw) as List;
      current = list
          .whereType<Map>()
          .map((m) => Userscript.fromJson(Map<String, dynamic>.from(m)))
          .whereType<Userscript>()
          .toList();
    } catch (_) {
      current = const [];
    }
  }

  static Future<void> _save(List<Userscript> next) async {
    current = next;
    final prefs = await SharedPreferences.getInstance();
    await LocalStoreCrypto.writePlain(
      prefs,
      _key,
      jsonEncode(next.map((s) => s.toJson()).toList()),
    );
  }

  /// Validates a script file and saves it. Returns null on success, else a reason code.
  /// A script with the same name replaces the earlier copy.
  static Future<String?> install(String code, {required int id}) async {
    if (code.length > UserscriptMatch.maxBytes) return 'too_large';
    final UserscriptHeader header;
    try {
      header = UserscriptHeader.parse(code);
    } on FormatException catch (e) {
      return e.message;
    }
    // A header whose patterns all fail to compile would install and never run.
    if (UserscriptMatch.sources(header.matches, header.includes).isEmpty) {
      return 'no_match';
    }
    // An exclude we cannot compile must not be dropped: the script would run
    // on pages its author excluded. Refuse the install instead.
    if (UserscriptMatch.excludeSources(header.excludes).length !=
        header.excludes.length) {
      return 'bad_exclude';
    }
    final next = List<Userscript>.from(current);
    final same = next.indexWhere((s) => s.name == header.name);
    if (same < 0 && next.length >= UserscriptMatch.maxScripts) {
      return 'too_many';
    }
    final script = Userscript(
      id: same >= 0 ? next[same].id : '$id',
      name: header.name,
      version: header.version,
      matches: header.matches,
      includes: header.includes,
      excludes: header.excludes,
      documentEnd: header.documentEnd,
      noframes: header.noframes,
      code: code,
      enabled: same >= 0 ? next[same].enabled : true,
    );
    if (same >= 0) {
      next[same] = script;
    } else {
      next.add(script);
    }
    await _save(next);
    return null;
  }

  static Future<void> setEnabled(String id, bool enabled) => _save(
    current.map((s) => s.id == id ? s.copyWith(enabled: enabled) : s).toList(),
  );

  static Future<void> remove(String id) =>
      _save(current.where((s) => s.id != id).toList());
}
