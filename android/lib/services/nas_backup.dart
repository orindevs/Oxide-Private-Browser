import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Encrypted backup to the user's own NAS over WebDAV.
/// Trust model: Oxide operates no server and has no account. The only
/// network peer is the WebDAV folder the user types in (their NAS, e.g.
/// Synology/QNAP/Nextcloud on their LAN or their own domain), and the
/// only payload is the same passphrase-encrypted `.oxidebackup` file the
/// local backup writes (native vaultExport envelope) — the NAS never
/// sees plaintext, bookmarks, or the backup passphrase.
/// Credential handling: there is no general secure-storage pattern in
/// the app for arbitrary secrets (the vault is for saved logins), so the
/// WebDAV password is NEVER persisted. Only the folder URL, username and
/// the LAN-http opt-in are kept in SharedPreferences; the password is
/// asked for on each visit to the screen and held in memory only.
/// Transport rules:
/// - https always allowed. Plain http only to a LAN/local host and only
/// when the user has explicitly opted in ([NasBackupConfig.allowLanHttp])
/// after a warning — Basic auth over http is readable by anyone on
/// that network, even though the backup file itself stays encrypted.
/// - Credentials in the URL are refused (they would be persisted).
/// - Redirects are not followed, so auth is never forwarded to another
/// origin or downgraded to http; the user is told to enter the final
/// folder URL.
/// - Listing hrefs must stay on the configured origin.
/// - Downloads are capped at the same 5 MB as local restore.
class NasBackupConfig {
  /// WebDAV folder URL, normalised to end with '/'.
  final Uri baseUri;
  final String username;

  /// Explicit user opt-in for plain http to a LAN host.
  final bool allowLanHttp;

  const NasBackupConfig({
    required this.baseUri,
    required this.username,
    required this.allowLanHttp,
  });

  bool get isLanHttp => baseUri.scheme == 'http';

  Uri fileUri(String name) => baseUri.resolve(Uri.encodeComponent(name));
}

class NasUrlCheck {
  final Uri? uri;
  final String? error;

  /// True when the (valid) URL is plain http to a LAN host.
  final bool isLanHttp;

  const NasUrlCheck.ok(this.uri, {this.isLanHttp = false}) : error = null;
  const NasUrlCheck.fail(this.error) : uri = null, isLanHttp = false;

  bool get ok => uri != null;
}

/// Validates and normalises a user-typed WebDAV folder URL.
NasUrlCheck validateNasUrl(String input, {required bool allowLanHttp}) {
  final raw = input.trim();
  if (raw.isEmpty)
    return const NasUrlCheck.fail('Enter the WebDAV folder URL.');
  final uri = Uri.tryParse(raw);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return const NasUrlCheck.fail(
      'That is not a complete URL. Example: https://nas.example.com/oxide/',
    );
  }
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') {
    return const NasUrlCheck.fail('Only https (or LAN http) URLs are allowed.');
  }
  if (uri.userInfo.isNotEmpty) {
    return const NasUrlCheck.fail(
      'Do not put the username or password in the URL. '
      'Use the fields below — the URL is saved on this phone.',
    );
  }
  if (uri.hasQuery || uri.hasFragment) {
    return const NasUrlCheck.fail(
      'Remove the ?query or #fragment from the URL.',
    );
  }
  if (uri.host.endsWith('.onion')) {
    return const NasUrlCheck.fail('Onion addresses are not supported here.');
  }
  var isLanHttp = false;
  if (scheme == 'http') {
    if (!isLanHost(uri.host)) {
      return const NasUrlCheck.fail(
        'Plain http is only allowed to a NAS on your own network. '
        'Use https for anything on the internet.',
      );
    }
    if (!allowLanHttp) {
      return const NasUrlCheck.fail(
        'This is an unencrypted http address on your network. '
        'Turn on "Allow http on my network" below only if you accept '
        'that anyone on that network could read the NAS password '
        '(the backup file itself stays encrypted).',
      );
    }
    isLanHttp = true;
  }
  var path = uri.path.isEmpty ? '/' : uri.path;
  if (!path.endsWith('/')) path = '$path/';
  return NasUrlCheck.ok(
    uri.replace(scheme: scheme, path: path),
    isLanHttp: isLanHttp,
  );
}

/// True for hosts that can only be on the user's own network: localhost,
/// single-label names, intranet suffixes, and private/loopback/link-local
/// IP literals (including Tailscale-style 100.64.0.0/10).
bool isLanHost(String host) {
  var h = host.trim().toLowerCase();
  if (h.startsWith('[') && h.endsWith(']')) h = h.substring(1, h.length - 1);
  while (h.endsWith('.')) {
    h = h.substring(0, h.length - 1);
  }
  if (h.isEmpty) return false;
  if (h == 'localhost') return true;
  if (h.contains(':')) return _isLanIpv6(h);
  final labels = h.split('.');
  if (labels.length < 2) return true; // bare name like "nas" / "diskstation"
  const lanSuffixes = {
    'local',
    'lan',
    'home',
    'internal',
    'intranet',
    'localdomain',
  };
  if (lanSuffixes.contains(labels.last)) return true;
  if (h.endsWith('.home.arpa')) return true;
  return _isLanIpv4(labels);
}

bool _isLanIpv4(List<String> labels) {
  if (labels.length != 4) return false;
  final octets = <int>[];
  for (final label in labels) {
    // Reject leading zeros / non-decimal spellings rather than guessing.
    if (!RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(label)) return false;
    final v = int.parse(label);
    if (v > 255) return false;
    octets.add(v);
  }
  final a = octets[0], b = octets[1];
  return a == 10 ||
      a == 127 ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 192 && b == 168) ||
      (a == 169 && b == 254) ||
      (a == 100 && b >= 64 && b <= 127);
}

bool _isLanIpv6(String h) {
  if (h == '::1') return true;
  // IPv4-mapped/embedded tail, e.g. :ffff:192.168.1.5
  final lastColon = h.lastIndexOf(':');
  final tail = h.substring(lastColon + 1);
  if (tail.contains('.')) return _isLanIpv4(tail.split('.'));
  final first = h.split(':').first;
  if (first.isEmpty) return false; // or:x other than:1
  final v = int.tryParse(first, radix: 16);
  if (v == null) return false;
  return (v & 0xffc0) == 0xfe80 || // fe80:/10 link-local
      (v & 0xfe00) == 0xfc00; // fc00:/7 unique-local
}

/// HTTP Basic auth header value, or null for anonymous access
/// (no username). The password is used only to build this header.
String? basicAuthHeader(String username, String password) {
  if (username.isEmpty) return null;
  return 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
}

/// Timestamped so repeated uploads never overwrite an older backup.
String nasBackupFileName(DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  return 'oxide-backup-${now.year}${two(now.month)}${two(now.day)}'
      '-${two(now.hour)}${two(now.minute)}${two(now.second)}.oxidebackup';
}

bool isNasBackupName(String name) =>
    RegExp(r'^oxide-backup-[A-Za-z0-9._-]+\.oxidebackup$').hasMatch(name) &&
    !name.contains('..');

class NasRemoteBackup {
  final String name;
  final Uri uri;
  final int? sizeBytes;
  final DateTime? modified;
  const NasRemoteBackup({
    required this.name,
    required this.uri,
    this.sizeBytes,
    this.modified,
  });
}

final _responseRe = RegExp(
  r'<(?:[A-Za-z0-9_-]+:)?response\b[^>]*>(.*?)</(?:[A-Za-z0-9_-]+:)?response\s*>',
  dotAll: true,
  caseSensitive: false,
);

String? _tagText(String block, String tag) {
  final m = RegExp(
    '<(?:[A-Za-z0-9_-]+:)?$tag\\b[^>]*>(.*?)</(?:[A-Za-z0-9_-]+:)?$tag\\s*>',
    dotAll: true,
    caseSensitive: false,
  ).firstMatch(block);
  return m?.group(1)?.trim();
}

String _xmlUnescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

/// Parses a WebDAV PROPFIND (Depth: 1) multistatus body into the Oxide
/// backups it contains, newest first. Collections, non-backup files and
/// hrefs pointing at a different origin are dropped — auth must never be
/// sent anywhere but the configured NAS.
List<NasRemoteBackup> parsePropfindListing(String xml, Uri base) {
  final out = <NasRemoteBackup>[];
  for (final m in _responseRe.allMatches(xml)) {
    final block = m.group(1)!;
    if (RegExp(
      r'<(?:[A-Za-z0-9_-]+:)?collection\s*/>',
      caseSensitive: false,
    ).hasMatch(block)) {
      continue;
    }
    final hrefRaw = _tagText(block, 'href');
    if (hrefRaw == null || hrefRaw.isEmpty) continue;
    final href = Uri.tryParse(_xmlUnescape(hrefRaw));
    if (href == null) continue;
    final resolved = base.resolveUri(href);
    if (resolved.scheme != base.scheme ||
        resolved.host.toLowerCase() != base.host.toLowerCase() ||
        _effectivePort(resolved) != _effectivePort(base)) {
      continue;
    }
    final segments = resolved.pathSegments.where((s) => s.isNotEmpty);
    if (segments.isEmpty) continue;
    final name = segments.last;
    if (!isNasBackupName(name)) continue;
    final size = int.tryParse(_tagText(block, 'getcontentlength') ?? '');
    DateTime? modified;
    final modRaw = _tagText(block, 'getlastmodified');
    if (modRaw != null) {
      try {
        modified = HttpDate.parse(modRaw);
      } catch (_) {
        modified = DateTime.tryParse(modRaw);
      }
    }
    out.add(
      NasRemoteBackup(
        name: name,
        uri: resolved,
        sizeBytes: size,
        modified: modified,
      ),
    );
  }
  out.sort((a, b) {
    final am = a.modified, bm = b.modified;
    if (am != null && bm != null) {
      final c = bm.compareTo(am);
      if (c != 0) return c;
    } else if (am != null) {
      return -1;
    } else if (bm != null) {
      return 1;
    }
    return b.name.compareTo(a.name);
  });
  return out;
}

int _effectivePort(Uri u) =>
    u.hasPort ? u.port : (u.scheme == 'https' ? 443 : 80);

enum NasErrorKind {
  invalidUrl,
  auth,
  notFound,
  redirect,
  tooLarge,
  server,
  network,
  cancelled,
}

class NasBackupException implements Exception {
  final NasErrorKind kind;
  final String message;
  const NasBackupException(this.kind, this.message);
  @override
  String toString() => message;
}

class NasResponse {
  final int status;
  final List<int> body;
  const NasResponse(this.status, this.body);
}

/// Injectable for tests; the default transport (in [NasBackupClient])
/// is dart:io HttpClient with redirects disabled, a hard response-size
/// cap, real byte progress and cancel-by-close.
typedef NasTransport = Future<NasResponse> Function(
  String method,
  Uri uri,
  Map<String, String> headers,
  List<int>? body,
  int maxResponseBytes,
);

class NasBackupClient {
  NasBackupClient({NasTransport? transport}) : _injected = transport;

  final NasTransport? _injected;

  /// Real byte progress for the default transport: (done, total) with
  /// total null when the NAS sent no length. Injected test transports
  /// do not report — callers then show indeterminate, never a fake %.
  void Function(int done, int? total)? onProgress;

  HttpClient? _activeClient;
  bool _cancelled = false;

  /// Cancels the in-flight request by closing its connection. An upload
  /// may leave a partial file on the NAS (WebDAV has no abort); the
  /// timestamped name means it never replaces an older backup.
  void cancelActive() {
    _cancelled = true;
    _activeClient?.close(force: true);
  }

  Future<NasResponse> _defaultTransport(
    String method,
    Uri uri,
    Map<String, String> headers,
    List<int>? body,
    int maxResponseBytes,
  ) async {
    _cancelled = false;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    _activeClient = client;
    try {
      final req = await client.openUrl(method, uri);
      req.followRedirects = false;
      headers.forEach(req.headers.set);
      if (body != null) {
        req.contentLength = body.length;
        // Chunked write so upload progress is real bytes handed to the
        // socket, flushed per chunk.
        var sent = 0;
        onProgress?.call(0, body.length);
        while (sent < body.length) {
          if (_cancelled) {
            throw const NasBackupException(
              NasErrorKind.cancelled,
              'Cancelled.',
            );
          }
          final end = sent + 64 * 1024 > body.length
              ? body.length
              : sent + 64 * 1024;
          req.add(body.sublist(sent, end));
          await req.flush();
          sent = end;
          onProgress?.call(sent, body.length);
        }
      }
      final res = await req.close().timeout(const Duration(seconds: 60));
      final total = res.contentLength > 0 ? res.contentLength : null;
      final bytes = <int>[];
      await for (final chunk in res.timeout(const Duration(seconds: 60))) {
        if (_cancelled) {
          throw const NasBackupException(NasErrorKind.cancelled, 'Cancelled.');
        }
        bytes.addAll(chunk);
        if (bytes.length > maxResponseBytes) {
          throw const NasBackupException(
            NasErrorKind.tooLarge,
            'That file is larger than 5 MB and cannot be restored.',
          );
        }
        if (method == 'GET') onProgress?.call(bytes.length, total);
      }
      return NasResponse(res.statusCode, bytes);
    } finally {
      if (identical(_activeClient, client)) _activeClient = null;
      client.close(force: true);
    }
  }

  /// Same cap as the local restore file read.
  static const int maxBackupBytes = 5 * 1024 * 1024;
  static const int _maxListingBytes = 2 * 1024 * 1024;

  static const String _propfindBody =
      '<?xml version="1.0" encoding="utf-8"?>'
      '<propfind xmlns="DAV:"><prop><resourcetype/>'
      '<getcontentlength/><getlastmodified/></prop></propfind>';

  Map<String, String> _headers(NasBackupConfig config, String password) {
    final auth = basicAuthHeader(config.username, password);
    return {
      'User-Agent': 'OxideBrowser',
      if (auth != null) 'Authorization': auth,
    };
  }

  void _checkConfig(NasBackupConfig config) {
    final check = validateNasUrl(
      config.baseUri.toString(),
      allowLanHttp: config.allowLanHttp,
    );
    if (!check.ok) {
      throw NasBackupException(NasErrorKind.invalidUrl, check.error!);
    }
  }

  Never _failForStatus(int status, {required String notFound}) {
    if (status == 401 || status == 403) {
      throw const NasBackupException(
        NasErrorKind.auth,
        'The NAS refused the username or password.',
      );
    }
    if (status == 404 || status == 409) {
      throw NasBackupException(NasErrorKind.notFound, notFound);
    }
    if (status >= 300 && status < 400) {
      throw const NasBackupException(
        NasErrorKind.redirect,
        'The NAS redirected to another address. Enter the final folder '
        'URL directly — Oxide does not forward your password to redirects.',
      );
    }
    if (status == 413 || status == 507) {
      throw const NasBackupException(
        NasErrorKind.tooLarge,
        'The NAS says there is not enough space, or the file is too large.',
      );
    }
    throw NasBackupException(
      NasErrorKind.server,
      'The NAS answered with an error (HTTP $status).',
    );
  }

  Future<NasResponse> _send(
    String method,
    Uri uri,
    Map<String, String> headers,
    List<int>? body,
    int maxBytes,
  ) async {
    try {
      return await (_injected ?? _defaultTransport)(
        method,
        uri,
        headers,
        body,
        maxBytes,
      );
    } on NasBackupException {
      rethrow;
    } on SocketException {
      throw const NasBackupException(
        NasErrorKind.network,
        'Could not reach the NAS. Check the address and that this phone '
        'is on the same network (or your VPN is on).',
      );
    } on HandshakeException {
      throw const NasBackupException(
        NasErrorKind.network,
        'The https connection failed — the NAS certificate could not be '
        'verified. Oxide does not skip certificate checks.',
      );
    } catch (_) {
      if (_cancelled) {
        throw const NasBackupException(
          NasErrorKind.cancelled,
          'Cancelled. Nothing was changed on this phone.',
        );
      }
      throw const NasBackupException(
        NasErrorKind.network,
        'The connection to the NAS failed or timed out.',
      );
    }
  }

  /// PROPFIND the folder; returns how many Oxide backups it holds.
  Future<int> testConnection(NasBackupConfig config, String password) async =>
      (await listBackups(config, password)).length;

  Future<List<NasRemoteBackup>> listBackups(
    NasBackupConfig config,
    String password,
  ) async {
    _checkConfig(config);
    final res = await _send(
      'PROPFIND',
      config.baseUri,
      {
        ..._headers(config, password),
        'Depth': '1',
        'Content-Type': 'application/xml; charset=utf-8',
      },
      utf8.encode(_propfindBody),
      _maxListingBytes,
    );
    if (res.status != 207 && res.status != 200) {
      _failForStatus(
        res.status,
        notFound:
            'That folder was not found on the NAS. Create it first, '
            'then check the URL path.',
      );
    }
    return parsePropfindListing(
      utf8.decode(res.body, allowMalformed: true),
      config.baseUri,
    );
  }

  /// PUTs the already-encrypted backup text. Never call this with
  /// plaintext — encryption happens in the backup flow before upload.
  Future<void> uploadBackup(
    NasBackupConfig config,
    String password, {
    required String name,
    required String encryptedText,
  }) async {
    _checkConfig(config);
    if (!isNasBackupName(name)) {
      throw const NasBackupException(
        NasErrorKind.invalidUrl,
        'Invalid backup file name.',
      );
    }
    final bytes = utf8.encode(encryptedText);
    if (bytes.length > maxBackupBytes) {
      throw const NasBackupException(
        NasErrorKind.tooLarge,
        'This backup is larger than 5 MB and was not uploaded.',
      );
    }
    final res = await _send(
      'PUT',
      config.fileUri(name),
      {
        ..._headers(config, password),
        'Content-Type': 'application/octet-stream',
      },
      bytes,
      64 * 1024,
    );
    if (res.status != 200 && res.status != 201 && res.status != 204) {
      _failForStatus(
        res.status,
        notFound:
            'That folder was not found on the NAS. Create it first, '
            'then check the URL path.',
      );
    }
  }

  /// GETs one backup and returns its encrypted text for the existing
  /// passphrase/restore flow.
  Future<String> downloadBackup(
    NasBackupConfig config,
    String password,
    NasRemoteBackup backup,
  ) async {
    _checkConfig(config);
    if (backup.uri.scheme != config.baseUri.scheme ||
        backup.uri.host.toLowerCase() != config.baseUri.host.toLowerCase() ||
        _effectivePort(backup.uri) != _effectivePort(config.baseUri)) {
      throw const NasBackupException(
        NasErrorKind.invalidUrl,
        'That backup is not on the configured NAS.',
      );
    }
    final res = await _send(
      'GET',
      backup.uri,
      _headers(config, password),
      null,
      maxBackupBytes,
    );
    if (res.status != 200) {
      _failForStatus(
        res.status,
        notFound: 'That backup is no longer on the NAS.',
      );
    }
    try {
      return utf8.decode(res.body);
    } on FormatException {
      throw const NasBackupException(
        NasErrorKind.server,
        'That file is not a readable Oxide backup.',
      );
    }
  }
}

/// Persisted NAS settings: URL + username + LAN-http opt-in only.
/// The password is deliberately never stored (see file doc).
class NasBackupSettings {
  final String url;
  final String username;
  final bool allowLanHttp;
  const NasBackupSettings({
    this.url = '',
    this.username = '',
    this.allowLanHttp = false,
  });

  static const _urlKey = 'nasBackupUrl';
  static const _userKey = 'nasBackupUsername';
  static const _lanHttpKey = 'nasBackupAllowLanHttp';

  static Future<NasBackupSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return NasBackupSettings(
      url: prefs.getString(_urlKey) ?? '',
      username: prefs.getString(_userKey) ?? '',
      allowLanHttp: prefs.getBool(_lanHttpKey) ?? false,
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_urlKey, url);
    await prefs.setString(_userKey, username);
    await prefs.setBool(_lanHttpKey, allowLanHttp);
  }
}
