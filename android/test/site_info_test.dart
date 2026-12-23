import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/widgets/site_info_sheet.dart';

void main() {
  group('SiteInfoRules permissions', () {
    test('sets a permission for a host and keeps the others', () {
      final out = SiteInfoRules.setPermission({}, 'example.com', 'camera', 'allow');
      expect(out, {'example.com': {'camera': 'allow'}});
      final more = SiteInfoRules.setPermission(out, 'example.com', 'mic', 'block');
      expect(more['example.com'], {'camera': 'allow', 'mic': 'block'});
    });

    test('clearing the last permission removes the host', () {
      final out = SiteInfoRules.setPermission({'a.com': {'camera': 'allow'}}, 'a.com', 'camera', null);
      expect(out.containsKey('a.com'), isFalse);
    });

    test('ask first is refused for a permission that cannot prompt', () {
      final out = SiteInfoRules.setPermission({}, 'a.com', 'autoplay', 'ask');
      expect(out['a.com']!['autoplay'], 'block');
      final ok = SiteInfoRules.setPermission({}, 'a.com', 'camera', 'ask');
      expect(ok['a.com']!['camera'], 'ask');
    });

    test('reset removes only that host', () {
      final out = SiteInfoRules.resetHost({'a.com': {'camera': 'allow'}, 'b.com': {'mic': 'block'}}, 'a.com');
      expect(out, {'b.com': {'mic': 'block'}});
    });

    test('the input map is not changed', () {
      final input = {'a.com': {'camera': 'allow'}};
      SiteInfoRules.setPermission(input, 'a.com', 'camera', null);
      expect(input, {'a.com': {'camera': 'allow'}});
    });

    test('host key drops www and lowercases', () {
      expect(SiteInfoRules.hostKey('www.Example.COM'), 'example.com');
    });

    test('choice labels', () {
      expect(SiteInfoRules.choiceLabel(null), 'Use global setting');
      expect(SiteInfoRules.choiceLabel('ask'), 'Ask first');
    });
  });

  group('SiteInfoRules certificate', () {
    final now = DateTime.utc(2026, 12, 12);
    test('no certificate says so plainly', () {
      expect(SiteInfoRules.certificateLines(null, now).single, contains('not available'));
    });

    test('lists issuer, dates and covered domains', () {
      final lines = SiteInfoRules.certificateLines({
        'issuedTo': 'example.com',
        'issuedBy': 'Let\'s Encrypt',
        'validFrom': DateTime.utc(2026, 1, 1).millisecondsSinceEpoch,
        'validUntil': DateTime.utc(2027, 1, 1).millisecondsSinceEpoch,
        'coveredDomains': ['example.com', 'www.example.com'],
      }, now);
      expect(lines, contains('Issued to: example.com'));
      expect(lines, contains("Issued by: Let's Encrypt"));
      expect(lines, contains('Valid until: 1 Jan 2027'));
      expect(lines, contains('Covers: example.com, www.example.com'));
    });

    test('an expired certificate is called expired', () {
      final lines = SiteInfoRules.certificateLines({
        'validUntil': DateTime.utc(2026, 2, 1).millisecondsSinceEpoch,
      }, now);
      expect(lines.single, 'Expired on: 1 Feb 2026');
    });

    test('a certificate error is said in plain words', () {
      expect(SiteInfoRules.certificateLines({'sslError': true}, now).single, contains('blocked'));
    });
  });

  group('SiteInfoRules mixed content', () {
    test('an HTTP page has no mixed content line', () {
      expect(SiteInfoRules.mixedContentLine(null, secure: false), '');
    });

    test('no flags from the engine means not checked yet', () {
      expect(SiteInfoRules.mixedContentLine({'issuedTo': 'a'}, secure: true), contains('not checked yet'));
      expect(SiteInfoRules.mixedContentLine(null, secure: true), contains('not checked yet'));
    });

    test('active mixed content is called a risk', () {
      final line = SiteInfoRules.mixedContentLine({'mixedActive': true, 'mixedPassive': false}, secure: true);
      expect(line, contains('scripts or frames'));
      expect(line, contains('risk'));
    });

    test('passive mixed content is described separately', () {
      final line = SiteInfoRules.mixedContentLine({'mixedActive': false, 'mixedPassive': true}, secure: true);
      expect(line, contains('images or media'));
    });

    test('a clean page says none found', () {
      final line = SiteInfoRules.mixedContentLine({'mixedActive': false, 'mixedPassive': false}, secure: true);
      expect(line, 'Mixed content: none found on this page.');
    });
  });
}
