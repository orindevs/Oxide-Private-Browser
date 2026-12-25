import 'package:flutter/foundation.dart';

/// The in-app diagnostic console: the pure rules behind the Debug logs screen, the live HUD and the
/// report. No widgets and no platform calls here, so these rules are unit-tested.
/// Zero-PII: nothing in this file builds an address. Lines come from the native log, which already removes URLs and
/// host names ([DebugLog.redact]); [redactForLog] is applied again before a line leaves Dart or enters a shared
/// report, because bare hosts, paths, queries and email addresses in error text have no scheme to match on.
/// Snapshot fields are ids, counts and sizes.

/// The filter chips of the Debug logs screen.
enum LogFilter { all, errors, nav, gecko, surface, shieldDns, tab, flutter }

extension LogFilterLabel on LogFilter {
  String get label => switch (this) {
    LogFilter.all => 'All',
    LogFilter.errors => 'Errors',
    LogFilter.nav => 'Nav',
    LogFilter.gecko => 'Gecko',
    LogFilter.surface => 'Surface',
    LogFilter.shieldDns => 'Shield/DNS',
    LogFilter.tab => 'Tab',
    LogFilter.flutter => 'Flutter',
  };
}

/// How a row is coloured: red for errors and exceptions, amber for slow or warning lines.
enum LineSeverity { normal, slow, error }

/// Live HUD switch (memory only, off by default; it is a testing aid, not a setting).
final ValueNotifier<bool> debugHudEnabled = ValueNotifier<bool>(false);

final RegExp _linePrefix = RegExp(r'^\d{2}:\d{2}:\d{2}\.\d{3} \[([^\]]+)\]');
final RegExp _errorWords = RegExp(
  r'error|exception|failed|uncaught|crash|\bANR\b',
  caseSensitive: false,
);
// Logcat level markers, as written by `logcat -v time` ("W/Gecko", "E/Gecko"). Case-sensitive on purpose.
final RegExp _logcatError = RegExp(r'\sE/');
final RegExp _slowWords = RegExp(
  r'slow|stall|timeout|not ready',
  caseSensitive: false,
);
final RegExp _logcatWarning = RegExp(r'\sW/');

/// The category in brackets after the time stamp: "10:00:00.000 [nav] .." gives "nav". Null when there is none.
String? categoryOf(String line) => _linePrefix.firstMatch(line)?.group(1);

LineSeverity severityOf(String line) {
  if (_errorWords.hasMatch(line) || _logcatError.hasMatch(line)) {
    return LineSeverity.error;
  }
  if (_slowWords.hasMatch(line) || _logcatWarning.hasMatch(line)) {
    return LineSeverity.slow;
  }
  return LineSeverity.normal;
}

/// Whether [line] belongs to [filter]. Nav chip covers the navigation trace and page timing ("page").
bool matchesFilter(String line, LogFilter filter) {
  if (filter == LogFilter.all) return true;
  if (filter == LogFilter.errors) return severityOf(line) == LineSeverity.error;
  final category = categoryOf(line);
  return switch (filter) {
    LogFilter.nav => category == 'nav' || category == 'page',
    LogFilter.gecko => category == 'gecko',
    LogFilter.surface => category == 'surface',
    LogFilter.shieldDns => category == 'shield' || category == 'dns',
    LogFilter.tab => category == 'tab',
    LogFilter.flutter => category == 'flutter',
    _ => true,
  };
}

/// Lines that pass the chip and the search. The search is a case-insensitive substring match.
List<String> filterLines(
  List<String> lines, {
  LogFilter filter = LogFilter.all,
  String query = '',
}) {
  final needle = query.trim().toLowerCase();
  return [
    for (final line in lines)
      if (matchesFilter(line, filter) &&
          (needle.isEmpty || line.toLowerCase().contains(needle)))
        line,
  ];
}

/// The last [count] navigation or error lines, oldest first. Feeds the 3-line HUD.
List<String> hudLines(List<String> lines, {int count = 3}) {
  final picked = [
    for (final line in lines)
      if (categoryOf(line) == 'nav' ||
          categoryOf(line) == 'page' ||
          severityOf(line) == LineSeverity.error)
        line,
  ];
  return picked.length <= count
      ? picked
      : picked.sublist(picked.length - count);
}

/// The live snapshot as text lines. Missing fields show a dash, so a partial reply still renders.
List<String> snapshotRows(
  Map<String, dynamic> snap, {
  bool? tabLoading,
  double? tabProgress,
}) {
  String value(String key) {
    final v = snap[key];
    return v == null || (v is String && v.isEmpty) ? '-' : '$v';
  }

  final extensions = snap['enabledExtensions'];
  final extList = extensions is List
      ? extensions.map((e) => '$e').toList()
      : const <String>[];
  final progress = tabProgress == null
      ? '-'
      : '${(tabProgress * 100).round()}%';
  return [
    'Android SDK: ${value('sdkInt')}',
    'GeckoView: ${value('geckoView')}',
    'Active tab id: ${value('activeTabId')}',
    'Surface attached: ${value('surfaceAttached')}',
    'Surface size: ${value('surfaceSize')}',
    'Live tabs: ${value('liveTabCount')}',
    'TRR mode: ${value('trrMode')}',
    'Extensions enabled (${extList.length}): ${extList.isEmpty ? '-' : extList.join(', ')}',
    'Available memory: ${value('availMemMb')} MB',
    'Active tab (Dart): loading ${tabLoading == null ? '-' : (tabLoading ? 'yes' : 'no')}, progress $progress',
  ];
}

/// The report: a snapshot header above every log line. Used by Copy Full Report and Share .txt.
String buildReport({
  required Map<String, dynamic> snapshot,
  required List<String> lines,
  bool? tabLoading,
  double? tabProgress,
  DateTime? now,
}) {
  final stamp = (now ?? DateTime.now()).toIso8601String();
  final buffer = StringBuffer()
    ..writeln('Oxide debug report, $stamp')
    ..writeln('== Live engine snapshot ==');
  for (final row in snapshotRows(
    snapshot,
    tabLoading: tabLoading,
    tabProgress: tabProgress,
  )) {
    // Snapshot values are ids/counts today, but they come from the
    // native side; redact them like log lines so a future field cannot
    // smuggle an address or secret into the shareable report.
    buffer.writeln(redactForLog(row));
  }
  buffer
    ..writeln()
    ..writeln('== Logs (${lines.length} lines, oldest first) ==');
  for (final line in lines) {
    // The report is shareable, so it gets the Dart-side redaction too, even
    // though the native log is supposed to have removed addresses already.
    buffer.writeln(redactForLog(line));
  }
  return buffer.toString();
}

/// One Dart error as a single log line for the native "flutter" tag: the type, the first line of the message,
/// the widget context when there is one, and the top eight stack frames. Stack frames are code locations only.
String formatFlutterError(Object error, StackTrace? stack, {String? context}) {
  final message = '$error'.split('\n').first;
  final parts = <String>['${error.runtimeType}: $message'];
  if (context != null && context.isNotEmpty) parts.add('context: $context');
  final frames = (stack?.toString() ?? '')
      .split('\n')
      .where((l) => l.trim().isNotEmpty)
      .take(8);
  parts.addAll(frames.map((f) => f.trim()));
  return redactForLog(parts.join(' | '));
}

// Credential assignments and auth headers in bare error text:
// `password=hunter2`, `api_key: abc`, `Authorization: Bearer xyz`,
// `Cookie: session=...`. These have no URL shape, so the patterns below
// would miss them; they are redacted first, keeping the key name so the
// log stays useful. The value runs to whitespace or a quote/comma/
// semicolon/closing bracket, so surrounding prose survives.
final RegExp _credentialPattern = RegExp(
  r'\b(password|passwd|pwd|passphrase|token|access[_-]?token|refresh[_-]?token|api[_-]?key|secret|client[_-]?secret|authorization|cookie|private[_-]?key)\b(\s*[:=]\s*)'
  r'''(?:"[^"]*"|'[^']*'|[^\s,;\]\)}]+)''',
  caseSensitive: false,
);
// `Authorization: Bearer <token>` / `Basic <base64>`: the scheme word
// is not the secret, the token after it is. Consume both together,
// before the generic assignment pattern stops at the space.
final RegExp _authHeaderPattern = RegExp(
  r'\b(authorization)(\s*[:=]\s*)(?:Bearer|Basic|Digest)\s+[^\s,;\]\)}]+',
  caseSensitive: false,
);
final RegExp _bearerPattern = RegExp(
  r'\bBearer\s+[A-Za-z0-9._~+/=-]+',
  caseSensitive: false,
);
final RegExp _urlPattern = RegExp(r'[A-Za-z][A-Za-z0-9+.\-]*://\S+');
// Scheme URIs without "//": about:config, file:/path, content://…, data:…,
// moz-extension:…, view-source:…, mailto:someone@… (the address is inside).
final RegExp _schemeUriPattern = RegExp(
  r'\b(?:about|file|content|data|blob|moz-extension|chrome|view-source|intent|javascript|mailto|tel|sms):\S+',
  caseSensitive: false,
);
// user@host, user:password@host and plain email addresses. The local part is
// the identifying half, so the whole token goes.
final RegExp _emailPattern = RegExp(
  r'[A-Za-z0-9._%+\-]+(?::[^\s/@]*)?@[A-Za-z0-9.\-]+(?::\d+)?(?:[/?#]\S*)?',
);
// Bracketed IPv6, with optional port/path: [2001:db8:1]:8443/admin?x=1
final RegExp _ipv6BracketedPattern = RegExp(
  r'\[[0-9A-Fa-f:.]+\](?::\d+)?(?:[/?#]\S*)?',
);
// Bare IPv6 / MAC-shaped colon groups. Times (10:00:00) are kept: see below.
final RegExp _colonGroupsPattern = RegExp(
  r'\b[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{0,4}){2,7}\b',
);
final RegExp _ipv4Pattern = RegExp(
  r'\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?(?:[/?#]\S*)?',
);
// Bare host with optional port/path/query/fragment: nas.lan/admin?token=…
final RegExp _hostPattern = RegExp(
  r'\b(?:[A-Za-z0-9_\-]+\.)+[A-Za-z]{2,}(?::\d+)?(?:[/?#]\S*)?',
);
final RegExp _localhostPattern = RegExp(
  r'\blocalhost(?::\d+)?(?:[/?#]\S*)?',
  caseSensitive: false,
);
// Single-label intranet host, but only when a port or a query makes it
// unmistakably an address (nas:8080/admin, nas/admin?token=…). A plain
// word/path stays, so ordinary log prose keeps its meaning.
final RegExp _labelPortPattern = RegExp(
  r'\b[A-Za-z][A-Za-z0-9\-]*:\d+(?:/\S*|\?\S*)',
);
final RegExp _labelPathQueryPattern = RegExp(
  r'\b[A-Za-z][A-Za-z0-9\-]*(?:/[\w.~%+\-]*)+\?\S*',
);
// Standalone absolute path: /home/user/secret, /admin?token=… The lookbehind
// keeps "and/or", "Shield/DNS" and dates, where the slash follows a word.
final RegExp _pathPattern = RegExp(
  r'(?<![\w/])/[\w.~%+\-]+(?:/[\w.~%+\-]*)*(?:\?[^\s]*)?',
);
// A leftover query string on its own: ?token=…
final RegExp _queryPattern = RegExp(r'\?[A-Za-z0-9_\-%.]+=[^\s]*');

/// File extensions that look like a host's last label. Stack frames
/// (browser_shell.dart:70:5) must stay readable, so a bare file name with no
/// path/query after it is not treated as a host.
const Set<String> _fileExtensions = {
  'dart',
  'kt',
  'kts',
  'java',
  'js',
  'ts',
  'json',
  'html',
  'css',
  'xml',
  'yaml',
  'yml',
  'toml',
  'md',
  'txt',
  'log',
  'png',
  'jpg',
  'jpeg',
  'gif',
  'svg',
  'webp',
  'ico',
  'gradle',
  'properties',
  'so',
  'dex',
  'apk',
  'zip',
};

String _redactHostMatch(Match m) {
  final text = m.group(0)!;
  final host = text.split(RegExp(r'[:/?#]')).first;
  final lastLabel = host.split('.').last.toLowerCase();
  final bare = !text.contains(RegExp(r'[/?#]'));
  if (bare && _fileExtensions.contains(lastLabel)) return text;
  // Code namespaces in stack traces and exception names are not addresses.
  const codePrefixes = [
    'java.',
    'javax.',
    'kotlin.',
    'android.',
    'androidx.',
    'org.oxide.',
  ];
  if (bare && codePrefixes.any(host.toLowerCase().startsWith)) return text;
  // A bare dotted token with an underscore or a capital is code
  // (_BrowserShellState.initState), not a host, unless its last label is a
  // known suffix (my_host.lan, EXAMPLE.COM still go).
  const knownSuffixes = {
    'com',
    'net',
    'org',
    'io',
    'co',
    'dev',
    'app',
    'me',
    'info',
    'biz',
    'lan',
    'local',
    'home',
    'internal',
    'intranet',
    'corp',
    'onion',
    'test',
    'example',
    'invalid',
  };
  if (bare &&
      !knownSuffixes.contains(lastLabel) &&
      (host.contains('_') || host.contains(RegExp(r'[A-Z]')))) {
    return text;
  }
  return '<host>';
}

// A token containing ":" that is shaped like an IPv6 address (1,
// 2001:db8:, fe80:1%eth0). Other ":" tokens (C++ scopes) stay.
final RegExp _doubleColonPattern = RegExp(r'[^\s]*::[^\s]*');
final RegExp _ipv6TokenPattern = RegExp(
  r'^\[?[0-9A-Fa-f:.]+\]?(?:%[\w\-]+)?(?::\d+)?(?:[/?#]\S*)?$',
);

String _redactDoubleColon(Match m) {
  final text = m.group(0)!;
  return _ipv6TokenPattern.hasMatch(text) ? '<host>' : text;
}

String _redactColonGroups(Match m) {
  final text = m.group(0)!;
  final groups = text.split(':');
  // A clock time (10:00:00) and other short all-digit groups are not addresses.
  final allDigits = groups.every(
    (g) => g.isNotEmpty && int.tryParse(g) != null,
  );
  if (allDigits && groups.length <= 3) return text;
  return '<host>';
}

/// Dart-side copy of the native redaction (DebugLog.redact), widened: full
/// URLs become "<url>", and bare hosts, IP addresses, localhost/intranet
/// addresses, absolute paths, query strings and email addresses are removed
/// too, because error text often carries them without a scheme. Applied
/// before a line leaves Dart and again in the shareable report, so an address
/// in an error message never reaches the log. Words, counts, error types and
/// stack-frame file names stay, so the log remains useful.
String redactForLog(String text) => text
    .replaceAllMapped(
      _authHeaderPattern,
      (m) => '${m.group(1)}${m.group(2)}<redacted>',
    )
    .replaceAllMapped(
      _credentialPattern,
      (m) => '${m.group(1)}${m.group(2)}<redacted>',
    )
    .replaceAll(_bearerPattern, 'Bearer <redacted>')
    .replaceAll(_urlPattern, '<url>')
    .replaceAll(_schemeUriPattern, '<url>')
    .replaceAll(_emailPattern, '<email>')
    .replaceAll(_ipv6BracketedPattern, '<host>')
    .replaceAllMapped(_doubleColonPattern, _redactDoubleColon)
    .replaceAllMapped(_colonGroupsPattern, _redactColonGroups)
    .replaceAll(_ipv4Pattern, '<host>')
    .replaceAllMapped(_hostPattern, _redactHostMatch)
    .replaceAll(_localhostPattern, '<host>')
    .replaceAll(_labelPortPattern, '<host>')
    .replaceAll(_labelPathQueryPattern, '<host>')
    .replaceAll(_pathPattern, '<path>')
    .replaceAll(_queryPattern, '<query>');

/// URLs (scheme://… and about:/file:/content:-style URIs) plus
/// credential assignments, for stack frames whose file names must stay
/// readable. A secret in frame-adjacent error text is still a secret.
String redactUrlsForLog(String text) => text
    .replaceAllMapped(
      _authHeaderPattern,
      (m) => '${m.group(1)}${m.group(2)}<redacted>',
    )
    .replaceAllMapped(
      _credentialPattern,
      (m) => '${m.group(1)}${m.group(2)}<redacted>',
    )
    .replaceAll(_bearerPattern, 'Bearer <redacted>')
    .replaceAll(_urlPattern, '<url>')
    .replaceAll(_schemeUriPattern, '<url>');
