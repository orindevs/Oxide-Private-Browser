// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/rdap_whois.dart';

void main() {
  group('rdap whois', () {
    test('registrable domain strips subdomains, keeps co.uk', () {
      expect(rdapRegistrableDomain('www.news.example.com'), 'example.com');
      expect(rdapRegistrableDomain('a.b.example.co.uk:8443'), 'example.co.uk');
      expect(rdapRegistrableDomain('example.com.'), 'example.com');
      expect(rdapRegistrableDomain('192.168.1.1'), isNull);
      expect(rdapRegistrableDomain('abc.onion'), isNull);
      expect(rdapRegistrableDomain('localhost'), isNull);
    });

    test('never private or Tor, off by default gate', () {
      expect(
        rdapShouldLookup(enabled: false, isPrivate: false, isOnion: false),
        isFalse,
      );
      expect(
        rdapShouldLookup(enabled: true, isPrivate: true, isOnion: false),
        isFalse,
      );
      expect(
        rdapShouldLookup(enabled: true, isPrivate: false, isOnion: true),
        isFalse,
      );
      expect(
        rdapShouldLookup(enabled: true, isPrivate: false, isOnion: false),
        isTrue,
      );
    });

    test('parses registry response', () {
      final r = parseRdap(
        '{"objectClassName":"domain","ldhName":"EXAMPLE.COM",'
            '"status":["client transfer prohibited"],'
            '"events":[{"eventAction":"registration","eventDate":"1995-08-14T04:00:00Z"},'
            '{"eventAction":"expiration","eventDate":"2026-08-13T04:00:00Z"}],'
            '"entities":[{"roles":["registrar"],"vcardArray":["vcard",'
            '[["fn",{},"text","Example Registrar Inc."]]]}],'
            '"nameservers":[{"ldhName":"NS1.EXAMPLE.COM"}],'
            '"secureDNS":{"delegationSigned":true}}',
        'example.com',
      );
      expect(r, isNotNull);
      expect(r!.domain, 'example.com');
      expect(r.registrar, 'Example Registrar Inc.');
      expect(r.registered, '1995-08-14');
      expect(r.expires, '2026-08-13');
      expect(r.nameservers, ['ns1.example.com']);
      expect(r.dnssec, isTrue);
      expect(r.lines.first, contains('Example Registrar'));
    });

    test('lookup sends only registrable domain', () async {
      Uri? seen;
      final r = await rdapLookup(
        'www.news.example.com',
        fetch: (uri) async {
          seen = uri;
          return (
            status: 200,
            body: '{"objectClassName":"domain","ldhName":"example.com"}',
          );
        },
      );
      expect(seen.toString(), 'https://rdap.org/domain/example.com');
      expect(r?.domain, 'example.com');
    });
  });
}
