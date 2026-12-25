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

/// Letter chip shown only while a site's favicon is being fetched, or
/// when the site has none. Never a generic globe for a website.
class SiteLetterFallback extends StatelessWidget {
  const SiteLetterFallback({
    super.key,
    required this.host,
    required this.size,
    this.color,
  });

  final String host;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final clean = host.trim().toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    final letter = clean.isEmpty ? '?' : clean.characters.first.toUpperCase();
    // Stable muted tint per host, so the same site always looks the same.
    var hash = 0;
    for (final c in clean.codeUnits) {
      hash = (hash * 31 + c) & 0x7fffffff;
    }
    final tint = HSLColor.fromAHSL(
      1,
      (hash % 360).toDouble(),
      0.45,
      0.62,
    ).toColor();
    return Container(
      key: const ValueKey('site-letter-fallback'),
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.20),
        borderRadius: BorderRadius.circular(size * 0.24),
        border: Border.all(color: tint.withValues(alpha: 0.45)),
      ),
      child: Center(
        child: Text(
          letter,
          style: TextStyle(
            fontSize: size * 0.58,
            height: 1,
            fontWeight: FontWeight.w700,
            color: color ?? tint,
          ),
        ),
      ),
    );
  }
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
          errorBuilder: (_, __, ___) => fallback,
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
