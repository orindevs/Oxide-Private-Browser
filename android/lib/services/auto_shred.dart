// Auto-Shred Sites. When the last tab on a listed site closes, that site's cookies, site storage and
// caches are cleared. Only sites on the user's list are affected. Nothing happens while the list is empty.
// Any tab kind (standard, private, onion) can trigger a shred, as the user chose on.
// An open or waiting tab on the same base domain, of any kind, blocks it.
import 'login_capture.dart';
import 'platform_service.dart';

/// The list entry for [input], for example "example.com". A leading "www." is removed. Null when [input] is not a web address.
String? autoShredEntry(String input) {
  final site = LoginCapture.siteFromInput(input);
  if (site == null) return null;
  var entry = site.startsWith('www.') ? site.substring(4) : site;
  entry = _matchHost(entry);
  return entry.isEmpty ? null : entry;
}

/// Host form used only for matching: trimmed, lower case, no trailing dot(s).
/// A trailing dot is the same site (example.com. == example.com), so it must not bypass the list.
String _matchHost(String host) {
  var h = host.trim().toLowerCase();
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  return h;
}

/// The list entry that covers [host] (the entry itself or one of its sub-domains). Null when none does.
String? autoShredDomainFor(String host, List<String> domains) {
  final h = _matchHost(host);
  if (h.isEmpty) return null;
  // The longest matching entry wins, so the result never depends on list order:
  // with [example.com, sub.example.com] a sub.example.com tab shreds only sub.example.com.
  String? best;
  for (final raw in domains) {
    final d = _matchHost(raw);
    if (d.isEmpty) continue;
    if ((h == d || h.endsWith('.$d')) &&
        (best == null || d.length > best.length)) {
      best = d;
    }
  }
  return best;
}

/// The list entry to shred now, or null. [closedHost] is the host of the tab that just left the window after its
/// Undo window. [openHosts] are the hosts of every other tab that is still open or still waiting for Undo.
String? autoShredTarget({
  required String closedHost,
  required List<String> domains,
  required Iterable<String> openHosts,
}) {
  if (domains.isEmpty) return null;
  final entry = autoShredDomainFor(closedHost, domains);
  if (entry == null) return null;
  for (final h in openHosts) {
    if (autoShredDomainFor(h, [entry]) != null) return null;
  }
  return entry;
}

/// Clears cookies and site storage for [entry] through the native bridge. Returns true when the bridge reports success.
Future<bool> runAutoShred(String entry) async {
  try {
    final r = await PlatformService.instance.clearSiteData(entry);
    return r['ok'] == true;
  } catch (_) {
    return false;
  }
}
