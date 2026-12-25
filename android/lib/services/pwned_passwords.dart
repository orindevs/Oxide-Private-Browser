import 'dart:convert';
import 'dart:io';

import 'bounded_http.dart';

/// Have I Been Pwned "Pwned Passwords" check (k-anonymity range API).
/// Privacy design: the password is SHA-1 hashed on-device, only the first
/// 5 hex characters of the hash are sent to api.pwnedpasswords.com, and the
/// suffix match happens locally. The password and full hash never leave the
/// phone. `Add-Padding: true` hides response size from traffic analysis.
/// No API key is required and HIBP documents no rate limit for this API.
/// This is opt-in only (user taps Check); never call it automatically, and
/// never from Private/Tor contexts where the request would link identities.
typedef RangeFetcher = Future<String> Function(String prefix);

/// One saved login handed to a health check. [id] is the vault entry id;
/// site/username are deliberately not part of this type, so nothing but a
/// 5-char hash prefix can ever reach the network layer.
class PasswordHealthEntry {
  const PasswordHealthEntry({required this.id, required this.password});
  final String id;
  final String password;
}

enum PasswordHealthStatus { pwned, clear, failed, skipped }

/// Per-login health result, kept in memory only by the caller.
class PasswordHealthResult {
  const PasswordHealthResult({
    required this.id,
    required this.status,
    this.breachCount = 0,
    this.reuseCount = 1,
    this.isWeak = false,
  });

  final String id;
  final PasswordHealthStatus status;

  /// Times this password appears in breach data (0 unless [status] is pwned).
  final int breachCount;

  /// How many checked logins share this exact password (1 = not reused).
  /// Computed locally; never sent anywhere.
  final int reuseCount;

  bool get isReused => reuseCount > 1;

  /// Short or single-character-class password, judged on-device only
  /// (see [PwnedPasswords.isWeakPassword]). Independent of breach status:
  /// a weak password that is not in breach data yet is still weak.
  final bool isWeak;
}

/// Outcome of one opt-in health check over the saved logins.
class PasswordHealthReport {
  const PasswordHealthReport({required this.results, required this.cancelled});

  /// One result per entry that was reached, keyed by entry id. Entries
  /// never reached (cancelled / vault locked mid-check) are absent, so
  /// the UI cannot mistake "not checked" for "clear".
  final Map<String, PasswordHealthResult> results;

  /// True when the check stopped early (user cancel or vault lock).
  final bool cancelled;

  int get pwnedCount => results.values
      .where((r) => r.status == PasswordHealthStatus.pwned)
      .length;
  int get clearCount => results.values
      .where((r) => r.status == PasswordHealthStatus.clear)
      .length;
  int get failedCount => results.values
      .where((r) => r.status == PasswordHealthStatus.failed)
      .length;
  int get reusedCount => results.values.where((r) => r.isReused).length;
  int get weakCount => results.values.where((r) => r.isWeak).length;
}

class PwnedPasswords {
  PwnedPasswords({RangeFetcher? fetcher}) : _fetcher = fetcher ?? _fetchRange;

  final RangeFetcher _fetcher;

  /// Range bodies fetched by this instance, by 5-char prefix. A health
  /// check creates one instance, so logins sharing a password (or merely
  /// a prefix) cost a single request; the cache dies with the instance.
  final Map<String, Future<String>> _rangeCache = {};

  Future<String> _range(String prefix) {
    final cached = _rangeCache[prefix];
    if (cached != null) return cached;
    final future = _fetcher(prefix);
    _rangeCache[prefix] = future;
    // A failed fetch must not poison later checks on this instance.
    future.then(
      (_) {},
      onError: (_) {
        if (identical(_rangeCache[prefix], future)) {
          _rangeCache.remove(prefix);
        }
      },
    );
    return future;
  }

  /// Returns how many times [password] appears in breach data, 0 if absent.
  /// Throws on network/HTTP failure so callers can say "couldn't check"
  /// instead of falsely claiming the password is safe.
  Future<int> check(String password) async {
    if (password.isEmpty) return 0;
    final hash = sha1Hex(utf8.encode(password)).toUpperCase();
    final prefix = hash.substring(0, 5);
    final suffix = hash.substring(5);
    final body = await _range(prefix);
    return countForSuffix(body, suffix);
  }

  /// Health-checks [entries] one at a time (no request burst), after the
  /// user explicitly opted in to this run. Only the 5-char SHA-1 prefix
  /// of each unique password is fetched; duplicates reuse one result.
  /// [shouldContinue] is consulted before every entry — return false
  /// (user cancelled, vault locked) to stop; unreached entries get no
  /// result. A network failure marks that login [PasswordHealthStatus.failed],
  /// never clear, and does not abort the rest. [onProgress] reports
  /// (entries finished, total entries) after each entry.
  Future<PasswordHealthReport> checkSavedLogins(
    List<PasswordHealthEntry> entries, {
    bool Function()? shouldContinue,
    void Function(int done, int total)? onProgress,
  }) async {
    final reuse = <String, int>{};
    for (final e in entries) {
      if (e.password.isNotEmpty) {
        reuse[e.password] = (reuse[e.password] ?? 0) + 1;
      }
    }
    final byPassword = <String, PasswordHealthResult>{};
    final results = <String, PasswordHealthResult>{};
    var cancelled = false;
    for (var i = 0; i < entries.length; i++) {
      if (shouldContinue != null && !shouldContinue()) {
        cancelled = true;
        break;
      }
      final e = entries[i];
      if (e.password.isEmpty) {
        results[e.id] = PasswordHealthResult(
          id: e.id,
          status: PasswordHealthStatus.skipped,
        );
      } else {
        var result = byPassword[e.password];
        if (result == null) {
          try {
            final count = await check(e.password);
            result = PasswordHealthResult(
              id: e.id,
              status: count > 0
                  ? PasswordHealthStatus.pwned
                  : PasswordHealthStatus.clear,
              breachCount: count,
              reuseCount: reuse[e.password] ?? 1,
              isWeak: isWeakPassword(e.password),
            );
          } catch (_) {
            result = PasswordHealthResult(
              id: e.id,
              status: PasswordHealthStatus.failed,
              reuseCount: reuse[e.password] ?? 1,
              isWeak: isWeakPassword(e.password),
            );
          }
          byPassword[e.password] = result;
        }
        results[e.id] = PasswordHealthResult(
          id: e.id,
          status: result.status,
          breachCount: result.breachCount,
          reuseCount: result.reuseCount,
          isWeak: result.isWeak,
        );
      }
      onProgress?.call(i + 1, entries.length);
    }
    return PasswordHealthReport(results: results, cancelled: cancelled);
  }

  /// Local strength floor: under 12 characters, or drawn from a single
  /// character class (all lowercase / all digits / ...), or one repeated
  /// character. Deliberately simple and explainable; breach and reuse
  /// checks above catch the rest. Never leaves the device.
  static bool isWeakPassword(String password) {
    if (password.isEmpty) return false;
    if (password.length < 12) return true;
    if (password.split('').toSet().length == 1) return true;
    var classes = 0;
    if (RegExp(r'[a-z]').hasMatch(password)) classes++;
    if (RegExp(r'[A-Z]').hasMatch(password)) classes++;
    if (RegExp(r'[0-9]').hasMatch(password)) classes++;
    if (RegExp(r'[^a-zA-Z0-9]').hasMatch(password)) classes++;
    return classes < 2;
  }

  static int countForSuffix(String body, String suffix) {
    final wanted = suffix.toUpperCase();
    for (final line in body.split('\n')) {
      final parts = line.trim().split(':');
      if (parts.length != 2) continue;
      if (parts[0].toUpperCase() == wanted) {
        return int.tryParse(parts[1].trim()) ?? 0;
      }
    }
    return 0;
  }

  static Future<String> _fetchRange(String prefix) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(
        Uri.https('api.pwnedpasswords.com', '/range/$prefix'),
      );
      req.followRedirects = false;
      req.headers.set('Add-Padding', 'true');
      req.headers.set(HttpHeaders.userAgentHeader, 'Oxide-Browser');
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) {
        throw HttpException('Pwned Passwords HTTP ${res.statusCode}');
      }
      // Cap the body and deadline the whole read: a padded range
      // response is well under 200 KB, and a slow-drip body must not
      // hang the health check past the point where cancel can act.
      final bytes = await readBoundedBody(
        res,
        maxBytes: 512 * 1024,
        timeout: const Duration(seconds: 15),
      );
      return utf8.decode(bytes);
    } finally {
      client.close(force: true);
    }
  }

  /// Pure-Dart SHA-1 (FIPS 180-1). Used only as a lookup fingerprint for
  /// the range API, never for password storage.
  static String sha1Hex(List<int> input) {
    var h0 = 0x67452301, h1 = 0xEFCDAB89, h2 = 0x98BADCFE;
    var h3 = 0x10325476, h4 = 0xC3D2E1F0;
    final msg = List<int>.from(input);
    final bitLen = input.length * 8;
    msg.add(0x80);
    while (msg.length % 64 != 56) {
      msg.add(0);
    }
    for (var i = 7; i >= 0; i--) {
      msg.add((bitLen >> (8 * i)) & 0xff);
    }
    int rol(int v, int n) => ((v << n) | (v >>> (32 - n))) & 0xffffffff;
    final w = List<int>.filled(80, 0);
    for (var chunk = 0; chunk < msg.length; chunk += 64) {
      for (var i = 0; i < 16; i++) {
        final j = chunk + i * 4;
        w[i] =
            (msg[j] << 24) |
            (msg[j + 1] << 16) |
            (msg[j + 2] << 8) |
            msg[j + 3];
      }
      for (var i = 16; i < 80; i++) {
        w[i] = rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
      }
      var a = h0, b = h1, c = h2, d = h3, e = h4;
      for (var i = 0; i < 80; i++) {
        int f, k;
        if (i < 20) {
          f = (b & c) | ((~b) & d);
          k = 0x5A827999;
        } else if (i < 40) {
          f = b ^ c ^ d;
          k = 0x6ED9EBA1;
        } else if (i < 60) {
          f = (b & c) | (b & d) | (c & d);
          k = 0x8F1BBCDC;
        } else {
          f = b ^ c ^ d;
          k = 0xCA62C1D6;
        }
        final tmp = (rol(a, 5) + f + e + k + w[i]) & 0xffffffff;
        e = d;
        d = c;
        c = rol(b, 30);
        b = a;
        a = tmp;
      }
      h0 = (h0 + a) & 0xffffffff;
      h1 = (h1 + b) & 0xffffffff;
      h2 = (h2 + c) & 0xffffffff;
      h3 = (h3 + d) & 0xffffffff;
      h4 = (h4 + e) & 0xffffffff;
    }
    return [
      h0,
      h1,
      h2,
      h3,
      h4,
    ].map((h) => h.toRadixString(16).padLeft(8, '0')).join();
  }
}
