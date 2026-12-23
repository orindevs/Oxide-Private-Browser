import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/tracker_report.dart';

void main() {
  final day = DateTime(2026, 12, 14, 9, 30);

  test('day key is local yyyy-mm-dd', () {
    expect(TrackerReport.dayKey(DateTime(2026, 1, 5)), '2026-01-05');
    expect(TrackerReport.dayKey(day), '2026-12-14');
  });

  test('a tracker and an ad are counted separately for today', () {
    var store = <String, dynamic>{};
    store = TrackerReport.recordIn(store, now: day, isTracker: true, host: 'ads.example', keepDomain: true);
    store = TrackerReport.recordIn(store, now: day, isTracker: false, host: 'ads.example', keepDomain: true);
    final c = TrackerReport.countsFor(store, day);
    expect(c.trackers, 1);
    expect(c.ads, 1);
  });

  test('domain names are kept when allowed', () {
    var store = <String, dynamic>{};
    for (int i = 0; i < 3; i++) {
      store = TrackerReport.recordIn(store, now: day, isTracker: true, host: 'WWW.tracker.example', keepDomain: true);
    }
    store = TrackerReport.recordIn(store, now: day, isTracker: true, host: 'other.example', keepDomain: true);
    final top = TrackerReport.topDomains(store, day);
    expect(top.first.key, 'tracker.example');
    expect(top.first.value, 3);
    expect(top[1].key, 'other.example');
  });

  test('no domain names are kept when keepDomain is false (private tab open)', () {
    var store = <String, dynamic>{};
    store = TrackerReport.recordIn(store, now: day, isTracker: true, host: 'secret.example', keepDomain: false);
    expect(TrackerReport.countsFor(store, day).trackers, 1);
    expect(TrackerReport.topDomains(store, day), isEmpty);
    final raw = store[TrackerReport.dayKey(day)] as Map;
    expect(raw['domains'], isEmpty);
  });

  test('unknown or empty hosts are not kept as domains', () {
    var store = <String, dynamic>{};
    store = TrackerReport.recordIn(store, now: day, isTracker: false, host: 'unknown', keepDomain: true);
    store = TrackerReport.recordIn(store, now: day, isTracker: false, host: '', keepDomain: true);
    expect(TrackerReport.countsFor(store, day).ads, 2);
    expect(TrackerReport.topDomains(store, day), isEmpty);
  });

  test('only seven days are kept', () {
    var store = <String, dynamic>{};
    for (int i = 0; i < 10; i++) {
      store = TrackerReport.recordIn(store, now: DateTime(2026, 12, 1 + i, 12), isTracker: true, host: 'd.example', keepDomain: true);
    }
    expect(store.keys.length, TrackerReport.keepDays);
    expect(store.containsKey('2026-12-01'), isFalse);
    expect(store.containsKey('2026-12-10'), isTrue);
  });

  test('top domains are sorted by count, then by name', () {
    var store = <String, dynamic>{};
    store = TrackerReport.recordIn(store, now: day, isTracker: true, host: 'b.example', keepDomain: true);
    store = TrackerReport.recordIn(store, now: day, isTracker: true, host: 'a.example', keepDomain: true);
    final top = TrackerReport.topDomains(store, day);
    expect(top.map((e) => e.key).toList(), ['a.example', 'b.example']);
  });

  test('the input store is not changed', () {
    final store = <String, dynamic>{};
    TrackerReport.recordIn(store, now: day, isTracker: true, host: 'x.example', keepDomain: true);
    expect(store, isEmpty);
  });
}
