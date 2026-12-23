import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'favicon_store.dart';
import 'site_policy.dart' show isNonPublicHost, normalizeSiteHost;

/// Fetches a site's icon for Speed Dial and History when the page never gave one.
/// Order (owner spec): DuckDuckGo's icon service first, then Google's. The icon is kept by [FaviconStore],
/// so it stays on disk and shows the next time. Only real image bytes are kept, checked by their first
/// bytes, and only up to [FaviconStore.maxBytes].
/// Privacy: the host is sent to DuckDuckGo and then Google. So nothing is fetched while Tor is on
/// ([allowed] is set from the Tor state), a host that failed is not asked again for [retryAfter],
/// and only a public website name is ever sent.onion, intranet/localhost and IP-literal hosts
/// are refused outright, wherever the history entry or speed dial came from.
class FaviconFetcher {
  FaviconFetcher._();

  /// False while Tor is on. The shell sets it from the Tor state; it
  /// stays false until then (fail closed: nothing is fetched
  /// direct before the shell has said Tor is off).
  static bool _allowed = false;
  static bool get allowed => _allowed;

  /// True once the shell has set [allowed] at least once. Distinguishes
  /// "Tor state not known yet" from "Tor is on" for callers that defer
  /// work until the flag is known (EngineIcons).
  static bool _allowedEverSet = false;
  static bool get allowedEverSet => _allowedEverSet;

  static final Set<void Function()> _allowedListeners = <void Function()>{};

  static set allowed(bool value) {
    _allowedEverSet = true;
    if (_allowed == value) return;
    _allowed = value;
    for (final listener in _allowedListeners.toList()) {
      listener();
    }
  }

  /// Runs [listener] whenever [allowed] flips. Used to retry work that
  /// was deferred while the Tor state was unknown/on; the retry must
  /// re-check [allowed] before fetching (EngineIcons does).
  static void addAllowedListener(void Function() listener) =>
      _allowedListeners.add(listener);

  static void removeAllowedListener(void Function() listener) =>
      _allowedListeners.remove(listener);

  /// How long a host that failed waits before it is asked again.
  static const Duration retryAfter = Duration(minutes: 30);

  static const int _maxConcurrent = 3;

  /// Bounds so scrolling a long history cannot enqueue (and disclose) every host in it, and
  /// the failure map cannot grow for the life of the process. When the queue is full the
  /// oldest waiting host is dropped; it is asked again if its row is shown again.
  static const int _maxQueued = 50;
  static const int _maxFailed = 200;
  static const Duration _timeout = Duration(seconds: 8);

  static final Set<String> _inFlight = <String>{};
  static final Map<String, DateTime> _failedAt = <String, DateTime>{};
  static final Queue<String> _queue = Queue<String>();
  static int _running = 0;

  /// Test hook: replaces the network request. Returns the bytes, or null when there are none.
  @visibleForTesting
  static Future<Uint8List?> Function(Uri uri)? fetcher;

  /// Normalised store key for [host]: lower case, no trailing dot, no leading "www.".
  static String _key(String host) =>
      normalizeSiteHost(FaviconStore.keyFor(normalizeSiteHost(host)));

  /// The two icon sources for [host], in the order they are tried (owner spec).
  /// Empty for a host that must never be sent to a third party (see [isFetchableHost]).
  static List<Uri> sourcesFor(String host) {
    final h = _key(host);
    if (!isFetchableHost(h)) return const [];
    return [
      Uri.parse('https://icons.duckduckgo.com/ip3/$h.ico'),
      Uri.parse('https://www.google.com/s2/favicons?domain=$h&sz=128'),
    ];
  }

  /// A public website name only: no .onion, intranet or reserved suffix, no IP address in any
  /// spelling, no local name such as "localhost", no path or port.
  static bool isFetchableHost(String host) => !isNonPublicHost(_key(host));

  /// True when [b] starts with the signature of an image format Flutter can show (PNG, ICO, GIF, JPEG,
  /// WebP, BMP). HTML, SVG and error pages are refused.
  static bool looksLikeImage(Uint8List b) {
    bool at(int offset, List<int> sig) {
      if (b.length < offset + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (b[offset + i] != sig[i]) return false;
      }
      return true;
    }

    if (at(0, const [0x89, 0x50, 0x4E, 0x47])) return true; // PNG
    if (at(0, const [0x00, 0x00, 0x01, 0x00])) return true; // ICO
    if (at(0, const [0x47, 0x49, 0x46, 0x38])) return true; // GIF
    if (at(0, const [0xFF, 0xD8, 0xFF])) return true; // JPEG
    if (at(0, const [0x42, 0x4D])) return true; // BMP
    if (at(0, const [0x52, 0x49, 0x46, 0x46]) &&
        at(8, const [0x57, 0x45, 0x42, 0x50])) {
      return true; // WebP
    }
    return false;
  }

  /// Asks for [host]'s icon unless it is kept, already on its way, failed recently, or Tor is on.
  /// Cheap and safe to call on every build.
  static void ensure(String host) {
    if (!allowed) return;
    final h = _key(host);
    if (!isFetchableHost(h)) return;
    if (FaviconStore.forHost(h) != null) return;
    if (_inFlight.contains(h)) return;
    final failed = _failedAt[h];
    if (failed != null) {
      if (DateTime.now().difference(failed) < retryAfter) return;
      _failedAt.remove(
        h,
      ); // expired: do not keep it for the life of the process
    }
    while (_queue.length >= _maxQueued) {
      _inFlight.remove(_queue.removeFirst());
    }
    _inFlight.add(h);
    _queue.add(h);
    _pump();
  }

  static void _recordFailure(String host) {
    final now = DateTime.now();
    _failedAt.removeWhere((_, at) => now.difference(at) >= retryAfter);
    _failedAt.remove(host);
    _failedAt[host] = now;
    while (_failedAt.length > _maxFailed) {
      _failedAt.remove(_failedAt.keys.first);
    }
  }

  static void _pump() {
    while (_running < _maxConcurrent && _queue.isNotEmpty) {
      final h = _queue.removeFirst();
      _running++;
      unawaited(
        _fetch(h).whenComplete(() {
          _running--;
          _inFlight.remove(h);
          _pump();
        }),
      );
    }
  }

  static Future<void> _fetch(String host) async {
    for (final uri in sourcesFor(host)) {
      if (!allowed) {
        return; // Tor was turned on while this waited: send nothing more.
      }
      final bytes = await (fetcher?.call(uri) ?? _download(uri));
      if (bytes != null &&
          bytes.length <= FaviconStore.maxBytes &&
          looksLikeImage(bytes)) {
        _failedAt.remove(host);
        await FaviconStore.put(host, bytes);
        return;
      }
    }
    // Tor turned on mid-fetch is not a failure of the host: _fetch returns early above.
    if (allowed) _recordFailure(host);
  }

  /// Redirects may only stay on the two icon services (and Google's static host), over https.
  /// Anything else — a downgrade, an intranet target, another third party — ends the fetch.
  static bool _redirectAllowed(Uri uri) {
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && uri.port != 443) return false;
    final h = normalizeSiteHost(uri.host);
    return h == 'duckduckgo.com' ||
        h.endsWith('.duckduckgo.com') ||
        h == 'google.com' ||
        h.endsWith('.google.com') ||
        h == 'gstatic.com' ||
        h.endsWith('.gstatic.com');
  }

  static Future<Uint8List?> _download(Uri uri) async {
    final deadline = DateTime.now().add(_timeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) throw TimeoutException('favicon fetch');
      return left;
    }

    var current = uri;
    for (var hop = 0; hop <= 3; hop++) {
      if (!allowed || !_redirectAllowed(current)) return null;
      if (DateTime.now().isAfter(deadline)) return null;
      final client = HttpClient()..connectionTimeout = remaining();
      try {
        final req = await client.getUrl(current).timeout(remaining());
        req.followRedirects = false;
        req.headers.set(HttpHeaders.acceptHeader, 'image/*');
        final res = await req.close().timeout(remaining());
        if (res.statusCode >= 300 && res.statusCode < 400) {
          final location = res.headers.value(HttpHeaders.locationHeader);
          if (location == null || hop == 3) return null;
          current = current.resolve(location);
          continue;
        }
        if (res.statusCode != 200) {
          return null;
        }
        final builder = BytesBuilder(copy: false);
        var total = 0;
        await for (final chunk in res.timeout(remaining())) {
          remaining(); // one deadline for the whole fetch, not one per chunk
          total += chunk.length;
          if (total > FaviconStore.maxBytes) {
            return null; // too big to keep: try the next source
          }
          builder.add(chunk);
        }
        return builder.takeBytes();
      } catch (_) {
        return null;
      } finally {
        client.close(force: true);
      }
    }
    return null;
  }

  /// Test helper: forgets the queue and the failed hosts.
  @visibleForTesting
  static void resetForTest() {
    _inFlight.clear();
    _failedAt.clear();
    _queue.clear();
    _running = 0;
    // Direct field writes: a reset must not fire deferred retries, and
    // the flag returns to its never-set, fail-closed state.
    _allowed = false;
    _allowedEverSet = false;
    fetcher = null;
  }
}
