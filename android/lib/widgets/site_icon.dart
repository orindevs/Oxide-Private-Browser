import 'package:flutter/material.dart';

import '../services/favicon_fetcher.dart';
import '../services/favicon_store.dart';

/// A site's own icon when one is saved for [host]. Otherwise [fallback], which is usually
/// the first letter of the title (shown while the icon loads, or when it cannot be had). Rebuilds when the
/// icon store changes. With [fetchMissing] the icon is fetched when it is not saved.
/// Hosts whose favicon is a near-black glyph on transparency (GitHub's
/// octocat, Wikipedia's W, X, Apple, Notion..). On Oxide's dark tiles
/// they are effectively invisible, so they get a light chip behind the
/// glyph. Suffix match covers subdomains.
const Set<String> kDarkGlyphHosts = {
  'github.com',
  'wikipedia.org',
  'x.com',
  'twitter.com',
  'apple.com',
  'notion.so',
  'medium.com',
  'gitlab.com',
};

bool siteIconNeedsLightBackdrop(String host) {
  final h = host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
  return kDarkGlyphHosts.any((d) => h == d || h.endsWith('.$d'));
}

class SiteIcon extends StatelessWidget {
  const SiteIcon({
    super.key,
    required this.host,
    required this.size,
    required this.fallback,
    this.fetchMissing = false,
  });

  final String host;
  final double size;
  final Widget fallback;
  final bool fetchMissing;

  @override
  Widget build(BuildContext context) {
    if (fetchMissing && host.isNotEmpty) FaviconFetcher.ensure(host);
    return ValueListenableBuilder<int>(
      valueListenable: FaviconStore.version,
      builder: (context, _, __) {
        final png = FaviconStore.forHost(host);
        if (png == null) return fallback;
        final img = Image.memory(
          png,
          width: size,
          height: size,
          fit: BoxFit.contain,
          gaplessPlayback: true,
        );
        if (!siteIconNeedsLightBackdrop(host)) {
          // Rounded like an app icon: a favicon with its own opaque
          // background never reads as a hard square box on a glass tile.
          return ClipRRect(
            borderRadius: BorderRadius.circular(size * 0.24),
            child: img,
          );
        }
        // Light chip so a black-on-transparent glyph reads on dark tiles.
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
      },
    );
  }
}
