// The oxide:// address layer.
// GeckoView keeps its own moz-extension://<uuid>/<path> addresses for add-on pages. Those are never rewritten
// inside the engine. This file only translates them for the UI, in both directions:
// Engine → UI moz-extension://<uuid>/options.html → oxide://extensions/<slug>/settings
// other add-on pages → oxide://extensions/<slug>/<page>
// unknown extension → oxide://extension/settings
// UI → Engine oxide://extensions/<slug>/settings → the real optionsPageUrl (never the UI form)
// The address bar, Copy URL and the tab labels use these functions. No text they return contains "Mozilla".

import 'package:flutter/foundation.dart';

import 'addon_service.dart';

/// One installed extension, as the address layer sees it.
@immutable
class OxideExtensionEntry {
  const OxideExtensionEntry({
    required this.name,
    this.id,
    this.uuid,
    this.optionsUrl,
    this.allowedInPrivate = false,
  });

  final String name;

  /// The add-on's stable id (for example uBlock0@raymondhill.net), when known.
  /// Used only to tell apart extensions whose names slugify alike.
  final String? id;

  /// The moz-extension:// UUID host, when known separately from [optionsUrl]
  /// (an extension with no options page still has one). Without it, only the
  /// options page can be mapped back to an engine address.
  final String? uuid;

  /// The real moz-extension:// options page, or null when the extension has none.
  final String? optionsUrl;

  /// True when the extension is allowed in private browsing. Its options
  /// page still opens in a standard tab (blank in a private session).
  final bool allowedInPrivate;

  String get slug => OxideUrlMapper.slugFor(name);
  String? get engineUuid => uuid ?? OxideUrlMapper.uuidOf(optionsUrl);
}

/// What an oxide:// address asks for.
enum OxideRouteKind {
  newtab,
  extensions,
  extensionSettings,
  extensionPage,
  settings,
  history,
  bookmarks,
  downloads,
  sync,
  tor,
  unknown,
}

@immutable
class OxideRoute {
  const OxideRoute(this.kind, {this.slug, this.page});

  final OxideRouteKind kind;

  /// The extension's slug, for extension routes.
  final String? slug;

  /// The extension page name (for example "settings" or "popup"), for extension routes.
  final String? page;
}

class OxideUrlMapper {
  OxideUrlMapper._();

  /// The name shown when the extension cannot be identified.
  static const String fallbackLabel = 'Extension Settings';

  /// The address used when the extension cannot be identified.
  static const String fallbackOxide = 'oxide://extension/settings';

  static const String _engineScheme = 'moz-extension';

  /// The installed extensions, as last read from the native add-on list. Empty until the first read.
  static final ValueNotifier<List<OxideExtensionEntry>> directory =
      ValueNotifier<List<OxideExtensionEntry>>(const []);

  static bool _refreshing = false;

  /// Replaces the directory from a list the caller already holds (the Extensions screen does this).
  static void setDirectory(List<AddonInfo> addons) {
    directory.value = [
      for (final a in addons)
        OxideExtensionEntry(
          name: a.name,
          id: a.id.isEmpty ? null : a.id,
          optionsUrl: a.optionsUrl,
          allowedInPrivate: a.allowedInPrivate,
        ),
    ];
  }

  /// Reads the native add-on list into [directory]. One read at a time. A failed read keeps the last list.
  static Future<void> refreshDirectory() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      setDirectory(await AddonService.list());
    } catch (_) {
      // The address bar falls back to [fallbackLabel] until a read succeeds.
    } finally {
      _refreshing = false;
    }
  }

  static bool isExtensionUrl(String url) =>
      url.trimLeft().toLowerCase().startsWith('$_engineScheme://');

  static bool isOxideUrl(String text) =>
      text.trim().toLowerCase().startsWith('oxide://');

  /// Extension pages hide website-only actions (Share).
  static bool hidesWebsiteActions(String url) => isExtensionUrl(url);

  /// The UUID host of a moz-extension:// URL, or null for any other URL.
  static String? uuidOf(String? url) {
    if (url == null || !isExtensionUrl(url)) return null;
    final host = Uri.tryParse(url.trim())?.host ?? '';
    return host.isEmpty ? null : host;
  }

  /// A URL-safe name: lower case, words joined by dashes. Never empty.
  static String slugFor(String name) {
    final s = name
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return s.isEmpty ? 'extension' : s;
  }

  static OxideExtensionEntry? entryForUrl(
    String engineUrl, {
    List<OxideExtensionEntry>? entries,
  }) {
    final uuid = uuidOf(engineUrl);
    if (uuid == null) return null;
    for (final e in entries ?? directory.value) {
      if (e.engineUuid == uuid) return e;
    }
    return null;
  }

  /// The slug that identifies [entry] among [entries]. The plain name slug
  /// when it is unique; when two names slugify alike ("Foo Bar" / "Foo-Bar",
  /// or both falling back to "extension"), a short stable suffix from the
  /// add-on id / UUID / options address is added, so each extension keeps its
  /// own oxide:// address instead of opening whichever came first.
  static String uniqueSlugFor(
    OxideExtensionEntry entry, {
    List<OxideExtensionEntry>? entries,
  }) {
    final all = entries ?? directory.value;
    final base = entry.slug;
    if (all.where((e) => e.slug == base).length <= 1) return base;
    final source =
        entry.id ?? entry.engineUuid ?? entry.optionsUrl ?? entry.name;
    return '$base-${_shortHash(source)}';
  }

  /// FNV-1a, as 8 hex digits. Stable across runs, unlike Object.hashCode.
  static String _shortHash(String source) {
    var hash = 0x811c9dc5;
    for (final unit in source.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  static OxideExtensionEntry? entryForSlug(
    String slug, {
    List<OxideExtensionEntry>? entries,
  }) {
    final all = entries ?? directory.value;
    for (final e in all) {
      if (uniqueSlugFor(e, entries: all) == slug) return e;
    }
    // A plain slug from before disambiguation still works when it names
    // exactly one extension. When it names several, it must not guess: the
    // caller falls back to the Extensions list.
    final plain = all.where((e) => e.slug == slug).toList();
    return plain.length == 1 ? plain.single : null;
  }

  /// True only for the extension's real options page: same UUID and same path
  /// as [OxideExtensionEntry.optionsUrl]. A page merely named settings.html or
  /// options.html is an ordinary page, not the options page.
  static bool _isOptionsPage(String engineUrl, OxideExtensionEntry? entry) {
    if (entry?.optionsUrl == null) return false;
    if (uuidOf(engineUrl) == null ||
        uuidOf(engineUrl) != uuidOf(entry!.optionsUrl)) {
      return false;
    }
    final path = Uri.tryParse(engineUrl)?.path ?? '';
    final optionsPath = Uri.tryParse(entry.optionsUrl!)?.path;
    return optionsPath != null && optionsPath.isNotEmpty && optionsPath == path;
  }

  /// The last path segment without ".html", as a slug. "page" when there is none.
  static String _pageName(String engineUrl) {
    final segs = Uri.tryParse(engineUrl)?.pathSegments ?? const <String>[];
    if (segs.isEmpty) return 'page';
    var last = segs.last;
    if (last.toLowerCase().endsWith('.html')) {
      last = last.substring(0, last.length - 5);
    }
    if (last.trim().isEmpty) return 'page';
    return slugFor(last);
  }

  static String _titleOf(String slug) => slug
      .split('-')
      .where((w) => w.isNotEmpty)
      .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');

  /// Engine → UI. The oxide:// address for a moz-extension:// URL. Any other URL is returned unchanged.
  /// The page's directory, query and fragment are kept, so copying and
  /// reopening the address returns to the same page state. The ".html" of the
  /// last segment is dropped, except for a non-options page named
  /// settings.html, where keeping it is what tells it apart from the reserved
  /// "../settings" options address.
  static String toOxide(String url, {List<OxideExtensionEntry>? entries}) {
    if (!isExtensionUrl(url)) return url;
    final all = entries ?? directory.value;
    final entry = entryForUrl(url, entries: all);
    if (entry == null) return fallbackOxide;
    final slug = uniqueSlugFor(entry, entries: all);
    final uri = Uri.tryParse(url.trim());
    final suffix = StringBuffer();
    if (uri != null && uri.hasQuery) suffix.write('?${uri.query}');
    if (uri != null && uri.hasFragment) suffix.write('#${uri.fragment}');
    if (_isOptionsPage(url, entry)) {
      return 'oxide://extensions/$slug/settings$suffix';
    }
    final segs = (uri?.pathSegments ?? const <String>[])
        .where((x) => x.isNotEmpty)
        .toList();
    if (segs.isEmpty) return 'oxide://extensions/$slug/page$suffix';
    var last = segs.last;
    if (last.toLowerCase().endsWith('.html')) {
      final stripped = last.substring(0, last.length - 5);
      if (stripped.isNotEmpty &&
          !(segs.length == 1 && stripped.toLowerCase() == 'settings')) {
        last = stripped;
      }
    }
    final page = [
      ...segs.take(segs.length - 1),
      last,
    ].map(Uri.encodeComponent).join('/');
    return 'oxide://extensions/$slug/$page$suffix';
  }

  /// The resting label of an extension page: "<Name> · Settings" for the options page.
  /// "Extension Settings" when the extension cannot be identified. Other URLs give "".
  static String labelFor(String url, {List<OxideExtensionEntry>? entries}) {
    if (!isExtensionUrl(url)) return '';
    final entry = entryForUrl(url, entries: entries);
    final name = entry?.name.trim() ?? '';
    if (entry == null || name.isEmpty) return fallbackLabel;
    if (_isOptionsPage(url, entry)) return '$name · Settings';
    return '$name · ${_titleOf(_pageName(url))}';
  }

  /// UI → engine. Parses an oxide:// address. Anything that is not oxide:// is unknown.
  static OxideRoute parse(String oxide) {
    final uri = Uri.tryParse(oxide.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'oxide') {
      return const OxideRoute(OxideRouteKind.unknown);
    }
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    switch (uri.host.toLowerCase()) {
      case 'newtab':
        return const OxideRoute(OxideRouteKind.newtab);
      case 'extensions':
        if (segs.length < 2) return const OxideRoute(OxideRouteKind.extensions);
        final slug = slugFor(segs[0]);
        // The page keeps its directory and its exact name (settings.html is a
        // page; only the bare reserved segment "settings" is the options page).
        final page = segs.sublist(1).join('/');
        if (page == 'settings') {
          return OxideRoute(
            OxideRouteKind.extensionSettings,
            slug: slug,
            page: page,
          );
        }
        return OxideRoute(OxideRouteKind.extensionPage, slug: slug, page: page);
      case 'extension':
        // The fallback form. The Extensions list is the graceful target.
        return const OxideRoute(OxideRouteKind.extensions);
      case 'settings':
        return const OxideRoute(OxideRouteKind.settings);
      case 'history':
        return const OxideRoute(OxideRouteKind.history);
      case 'bookmarks':
        return const OxideRoute(OxideRouteKind.bookmarks);
      case 'downloads':
        return const OxideRoute(OxideRouteKind.downloads);
      case 'sync':
        return const OxideRoute(OxideRouteKind.sync);
      case 'tor':
        return const OxideRoute(OxideRouteKind.tor);
      default:
        return const OxideRoute(OxideRouteKind.unknown);
    }
  }

  /// UI → engine. The real moz-extension:// address for an oxide:// extension
  /// address: the options page for "../settings", the named page otherwise.
  /// Query and fragment from the oxide:// address are carried over. Null when
  /// the extension is unknown/ambiguous, has no options page (settings), or
  /// its UUID is not known (other pages).
  static String? engineUrlFor(
    String oxide, {
    List<OxideExtensionEntry>? entries,
  }) {
    final r = parse(oxide);
    if (r.slug == null) return null;
    final entry = entryForSlug(r.slug!, entries: entries);
    if (entry == null) return null;
    // Query/fragment are carried over as written (no decode/re-encode round
    // trip). When the oxide:// address has neither, the base address keeps
    // its own (an options page may open on a fragment of its own).
    String withState(String base) {
      final hashAt = oxide.indexOf('#');
      final fragment = hashAt < 0 ? null : oxide.substring(hashAt + 1);
      final head = hashAt < 0 ? oxide : oxide.substring(0, hashAt);
      final queryAt = head.indexOf('?');
      final query = queryAt < 0 ? null : head.substring(queryAt + 1);
      if (query == null && fragment == null) return base;
      var cut = base.length;
      if (query != null) {
        final q = base.indexOf('?');
        if (q >= 0 && q < cut) cut = q;
      }
      final h = base.indexOf('#');
      if (h >= 0 && h < cut) cut = h;
      final out = StringBuffer(base.substring(0, cut));
      if (query != null) out.write('?$query');
      if (fragment != null) out.write('#$fragment');
      return out.toString();
    }

    if (r.kind == OxideRouteKind.extensionSettings) {
      final options = entry.optionsUrl;
      return options == null ? null : withState(options);
    }
    if (r.kind != OxideRouteKind.extensionPage || r.page == null) return null;
    final uuid = entry.engineUuid;
    if (uuid == null) return null;
    final segs = r.page!.split('/');
    if (segs.any((x) => x.isEmpty || x == '.' || x == '..')) return null;
    var last = segs.last;
    // toOxide drops a trailing ".html"; put it back unless the segment kept
    // a page extension of its own (settings.html, page.htm, …).
    if (!RegExp(
      r'\.(html?|xhtml|shtml|jsp|php|aspx)$',
      caseSensitive: false,
    ).hasMatch(last)) {
      last = '$last.html';
    }
    final path = [
      ...segs.take(segs.length - 1),
      last,
    ].map(Uri.encodeComponent).join('/');
    return withState('$_engineScheme://$uuid/$path');
  }
}
