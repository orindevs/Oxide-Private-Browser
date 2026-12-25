import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'local_store_crypto.dart';
import 'profiles.dart';

/// Daily tracker report. Counts blocks per local day, and the top domains for that day.
/// Stored on the phone only. Nothing is sent anywhere.
/// Privacy rule: domain names are kept only while no private or onion tab is open. Counts are always kept.
/// Seven days are kept; older days are dropped on every write.
class TrackerReport {
  TrackerReport._();

  static String get _key =>
      Profiles.keyFor('tracker_report_v1', profileId: Profiles.cachedActiveId);
  static const keepDays = 7;
  static const maxDomainsPerDay = 200;

  /// Local calendar day as yyyy-mm-dd (the phone's time zone).
  static String dayKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Lower-case host without "www.". Empty or unknown hosts return an empty string.
  static String normaliseHost(String host) {
    final h = host.trim().toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    if (h.isEmpty || h == 'unknown') return '';
    return h;
  }

  /// Pure: returns a new store with one block added for [now]'s day. [store] is not changed.
  static Map<String, dynamic> recordIn(
    Map<String, dynamic> store, {
    required DateTime now,
    required bool isTracker,
    required String host,
    required bool keepDomain,
  }) {
    final out = sanitised(store);
    final key = dayKey(now);
    final storedDay = out[key];
    final day = storedDay is Map
        ? Map<String, dynamic>.from(storedDay)
        : <String, dynamic>{};
    final trackers = _asInt(day['trackers']);
    final ads = _asInt(day['ads']);
    day['trackers'] = isTracker ? trackers + 1 : trackers;
    day['ads'] = isTracker ? ads : ads + 1;
    final domains = _domainsOf(day);
    final h = normaliseHost(host);
    if (keepDomain &&
        h.isNotEmpty &&
        (domains.containsKey(h) || domains.length < maxDomainsPerDay)) {
      domains[h] = (domains[h] ?? 0) + 1;
    }
    day['domains'] = domains;
    out[key] = day;
    return pruned(out, now);
  }

  /// Pure: drops days older than [keepDays] before [now].
  static Map<String, dynamic> pruned(Map<String, dynamic> store, DateTime now) {
    final keep = <String>{
      for (int i = 0; i < keepDays; i++)
        dayKey(DateTime(now.year, now.month, now.day - i)),
    };
    return {
      for (final e in store.entries)
        if (keep.contains(e.key)) e.key: e.value,
    };
  }

  /// Pure: the most-blocked domains for one day, highest first. Ties are sorted by name.
  static List<MapEntry<String, int>> topDomains(
    Map<String, dynamic> store,
    DateTime day, {
    int n = 5,
  }) {
    final entry = store[dayKey(day)];
    if (entry is! Map) return const [];
    final list = _domainsOf(entry).entries.toList()
      ..sort(
        (a, b) => b.value != a.value
            ? b.value.compareTo(a.value)
            : a.key.compareTo(b.key),
      );
    return list.take(n).toList();
  }

  /// Pure: counts for one day, or zeros.
  static ({int trackers, int ads}) countsFor(
    Map<String, dynamic> store,
    DateTime day,
  ) {
    final entry = store[dayKey(day)];
    if (entry is! Map) return (trackers: 0, ads: 0);
    return (trackers: _asInt(entry['trackers']), ads: _asInt(entry['ads']));
  }

  /// Estimates for the Shields summary card. They are assumptions, not measurements.
  /// kEstBytesPerBlock matches the native engine's bytesSavedEstimate. kEstMsPerBlock is a rough page-time figure.
  static const int kEstBytesPerBlock = 2048;
  static const int kEstMsPerBlock = 40;

  /// Pure: blocks per day for the last [keepDays] days, oldest first. Each value is trackers plus ads.
  static List<int> weekDaily(Map<String, dynamic> store, DateTime now) {
    return [
      for (int i = keepDays - 1; i >= 0; i--)
        () {
          final c = countsFor(
            store,
            DateTime(now.year, now.month, now.day - i),
          );
          return c.trackers + c.ads;
        }(),
    ];
  }

  /// Pure: whole-number estimates for the last [keepDays] days.
  static ({int blocked, int bytesSaved, int secondsSaved}) weekEstimates(
    Map<String, dynamic> store,
    DateTime now,
  ) {
    var blocked = 0;
    for (final n in weekDaily(store, now)) {
      blocked += n;
    }
    return (
      blocked: blocked,
      bytesSaved: blocked * kEstBytesPerBlock,
      secondsSaved: (blocked * kEstMsPerBlock) ~/ 1000,
    );
  }

  /// A stored count: numbers and numeric strings are accepted, anything else is 0, so one wrongly-typed
  /// stored value cannot freeze the report or crash its screen.
  static int _asInt(Object? v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? double.tryParse(v)?.toInt() ?? 0;
    return 0;
  }

  /// The domain counts of one stored day, coerced. Non-map or non-numeric entries are dropped.
  static Map<String, int> _domainsOf(Map<dynamic, dynamic> day) {
    final stored = day['domains'];
    if (stored is! Map) return <String, int>{};
    return {
      for (final e in stored.entries)
        if (e.value is num ||
            (e.value is String && num.tryParse(e.value as String) != null))
          '${e.key}': _asInt(e.value),
    };
  }

  /// Pure: a store with every day coerced to {trackers, ads, domains}; unusable days are dropped.
  static Map<String, dynamic> sanitised(Map<String, dynamic> store) => {
    for (final e in store.entries)
      if (e.value is Map)
        e.key: <String, dynamic>{
          'trackers': _asInt((e.value as Map)['trackers']),
          'ads': _asInt((e.value as Map)['ads']),
          'domains': _domainsOf(e.value as Map),
        },
  };

  static Future<Map<String, dynamic>> load([String? key]) async {
    key ??= _key;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = await LocalStoreCrypto.readPlain(prefs, key);
      if (raw == null || raw.isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(raw);
      return decoded is Map
          ? sanitised(Map<String, dynamic>.from(decoded))
          : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// Record/clear run on this one chain, in call order. Concurrent records no longer overwrite each
  /// other's counts, and a clear queued after in-flight records removes what they wrote instead of being
  /// undone by them.
  static Future<void>? _queue;

  static Future<bool> _enqueue(Future<bool> Function() action) {
    final previous = _queue;
    final run =
        (previous == null ? Future<void>.value() : previous.catchError((_) {}))
            .then((_) => action());
    late final Future<void> tail;
    tail = run.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_queue, tail)) _queue = null;
    });
    _queue = tail;
    return run;
  }

  /// Records one block and reports whether it persisted. Called for every native shield block; keeps no URL,
  /// only the domain when [keepDomain] is true. A failed write must never break browsing.
  static Future<bool> record({
    required bool isTracker,
    required String host,
    required bool keepDomain,
    DateTime? now,
  }) {
    final key = _key;
    return _enqueue(() async {
      try {
        final store = await load(key);
        final next = recordIn(
          store,
          now: now ?? DateTime.now(),
          isTracker: isTracker,
          host: host,
          keepDomain: keepDomain,
        );
        final prefs = await SharedPreferences.getInstance();
        return LocalStoreCrypto.writePlain(prefs, key, jsonEncode(next));
      } catch (_) {
        return false;
      }
    });
  }

  /// Waits for queued writes (profile switch flush).
  static Future<void> flush() async {
    await _enqueue(() async => true);
  }

  static Future<bool> clear() {
    final key = _key;
    return _enqueue(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        return await prefs.remove(key);
      } catch (_) {
        return false;
      }
    });
  }
}
