// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'login_capture.dart';
import 'platform_service.dart';

/// One login fetched from Bitwarden/Vaultwarden for a single fill.
/// Exists only in memory; never written to disk.
class BitwardenLogin {
  final String name;
  final String username;
  final String password;
  const BitwardenLogin(this.name, this.username, this.password);
}

class BitwardenResult {
  final List<BitwardenLogin> logins;

  /// Plain-language failure, or null on success. `needs_2fa` is a
  /// sentinel the UI turns into a code prompt.
  final String? error;
  final int? twoFactorProvider;
  const BitwardenResult.ok(this.logins)
    : error = null,
      twoFactorProvider = null;
  const BitwardenResult.fail(this.error, {this.twoFactorProvider})
    : logins = const [];
}

/// Fetch-on-tap Bitwarden / Vaultwarden client.
///
/// Nothing is stored: no vault cache, no master password, no tokens.
/// Each fetch logs in, downloads the encrypted vault, decrypts only
/// the logins matching the current site (in native code, in memory),
/// and drops everything else. The server only ever sees ciphertext
/// plus the login hash, exactly like the official clients.
///
/// Honest limits: PBKDF2 accounts only (Argon2id accounts get a plain
/// message), personal vault only (no organizations/collections),
/// logins only (no cards/identities/passkeys/TOTP fill yet), and the
/// API is Bitwarden's client API, which can change between releases.
class BitwardenClient {
  BitwardenClient._();

  static const cloudUs = 'https://vault.bitwarden.com';
  static const cloudEu = 'https://vault.bitwarden.eu';

  /// Identity/API bases for a configured server URL.
  static ({String identity, String api}) basesFor(String server) {
    final base = server.trim().replaceAll(RegExp(r'/+$'), '');
    if (base == cloudUs) {
      return (
        identity: 'https://identity.bitwarden.com',
        api: 'https://api.bitwarden.com',
      );
    }
    if (base == cloudEu) {
      return (
        identity: 'https://identity.bitwarden.eu',
        api: 'https://api.bitwarden.eu',
      );
    }
    return (identity: '$base/identity', api: '$base/api');
  }

  static bool isValidServer(String server) {
    final uri = Uri.tryParse(server.trim());
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty;
  }

  static String _deviceId() {
    final rng = Random.secure();
    String hex(int n) =>
        List.generate(n, (_) => rng.nextInt(16).toRadixString(16)).join();
    return '${hex(8)}-${hex(4)}-4${hex(3)}-a${hex(3)}-${hex(12)}';
  }

  static Future<({int status, Map<String, dynamic> json})> _post(
    String url,
    Map<String, String> form, {
    String? bearer,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.postUrl(Uri.parse(url));
      req.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
      );
      req.headers.set('Accept', 'application/json');
      req.headers.set('Bitwarden-Client-Name', 'Oxide');
      req.headers.set('Bitwarden-Client-Version', '1.2.10');
      if (bearer != null) {
        req.headers.set('Authorization', 'Bearer $bearer');
      }
      req.write(
        form.entries
            .map(
              (e) =>
                  '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
            )
            .join('&'),
      );
      final res = await req.close().timeout(const Duration(seconds: 30));
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 30));
      Map<String, dynamic> json = {};
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map) json = decoded.cast<String, dynamic>();
      } catch (_) {}
      return (status: res.statusCode, json: json);
    } finally {
      client.close(force: true);
    }
  }

  static Future<({int status, Map<String, dynamic> json})> _get(
    String url,
    String bearer,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('Accept', 'application/json');
      req.headers.set('Authorization', 'Bearer $bearer');
      req.headers.set('Bitwarden-Client-Name', 'Oxide');
      req.headers.set('Bitwarden-Client-Version', '1.2.10');
      final res = await req.close().timeout(const Duration(seconds: 30));
      final body = await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 60));
      Map<String, dynamic> json = {};
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map) json = decoded.cast<String, dynamic>();
      } catch (_) {}
      return (status: res.statusCode, json: json);
    } finally {
      client.close(force: true);
    }
  }

  /// Logs in and returns (accessToken, userKeyB64) or an error result.
  /// [apiKey] form: `clientId:clientSecret` from the account's API key
  /// page; when given it replaces the password grant, but the master
  /// password is still needed once to unlock the vault.
  static Future<({String token, String userKey, String api})?> _login({
    required String server,
    required String email,
    required String masterPassword,
    String? apiKey,
    String? twoFactorCode,
    int? twoFactorProvider,
    required void Function(BitwardenResult) onFail,
  }) async {
    final bases = basesFor(server);
    // Prelogin: KDF type + iterations for this account.
    final pre = await _post('${bases.identity}/accounts/prelogin', {
      'email': email.trim().toLowerCase(),
    });
    if (pre.status != 200) {
      onFail(
        const BitwardenResult.fail(
          'Could not reach the Bitwarden server. Check the server address.',
        ),
      );
      return null;
    }
    final kdf = (pre.json['kdf'] as num?)?.toInt() ?? 0;
    final iterations = (pre.json['kdfIterations'] as num?)?.toInt() ?? 600000;
    if (kdf != 0) {
      onFail(
        const BitwardenResult.fail(
          'This account uses Argon2id, which Oxide cannot unlock yet. '
          'Change the account KDF to PBKDF2 in Bitwarden, or use the '
          'Bitwarden app with External autofill.',
        ),
      );
      return null;
    }
    final hashRes = await PlatformService.instance.bitwardenLoginHash(
      email,
      masterPassword,
      iterations,
    );
    if (hashRes['ok'] != true) {
      onFail(const BitwardenResult.fail('Could not unlock. Try again.'));
      return null;
    }
    final form = <String, String>{
      'scope': 'api offline_access',
      'client_id': 'mobile',
      'deviceType': '0',
      'deviceIdentifier': _deviceId(),
      'deviceName': 'Oxide Android',
    };
    if (apiKey != null && apiKey.contains(':')) {
      final parts = apiKey.split(':');
      form['grant_type'] = 'client_credentials';
      form['client_id'] = parts.first.trim();
      form['client_secret'] = parts.sublist(1).join(':').trim();
    } else {
      form['grant_type'] = 'password';
      form['username'] = email.trim().toLowerCase();
      form['password'] = '${hashRes['loginHash']}';
    }
    if (twoFactorCode != null && twoFactorCode.isNotEmpty) {
      form['twoFactorToken'] = twoFactorCode.trim();
      form['twoFactorProvider'] = '${twoFactorProvider ?? 0}';
      form['twoFactorRemember'] = '0';
    }
    final tokenRes = await _post('${bases.identity}/connect/token', form);
    if (tokenRes.status != 200) {
      final providers =
          tokenRes.json['TwoFactorProviders'] ??
          tokenRes.json['twoFactorProviders'];
      if (providers is List && providers.isNotEmpty) {
        onFail(
          BitwardenResult.fail(
            'needs_2fa',
            twoFactorProvider: (providers.first as num?)?.toInt() ?? 0,
          ),
        );
        return null;
      }
      onFail(
        const BitwardenResult.fail(
          'Sign-in failed. Check the email, master password and server.',
        ),
      );
      return null;
    }
    final token = tokenRes.json['access_token'] as String?;
    final protectedKey =
        tokenRes.json['Key'] as String? ?? tokenRes.json['key'] as String?;
    if (token == null || protectedKey == null) {
      onFail(const BitwardenResult.fail('The server reply was incomplete.'));
      return null;
    }
    final unlock = await PlatformService.instance.bitwardenUnlock(
      email,
      masterPassword,
      iterations,
      protectedKey,
    );
    if (unlock['ok'] != true || unlock['userKey'] is! String) {
      onFail(
        const BitwardenResult.fail(
          'Could not unlock the vault. Check the master password.',
        ),
      );
      return null;
    }
    return (token: token, userKey: unlock['userKey'] as String, api: bases.api);
  }

  static Future<String?> _decrypt(String userKey, Object? enc) async {
    if (enc is! String || enc.isEmpty) return null;
    final r = await PlatformService.instance.bitwardenDecryptField(
      userKey,
      enc,
    );
    return r['ok'] == true && r['text'] is String ? r['text'] as String : null;
  }

  /// Fetches logins matching [site] (a LoginCapture origin key).
  /// Only matching logins are decrypted; everything else stays
  /// ciphertext and is dropped with the response.
  static Future<BitwardenResult> fetchForSite({
    required String server,
    required String email,
    required String masterPassword,
    required String site,
    String? apiKey,
    String? twoFactorCode,
    int? twoFactorProvider,
  }) async {
    BitwardenResult? failure;
    try {
      final session = await _login(
        server: server,
        email: email,
        masterPassword: masterPassword,
        apiKey: apiKey,
        twoFactorCode: twoFactorCode,
        twoFactorProvider: twoFactorProvider,
        onFail: (r) => failure = r,
      );
      if (session == null) {
        return failure ?? const BitwardenResult.fail('Sign-in failed.');
      }
      final sync = await _get(
        '${session.api}/sync?excludeDomains=true',
        session.token,
      );
      if (sync.status != 200) {
        return const BitwardenResult.fail('Could not download the vault.');
      }
      final ciphers = sync.json['ciphers'] ?? sync.json['Ciphers'];
      if (ciphers is! List) return const BitwardenResult.ok([]);
      final out = <BitwardenLogin>[];
      for (final raw in ciphers) {
        if (raw is! Map) continue;
        final cipher = raw.cast<String, dynamic>();
        if ((cipher['type'] as num?)?.toInt() != 1) continue;
        if (cipher['deletedDate'] != null) continue;
        final login = (cipher['login'] as Map?)?.cast<String, dynamic>();
        if (login == null) continue;
        final uris = login['uris'];
        var matched = false;
        if (uris is List) {
          for (final u in uris) {
            if (u is! Map) continue;
            final uriPlain = await _decrypt(session.userKey, u['uri']);
            if (uriPlain == null) continue;
            final origin = LoginCapture.originFromInput(uriPlain);
            if (origin != null && LoginCapture.siteKeysMatch(origin, site)) {
              matched = true;
              break;
            }
          }
        }
        if (!matched) continue;
        final username = await _decrypt(session.userKey, login['username']);
        final password = await _decrypt(session.userKey, login['password']);
        if (password == null || password.isEmpty) continue;
        final name = await _decrypt(session.userKey, cipher['name']) ?? site;
        out.add(BitwardenLogin(name, username ?? '', password));
      }
      return BitwardenResult.ok(out);
    } catch (_) {
      return const BitwardenResult.fail(
        'Could not reach the Bitwarden server. Check the connection.',
      );
    }
  }

  /// Saves one login to the server, encrypted locally first. Returns
  /// null on success or a plain-language error (`needs_2fa` sentinel
  /// included, with [onTwoFactor] reporting the provider).
  static Future<String?> saveLogin({
    required String server,
    required String email,
    required String masterPassword,
    required String site,
    required String username,
    required String password,
    String? apiKey,
    String? twoFactorCode,
    int? twoFactorProvider,
    void Function(int provider)? onTwoFactor,
  }) async {
    BitwardenResult? failure;
    try {
      final session = await _login(
        server: server,
        email: email,
        masterPassword: masterPassword,
        apiKey: apiKey,
        twoFactorCode: twoFactorCode,
        twoFactorProvider: twoFactorProvider,
        onFail: (r) => failure = r,
      );
      if (session == null) {
        if (failure?.error == 'needs_2fa') {
          onTwoFactor?.call(failure?.twoFactorProvider ?? 0);
        }
        return failure?.error ?? 'Sign-in failed.';
      }
      Future<String?> enc(String plain) async {
        final r = await PlatformService.instance.bitwardenEncryptField(
          session.userKey,
          plain,
        );
        return r['ok'] == true && r['text'] is String
            ? r['text'] as String
            : null;
      }

      final name = await enc(site);
      final user = await enc(username);
      final pass = await enc(password);
      final uri = await enc('https://$site');
      if (name == null || user == null || pass == null || uri == null) {
        return 'Could not encrypt the login.';
      }
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 20);
      try {
        final req = await client.postUrl(Uri.parse('${session.api}/ciphers'));
        req.headers.contentType = ContentType.json;
        req.headers.set('Authorization', 'Bearer ${session.token}');
        req.headers.set('Bitwarden-Client-Name', 'Oxide');
        req.headers.set('Bitwarden-Client-Version', '1.2.10');
        req.write(
          jsonEncode({
            'type': 1,
            'name': name,
            'favorite': false,
            'login': {
              'username': user,
              'password': pass,
              'uris': [
                {'uri': uri, 'match': null},
              ],
            },
          }),
        );
        final res = await req.close().timeout(const Duration(seconds: 30));
        await res.drain<void>();
        return res.statusCode >= 200 && res.statusCode < 300
            ? null
            : 'The server refused the new login.';
      } finally {
        client.close(force: true);
      }
    } catch (_) {
      return 'Could not reach the Bitwarden server. Check the connection.';
    }
  }
}
