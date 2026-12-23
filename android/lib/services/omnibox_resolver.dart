// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import '../models/settings_model.dart';

/// Result of resolving omnibox input.
class OmniboxResult {
  final String url;
  final bool isSearch;
  final String? bangName;
  const OmniboxResult(this.url, {this.isSearch = false, this.bangName});
}

/// Pure, testable resolver: URL vs. search vs. bang vs. onion routing.
class OmniboxResolver {
  OmniboxResolver._();

  static const Map<String, String> _bangs = {
    'ddg': 'https://duckduckgo.com/?q=%s',
    'brave': 'https://search.brave.com/search?q=%s',
    'sp': 'https://www.startpage.com/sp/search?query=%s',
    'mj': 'https://www.mojeek.com/search?q=%s',
    'w': 'https://en.wikipedia.org/w/index.php?search=%s',
    'gh': 'https://github.com/search?q=%s',
  };

  static final RegExp _schemeRe = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*://');
  static final RegExp _bangRe = RegExp(r'^!(\w+)\s+(.+)$');
  static final RegExp _schemeNoSlashRe = RegExp(
    r'^[a-zA-Z][a-zA-Z0-9+.\-]*:(?![0-9/])',
  );
  // Unicode letters allowed, so an IDN host (bücher.de) still opens.
  static final RegExp _labelRe = RegExp(
    r'^[\p{L}\p{N}](?:[\p{L}\p{N}\-]*[\p{L}\p{N}])?$',
    unicode: true,
  );
  static final RegExp _ipv4LikeRe = RegExp(r'^\d+(?:\.\d+){3}\.?$');
  static final RegExp _digitsRe = RegExp(r'^\d+$');

  /// Suffixes that only ever name local-network hosts. They are opened over
  /// plain http: forcing https on a router/NAS/dev box just breaks it (and
  /// .onion services are typically plain http too).
  static const Set<String> _localSuffixes = {
    'onion',
    'local',
    'lan',
    'home',
    'internal',
    'intranet',
    'corp',
    'test',
  };

  static OmniboxResult resolve(
    String input, {
    SearchEngine? engine,
    bool bangsEnabled = true,
    bool onion = false,
  }) {
    final t = input.trim();
    if (t.isEmpty) return const OmniboxResult('oxide://newtab');
    if (t.startsWith('oxide://')) return OmniboxResult(t);

    if (_schemeRe.hasMatch(t)) {
      final uri = Uri.tryParse(t);
      if (uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          _validExplicitUrl(uri)) {
        return OmniboxResult(t);
      }
      return OmniboxResult(_search(t, engine, onion), isSearch: true);
    }

    if (bangsEnabled && t.startsWith('!')) {
      final m = _bangRe.firstMatch(t);
      if (m != null) {
        final key = m.group(1)!.toLowerCase();
        final tmpl = _bangs[key];
        if (tmpl != null) {
          return OmniboxResult(
            tmpl.replaceAll('%s', Uri.encodeQueryComponent(m.group(2)!)),
            isSearch: true,
            bangName: key,
          );
        }
      }
    }

    // "scheme:" without "//" is never a host (javascript, data, vbscript, file, intent,
    // mailto, and any other). A digit after the colon is a port (example.com:8080, localhost:3000), so those stay hosts.
    if (_schemeNoSlashRe.hasMatch(t)) {
      return OmniboxResult(_search(t, engine, onion), isSearch: true);
    }

    if (!RegExp(r'\s').hasMatch(t)) {
      final url = _hostUrl(t);
      if (url != null) return OmniboxResult(url);
    }

    return OmniboxResult(_search(t, engine, onion), isSearch: true);
  }

  /// A typed http(s) URL is opened as typed only when its host and port are
  /// usable; https://example.com:99999 or https://999.999.999.999/ is a search.
  static bool _validExplicitUrl(Uri uri) {
    if (uri.host.isEmpty) return false;
    try {
      if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return false;
    } catch (_) {
      return false;
    }
    if (_ipv4LikeRe.hasMatch(uri.host)) return _ipv4Octets(uri.host) != null;
    return true;
  }

  /// The URL for a typed bare address (no scheme), or null when [t] is not a
  /// usable address and should be searched instead.
  /// The `@` anti-spoofing rule applies to the authority only, so
  /// youtube.com/@handle opens while user@example.com and
  /// paypal.com@evil.example stay searches. A query or fragment may follow
  /// the host/port directly (example.com?x=1, example.com#top). Invalid IP
  /// octets and out-of-range ports are searches, not dead URLs. Loopback,
  /// private-network and local-suffix hosts use http; everything else https.
  static String? _hostUrl(String t) {
    final authorityEnd = t.indexOf(RegExp(r'[/?#]'));
    final authority = authorityEnd < 0 ? t : t.substring(0, authorityEnd);
    final rest = authorityEnd < 0 ? '' : t.substring(authorityEnd);
    if (authority.isEmpty || authority.contains('@')) return null;

    // Bracketed IPv6: [:1], [2001:db8:1]:8080/path
    if (authority.startsWith('[')) {
      final close = authority.indexOf(']');
      if (close < 0) return null;
      final host = authority.substring(1, close);
      final tail = authority.substring(close + 1);
      int? port;
      if (tail.isNotEmpty) {
        if (!tail.startsWith(':') || !_validPort(tail.substring(1))) {
          return null;
        }
        port = int.parse(tail.substring(1));
      }
      final parsed = Uri.tryParse('http://[$host]/');
      if (parsed == null || !parsed.host.contains(':')) return null;
      final scheme = _isLocalIpv6(host) ? 'http' : 'https';
      return '$scheme://[$host]${port == null ? '' : ':$port'}$rest';
    }

    var host = authority;
    int? port;
    final colon = authority.lastIndexOf(':');
    if (colon >= 0) {
      final portText = authority.substring(colon + 1);
      if (!_validPort(portText)) return null;
      port = int.parse(portText);
      host = authority.substring(0, colon);
      if (host.contains(':')) return null;
    }
    if (host.isEmpty) return null;
    final lower = host.toLowerCase();
    final portPart = port == null ? '' : ':$port';

    if (lower == 'localhost' || lower.endsWith('.localhost')) {
      return 'http://$host$portPart$rest';
    }

    if (_ipv4LikeRe.hasMatch(host)) {
      final octets = _ipv4Octets(host);
      if (octets == null) return null;
      // Rewritten without leading zeros, so 010.0.0.1 cannot be read as octal.
      final normalized = octets.join('.');
      final scheme = _isLocalIpv4(octets) ? 'http' : 'https';
      return '$scheme://$normalized$portPart$rest';
    }

    final labels = lower.replaceFirst(RegExp(r'\.$'), '').split('.');
    if (labels.length == 1) {
      // A single label is a search word, unless an explicit port makes the
      // intranet intent unmistakable (nas:8080). It is never https-forced.
      if (port == null || !_labelRe.hasMatch(labels.single)) return null;
      return 'http://$host$portPart$rest';
    }
    final tld = labels.last;
    if (tld.length < 2 || !_digitsFree(tld)) return null;
    if (host.length > 253 || labels.any((l) => l.length > 63)) return null;
    if (!labels.every(_labelRe.hasMatch)) return null;
    final scheme = _localSuffixes.contains(tld) ? 'http' : 'https';
    return '$scheme://$host$portPart$rest';
  }

  static bool _digitsFree(String s) => !RegExp(r'\d').hasMatch(s);

  static bool _validPort(String s) {
    if (!_digitsRe.hasMatch(s)) return false;
    final port = int.tryParse(s);
    return port != null && port >= 1 && port <= 65535;
  }

  /// The four octets of an IPv4-like host, or null when one is out of range.
  static List<int>? _ipv4Octets(String host) {
    final parts = host.replaceFirst(RegExp(r'\.$'), '').split('.');
    if (parts.length != 4) return null;
    final octets = <int>[];
    for (final part in parts) {
      final value = int.tryParse(part);
      if (value == null || value > 255) return null;
      octets.add(value);
    }
    return octets;
  }

  /// Loopback, private, link-local and CGNAT (Tailscale-style) addresses.
  static bool _isLocalIpv4(List<int> o) =>
      o[0] == 10 ||
      o[0] == 127 ||
      o[0] == 0 ||
      (o[0] == 172 && o[1] >= 16 && o[1] <= 31) ||
      (o[0] == 192 && o[1] == 168) ||
      (o[0] == 169 && o[1] == 254) ||
      (o[0] == 100 && o[1] >= 64 && o[1] <= 127);

  static bool _isLocalIpv6(String host) {
    final h = host.toLowerCase();
    return h == '::1' ||
        h == '::' ||
        h.startsWith('fe8') ||
        h.startsWith('fe9') ||
        h.startsWith('fea') ||
        h.startsWith('feb') ||
        h.startsWith('fc') ||
        h.startsWith('fd');
  }

  static String _search(String query, SearchEngine? engine, bool onion) {
    final encoded = Uri.encodeQueryComponent(query);
    const fallback = 'https://duckduckgo.com/?q=%s';
    // Only an http/https template with a host and one %s ever
    // resolves, whatever the engine object carries (stored, synced or
    // hand-built). Anything else falls back to DuckDuckGo instead of
    // handing a non-web scheme to the page loader.
    if (onion && engine?.onionUrl != null) {
      final onionTemplate = engine!.onionUrl!;
      if (isValidSearchTemplate(onionTemplate)) {
        return onionTemplate.replaceAll('%s', encoded);
      }
    }
    final tmpl = engine?.templateUrl ?? fallback;
    if (!isValidSearchTemplate(tmpl)) return fallback.replaceAll('%s', encoded);
    // A .onion address is used only inside a Tor tab (see [onion] above).
    // Outside Tor, fall back to HTTPS DuckDuckGo. Trailing dots ignored.
    final host = (Uri.tryParse(tmpl.replaceAll('%s', 'x'))?.host ?? '')
        .toLowerCase()
        .replaceAll(RegExp(r'\.+$'), '');
    if (!onion && (host == 'onion' || host.endsWith('.onion'))) {
      return fallback.replaceAll('%s', encoded);
    }
    return tmpl.replaceAll('%s', encoded);
  }
}
