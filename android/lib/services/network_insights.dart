import 'local_store_crypto.dart';
import 'profiles.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'site_policy.dart';
import 'tracker_report.dart';

/// Network log, data meter, TLS warnings and permission auto-revoke
///. Everything here is local-only: nothing is sent anywhere,
/// and the stored form never holds a full address.
/// Privacy rules, enforced in this file rather than trusted to callers:
/// * Only a scheme and a host are kept. Path, query, fragment, user-info
/// and port are dropped by [redactHost] before anything is stored.
/// * The host log is opt-in (off by default), capped and short-lived.
/// * The data meter keeps anonymous daily counts only (no hosts), so it
/// can run while the log is off. Callers still refuse private, onion
/// and container tabs for host entries; see platform_bridge_provider.
/// * Permission stamps hold host + permission + first-seen time, the
/// minimum needed to age an "allow" out. No page address is kept.

enum NetEntryKind { page, blocked, warning }

/// One redacted network-log row: a finished page load, a blocked
/// subresource, or a TLS/HTTP warning raised by a real load.
class NetLogEntry {
  const NetLogEntry({
    required this.at,
    required this.host,
    required this.scheme,
    required this.kind,
    required this.outcome,
    this.detail,
    this.durationMs,
  });

  final DateTime at;

  /// Host only (lower case, no "www.", no port). Never a full address.
  final String host;
  final String scheme; // 'https' or 'http'
  final NetEntryKind kind;

  /// Short outcome word: 'loaded', 'failed', 'blocked', 'warning'.
  final String outcome;

  /// Short, address-free detail (an error category or warning title).
  final String? detail;
  final int? durationMs;

  bool get isWarning => kind == NetEntryKind.warning;

  Map<String, dynamic> toJson() => {
    'at': at.millisecondsSinceEpoch,
    'host': host,
    'scheme': scheme,
    'kind': kind.name,
    'outcome': outcome,
    if (detail != null) 'detail': detail,
    if (durationMs != null) 'ms': durationMs,
  };

  /// Sanitising read: a damaged or foreign stored row is dropped, never
  /// trusted. Hosts are re-redacted so a hand-edited store cannot smuggle
  /// a path or query back into the log.
  static NetLogEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final at = raw['at'];
    final host = redactHost('${raw['host'] ?? ''}');
    if (at is! num || host.isEmpty) return null;
    final kind = NetEntryKind.values.firstWhere(
      (k) => k.name == raw['kind'],
      orElse: () => NetEntryKind.page,
    );
    final detail = raw['detail'];
    final ms = raw['ms'];
    return NetLogEntry(
      at: DateTime.fromMillisecondsSinceEpoch(at.toInt()),
      host: host,
      scheme: raw['scheme'] == 'http' ? 'http' : 'https',
      kind: kind,
      outcome: switch (raw['outcome']) {
        'failed' || 'blocked' || 'warning' => raw['outcome'] as String,
        _ => 'loaded',
      },
      detail: detail is String && detail.isNotEmpty
          ? detail.substring(0, detail.length.clamp(0, 80))
          : null,
      durationMs: ms is num && ms >= 0 ? ms.toInt() : null,
    );
  }
}

/// Host-only redaction for anything the log or stamps may keep. Accepts a
/// full address or a bare host; returns '' when there is no usable host.
/// Onion hosts are refused here too, as a second line of defence.
String redactHost(String raw) {
  var text = raw.trim().toLowerCase();
  if (text.isEmpty) return '';
  final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
  var host = (uri?.host ?? '').replaceAll(RegExp(r'\.+$'), '');
  if (host.startsWith('www.')) host = host.substring(4);
  if (host.isEmpty || host == 'onion' || host.endsWith('.onion')) return '';
  if (!RegExp(r'^[a-z0-9.\-:]+$').hasMatch(host)) return '';
  return host;
}

/// Anonymous counts for one local day. No hosts, by construction.
class DayMeter {
  const DayMeter({
    this.loads = 0,
    this.errors = 0,
    this.blocked = 0,
    this.httpLoads = 0,
    this.tlsWarnings = 0,
  });

  final int loads;
  final int errors;
  final int blocked;
  final int httpLoads;
  final int tlsWarnings;

  /// Estimate, not a measurement: GeckoView does not expose per-request
  /// bytes to the app, so blocked savings use the same per-block figure
  /// as the tracker report and are always labelled as an estimate.
  int get estimatedSavedBytes => blocked * TrackerReport.kEstBytesPerBlock;

  DayMeter operator +(DayMeter other) => DayMeter(
    loads: loads + other.loads,
    errors: errors + other.errors,
    blocked: blocked + other.blocked,
    httpLoads: httpLoads + other.httpLoads,
    tlsWarnings: tlsWarnings + other.tlsWarnings,
  );

  Map<String, dynamic> toJson() => {
    'loads': loads,
    'errors': errors,
    'blocked': blocked,
    'http': httpLoads,
    'tls': tlsWarnings,
  };

  static DayMeter fromJson(Object? raw) {
    if (raw is! Map) return const DayMeter();
    int n(String key) {
      final v = raw[key];
      return v is num && v > 0 ? v.toInt() : 0;
    }

    return DayMeter(
      loads: n('loads'),
      errors: n('errors'),
      blocked: n('blocked'),
      httpLoads: n('http'),
      tlsWarnings: n('tls'),
    );
  }
}

enum TlsSeverity { info, warning, critical }

class TlsWarning {
  const TlsWarning(this.severity, this.code, this.title, this.body);
  final TlsSeverity severity;

  /// Stable short code ('expired', 'mixed_active'..), safe to store.
  final String code;
  final String title;
  final String body;
}

/// TLS / connection warnings derived only from what a real load reported:
/// the engine certificate map (see GeckoEngine.certificate) or a load
/// error category. Oxide never probes a host to fill this in, and never
/// offers a bypass: a certificate failure stays blocked.
class TlsWarnings {
  TlsWarnings._();

  static const expiringSoonDays = 14;

  /// Warnings for one page. [cert] is the engine map, or null when the
  /// engine has reported nothing yet (then only the scheme speaks).
  static List<TlsWarning> evaluate({
    required String url,
    Map<dynamic, dynamic>? cert,
    DateTime? now,
  }) {
    final uri = Uri.tryParse(url.trim());
    final scheme = uri?.scheme.toLowerCase() ?? '';
    // Certificate names match the real host: redactHost strips "www.",
    // which would make '*.example.com' look wrong for www.example.com.
    final host = (uri?.host ?? '').toLowerCase().replaceAll(
      RegExp(r'\.+$'),
      '',
    );
    if (scheme == 'http') {
      return const [
        TlsWarning(
          TlsSeverity.warning,
          'http',
          'Not encrypted (HTTP)',
          'Anyone on the same network could read or change this page. '
              'Do not enter passwords or payment details here.',
        ),
      ];
    }
    if (scheme != 'https') return const [];
    final out = <TlsWarning>[];
    if (cert == null) return out;
    if (cert['sslError'] == true) {
      out.add(
        const TlsWarning(
          TlsSeverity.critical,
          'ssl_error',
          'Certificate problem',
          'The connection was blocked because the site certificate could '
              'not be verified. Oxide does not offer a way past this.',
        ),
      );
      return out;
    }
    final at = now ?? DateTime.now();
    final from = cert['validFrom'];
    final until = cert['validUntil'];
    if (from is num &&
        DateTime.fromMillisecondsSinceEpoch(from.toInt()).isAfter(at)) {
      out.add(
        const TlsWarning(
          TlsSeverity.critical,
          'not_yet_valid',
          'Certificate not yet valid',
          'The certificate start date is in the future. Check the phone '
              'date and time, and do not trust this connection yet.',
        ),
      );
    }
    if (until is num) {
      final expiry = DateTime.fromMillisecondsSinceEpoch(until.toInt());
      if (!expiry.isAfter(at)) {
        out.add(
          const TlsWarning(
            TlsSeverity.critical,
            'expired',
            'Certificate expired',
            'This site certificate has expired, so the connection cannot '
                'be trusted.',
          ),
        );
      } else if (expiry.difference(at).inDays < expiringSoonDays) {
        out.add(
          TlsWarning(
            TlsSeverity.warning,
            'expiring_soon',
            'Certificate expires soon',
            'This site certificate expires in '
                '${expiry.difference(at).inDays + 1} day(s). The site '
                'needs to renew it.',
          ),
        );
      }
    }
    final covered = cert['coveredDomains'];
    if (host.isNotEmpty && covered is List && covered.isNotEmpty) {
      final names = covered.map((e) => '$e'.toLowerCase()).toList();
      if (!names.any((name) => _covers(name, host))) {
        out.add(
          const TlsWarning(
            TlsSeverity.critical,
            'name_mismatch',
            'Certificate is for another site',
            'The certificate does not cover this address. That can mean '
                'the connection is being intercepted.',
          ),
        );
      }
    }
    if (cert['mixedActive'] == true) {
      out.add(
        const TlsWarning(
          TlsSeverity.warning,
          'mixed_active',
          'Mixed content (scripts)',
          'This encrypted page loaded scripts or frames without '
              'encryption. Those parts can be read or changed in transit.',
        ),
      );
    } else if (cert['mixedPassive'] == true) {
      out.add(
        const TlsWarning(
          TlsSeverity.info,
          'mixed_passive',
          'Mixed content (media)',
          'This encrypted page loaded some images or media without '
              'encryption.',
        ),
      );
    }
    return out;
  }

  /// One-label wildcard match, as certificates use it: '*.example.com'
  /// covers 'www.example.com' but not 'example.com' or 'a.b.example.com'.
  static bool _covers(String pattern, String host) {
    final p = pattern.replaceAll(RegExp(r'\.+$'), '');
    if (p == host) return true;
    if (!p.startsWith('*.')) return false;
    final suffix = p.substring(1); // '.example.com'
    if (!host.endsWith(suffix)) return false;
    final label = host.substring(0, host.length - suffix.length);
    return label.isNotEmpty && !label.contains('.');
  }

  /// Warning for a failed load's error category (native geckoErrorCategory
  /// values), or null when the failure is not a TLS/connection-security one.
  static TlsWarning? forErrorCategory(String? category) => switch (category) {
    'certificate' || 'security' => const TlsWarning(
      TlsSeverity.critical,
      'ssl_error',
      'Certificate problem',
      'The connection was blocked because the site certificate could '
          'not be verified. Oxide does not offer a way past this.',
    ),
    'https_only' => const TlsWarning(
      TlsSeverity.warning,
      'https_only',
      'Plain HTTP blocked',
      'HTTPS-Only mode stopped this unencrypted load before it left '
          'the phone.',
    ),
    _ => null,
  };

  /// True when a load-error message is the certificate one, so the error
  /// card can show the TLS banner without a new plumbing path.
  static bool isCertificateMessage(String message) =>
      message.toLowerCase().contains('certificate');
}

/// Ageing out per-site permission "allow"s. Only sensitive, promptable
/// permissions are aged; content choices (JavaScript, autoplay, zoom,
/// desktop) are preferences, not grants, and are left alone. A "block"
/// is never touched: revoking can only remove access, never add it.
class PermissionRevoke {
  PermissionRevoke._();

  static const sensitiveKeys = {
    'location',
    'camera',
    'mic',
    'notifications',
    'drm',
  };

  /// Choices in the UI. 0 means never auto-revoke.
  static const periodChoices = [30, 90, 180, 0];
  static const defaultPeriodDays = 90;

  /// One sweep. [overrides] is the parsed site-overrides map, [stamps] is
  /// 'host|key' -> first-seen epoch ms. Pure: inputs are not mutated.
  /// A grant seen for the first time is stamped now, so grants that
  /// predate this feature get a full period rather than expiring at once.
  /// Stamps for grants that no longer exist are dropped.
  static ({
    Map<String, Map<String, String>> overrides,
    Map<String, int> stamps,
    List<String> revoked,
  })
  sweep({
    required Map<String, Map<String, String>> overrides,
    required Map<String, int> stamps,
    required int periodDays,
    required DateTime now,
  }) {
    final nextOverrides = <String, Map<String, String>>{
      for (final e in overrides.entries)
        e.key: Map<String, String>.from(e.value),
    };
    final nextStamps = <String, int>{};
    final revoked = <String>[];
    final nowMs = now.millisecondsSinceEpoch;
    final limitMs = periodDays * Duration.millisecondsPerDay;
    for (final hostEntry in overrides.entries) {
      for (final perm in hostEntry.value.entries) {
        if (!sensitiveKeys.contains(perm.key) || perm.value != 'allow') {
          continue;
        }
        final stampKey = '${hostEntry.key}|${perm.key}';
        final firstSeen = stamps[stampKey] ?? nowMs;
        if (periodDays > 0 && nowMs - firstSeen >= limitMs) {
          nextOverrides[hostEntry.key]?.remove(perm.key);
          revoked.add(stampKey);
        } else {
          nextStamps[stampKey] = firstSeen;
        }
      }
    }
    nextOverrides.removeWhere((_, perms) => perms.isEmpty);
    return (overrides: nextOverrides, stamps: nextStamps, revoked: revoked);
  }

  /// Days left before one grant ages out, or null when it never does.
  static int? daysLeft({
    required int? firstSeenMs,
    required int periodDays,
    required DateTime now,
  }) {
    if (periodDays <= 0 || firstSeenMs == null) return null;
    final leftMs =
        firstSeenMs +
        periodDays * Duration.millisecondsPerDay -
        now.millisecondsSinceEpoch;
    return leftMs <= 0 ? 0 : (leftMs / Duration.millisecondsPerDay).ceil();
  }
}

/// The local store behind the grouped settings screen. One JSON document
/// in shared preferences, written through a serial queue like
/// [TrackerReport] so concurrent records cannot overwrite each other.
class NetworkInsights {
  NetworkInsights._();

  static String get _key => Profiles.keyFor(
    'network_insights_v1',
    profileId: Profiles.cachedActiveId,
  );
  static const maxEntries = 300;
  static const keepDays = 7;

  /// Bumped on every change so the settings screen can rebuild live.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static bool _loaded = false;

  /// Profile epoch: bumped synchronously when a profile reload is
  /// requested. Queued actions capture the epoch (and key) at enqueue
  /// time and drop themselves if it has moved on, so one profile's
  /// in-memory entries can never be saved under another profile's key
  /// while a switch is in flight. Dropping a log/meter update is the
  /// safe failure here.
  static int _epoch = 0;
  static String? _loadedKey;
  static bool _logOn = false;
  static List<NetLogEntry> _entries = const [];
  static Map<String, DayMeter> _days = const {};
  static int _revokeDays = PermissionRevoke.defaultPeriodDays;
  static Map<String, int> _stamps = const {};

  /// Page loads in flight, by tab id. Memory only: a load that never
  /// finishes leaves no trace, and private/onion/container tabs are never
  /// put here by the caller, so their stop/error finds nothing to record.
  static final Map<String, ({String host, String scheme, DateTime at})>
  _pending = {};

  static bool get logOn => _logOn;
  static int get revokeDays => _revokeDays;
  static Map<String, int> get stamps => Map.unmodifiable(_stamps);

  /// Newest first.
  static List<NetLogEntry> get entries => List.unmodifiable(_entries);

  static List<NetLogEntry> get warnings =>
      _entries.where((e) => e.isWarning).toList();

  /// Entries grouped by host, groups ordered by their newest entry.
  static Map<String, List<NetLogEntry>> groupedByHost(
    Iterable<NetLogEntry> source,
  ) {
    final out = <String, List<NetLogEntry>>{};
    for (final entry in source) {
      (out[entry.host] ??= []).add(entry);
    }
    return out;
  }

  static DayMeter meterFor(DateTime day) =>
      _days[TrackerReport.dayKey(day)] ?? const DayMeter();

  /// The last [keepDays] days, oldest first, for the meter bars.
  static List<({DateTime day, DayMeter meter})> meterWeek(DateTime now) => [
    for (var i = keepDays - 1; i >= 0; i--)
      (
        day: DateTime(now.year, now.month, now.day - i),
        meter: meterFor(DateTime(now.year, now.month, now.day - i)),
      ),
  ];

  static DayMeter meterTotal(DateTime now) =>
      meterWeek(now).fold(const DayMeter(), (sum, e) => sum + e.meter);

  static Future<void>? _queue;

  static Future<void> _enqueue(Future<void> Function() action) {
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

  static Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    final key = _key;
    final epoch = _epoch;
    return _enqueue(() async {
      if (epoch != _epoch) return;
      await _load(key);
    });
  }

  /// Waits for queued writes (profile switch flush).
  static Future<void> flush() => _enqueue(() async {});

  /// Drops the in-memory entries and reads the newly active profile's.
  static Future<void> reloadForProfile() {
    final key = _key;
    // Bump synchronously, before queueing: actions already queued for
    // the old profile (and any arriving during the switch) see a stale
    // epoch and drop instead of writing into the new profile.
    final epoch = ++_epoch;
    return _enqueue(() async {
      if (epoch != _epoch) return; // a newer reload superseded this one
      _loaded = false;
      _loadedKey = null;
      _logOn = false;
      _entries = const [];
      _days = const {};
      _revokeDays = PermissionRevoke.defaultPeriodDays;
      _stamps = const {};
      _pending.clear();
      revision.value++;
      await _load(key);
    });
  }

  static Future<void> _load([String? key]) async {
    key ??= _key;
    if (_loaded) return;
    _loaded = true; // A failed read keeps defaults; never wedge recording.
    _loadedKey = key;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = await LocalStoreCrypto.readPlain(prefs, key);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      _logOn = decoded['logOn'] == true;
      final entries = decoded['entries'];
      if (entries is List) {
        _entries = _pruned([
          for (final e in entries) ?NetLogEntry.fromJson(e),
        ], DateTime.now());
      }
      final days = decoded['days'];
      if (days is Map) {
        _days = {
          for (final e in days.entries)
            if (e.key is String) e.key as String: DayMeter.fromJson(e.value),
        };
      }
      final revoke = decoded['revokeDays'];
      if (revoke is num &&
          PermissionRevoke.periodChoices.contains(revoke.toInt())) {
        _revokeDays = revoke.toInt();
      }
      final stamps = decoded['stamps'];
      if (stamps is Map) {
        _stamps = {
          for (final e in stamps.entries)
            if (e.key is String && e.value is num)
              e.key as String: (e.value as num).toInt(),
        };
      }
    } catch (_) {
      // Corrupt local store: defaults, and the next write replaces it.
    }
    revision.value++;
  }

  static List<NetLogEntry> _pruned(List<NetLogEntry> entries, DateTime now) {
    final cutoff = now.subtract(const Duration(days: keepDays));
    final kept = entries.where((e) => !e.at.isBefore(cutoff)).toList()
      ..sort((a, b) => b.at.compareTo(a.at));
    return kept.take(maxEntries).toList();
  }

  /// Saves to [key], the key captured when the action was enqueued —
  /// never re-derived from the active profile at save time. Refuses
  /// when the in-memory state belongs to a different profile's key.
  static Future<void> _save(String key) async {
    if (_loadedKey != null && _loadedKey != key) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await LocalStoreCrypto.writePlain(
        prefs,
        key,
        jsonEncode({
          'logOn': _logOn,
          'entries': [for (final e in _entries) e.toJson()],
          'days': {for (final e in _days.entries) e.key: e.value.toJson()},
          'revokeDays': _revokeDays,
          'stamps': _stamps,
        }),
      );
    } catch (_) {
      // A failed write must never break browsing.
    }
    revision.value++;
  }

  static void _bumpDay(DateTime now, DayMeter delta) {
    final key = TrackerReport.dayKey(now);
    final keep = {
      for (var i = 0; i < keepDays; i++)
        TrackerReport.dayKey(DateTime(now.year, now.month, now.day - i)),
    };
    _days = {
      for (final e in _days.entries)
        if (keep.contains(e.key)) e.key: e.value,
      key: (_days[key] ?? const DayMeter()) + delta,
    };
  }

  static void _addEntry(NetLogEntry entry) {
    if (!_logOn) return;
    _entries = _pruned([entry, ..._entries], entry.at);
  }

  /// Turning the log off also clears what it held: "off" must not leave a
  /// host history sitting on disk.
  static Future<void> setLogOn(bool on) {
    final key = _key;
    final epoch = _epoch;
    return _enqueue(() async {
      if (epoch != _epoch) return;
      await _load(key);
      _logOn = on;
      if (!on) {
        _entries = const [];
        _pending.clear();
      }
      await _save(key);
    });
  }

  static Future<void> clearLog() {
    final key = _key;
    final epoch = _epoch;
    return _enqueue(() async {
      if (epoch != _epoch) return;
      await _load(key);
      _entries = const [];
      await _save(key);
    });
  }

  static Future<void> clearMeter() {
    final key = _key;
    final epoch = _epoch;
    return _enqueue(() async {
      if (epoch != _epoch) return;
      await _load(key);
      _days = const {};
      await _save(key);
    });
  }

  static Future<void> setRevokeDays(int days) {
    final key = _key;
    final epoch = _epoch;
    return _enqueue(() async {
      if (epoch != _epoch) return;
      await _load(key);
      if (PermissionRevoke.periodChoices.contains(days)) _revokeDays = days;
      await _save(key);
    });
  }

  /// Renews one grant's stamp ("Keep" in the UI), restarting its period.
  static Future<void> renewStamp(String host, String stampKey) {
    final key = _key;
    final epoch = _epoch;
    return _enqueue(() async {
      if (epoch != _epoch) return;
      await _load(key);
      _stamps = {
        ..._stamps,
        '$host|$stampKey': DateTime.now().millisecondsSinceEpoch,
      };
      await _save(key);
    });
  }

  /// A standard tab started loading [url]. Only scheme + host are kept,
  /// in memory, until the load finishes.
  static void notePageStart(String tabId, String url) {
    final uri = Uri.tryParse(url.trim());
    final scheme = uri?.scheme.toLowerCase() ?? '';
    final host = redactHost(url);
    if (host.isEmpty || (scheme != 'http' && scheme != 'https')) {
      _pending.remove(tabId);
      return;
    }
    _pending[tabId] = (host: host, scheme: scheme, at: DateTime.now());
  }

  /// The load for [tabId] finished. Unknown tabs (private, onion,
  /// container, or a start that was refused) record nothing at all.
  static Future<void> notePageEnd(
    String tabId, {
    required bool ok,
    String? errorCategory,
    String? url,
  }) {
    final pending = _pending.remove(tabId);
    if (pending == null) return Future<void>.value();
    final now = DateTime.now();
    final key = _key;
    final epoch = _epoch;
    return _enqueue(() async {
      if (epoch != _epoch) return;
      await _load(key);
      _bumpDay(
        now,
        DayMeter(
          loads: 1,
          errors: ok ? 0 : 1,
          httpLoads: pending.scheme == 'http' ? 1 : 0,
        ),
      );
      _addEntry(
        NetLogEntry(
          at: now,
          host: pending.host,
          scheme: pending.scheme,
          kind: NetEntryKind.page,
          outcome: ok ? 'loaded' : 'failed',
          detail: ok ? null : errorCategory,
          durationMs: now.difference(pending.at).inMilliseconds,
        ),
      );
      // TLS/HTTP warnings ride along with the load that raised them.
      final warning = ok
          ? (pending.scheme == 'http'
                ? TlsWarnings.evaluate(url: 'http://${pending.host}').first
                : null)
          : TlsWarnings.forErrorCategory(errorCategory);
      if (warning != null) {
        _bumpDay(now, const DayMeter(tlsWarnings: 1));
        _addEntry(
          NetLogEntry(
            at: now,
            host: pending.host,
            scheme: pending.scheme,
            kind: NetEntryKind.warning,
            outcome: 'warning',
            detail: warning.title,
          ),
        );
      }
      await _save(key);
    });
  }

  /// An HTTPS-Only block (no page load followed). [recordHost] is false
  /// whenever the tab kind is private/onion/container or unknown-private.
  static Future<void> noteHttpsOnlyBlock(
    String url, {
    required bool recordHost,
  }) {
    final now = DateTime.now();
    final host = recordHost ? redactHost(url) : '';
    final key = _key;
    final epoch = _epoch;
    return _enqueue(() async {
      if (epoch != _epoch) return;
      await _load(key);
      _bumpDay(now, const DayMeter(tlsWarnings: 1));
      if (host.isNotEmpty) {
        _addEntry(
          NetLogEntry(
            at: now,
            host: host,
            scheme: 'http',
            kind: NetEntryKind.warning,
            outcome: 'warning',
            detail: TlsWarnings.forErrorCategory('https_only')!.title,
          ),
        );
      }
      await _save(key);
    });
  }

  /// One shield-blocked subresource. The meter always counts it (an
  /// anonymous count, like the tracker report); the host row is added
  /// only when [recordHost] and the log is on.
  static Future<void> noteBlocked({
    required String blockedHost,
    required bool recordHost,
  }) {
    final now = DateTime.now();
    final host = recordHost ? redactHost(blockedHost) : '';
    final key = _key;
    final epoch = _epoch;
    return _enqueue(() async {
      if (epoch != _epoch) return;
      await _load(key);
      _bumpDay(now, const DayMeter(blocked: 1));
      if (host.isNotEmpty) {
        _addEntry(
          NetLogEntry(
            at: now,
            host: host,
            scheme: 'https',
            kind: NetEntryKind.blocked,
            outcome: 'blocked',
          ),
        );
      }
      await _save(key);
    });
  }

  /// Runs one auto-revoke sweep against the stored overrides and returns
  /// the new overrides JSON when something was revoked, else null. The
  /// caller writes it back through the settings notifier, so the native
  /// site policy follows the usual push. Stamps are saved either way.
  static Future<String?> runRevokeSweep(String siteOverridesJson) async {
    String? nextJson;
    final key = _key;
    final epoch = _epoch;
    await _enqueue(() async {
      if (epoch != _epoch) return;
      await _load(key);
      final result = PermissionRevoke.sweep(
        overrides: SitePolicySnapshot.parseOverrides(siteOverridesJson),
        stamps: _stamps,
        periodDays: _revokeDays,
        now: DateTime.now(),
      );
      _stamps = result.stamps;
      if (result.revoked.isNotEmpty) {
        nextJson = SitePolicySnapshot.encodeOverrides(result.overrides);
      }
      await _save(key);
    });
    return nextJson;
  }

  /// Test seam: forget in-memory state so a fresh store can be read.
  @visibleForTesting
  static void resetForTest() {
    _epoch++;
    _loadedKey = null;
    _loaded = false;
    _logOn = false;
    _entries = const [];
    _days = const {};
    _revokeDays = PermissionRevoke.defaultPeriodDays;
    _stamps = const {};
    _pending.clear();
    _queue = null;
  }
}
