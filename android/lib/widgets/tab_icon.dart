import 'package:flutter/material.dart';

import '../models/tab_model.dart';
import 'oxide_icon.dart';

/// Tab icon. Standard tabs show the site's own icon once it has arrived; private and onion
/// tabs always keep their mode icon. Falls back to the mode icon until then.
class TabIcon extends StatelessWidget {
  const TabIcon({
    super.key,
    required this.tab,
    required this.size,
    required this.color,
  });

  final TabModel tab;
  final double size;
  final Color color;

  /// Bare host for comparison: `displayHost` may be `host:port` or
  /// `[ipv6]:port` while `faviconHost` is the bare `Uri.host`, so strip the
  /// port and IPv6 brackets (and case/trailing dots) from both sides.
  /// `www.` is deliberately kept: it is a different origin's icon.
  static String bareHost(String host) {
    var h = host.trim().toLowerCase();
    if (h.startsWith('[')) {
      final end = h.indexOf(']');
      if (end > 0) h = h.substring(1, end);
    } else {
      // Only a single colon with a numeric suffix is host:port; a bare
      // IPv6 literal (faviconHost, e.g. :1) has several colons that are
      // part of the address and must be kept whole.
      final colon = h.indexOf(':');
      if (colon > 0 &&
          colon == h.lastIndexOf(':') &&
          RegExp(r'^\d+$').hasMatch(h.substring(colon + 1))) {
        h = h.substring(0, colon);
      }
    }
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    return h;
  }

  /// True when the stored favicon belongs to the host the tab now shows.
  static bool faviconMatches(String faviconHost, String displayHost) {
    final fav = bareHost(faviconHost);
    return fav.isNotEmpty && fav == bareHost(displayHost);
  }

  @override
  Widget build(BuildContext context) {
    final fav = tab.favicon;
    final useFavicon =
        fav != null &&
        !tab.isPrivate &&
        faviconMatches(tab.faviconHost, tab.displayHost);
    if (useFavicon) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: Image.memory(
          fav,
          width: size,
          height: size,
          fit: BoxFit.contain,
          gaplessPlayback: true,
        ),
      );
    }
    return OxideIcon(tabIconName(tab), color: color, size: size);
  }
}
