import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'bounded_http.dart';

/// The string, or null when it is missing or blank.
String? _addonNonEmpty(String? v) => (v == null || v.trim().isEmpty) ? null : v;

/// A channel list of strings, trimmed and de-duplicated; anything else is empty.
List<String> _addonStringList(Object? v) {
  if (v is! List) return const [];
  final seen = <String>{};
  return [
    for (final e in v)
      if (e is String && e.trim().isNotEmpty && seen.add(e.trim())) e.trim(),
  ];
}

/// One installed add-on, as the Extensions & Add-ons screen shows it.
/// Built-in modules and system routing extensions never reach Dart (the Kotlin side leaves them out).
class AddonInfo {
  final String id;
  final String name;
  final String version;
  final String description;
  final bool enabled;

  /// Effective private access: the master switch AND [privateChoice] (what GeckoView reports).
  final bool allowedInPrivate;

  /// The row's own "Allow in Private & Tor Tabs" choice (uBlock defaults on, the rest off).
  final bool privateChoice;

  /// The extension's settings page (e.g. uBlock's dashboard). Null when it has none.
  final String? optionsUrl;

  /// Shipped by Oxide itself (uBlock). It can be switched off, but not removed.
  final bool bundled;

  /// The 96 px icon cached natively (cacheDir/ext_icons). Null when the engine has none.
  final String? iconPath;

  /// The publisher named in the add-on's metadata. Empty when unknown.
  final String creatorName;

  /// Granted API permissions (required + granted optional), for the
  /// permissions review screen. Empty on older native replies.
  final List<String> permissions;

  /// Granted host origins (match patterns, e.g. `<all_urls>`), as above.
  final List<String> origins;

  const AddonInfo({
    required this.id,
    required this.name,
    required this.version,
    this.description = '',
    required this.enabled,
    this.allowedInPrivate = false,
    this.privateChoice = true,
    this.optionsUrl,
    this.bundled = false,
    this.iconPath,
    this.creatorName = '',
    this.permissions = const [],
    this.origins = const [],
  });

  /// Only a user-installed add-on can be removed (decided).
  bool get removable => !bundled;

  factory AddonInfo.fromMap(Map<dynamic, dynamic> m) {
    final options = (m['optionsUrl'] as String?)?.trim();
    return AddonInfo(
      id: m['id'] as String? ?? '',
      name: m['name'] as String? ?? '',
      version: m['version'] as String? ?? '',
      description: m['description'] as String? ?? '',
      enabled: m['enabled'] as bool? ?? false,
      allowedInPrivate:
          (m['allowedInPrivateBrowsing'] ?? m['allowedInPrivate']) as bool? ??
          false,
      privateChoice: m['privateChoice'] as bool? ?? true,
      optionsUrl: (options == null || options.isEmpty) ? null : options,
      bundled: m['bundled'] as bool? ?? false,
      iconPath: _addonNonEmpty(m['iconPath'] as String?),
      creatorName: m['creatorName'] as String? ?? '',
      permissions: _addonStringList(m['permissions']),
      origins: _addonStringList(m['origins']),
    );
  }
}

/// A permission prompt the user must answer before an add-on installs.
class AddonPrompt {
  final int promptId;
  final String id;
  final List<String> permissions;
  final List<String> origins;

  /// Metadata for the install sheet. Name falls back to the id.
  final String name;
  final String creator;
  final String version;
  final String description;

  /// The 96 px icon file (cacheDir/ext_icons), or null for the letter fallback.
  final String? iconPath;

  const AddonPrompt({
    required this.promptId,
    required this.id,
    required this.permissions,
    required this.origins,
    this.name = '',
    this.creator = '',
    this.version = '',
    this.description = '',
    this.iconPath,
  });

  factory AddonPrompt.fromMap(Map<dynamic, dynamic> m) => AddonPrompt(
    promptId: m['promptId'] as int? ?? 0,
    id: m['id'] as String? ?? '',
    permissions: (m['permissions'] as List?)?.cast<String>() ?? const [],
    origins: (m['origins'] as List?)?.cast<String>() ?? const [],
    name: (m['name'] as String?)?.trim().isNotEmpty == true
        ? (m['name'] as String).trim()
        : (m['id'] as String? ?? ''),
    creator: m['creator'] as String? ?? '',
    version: m['version'] as String? ?? '',
    description: m['description'] as String? ?? '',
    iconPath: _addonNonEmpty(m['iconPath'] as String?),
  );
}

/// Add-ons on the GeckoView engine. Off while the engine is off.
class AddonService {
  static const MethodChannel _methods = MethodChannel(
    'org.oxide.browser/addons',
  );
  static const EventChannel _events = EventChannel(
    'org.oxide.browser/addon_events',
  );

  /// Only addons.mozilla.org over https. Same rule as AddonManager.kt.
  static String? urlRefusal(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return 'That is not a web address.';
    if (uri.scheme != 'https') {
      return 'Add-ons can only be installed over a secure (https) link.';
    }
    if (uri.host != 'addons.mozilla.org') {
      return 'Add-ons can only be installed from addons.mozilla.org.';
    }
    return null;
  }

  /// True for the add-on file link on the store ("Add to Firefox" target, ends in .xpi).
  /// Same rule as AddonManager.isStoreInstallLink on the Kotlin side.
  static bool isStoreInstallLink(String url) {
    if (urlRefusal(url) != null) return false;
    final path = Uri.parse(url.trim()).path.toLowerCase();
    return path.endsWith('.xpi') || path.contains('/downloads/file/');
  }

  /// Store page link, e.g. https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/.
  static final RegExp _pagePath = RegExp(
    r'^(?:/[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,4})?)?(?:/(?:firefox|android))?/addon/([A-Za-z0-9._-]+)(?:/.*)?$',
  );

  /// Returns the add-on name (slug) when [url] is a store page link, or null for any other link.
  static String? storePageSlug(String url) {
    if (urlRefusal(url) != null) return null;
    final m = _pagePath.firstMatch(Uri.parse(url.trim()).path);
    return m?.group(1);
  }

  /// Pure: the install file address from the store's JSON, or null when the add-on has no usable file.
  static String? fileUrlFromApi(String body) => fileFromApi(body).url;

  /// Pure: the install file address and the add-on's AMO guid from the
  /// store's JSON. The guid is the id the installed add-on must claim
  /// callers pass it to [install] as expectedId so a substituted
  /// file cannot install under a different id. Either field is null when
  /// the JSON does not carry a usable one.
  static ({String? url, String? guid}) fileFromApi(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return (url: null, guid: null);
      final rawGuid = decoded['guid'];
      final guid = rawGuid is String && rawGuid.trim().isNotEmpty
          ? rawGuid.trim()
          : null;
      final version = decoded['current_version'];
      if (version is! Map) return (url: null, guid: guid);
      final file = version['file'];
      if (file is! Map) return (url: null, guid: guid);
      final status = file['status'];
      if (status is String && status != 'public') {
        return (url: null, guid: guid);
      }
      final url = file['url'];
      if (url is! String || urlRefusal(url) != null) {
        return (url: null, guid: guid);
      }
      return (url: url, guid: guid);
    } catch (_) {
      return (url: null, guid: null);
    }
  }

  /// One lookup by name. Returns the install file address and the
  /// AMO guid (for [install]'s expectedId), or a short error code.
  /// This is a plain request to addons.mozilla.org, so the screen refuses it while Tor is on.
  static Future<({String? url, String? error, String? guid})> lookupInstallUrl(
    String slug, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final uri = Uri.https(
        'addons.mozilla.org',
        '/api/v5/addons/addon/${Uri.encodeComponent(slug)}/',
      );
      final req = await client.getUrl(uri).timeout(timeout);
      // The lookup is pinned to addons.mozilla.org: a redirect must not
      // carry it to another (potentially LAN) host.
      req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 14)',
      );
      final res = await req.close().timeout(timeout);
      if (res.statusCode == 404) {
        return (url: null, error: 'not_found', guid: null);
      }
      if (res.statusCode != 200) {
        return (url: null, error: 'store_error', guid: null);
      }
      // Streamed with a hard cap and deadline: the AMO JSON for one
      // add-on is far under 1 MB, and a hostile body must not exhaust
      // memory inside the timeout window.
      final body = utf8.decode(
        await readBoundedBody(res, maxBytes: 1024 * 1024, timeout: timeout),
      );
      final file = fileFromApi(body);
      if (file.url == null) {
        return (url: null, error: 'no_file', guid: file.guid);
      }
      return (url: file.url, error: null, guid: file.guid);
    } catch (_) {
      return (url: null, error: 'network', guid: null);
    } finally {
      client.close(force: true);
    }
  }

  /// Plain-English reason for a failed install. [detail] is the engine's own message, if it sent one.
  static String explain(String? error, {String? detail}) {
    switch (error) {
      case 'not_https':
        return 'Add-ons can only be installed over a secure (https) link.';
      case 'not_store':
        return 'Add-ons can only be installed from addons.mozilla.org.';
      case 'bad_url':
        return 'That is not a web address.';
      case 'not_found':
        return 'No add-on with that name was found on addons.mozilla.org.';
      case 'no_file':
        return 'This add-on has no installable file right now.';
      case 'store_error':
        return 'addons.mozilla.org did not answer as expected. Try again later.';
      case 'network':
        return 'Could not reach addons.mozilla.org. Check the connection and try again.';
      case 'unsigned':
        return 'Only add-ons signed by Mozilla can be installed in this build.';
      case 'too_large':
        return 'That add-on file is larger than 50 MB.';
      case 'read_failed':
        return 'Could not read that file.';
      case 'no_answer':
        return 'Oxide could not reach your add-ons. Nothing was changed.';
      case 'reserved_id':
        return 'That add-on claims an Oxide internal id, so it was refused. Nothing was changed.';
      case 'reserved_id_uninstall_failed':
        return 'That add-on claims an Oxide internal id and could not be removed automatically. Remove it from Extensions.';
      case 'unexpected_id':
        return 'The installed add-on did not match the one from addons.mozilla.org, so it was removed. Nothing was kept.';
      case 'unexpected_id_uninstall_failed':
        return 'The installed add-on did not match the one from addons.mozilla.org and could not be removed automatically. Remove it from Extensions.';
      case 'private_access_failed':
        return 'The add-on was installed, but its private-tab access could not be set as chosen. Check it in Extensions.';
      case 'list_failed':
        return 'Oxide could not list your add-ons. Nothing was changed; try again.';
    }
    final d = (detail ?? error ?? '').trim();
    if (d.isEmpty || d == 'install_failed') {
      return 'Oxide could not install this file. Nothing was changed.';
    }
    // Unknown native detail stays in logs, never on screen.
    return 'Install failed. Nothing was changed. Check your connection and try again.';
  }

  static Future<List<AddonInfo>> list() async {
    final raw = await _methods.invokeListMethod<dynamic>('list') ?? const [];
    return raw.whereType<Map>().map(AddonInfo.fromMap).toList();
  }

  /// Installs from a store link. [onboarding] marks a Step 4 install (auto-approved, no sheet).
  /// [expectedId] is the AMO guid from [lookupInstallUrl]: when
  /// given, native refuses/removes an install whose id does not match.
  static Future<Map<String, dynamic>> install(
    String url, {
    bool onboarding = false,
    String? expectedId,
  }) async {
    final res = await _methods.invokeMapMethod<String, dynamic>('install', {
      'url': url.trim(),
      'onboarding': onboarding,
      if (expectedId != null) 'expectedId': expectedId,
    });
    return res ?? {'ok': false, 'error': 'no_answer'};
  }

  /// uBlock Origin from its AMO file. Native checks list() first and installs only when it is missing
  /// (install with INSTALLATION_METHOD_ONBOARDING, never ensureBuiltIn). Returns {ok, present} or {ok: false, error}.
  /// uBlock from its AMO file (native: list() first, then the onboarding install). The bundled XPI is not used.
  static Future<Map<String, dynamic>> installUblockFromStore() async {
    final res = await _methods.invokeMapMethod<String, dynamic>(
      'installUblock',
    );
    return res ?? {'ok': false, 'error': 'no_answer'};
  }

  /// Installs a .xpi the user picked from storage. [uri] comes from the file picker (content:/).
  static Future<Map<String, dynamic>> installLocal(String uri) async {
    final res = await _methods.invokeMapMethod<String, dynamic>(
      'installLocal',
      {'uri': uri},
    );
    return res ?? {'ok': false, 'error': 'no_answer'};
  }

  static Future<bool> setEnabled(String id, bool on) async =>
      await _methods.invokeMethod<bool>('setEnabled', {'id': id, 'on': on}) ??
      false;

  /// The "Extensions in private tabs" switch. Onion (Tor) tabs follow it too (private mode).
  static Future<bool> privateAllowed() async =>
      await _methods.invokeMethod<bool>('privateAllowed') ?? true;

  static Future<bool> setPrivateAllowed(bool on) async =>
      await _methods.invokeMethod<bool>('setPrivateAllowed', {'on': on}) ??
      false;

  /// The row's own "Allow in Private & Tor Tabs" choice. It applies only while the master switch is on.
  static Future<bool> setExtPrivate(String id, bool on) async =>
      await _methods.invokeMethod<bool>('setExtPrivate', {
        'id': id,
        'on': on,
      }) ??
      false;

  static Future<bool> uninstall(String id) async =>
      await _methods.invokeMethod<bool>('uninstall', {'id': id}) ?? false;

  static Future<void> answerPrompt(int promptId, bool allow) =>
      _methods.invokeMethod<void>('answerPrompt', {
        'promptId': promptId,
        'allow': allow,
      });

  /// Prompts to answer. Listen while the Extensions screen is open.
  static Stream<AddonPrompt> prompts() => _events
      .receiveBroadcastStream()
      .where((e) => e is Map)
      .map((e) => AddonPrompt.fromMap(e as Map));
}
