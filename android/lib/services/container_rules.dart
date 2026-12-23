// Auto-assign domain rules for containers. A rule for work.example.com also covers its subdomains.
import 'dart:convert';

import '../models/settings_model.dart';

class ContainerRules {
  ContainerRules._();

  static final RegExp _hostPattern = RegExp(r'^[a-z0-9-]+(\.[a-z0-9-]+)+$');

  /// Turns typed input (a host, a URL, or a host with a port or path) into a bare host.
  /// Returns null when the result is not a valid host.
  static String? normalizeHost(String raw) {
    var h = raw.trim().toLowerCase();
    h = h.replaceFirst(RegExp(r'^https?://'), '');
    h = h.split('/').first.split('?').first.split('#').first;
    final colon = h.indexOf(':');
    if (colon >= 0) h = h.substring(0, colon);
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    if (h.isEmpty || h.length > 253 || !_hostPattern.hasMatch(h)) return null;
    return h;
  }

  /// Parses the stored JSON into slot → hosts. Bad entries are dropped, never thrown.
  static Map<int, List<String>> parse(String raw) {
    final out = <int, List<String>>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return out;
      decoded.forEach((key, value) {
        final slot = int.tryParse(key.toString());
        if (slot == null ||
            slot < 0 ||
            slot >= kContainerSlots ||
            value is! List) {
          return;
        }
        final hosts = <String>[];
        for (final item in value) {
          if (item is! String) continue;
          final host = normalizeHost(item);
          if (host != null && !hosts.contains(host)) hosts.add(host);
        }
        if (hosts.isNotEmpty) out[slot] = hosts;
      });
    } catch (_) {
      // Malformed stored JSON: no rules.
    }
    return out;
  }

  /// Serialises slot → hosts back to the stored form.
  static String encode(Map<int, List<String>> rules) {
    final clean = <String, List<String>>{};
    rules.forEach((slot, hosts) {
      if (slot >= 0 && slot < kContainerSlots && hosts.isNotEmpty) {
        clean['$slot'] = hosts;
      }
    });
    return jsonEncode(clean);
  }

  /// Host → slot, as the native router expects. When a host is listed twice, the lower slot wins.
  static Map<String, int> routeMap(String raw) {
    final out = <String, int>{};
    final rules = parse(raw);
    final slots = rules.keys.toList()..sort();
    for (final slot in slots) {
      for (final host in rules[slot]!) {
        out.putIfAbsent(host, () => slot);
      }
    }
    return out;
  }

  /// The slot a host belongs to, or null. A host matches a rule when it equals the rule or ends with ".rule".
  /// The longest matching rule wins.
  static int? slotForHost(String host, Map<String, int> routes) {
    // A trailing dot is the same site (example.com. == example.com), so strip it from the
    // candidate and from each rule before matching; case is folded on both sides too.
    final h = _matchHost(host);
    if (h.isEmpty) return null;
    String? best;
    int? slot;
    routes.forEach((rawRule, s) {
      final rule = _matchHost(rawRule);
      if (rule.isEmpty) return;
      final matches = h == rule || h.endsWith('.$rule');
      if (matches && (best == null || rule.length > best!.length)) {
        best = rule;
        slot = s;
      }
    });
    return slot;
  }

  /// Host form used only for matching: trimmed, lower case, no trailing dot(s).
  static String _matchHost(String host) {
    var h = host.trim().toLowerCase();
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    return h;
  }

  /// The slot a URL belongs to, or null. Only http and https URLs route.
  static int? slotForUrl(String url, Map<String, int> routes) {
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    final host = uri.host;
    if (host.isEmpty) return null;
    return slotForHost(host, routes);
  }
}
