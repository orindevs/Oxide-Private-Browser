import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../models/settings_model.dart' show customSearchError;
import 'site_policy.dart'
    show isNonPublicHost, normalizeSiteHost, registrableDomain;

/// A site the user browsed that advertises an OpenSearch engine with `<link rel="search">`.
/// The page's own script reports the description address only. Nothing is fetched until the user taps
/// Add. The list is kept in memory: Burn and Clear Browsing Data empty it, and a restart empties it too.
class OpenSearchSite {
  final String host;
  final Uri descriptionUrl;
  const OpenSearchSite({required this.host, required this.descriptionUrl});
}

/// A search engine read from an OpenSearch description. [template] has one %s for the query.
class OpenSearchEngine {
  final String name;
  final String template;
  const OpenSearchEngine({required this.name, required this.template});
}

class OpenSearchDiscovery {
  OpenSearchDiscovery._();

  static const int maxSites = 20;
  static const Duration _timeout = Duration(seconds: 6);
  static const int _maxBytes = 64 * 1024;

  /// Newest first, one entry per host.
  static final ValueNotifier<List<OpenSearchSite>> sites =
      ValueNotifier<List<OpenSearchSite>>(const []);

  /// A description address that may be fetched for a page on [pageHost]: https on the default
  /// port, no userinfo, a public host (never .onion, intranet, localhost or an IP literal),
  /// and on the same registrable domain as the page — the UI shows only the page's host, so
  /// the tap must not be aimed anywhere else. Returns the address with a normalised host.
  static Uri? _fetchableDescription(Uri desc, String pageHost) {
    if (desc.scheme != 'https' || desc.userInfo.isNotEmpty) return null;
    if (desc.hasPort && desc.port != 443) return null;
    final host = normalizeSiteHost(desc.host);
    if (isNonPublicHost(host)) return null;
    if (registrableDomain(host) != registrableDomain(pageHost)) return null;
    return desc.replace(host: host, fragment: '');
  }

  /// Records a page's description address. Only https descriptions from http(s) pages count.
  /// Onion and intranet pages never do, and the description must belong to the page's own site.
  static void record({
    required String pageUrl,
    required String descriptionUrl,
  }) {
    final page = Uri.tryParse(pageUrl);
    final desc = Uri.tryParse(descriptionUrl);
    if (page == null || desc == null) return;
    if (page.scheme != 'https' && page.scheme != 'http') return;
    final pageHost = normalizeSiteHost(page.host);
    if (isNonPublicHost(pageHost)) return;
    final fetchable = _fetchableDescription(desc, pageHost);
    if (fetchable == null) return;
    final site = OpenSearchSite(host: pageHost, descriptionUrl: fetchable);
    final next = [
      site,
      for (final s in sites.value)
        if (s.host != site.host) s,
    ];
    sites.value = List<OpenSearchSite>.unmodifiable(next.take(maxSites));
  }

  /// Drops one host (Clear Browsing Data for that site).
  static void forget(String host) {
    final h = normalizeSiteHost(host);
    sites.value = List<OpenSearchSite>.unmodifiable([
      for (final s in sites.value)
        if (s.host != h) s,
    ]);
  }

  /// Empties the list (Burn, Clear Browsing Data).
  static void clear() => sites.value = const [];

  /// Reads one OpenSearch description (XML). Returns the first HTML GET search that is valid as a
  /// custom engine, or null. Relative templates are resolved against [base]. Regex-based on purpose:
  /// descriptions are small and flat, and no XML package is needed.
  static OpenSearchEngine? parse(String xml, Uri base) {
    final shortName = RegExp(
      r'<ShortName[^>]*>([\s\S]*?)</ShortName>',
      caseSensitive: false,
    ).firstMatch(xml)?.group(1);
    var name = _cleanText(shortName ?? '');
    if (name.length > 32) name = name.substring(0, 32).trim();
    final label = name.isEmpty ? base.host : name;

    for (final m in RegExp(
      r'<Url\b([^>]*)>',
      caseSensitive: false,
    ).allMatches(xml)) {
      final attrs = m.group(1)!;
      final type = (_attr(attrs, 'type') ?? '').toLowerCase();
      if (type != 'text/html') continue;
      final method = (_attr(attrs, 'method') ?? 'GET').toUpperCase();
      if (method != 'GET') continue;
      final rel = (_attr(attrs, 'rel') ?? 'results').toLowerCase();
      if (rel != 'results') continue;
      final raw = _attr(attrs, 'template');
      if (raw == null) continue;
      final template = _toTemplate(raw, base);
      if (template == null) continue;
      if (customSearchError(label, template) != null) continue;
      return OpenSearchEngine(name: label, template: template);
    }
    return null;
  }

  /// Downloads a site's description and parses it. Null on any failure, a non-200 answer, or a body over 64 KB.
  /// No referrer and no cookies are sent. Called only from the user's tap.
  /// The address is re-validated here (a site object need not have come from [record]), redirects
  /// are followed manually for at most 3 hops and only to https on the exact same host, and one
  /// deadline covers every hop and the body, so a slow drip cannot hold the Add flow open.
  static Future<OpenSearchEngine?> fetch(OpenSearchSite site) async {
    final first = _fetchableDescription(
      site.descriptionUrl,
      normalizeSiteHost(site.host),
    );
    if (first == null) return null;
    final deadline = DateTime.now().add(_timeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) throw TimeoutException('opensearch fetch');
      return left;
    }

    var current = first;
    for (var hop = 0; hop <= 3; hop++) {
      if (DateTime.now().isAfter(deadline)) return null;
      final client = HttpClient()..connectionTimeout = remaining();
      try {
        final req = await client.getUrl(current).timeout(remaining());
        req.followRedirects = false;
        req.headers.set(
          'Accept',
          'application/opensearchdescription+xml, application/xml;q=0.9, */*;q=0.1',
        );
        final res = await req.close().timeout(remaining());
        if (res.statusCode >= 300 && res.statusCode < 400) {
          final location = res.headers.value(HttpHeaders.locationHeader);
          if (location == null || hop == 3) return null;
          final next = current.resolve(location);
          // No downgrade and no leaving the host the user was shown.
          if (next.scheme != 'https' ||
              normalizeSiteHost(next.host) != normalizeSiteHost(current.host) ||
              next.userInfo.isNotEmpty ||
              (next.hasPort && next.port != 443)) {
            return null;
          }
          current = next;
          continue;
        }
        if (res.statusCode != 200) {
          return null;
        }
        if (res.contentLength > _maxBytes) return null;
        final builder = BytesBuilder(copy: false);
        await for (final chunk in res.timeout(remaining())) {
          remaining();
          builder.add(chunk);
          if (builder.length > _maxBytes) return null;
        }
        final Uint8List bytes = builder.takeBytes();
        return parse(utf8.decode(bytes, allowMalformed: true), current);
      } catch (_) {
        return null;
      } finally {
        client.close(force: true);
      }
    }
    return null;
  }

  static String? _attr(String attrs, String name) {
    final m = RegExp(
      r'\b' + name + r'''\s*=\s*(?:"([^"]*)"|'([^']*)')''',
      caseSensitive: false,
    ).firstMatch(attrs);
    if (m == null) return null;
    return _decode(m.group(1) ?? m.group(2) ?? '');
  }

  /// Turns an OpenSearch template into a custom engine template with one %s. Null when it cannot be used.
  static String? _toTemplate(String raw, Uri base) {
    var t = raw
        .replaceAll('{searchTerms}', '%s')
        .replaceAll('{searchTerms?}', '%s');
    // An optional parameter (&lang={language?}) is dropped with its key. A required placeholder we cannot fill refuses the engine.
    t = t.replaceAll(RegExp(r'[&?][^&?=]*=\{[^{}]*\?\}'), '');
    t = t.replaceAll(RegExp(r'\{[^{}]*\?\}'), '');
    if (t.contains('{')) return null;
    if ('%s'.allMatches(t).length != 1) return null;
    try {
      const placeholder = '__OXIDE_TERMS__';
      final uri = base.resolveUri(Uri.parse(t.replaceAll('%s', placeholder)));
      // The engine being added must search the site the description came from, over https:
      // a description must not install an intranet or third-party search endpoint.
      if (uri.scheme != 'https' || uri.userInfo.isNotEmpty) return null;
      if (uri.hasPort && uri.port != 443) return null;
      final host = normalizeSiteHost(uri.host);
      if (isNonPublicHost(host)) return null;
      if (registrableDomain(host) != registrableDomain(base.host)) return null;
      final out = uri
          .replace(host: host)
          .toString()
          .replaceAll(placeholder, '%s');
      return out;
    } catch (_) {
      return null;
    }
  }

  static String _cleanText(String raw) =>
      _decode(raw.replaceAll(RegExp(r'<[^>]*>'), '')).trim();

  static String _decode(String raw) {
    return raw
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&');
  }
}
