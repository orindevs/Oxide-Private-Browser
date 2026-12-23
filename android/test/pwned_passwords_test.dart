import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/pwned_passwords.dart';

void main() {
  test('sha1 known vectors', () {
    expect(
      PwnedPasswords.sha1Hex(utf8.encode('password')),
      '5baa61e4c9b93f3f0682250b6cf8331b7ee68fd8',
    );
    expect(
      PwnedPasswords.sha1Hex(utf8.encode('')),
      'da39a3ee5e6b4b0d3255bfef95601890afd80709',
    );
    expect(
      PwnedPasswords.sha1Hex(utf8.encode('abc')),
      'a9993e364706816aba3e25717850c26c9cd0d89d',
    );
  });

  test('only 5-char prefix is fetched, suffix matched locally', () async {
    String? seenPrefix;
    final svc = PwnedPasswords(
      fetcher: (prefix) async {
        seenPrefix = prefix;
        return '00112233445566778899AABBCCDDEEFF001:3\r\n'
            '1E4C9B93F3F0682250B6CF8331B7EE68FD8:52372427\r\n'
            'FFEEDDCCBBAA998877665544332211000FF:0\r\n';
      },
    );
    expect(await svc.check('password'), 52372427);
    expect(seenPrefix, '5BAA6');
    expect(seenPrefix!.length, 5);
  });

  test('absent password returns 0, padding rows ignored', () async {
    final svc = PwnedPasswords(
      fetcher: (_) async => 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:0\n',
    );
    expect(await svc.check('correct horse battery staple xyz'), 0);
  });

  test('network failure throws instead of claiming safe', () async {
    final svc = PwnedPasswords(fetcher: (_) async => throw Exception('off'));
    expect(svc.check('password'), throwsException);
  });

  group('saved-logins health check', () {
    test('dedupes by password, only 5-char prefixes fetched', () async {
      final prefixes = <String>[];
      final svc = PwnedPasswords(
        fetcher: (prefix) async {
          prefixes.add(prefix);
          return prefix == '5BAA6'
              ? '1E4C9B93F3F0682250B6CF8331B7EE68FD8:52372427\n'
              : 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:0\n';
        },
      );
      final progress = <int>[];
      final report = await svc.checkSavedLogins(const [
        PasswordHealthEntry(id: 'a', password: 'password'),
        PasswordHealthEntry(id: 'b', password: 'password'),
        PasswordHealthEntry(id: 'c', password: 'unique-passphrase-xyz'),
        PasswordHealthEntry(id: 'd', password: ''),
      ], onProgress: (done, total) => progress.add(done));
      // One fetch per unique password, never the password/full hash.
      expect(prefixes.length, 2);
      expect(prefixes.every((p) => p.length == 5), isTrue);
      expect(report.cancelled, isFalse);
      expect(report.results['a']!.status, PasswordHealthStatus.pwned);
      expect(report.results['a']!.breachCount, 52372427);
      expect(report.results['a']!.reuseCount, 2);
      expect(report.results['b']!.status, PasswordHealthStatus.pwned);
      expect(report.results['b']!.isReused, isTrue);
      expect(report.results['c']!.status, PasswordHealthStatus.clear);
      expect(report.results['c']!.isReused, isFalse);
      expect(report.results['d']!.status, PasswordHealthStatus.skipped);
      expect(report.pwnedCount, 2);
      expect(report.reusedCount, 2);
      expect(progress, [1, 2, 3, 4]);
    });

    test('a failed fetch is failed, never clear, and does not abort', () async {
      final svc = PwnedPasswords(
        fetcher: (prefix) async {
          if (prefix == '5BAA6') throw Exception('offline');
          return 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:0\n';
        },
      );
      final report = await svc.checkSavedLogins(const [
        PasswordHealthEntry(id: 'a', password: 'password'),
        PasswordHealthEntry(id: 'c', password: 'unique-passphrase-xyz'),
      ]);
      expect(report.results['a']!.status, PasswordHealthStatus.failed);
      expect(report.results['c']!.status, PasswordHealthStatus.clear);
      expect(report.failedCount, 1);
      expect(report.clearCount, 1);
    });

    test('stopping early leaves unreached logins without a verdict', () async {
      var calls = 0;
      final svc = PwnedPasswords(
        fetcher: (_) async => 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:0\n',
      );
      final report = await svc.checkSavedLogins(
        const [
          PasswordHealthEntry(id: 'a', password: 'one-passphrase'),
          PasswordHealthEntry(id: 'b', password: 'two-passphrase'),
          PasswordHealthEntry(id: 'c', password: 'three-passphrase'),
        ],
        // Vault locks / user cancels after the first entry.
        shouldContinue: () => calls++ == 0,
      );
      expect(report.cancelled, isTrue);
      expect(report.results.keys, ['a']);
    });
  });
}
