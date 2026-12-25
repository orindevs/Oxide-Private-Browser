import 'package:flutter/material.dart';

import '../models/tab_model.dart';
import '../services/favicon_fetcher.dart';
import '../services/favicon_store.dart';
import 'oxide_icon.dart';
import 'site_icon.dart' show SiteLetterFallback, siteIconNeedsLightBackdrop;

/// Tab icon. Standard tabs show the site's own icon: the live one once
/// it has arrived, otherwise the cached icon for that host (kept on
/// disk in [FaviconStore], so restored and inactive tabs show their
/// real favicon instead of a globe). On a cache miss the favicon is
/// fetched and cached (standard http/https tabs only; the fetcher
/// itself refuses private/onion/local hosts and stays off while Tor
/// is on), with a site-letter chip meanwhile — never a globe for a
/// website. Private and onion tabs always keep their mode icon and
/// never read the cache or fetch.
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
    return ValueListenableBuilder<int>(
      valueListenable: FaviconStore.version,
      builder: (context, _, __) {
        final live = tab.favicon;
        final fav = tab.isPrivate
            ? null
            : (live != null && faviconMatches(tab.faviconHost, tab.displayHost)
                  ? live
                  : FaviconStore.forHost(tab.displayHost));
        if (fav == null) {
          if (tab.isPrivate) {
            return OxideIcon(tabIconName(tab), color: color, size: size);
          }
          final uri = Uri.tryParse(tab.url);
          final host = bareHost(tab.displayHost);
          if ((uri?.scheme == 'http' || uri?.scheme == 'https') &&
              host.isNotEmpty) {
            // Cache miss: fetch + cache it, then FaviconStore.version
            // rebuilds this icon with the real favicon.
            FaviconFetcher.ensure(host);
            return SiteLetterFallback(host: host, size: size);
          }
          // Internal pages (New Tab etc.) have no website favicon.
          return OxideIcon('home', color: color, size: size);
        }
        final img = Image.memory(
          fav,
          width: size,
          height: size,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => tab.isPrivate
              ? OxideIcon(tabIconName(tab), color: color, size: size)
              : SiteLetterFallback(host: bareHost(tab.displayHost), size: size),
        );
        // Dark-glyph favicons (GitHub, Wikipedia…) need a light chip
        // to read on Oxide's dark tiles, same as SiteIcon.
        if (siteIconNeedsLightBackdrop(tab.displayHost)) {
          return Container(
            width: size,
            height: size,
            padding: EdgeInsets.all(size * 0.08),
            decoration: BoxDecoration(
              color: const Color(0xFFF4F4F6),
              borderRadius: BorderRadius.circular(size * 0.22),
            ),
            child: img,
          );
        }
        return ClipRRect(borderRadius: BorderRadius.circular(3), child: img);
      },
    );
  }
}
