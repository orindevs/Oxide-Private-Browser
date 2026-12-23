// Pure rules of the diagnostic console (20 Dec 2026). No widgets, no platform channel: these are unit tests.
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/diagnostic_console.dart';

const _nav = '10:00:00.000 [nav] [nav-trace] 5_onPageStart tab=t1 seq=2 +812ms';
const _navError = '10:00:01.000 [nav] [nav-trace] load_error tab=t1 code=-2 category=host +900ms';
const _slow = '10:00:02.000 [shield] [shield] slow_req ms=220 path=cname';
const _gecko = '10:00:03.000 [gecko] W/Gecko: WebRender surface lost';
const _geckoError = '10:00:03.500 [gecko] E/GeckoConsole: crashed in compositor';
const _surface = '10:00:04.000 [surface] [surface] layout 1080 x 2000';
const _dns = '10:00:05.000 [dns] [dns] trrMode=first code=2 uri=<url>';
const _tab = '10:00:06.000 [tab] open id=t2 type=NORMAL';
const _flutter = '10:00:07.000 [flutter] Null check failed: exception thrown | context: x';
const _exit = '10:00:08.000 [exit] previous run ended: reason=CRASH (Java) status=0 desc=-';
const _page = '10:00:09.000 [page] load 812 ms ok=true';

void main() {
  test('categoryOf reads the bracketed category after the time stamp', () {
    expect(categoryOf(_nav), 'nav');
    expect(categoryOf(_gecko), 'gecko');
    expect(categoryOf('no time here [nav] x'), isNull);
  });

  test('each chip picks its own categories', () {
    expect(matchesFilter(_nav, LogFilter.nav), isTrue);
    expect(matchesFilter(_page, LogFilter.nav), isTrue, reason: 'page timing sits with Nav');
    expect(matchesFilter(_gecko, LogFilter.gecko), isTrue);
    expect(matchesFilter(_surface, LogFilter.surface), isTrue);
    expect(matchesFilter(_slow, LogFilter.shieldDns), isTrue);
    expect(matchesFilter(_dns, LogFilter.shieldDns), isTrue);
    expect(matchesFilter(_tab, LogFilter.tab), isTrue);
    expect(matchesFilter(_flutter, LogFilter.flutter), isTrue);
    expect(matchesFilter(_nav, LogFilter.gecko), isFalse);
    expect(matchesFilter(_tab, LogFilter.nav), isFalse);
  });

  test('All keeps everything, and Errors keeps only error rows', () {
    final lines = [_nav, _navError, _slow, _gecko, _geckoError, _flutter, _exit];
    expect(filterLines(lines), lines);
    expect(filterLines(lines, filter: LogFilter.errors), [_navError, _geckoError, _flutter, _exit]);
  });

  test('severity: errors and exceptions are red, slow and warning rows amber', () {
    expect(severityOf(_navError), LineSeverity.error);
    expect(severityOf(_geckoError), LineSeverity.error);
    expect(severityOf(_flutter), LineSeverity.error);
    expect(severityOf(_exit), LineSeverity.error);
    expect(severityOf(_slow), LineSeverity.slow);
    expect(severityOf(_gecko), LineSeverity.slow, reason: 'a logcat W line is a warning');
    expect(severityOf(_nav), LineSeverity.normal);
    expect(severityOf('10:00:00.000 [tab] w/o network'), LineSeverity.normal, reason: 'w/ in prose is not a level');
  });

  test('search is a case-insensitive substring match, combined with the chip', () {
    final lines = [_nav, _slow, _tab];
    expect(filterLines(lines, query: 'SLOW_REQ'), [_slow]);
    expect(filterLines(lines, filter: LogFilter.nav, query: 'slow'), isEmpty);
    expect(filterLines(lines, query: '   '), lines);
  });

  test('the HUD shows the last three navigation or error lines, oldest first', () {
    final lines = [_tab, _nav, _slow, _navError, _tab, _page, _tab];
    expect(hudLines(lines), [_nav, _navError, _page]);
  });

  test('the HUD keeps only the newest three', () {
    final lines = [_nav, _navError, _page, _exit];
    expect(hudLines(lines), [_navError, _page, _exit]);
    expect(hudLines(const []), isEmpty);
  });

  test('the snapshot rows show every field and a dash when one is missing', () {
    final rows = snapshotRows(
      {
        'sdkInt': 34,
        'geckoView': '162.0.1',
        'activeTabId': 'tab-1',
        'surfaceAttached': true,
        'surfaceSize': '1080 x 2000',
        'liveTabCount': 3,
        'trrMode': 'first',
        'enabledExtensions': ['uBlock0@raymondhill.net', 'oxide-shield@oxide.browser'],
        'availMemMb': 900,
      },
      tabLoading: true,
      tabProgress: 0.42,
    );
    expect(rows, contains('Android SDK: 34'));
    expect(rows, contains('Extensions enabled (2): uBlock0@raymondhill.net, oxide-shield@oxide.browser'));
    expect(rows, contains('Active tab (Dart): loading yes, progress 42%'));

    final partial = snapshotRows({});
    expect(partial, contains('Android SDK: -'));
    expect(partial, contains('Extensions enabled (0): -'));
    expect(partial, contains('Active tab (Dart): loading -, progress -'));
  });

  test('the report puts the snapshot header above every log line', () {
    final report = buildReport(
      snapshot: {'sdkInt': 34, 'trrMode': 'off'},
      lines: [_nav, _slow],
      tabLoading: false,
      tabProgress: 1.0,
      now: DateTime.utc(2026, 12, 20, 4, 9),
    );
    final header = report.indexOf('== Live engine snapshot ==');
    final logs = report.indexOf('== Logs (2 lines, oldest first) ==');
    expect(header, greaterThanOrEqualTo(0));
    expect(logs, greaterThan(header));
    expect(report.indexOf(_nav), greaterThan(logs));
    expect(report, contains('TRR mode: off'));
    expect(report, contains('Active tab (Dart): loading no, progress 100%'));
  });

  test('a Dart error becomes one line with type, message, context and at most eight frames', () {
    final stack = StackTrace.fromString(List.generate(12, (i) => '#$i      frame$i (package:oxide_browser/x.dart:1)').join('\n'));
    final line = formatFlutterError(StateError('boom\nsecond line'), stack, context: 'while building BrowserScreen');
    expect(line.contains('\n'), isFalse);
    expect(line, startsWith('StateError: Bad state: boom | context: while building BrowserScreen'));
    expect(RegExp(r' \| #\d').allMatches(line).length, 8);
  });

  test('no output of this file contains a web address', () {
    final samples = [
      formatFlutterError(Exception('failed https://example.com/private?q=1'), null),
      buildReport(snapshot: {'enabledExtensions': <String>[]}, lines: [_nav, _tab]),
    ];
    for (final text in samples) {
      expect(RegExp(r'[a-z]+://').hasMatch(text), isFalse, reason: text);
    }
  });

  test('Dart-side redaction removes every URL before a line is sent', () {
    expect(redactForLog('fetch https://example.com/a?b=1 failed'), 'fetch <url> failed');
    expect(redactForLog('moz-extension://abc/page.html'), '<url>');
    expect(redactForLog('no address here'), 'no address here');
  });

  test('the live HUD switch is off by default and kept in memory only', () {
    expect(debugHudEnabled.value, isFalse);
  });
}
