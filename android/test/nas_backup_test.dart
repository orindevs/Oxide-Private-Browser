import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/nas_backup.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('validateNasUrl', () {
    test('https folder is accepted and normalised to trailing slash', () {
      final check = validateNasUrl(
        'https://nas.example.com:5006/oxide',
        allowLanHttp: false,
      );
      expect(check.ok, isTrue);
      expect(check.uri.toString(), 'https://nas.example.com:5006/oxide/');
      expect(check.isLanHttp, isFalse);
    });

    test('https to a LAN host needs no opt-in', () {
      final check = validateNasUrl(
        'https://192.168.1.10:5006/oxide/',
        allowLanHttp: false,
      );
      expect(check.ok, isTrue);
      expect(check.isLanHttp, isFalse);
    });

    test('http to the internet is refused even with the opt-in', () {
      for (final url in [
        'http://nas.example.com/oxide/',
        'http://8.8.8.8/oxide/',
        'http://172.32.0.5/oxide/', // just outside 172.16.0.0/12
        'http://100.128.0.5/oxide/', // just outside 100.64.0.0/10
      ]) {
        final check = validateNasUrl(url, allowLanHttp: true);
        expect(check.ok, isFalse, reason: url);
        expect(check.error, contains('own network'), reason: url);
      }
    });

    test('LAN http requires the explicit opt-in flag', () {
      const url = 'http://192.168.1.10:5005/oxide/';
      final refused = validateNasUrl(url, allowLanHttp: false);
      expect(refused.ok, isFalse);
      expect(refused.error, contains('Allow http on my network'));

      final allowed = validateNasUrl(url, allowLanHttp: true);
      expect(allowed.ok, isTrue);
      expect(allowed.isLanHttp, isTrue);
    });

    test('credentials, query, fragment, onion and junk are refused', () {
      for (final url in [
        'https://user:secret@nas.example.com/oxide/',
        'https://nas.example.com/oxide/?x=1',
        'https://nas.example.com/oxide/#frag',
        'https://abcdefghijklmnop.onion/oxide/',
        'ftp://nas.example.com/oxide/',
        'nas.example.com/oxide',
        '',
        '   ',
      ]) {
        expect(
          validateNasUrl(url, allowLanHttp: true).ok,
          isFalse,
          reason: url,
        );
      }
    });
  });

  group('isLanHost', () {
    test('private, loopback and intranet hosts', () {
      for (final host in [
        '192.168.0.2',
        '10.0.0.5',
        '172.16.3.4',
        '172.31.255.1',
        '127.0.0.1',
        '169.254.1.1',
        '100.100.1.2',
        'localhost',
        'diskstation',
        'nas.local',
        'nas.lan',
        'nas.home.arpa',
        '::1',
        'fe80::1',
        'fd00::2',
        '::ffff:192.168.1.5',
      ]) {
        expect(isLanHost(host), isTrue, reason: host);
      }
    });

    test('public hosts', () {
      for (final host in [
        'nas.example.com',
        '8.8.8.8',
        '172.32.0.1',
        '192.169.1.1',
        '2001:db8::1',
        '::ffff:8.8.8.8',
        '999.168.1.1',
        '0192.168.1.1', // leading-zero spelling is not guessed at
      ]) {
        expect(isLanHost(host), isFalse, reason: host);
      }
    });
  });

  group('basicAuthHeader', () {
    test('encodes username:password as UTF-8 base64', () {
      expect(
        basicAuthHeader('qasim', 'secret'),
        'Basic ${base64Encode(utf8.encode('qasim:secret'))}',
      );
      expect(basicAuthHeader('user', 'päss:wörd'), startsWith('Basic '));
    });

    test('no username means anonymous (no header)', () {
      expect(basicAuthHeader('', 'secret'), isNull);
    });
  });

  group('backup file names', () {
    test('timestamped name round-trips the name check', () {
      final name = nasBackupFileName(DateTime(2026, 12, 19, 21, 5, 9));
      expect(name, 'oxide-backup-20261219-210509.oxidebackup');
      expect(isNasBackupName(name), isTrue);
      // The date-only local-backup name is also recognised.
      expect(isNasBackupName('oxide-backup-2026-12-19.oxidebackup'), isTrue);
    });

    test('other names are rejected', () {
      for (final name in [
        'oxide-backup-20261219.txt',
        'notes.oxidebackup',
        'oxide-backup-../evil.oxidebackup',
        'oxide-backup-a/b.oxidebackup',
        '.oxidebackup',
      ]) {
        expect(isNasBackupName(name), isFalse, reason: name);
      }
    });
  });

  group('parsePropfindListing', () {
    final base = Uri.parse('https://nas.example.com:5006/oxide/');
    const xml = '''
<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/oxide/</d:href>
    <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/oxide/oxide-backup-20261201-100000.oxidebackup</d:href>
    <d:propstat><d:prop>
      <d:resourcetype/>
      <d:getcontentlength>12345</d:getcontentlength>
      <d:getlastmodified>Mon, 01 Dec 2026 10:00:00 GMT</d:getlastmodified>
    </d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>https://nas.example.com:5006/oxide/oxide-backup-20261219-210509.oxidebackup</d:href>
    <d:propstat><d:prop>
      <d:getcontentlength>999</d:getcontentlength>
      <d:getlastmodified>Sat, 19 Dec 2026 21:05:09 GMT</d:getlastmodified>
    </d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/oxide/family-photo.jpg</d:href>
    <d:propstat><d:prop><d:getcontentlength>5</d:getcontentlength></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>https://evil.example.net/oxide/oxide-backup-20261220-000000.oxidebackup</d:href>
    <d:propstat><d:prop><d:getcontentlength>5</d:getcontentlength></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>http://nas.example.com:5006/oxide/oxide-backup-20261221-000000.oxidebackup</d:href>
    <d:propstat><d:prop><d:getcontentlength>5</d:getcontentlength></d:prop></d:propstat>
  </d:response>
</d:multistatus>''';

    test('keeps only same-origin Oxide backups, newest first', () {
      final backups = parsePropfindListing(xml, base);
      expect(backups.map((b) => b.name), [
        'oxide-backup-20261219-210509.oxidebackup',
        'oxide-backup-20261201-100000.oxidebackup',
      ]);
      expect(backups.first.sizeBytes, 999);
      expect(backups.first.modified?.toUtc().year, 2026);
      expect(
        backups.last.uri.toString(),
        'https://nas.example.com:5006/oxide/'
        'oxide-backup-20261201-100000.oxidebackup',
      );
    });

    test('namespace-less (Nextcloud-style) listing parses too', () {
      const plain = '''
<multistatus xmlns="DAV:"><response>
<href>/remote.php/dav/files/u/oxide/oxide-backup-2026-12-19.oxidebackup</href>
<propstat><prop><getcontentlength>42</getcontentlength></prop></propstat>
</response></multistatus>''';
      final backups = parsePropfindListing(
        plain,
        Uri.parse('https://cloud.example.com/remote.php/dav/files/u/oxide/'),
      );
      expect(backups.single.name, 'oxide-backup-2026-12-19.oxidebackup');
      expect(backups.single.sizeBytes, 42);
      expect(backups.single.modified, isNull);
    });

    test('garbage and empty bodies give an empty list', () {
      expect(parsePropfindListing('', base), isEmpty);
      expect(parsePropfindListing('<html>nope</html>', base), isEmpty);
    });
  });

  group('NasBackupClient (fake transport)', () {
    final config = NasBackupConfig(
      baseUri: Uri.parse('https://nas.example.com/oxide/'),
      username: 'qasim',
      allowLanHttp: false,
    );

    test('PROPFIND sends Depth 1 and Basic auth, parses listing', () async {
      late String method;
      late Map<String, String> headers;
      final client = NasBackupClient(
        transport: (m, uri, h, body, max) async {
          method = m;
          headers = h;
          expect(uri, config.baseUri);
          return NasResponse(
            207,
            utf8.encode(
              '<d:multistatus xmlns:d="DAV:"><d:response>'
              '<d:href>/oxide/oxide-backup-20261219-210509.oxidebackup</d:href>'
              '</d:response></d:multistatus>',
            ),
          );
        },
      );
      final backups = await client.listBackups(config, 'secret');
      expect(method, 'PROPFIND');
      expect(headers['Depth'], '1');
      expect(headers['Authorization'], basicAuthHeader('qasim', 'secret'));
      expect(backups.single.name, 'oxide-backup-20261219-210509.oxidebackup');
      expect(await client.testConnection(config, 'secret'), 1);
    });

    test('401 maps to an auth error without echoing the password', () async {
      final client = NasBackupClient(
        transport: (m, uri, h, body, max) async => const NasResponse(401, []),
      );
      await expectLater(
        client.listBackups(config, 'hunter2'),
        throwsA(
          isA<NasBackupException>()
              .having((e) => e.kind, 'kind', NasErrorKind.auth)
              .having((e) => e.message, 'message', isNot(contains('hunter2'))),
        ),
      );
    });

    test('redirects are refused, not followed with auth', () async {
      final client = NasBackupClient(
        transport: (m, uri, h, body, max) async => const NasResponse(302, []),
      );
      await expectLater(
        client.uploadBackup(
          config,
          'secret',
          name: 'oxide-backup-20261219-210509.oxidebackup',
          encryptedText: 'ciphertext',
        ),
        throwsA(
          isA<NasBackupException>().having(
            (e) => e.kind,
            'kind',
            NasErrorKind.redirect,
          ),
        ),
      );
    });

    test('PUT uploads the encrypted text to the folder URL', () async {
      late Uri putUri;
      late List<int>? putBody;
      final client = NasBackupClient(
        transport: (m, uri, h, body, max) async {
          expect(m, 'PUT');
          putUri = uri;
          putBody = body;
          return const NasResponse(201, []);
        },
      );
      await client.uploadBackup(
        config,
        'secret',
        name: 'oxide-backup-20261219-210509.oxidebackup',
        encryptedText: 'encrypted-envelope',
      );
      expect(
        putUri.toString(),
        'https://nas.example.com/oxide/'
        'oxide-backup-20261219-210509.oxidebackup',
      );
      expect(utf8.decode(putBody!), 'encrypted-envelope');
    });

    test('download refuses a backup pointing at another origin', () async {
      var called = false;
      final client = NasBackupClient(
        transport: (m, uri, h, body, max) async {
          called = true;
          return const NasResponse(200, []);
        },
      );
      await expectLater(
        client.downloadBackup(
          config,
          'secret',
          NasRemoteBackup(
            name: 'oxide-backup-20261219-210509.oxidebackup',
            uri: Uri.parse(
              'https://evil.example.net/oxide-backup-20261219-210509.oxidebackup',
            ),
          ),
        ),
        throwsA(isA<NasBackupException>()),
      );
      expect(called, isFalse);
    });

    test(
      'LAN http config without opt-in never reaches the transport',
      () async {
        var called = false;
        final client = NasBackupClient(
          transport: (m, uri, h, body, max) async {
            called = true;
            return const NasResponse(207, []);
          },
        );
        await expectLater(
          client.listBackups(
            NasBackupConfig(
              baseUri: Uri.parse('http://192.168.1.10/oxide/'),
              username: 'qasim',
              allowLanHttp: false,
            ),
            'secret',
          ),
          throwsA(
            isA<NasBackupException>().having(
              (e) => e.kind,
              'kind',
              NasErrorKind.invalidUrl,
            ),
          ),
        );
        expect(called, isFalse);
      },
    );
  });

  group('NasBackupSettings', () {
    test('persists URL/username/opt-in and never a password', () async {
      SharedPreferences.setMockInitialValues({});
      await const NasBackupSettings(
        url: 'https://nas.example.com/oxide/',
        username: 'qasim',
        allowLanHttp: true,
      ).save();
      final loaded = await NasBackupSettings.load();
      expect(loaded.url, 'https://nas.example.com/oxide/');
      expect(loaded.username, 'qasim');
      expect(loaded.allowLanHttp, isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getKeys().where((k) => k.toLowerCase().contains('password')),
        isEmpty,
      );
    });
  });
}
