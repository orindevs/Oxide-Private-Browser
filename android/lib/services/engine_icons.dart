import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/settings_model.dart';
import 'favicon_fetcher.dart';
import 'favicon_store.dart';
import 'site_policy.dart'
    show isNonPublicHost, normalizeSiteHost, registrableDomain;

/// Search engine logos.
/// Each engine's own favicon is fetched once from the engine's own site and kept in [FaviconStore]
/// (so Clear Browsing Data also clears it). Nothing is fetched from any Google service. While Tor is
/// on, nothing is fetched: this request would leave the app directly rather than through Tor. The
/// letter mark is shown instead. Custom engines get the letter mark.
/// Tor state is re-checked before every request, not just on entry: [ensureAll]'s torOn is a
/// snapshot taken by the caller, so the live flag the shell maintains for the favicon fetcher
/// ([FaviconFetcher.allowed], false until the shell sets it) is checked too. Either one saying
/// "Tor" stops the fetch — fail closed. A request already on the wire when Tor flips cannot be
/// recalled; no further request is started.
class EngineIcons {
  EngineIcons._();

  static final Set<String> _inFlight = <String>{};

  /// Engines from an [ensureAll] call deferred because the Tor flag had
  /// not been set yet (or said Tor on) while the caller said torOn:false
  ///. Retried once [FaviconFetcher.allowed] flips true;
  /// the retry re-checks the flag before every request, so deferring
  /// never weakens Tor protection — it only stops first-run logos from
  /// being permanently skipped when onboarding runs before the shell.
  static List<SearchEngine>? _deferred;
  static bool _deferredArmed = false;

  static void _defer(List<SearchEngine> engines) {
    _deferred = engines;
    if (_deferredArmed) return;
    _deferredArmed = true;
    void retry() {
      if (!FaviconFetcher.allowed) return;
      final pending = _deferred;
      _deferred = null;
      _deferredArmed = false;
      FaviconFetcher.removeAllowedListener(retry);
      if (pending != null) unawaited(ensureAll(pending, torOn: false));
    }

    FaviconFetcher.addAllowedListener(retry);
  }

  static const Duration _timeout = Duration(seconds: 6);

  static bool _torBlocks(bool torOnSnapshot) =>
      torOnSnapshot || !FaviconFetcher.allowed;

  /// Nothing is fetched from any Google service, including by redirect or icon link.
  static bool _isGoogleHost(String host) {
    final h = normalizeSiteHost(host);
    return h == 'google.com' ||
        h.endsWith('.google.com') ||
        h == 'gstatic.com' ||
        h.endsWith('.gstatic.com') ||
        h == 'googleusercontent.com' ||
        h.endsWith('.googleusercontent.com') ||
        RegExp(r'(^|\.)google\.[a-z]{2,}(\.[a-z]{2})?$').hasMatch(h);
  }

  /// The host whose favicon stands for [engine], or null for custom engines.
  static String? hostFor(SearchEngine engine) {
    if (engine.id == SearchEngineId.custom) return null;
    // Nothing is fetched from any Google service. Google gets the letter mark.
    if (engine.id == SearchEngineId.google) return null;
    // The onion service's logo is DuckDuckGo's own logo; a .onion host is never fetched.
    if (engine.id == SearchEngineId.ddgOnion) return 'duckduckgo.com';
    final uri = Uri.tryParse(engine.templateUrl);
    final host = normalizeSiteHost(uri?.host ?? '');
    // Only a public website name: no .onion, intranet, localhost or IP-literal engine host.
    if (isNonPublicHost(host) || _isGoogleHost(host)) return null;
    return host;
  }

  /// Fetches missing logos for the given engines. Never throws. Does
  /// nothing when Tor is on, and stops as soon as Tor comes on while it
  /// is working through the list. When the caller says Tor is off but
  /// the shell flag has not caught up (never set, or still false), the
  /// call is deferred and retried when the flag flips true instead of
  /// being dropped for the whole first run. Trusting torOn:false
  /// alone would weaken Tor protection (callers derive it inconsistently,
  /// e.g. isActive misses the starting/error phases), so nothing fetches
  /// until the flag itself says Tor is off.
  static Future<void> ensureAll(
    Iterable<SearchEngine> engines, {
    required bool torOn,
  }) async {
    if (torOn) return;
    if (!FaviconFetcher.allowed) {
      _defer(engines.toList());
      return;
    }
    for (final e in engines) {
      if (_torBlocks(torOn)) return;
      final host = hostFor(e);
      if (host == null) continue;
      if (FaviconStore.forHost(host) != null) continue;
      if (!_inFlight.add(host)) continue;
      try {
        final png = await _fetch(host, torOn);
        if (png != null) await FaviconStore.put(host, png);
      } catch (_) {
        // Offline or blocked: the letter mark stays.
      } finally {
        _inFlight.remove(host);
      }
    }
  }

  static Future<Uint8List?> _fetch(String host, bool torOn) async {
    // 1. The conventional icon file.
    final direct = await _getImage(Uri.https(host, '/favicon.ico'), torOn);
    if (direct != null) return direct;
    if (_torBlocks(torOn)) return null;
    // 2. Some engines (Brave) have no /favicon.ico and link a PNG from their home page instead.
    final page = await _getText(Uri.https(host, '/'), torOn);
    if (page == null) return null;
    final link = pickIconLink(page, Uri.https(host, '/'));
    if (link == null) return null;
    return _getImage(link, torOn);
  }

  /// True when [uri] may be fetched for an icon of [siteHost]: https on the default port, no
  /// userinfo, a public non-Google host on the same registrable domain as the engine. A public
  /// suffix (`co.uk`, `github.io`) is never "the same site" as its tenants.
  static bool _fetchableFor(Uri uri, String siteHost) {
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && uri.port != 443) return false;
    final host = normalizeSiteHost(uri.host);
    if (isNonPublicHost(host) || _isGoogleHost(host)) return false;
    return registrableDomain(host) == registrableDomain(siteHost);
  }

  /// The first icon link in [html] that is a PNG or ICO on the same site as [base], resolved
  /// against [base]. SVG is refused, because the app cannot draw it. Public for tests.
  static Uri? pickIconLink(String html, Uri base) {
    final tag = RegExp(r'<link\b[^>]*>', caseSensitive: false);
    final rel = RegExp(
      r'''\brel\s*=\s*["']([^"']*)["']''',
      caseSensitive: false,
    );
    final type = RegExp(
      r'''\btype\s*=\s*["']([^"']*)["']''',
      caseSensitive: false,
    );
    final href = RegExp(
      r'''\bhref\s*=\s*["']([^"']*)["']''',
      caseSensitive: false,
    );
    for (final m in tag.allMatches(html)) {
      final t = m.group(0)!;
      final relValue = rel.firstMatch(t)?.group(1)?.toLowerCase() ?? '';
      if (!relValue.split(RegExp(r'\s+')).contains('icon')) continue;
      final typeValue = type.firstMatch(t)?.group(1)?.toLowerCase() ?? '';
      if (typeValue.contains('svg')) continue;
      final hrefValue = href.firstMatch(t)?.group(1)?.trim() ?? '';
      if (hrefValue.isEmpty) continue;
      final uri = base.resolve(hrefValue);
      if (!_fetchableFor(uri, base.host)) continue;
      if (uri.path.toLowerCase().endsWith('.svg')) continue;
      return uri;
    }
    return null;
  }

  /// Fetches [uri] as an image. Null when missing, too big, or not PNG, ICO, GIF or JPEG.
  static Future<Uint8List?> _getImage(Uri uri, bool torOn) async {
    final bytes = await _getBytes(uri, FaviconStore.maxBytes, torOn: torOn);
    if (bytes == null) return null;
    return _looksLikeImage(bytes) ? bytes : null;
  }

  /// Fetches [uri] as text (first 256 KB). Null on any failure.
  static Future<String?> _getText(Uri uri, bool torOn) async {
    final bytes = await _getBytes(
      uri,
      256 * 1024,
      torOn: torOn,
      truncate: true,
    );
    if (bytes == null) return null;
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// One GET with manual redirects: at most 3 hops, each re-validated as https on the same
  /// registrable domain as the original host (so a redirect to Google, a CDN on another site,
  /// plain http or an intranet address is refused), Tor re-checked before each hop, and one
  /// deadline for the whole fetch rather than one per chunk.
  static Future<Uint8List?> _getBytes(
    Uri uri,
    int limit, {
    required bool torOn,
    bool truncate = false,
  }) async {
    final deadline = DateTime.now().add(_timeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) throw TimeoutException('engine icon fetch');
      return left;
    }

    var current = uri;
    for (var hop = 0; hop <= 3; hop++) {
      if (_torBlocks(torOn) || !_fetchableFor(current, uri.host)) return null;
      if (DateTime.now().isAfter(deadline)) return null;
      final client = HttpClient()..connectionTimeout = remaining();
      try {
        final req = await client.getUrl(current).timeout(remaining());
        req.followRedirects = false;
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
        await for (final chunk in res.timeout(remaining())) {
          remaining();
          builder.add(chunk);
          if (builder.length > limit) {
            if (!truncate) return null;
            break;
          }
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

  /// Accepts PNG, ICO, GIF, and JPEG by their first bytes. Anything else is refused.
  static bool _looksLikeImage(Uint8List b) {
    if (b.length < 8) return false;
    final png = b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;
    final ico = b[0] == 0x00 && b[1] == 0x00 && b[2] == 0x01 && b[3] == 0x00;
    final gif = b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46;
    final jpg = b[0] == 0xFF && b[1] == 0xD8;
    return png || ico || gif || jpg;
  }
}
