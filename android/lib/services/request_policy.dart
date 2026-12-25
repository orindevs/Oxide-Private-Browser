// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import '../models/settings_model.dart';

/// A request after policy has been applied.
class PreparedRequest {
  final Uri uri;
  final Map<String, String> headers;
  final bool upgraded;
  final int strippedParams;

  /// Balanced mode: a plain-http load needs the user's choice before it goes ahead.
  final bool httpWarning;

  const PreparedRequest({
    required this.uri,
    required this.headers,
    this.upgraded = false,
    this.strippedParams = 0,
    this.httpWarning = false,
  });

  bool get changed => upgraded || strippedParams > 0;
}

/// Hosts that may load over plain http without upgrade/warning: loopback,
/// private/link-local IP literals, mDNS/intranet suffixes, single-label
/// intranet names and onion services. Trailing dots are ignored.
bool isLocalHttpHost(String rawHost) {
  var host = rawHost.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.isEmpty) return false;
  if (host == 'localhost' || host.endsWith('.localhost')) return true;
  const localSuffixes = [
    '.onion',
    '.local',
    '.lan',
    '.home',
    '.internal',
    '.intranet',
    '.localdomain',
  ];
  if (host == 'onion' || localSuffixes.any(host.endsWith)) return true;
  if (host.contains(':')) {
    // IPv6 literal: loopback, link-local fe80:/10, unique-local fc00:/7.
    return host == '::1' ||
        host.startsWith('fe8') ||
        host.startsWith('fe9') ||
        host.startsWith('fea') ||
        host.startsWith('feb') ||
        host.startsWith('fc') ||
        host.startsWith('fd');
  }
  final parts = host.split('.');
  if (parts.length == 1) {
    // Single-label intranet name — but a bare number (decimal or hex) is
    // an IPv4 literal to Gecko (2130706433, 0x7f000001), not a name, and
    // may be a public address. Never exempt those.
    if (RegExp(r'^(0x[0-9a-f]+|[0-9]+)$').hasMatch(host)) return false;
    return true;
  }
  // Only canonical dotted-decimal IPv4 may be exempted. Gecko's WHATWG
  // parser reads a leading-zero part as octal (010.1.2.3 is 8.1.2.3) and
  // accepts short/hex forms, so any non-canonical spelling must fall
  // through to the upgrade/warning instead of being classified here
  // with decimal parsing the engine does not share.
  final canonical = RegExp(r'^(0|[1-9][0-9]*)$');
  if (parts.length == 4 &&
      parts.every((e) => canonical.hasMatch(e) && int.parse(e) <= 255)) {
    final a = int.parse(parts[0]);
    final b = int.parse(parts[1]);
    return a == 10 ||
        a == 127 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (a == 169 && b == 254) ||
        a == 0;
  }
  return false;
}

/// Request policy: HTTPS upgrade, tracking-parameter stripping, GPC/DNT headers.
class RequestPolicy {
  final HttpsMode httpsMode;
  final bool stripTrackingParams;
  final bool globalPrivacyControl;
  final bool deAmpLinks;

  const RequestPolicy({
    this.httpsMode = HttpsMode.balanced,
    this.stripTrackingParams = true,
    this.globalPrivacyControl = true,
    this.deAmpLinks = true,
  });

  factory RequestPolicy.fromSettings(SettingsState s) => RequestPolicy(
    httpsMode: s.httpsMode,
    stripTrackingParams: s.stripTrackingParams,
    globalPrivacyControl: s.globalPrivacyControl,
    deAmpLinks: s.deAmpLinks,
  );

  static const Set<String> trackingParams = {
    'fbclid',
    'gclid',
    'dclid',
    'msclkid',
    'yclid',
    'igshid',
    'mc_eid',
    'mc_cid',
    '_hsenc',
    '_hsmi',
    'mkt_tok',
    'ref_src',
    'ref_url',
  };

  Map<String, String> get headers => {
    if (globalPrivacyControl) 'Sec-GPC': '1',
    if (globalPrivacyControl) 'DNT': '1',
  };

  /// Same URL with the scheme changed to https (port 80 becomes 443).
  static String upgradeToHttps(String raw) {
    final u = Uri.tryParse(raw);
    if (u == null || u.scheme != 'http') return raw;
    return u
        .replace(scheme: 'https', port: u.hasPort && u.port == 80 ? 443 : null)
        .toString();
  }

  /// [allowHttp] is set once the user has chosen to load a page over plain http (Balanced).
  PreparedRequest prepare(
    String raw, {
    bool onion = false,
    bool allowHttp = false,
  }) {
    Uri uri =
        Uri.tryParse(raw) ??
        Uri(scheme: 'https', host: 'duckduckgo.com', path: '/');
    if (deAmpLinks && !onion) uri = deAmp(uri);
    bool upgraded = false;
    bool httpWarning = false;
    int stripped = 0;

    // Plain http is never sent by Dart unless the user chose it. Onion
    // services and local/intranet hosts are exempt: they have no
    // public CA certificate to upgrade to, and the omnibox deliberately
    // routes them over http — upgrading or warning here would undo that.
    final plainHttp =
        uri.scheme == 'http' && !onion && !isLocalHttpHost(uri.host);
    if (plainHttp && httpsMode == HttpsMode.strict) {
      // Strict: upgrade silently. Native also refuses any plain http that remains.
      uri = uri.replace(
        scheme: 'https',
        port: uri.hasPort && uri.port == 80 ? 443 : null,
      );
      upgraded = true;
    } else if (plainHttp && httpsMode == HttpsMode.balanced && !allowHttp) {
      // Balanced: the caller asks the user, then loads http or upgrades.
      httpWarning = true;
    }

    if (stripTrackingParams && uri.hasQuery) {
      // Only tracking segments are removed. The rest of the query stays exactly as written.
      final cut = _stripRawQuery(uri.query, _isTracking);
      if (cut.removed > 0) {
        stripped = cut.removed;
        uri = Uri.parse(_rawWithQuery(uri.toString(), cut.query));
      }
    }

    return PreparedRequest(
      uri: uri,
      headers: headers,
      upgraded: upgraded,
      strippedParams: stripped,
      httpWarning: httpWarning,
    );
  }

  /// AMP -> canonical publisher URL. Handles Google AMP cache, Bing cache,
  /// amp and /amp/ suffixes, ?amp / ?output=1, and amp. subdomain.
  /// Conservative: only rewrites well-known AMP shapes.
  static Uri deAmp(Uri uri) {
    var u = uri;
    final host = u.host.toLowerCase();
    // Google AMP cache: www.google.com/amp/s/example.com/path
    if ((host == 'www.google.com' || host == 'google.com') &&
        u.pathSegments.length >= 3 &&
        u.pathSegments[0] == 'amp') {
      final secure = u.pathSegments[1] == 's';
      final rest = u.pathSegments.sublist(secure ? 2 : 1);
      if (rest.isNotEmpty && rest.first.contains('.')) {
        return Uri(
          scheme: secure ? 'https' : 'http',
          host: rest.first,
          pathSegments: rest.sublist(1),
          query: u.hasQuery ? u.query : null,
        );
      }
    }
    var path = u.path;
    var changed = false;
    if (path.endsWith('/amp/')) {
      path = path.substring(0, path.length - 5);
      changed = true;
    } else if (path.endsWith('/amp')) {
      path = path.substring(0, path.length - 4);
      changed = true;
    }
    if (path.isEmpty) path = '/';
    var newHost = host;
    if (host.startsWith('amp.')) {
      newHost = host.substring(4);
      changed = true;
    }
    var query = u.hasQuery ? u.query : null;
    if (query != null) {
      final kept = query.split('&').where((seg) {
        final k = seg.split('=').first.toLowerCase();
        return k != 'amp' && k != 'output';
      }).toList();
      if (kept.length != query.split('&').length) {
        query = kept.isEmpty ? null : kept.join('&');
        changed = true;
      }
    }
    if (!changed) return uri;
    return Uri(
      scheme: u.scheme,
      userInfo: u.userInfo.isEmpty ? null : u.userInfo,
      host: newHost,
      port: u.hasPort ? u.port : null,
      path: path,
      query: query,
      fragment: u.hasFragment ? u.fragment : null,
    );
  }

  /// Clean Share: the URL with tracking parameters removed, and how many were removed.
  /// [extraParams] adds names to strip for sharing only (e.g. `si`), so navigation is unchanged.
  static ({String url, int removed}) cleanForShare(
    String raw, {
    Set<String> extraParams = const {},
  }) {
    final trimmed = raw.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || !uri.hasQuery) {
      return (url: trimmed, removed: 0);
    }
    // The raw query is cut, never decoded and re-encoded. Scheme, host, path and fragment are kept as typed.
    final cut = _stripRawQuery(
      uri.query,
      (k) => _isTracking(k) || extraParams.contains(k.toLowerCase()),
    );
    if (cut.removed == 0) return (url: trimmed, removed: 0);
    return (url: _rawWithQuery(trimmed, cut.query), removed: cut.removed);
  }

  /// Splits a RAW query on "&" and drops the segments whose decoded name [drop] selects. Kept segments
  /// are returned byte for byte. A name that cannot be decoded is kept, never dropped by mistake.
  static ({String? query, int removed}) _stripRawQuery(
    String rawQuery,
    bool Function(String key) drop,
  ) {
    final kept = <String>[];
    var removed = 0;
    for (final seg in rawQuery.split('&')) {
      if (seg.isEmpty) continue;
      final eq = seg.indexOf('=');
      final rawName = eq < 0 ? seg : seg.substring(0, eq);
      String name;
      try {
        name = Uri.decodeQueryComponent(rawName);
      } catch (_) {
        kept.add(seg);
        continue;
      }
      if (drop(name)) {
        removed++;
      } else {
        kept.add(seg);
      }
    }
    return (query: kept.isEmpty ? null : kept.join('&'), removed: removed);
  }

  /// Rebuilds [full] with [rawQuery] (or none), keeping its scheme, authority, path and fragment as they are.
  static String _rawWithQuery(String full, String? rawQuery) {
    final hashAt = full.indexOf('#');
    final fragment = hashAt < 0 ? '' : full.substring(hashAt);
    final head = hashAt < 0 ? full : full.substring(0, hashAt);
    final queryAt = head.indexOf('?');
    final base = queryAt < 0 ? head : head.substring(0, queryAt);
    return base +
        (rawQuery == null || rawQuery.isEmpty ? '' : '?$rawQuery') +
        fragment;
  }

  static bool _isTracking(String key) {
    final k = key.toLowerCase();
    return k.startsWith('utm_') || trackingParams.contains(k);
  }
}
