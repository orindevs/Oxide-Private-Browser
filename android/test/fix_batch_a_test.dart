// Regression tests for Batch A (Dart core) fixes. Pure-logic cases only;
// platform-channel behaviour is covered by the existing suites.
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/download_item.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/models/url_display.dart';
import 'package:oxide_browser/services/auto_shred.dart';
import 'package:oxide_browser/services/diagnostic_console.dart';
import 'package:oxide_browser/services/favicon_fetcher.dart';
import 'package:oxide_browser/services/favicon_store.dart';
import 'package:oxide_browser/services/filter_lists.dart';
import 'package:oxide_browser/services/login_capture.dart';
import 'package:oxide_browser/services/omnibox_resolver.dart';
import 'package:oxide_browser/services/page_actions.dart';
import 'package:oxide_browser/services/request_policy.dart';
import 'package:oxide_browser/services/site_policy.dart';
import 'package:oxide_browser/services/tor_bridges.dart';
import 'package:oxide_browser/services/vault_store.dart';

VaultEntry _entry(String site, String user, String pass) => VaultEntry(
  id: '$site/$user',
  site: site,
  username: user,
  password: pass,
  updatedAt: 0,
);

void main() {
  group('OX-004/OX-005 credential origin binding', () {
    test('siteOf refuses plain http and binds non-default port', () {
      expect(LoginCapture.siteOf('http://example.com/login'), isNull);
      expect(
        LoginCapture.siteOf('https://example.com/login'),
        'https://example.com',
      );
      expect(
        LoginCapture.siteOf('https://example.com:8443/login'),
        'https://example.com:8443',
      );
      expect(
        LoginCapture.siteOf('https://example.com:443/login'),
        'https://example.com',
      );
      expect(
        LoginCapture.siteOf('https://www.example.com/'),
        'https://www.example.com',
      );
      expect(
        LoginCapture.siteOf('https://example.com./'),
        'https://example.com',
      );
      expect(
        LoginCapture.siteOf('http://localhost:3000/'),
        'http://localhost:3000',
      );
    });

    test('decideSave keys on site and username', () {
      final existing = [_entry('https://a.example.org', 'me@x.org', 'pw')];
      expect(
        LoginCapture.decideSave(
          mode: 'Ask',
          site: 'https://b.example.org',
          username: 'me@x.org',
          password: 'pw',
          existing: existing,
        ),
        'save',
      );
      expect(
        LoginCapture.decideSave(
          mode: 'Ask',
          site: 'https://a.example.org',
          username: ' me@x.org ',
          password: 'pw',
          existing: existing,
        ),
        'none',
      );
      expect(
        LoginCapture.decideSave(
          mode: 'Ask',
          site: 'https://a.example.org',
          username: 'me@x.org',
          password: 'new',
          existing: existing,
        ),
        'update',
      );
    });

    test('legacy bare-host entries match https default port only', () {
      final existing = [_entry('example.com', 'u', 'p')];
      expect(
        LoginCapture.matches(existing, 'https://example.com'),
        hasLength(1),
      );
      expect(
        LoginCapture.matches(existing, 'https://www.example.com'),
        hasLength(1),
      );
      expect(
        LoginCapture.matches(existing, 'https://example.com:8443'),
        isEmpty,
      );
      expect(
        LoginCapture.matches(existing, 'https://sub.example.com'),
        isEmpty,
      );
    });
  });

  group('OX-002/OX-057 host classification', () {
    test('favicon sources are empty for onion/intranet hosts', () {
      expect(FaviconFetcher.sourcesFor('abcdefghijklmnop.onion'), isEmpty);
      expect(FaviconFetcher.sourcesFor('router.lan'), isEmpty);
      expect(FaviconFetcher.sourcesFor('localhost'), isEmpty);
      expect(FaviconFetcher.sourcesFor('192.168.1.1'), isEmpty);
      expect(FaviconFetcher.sourcesFor('example.com.'), isNotEmpty);
    });

    test('registrable domain stops at public suffixes', () {
      expect(registrableDomain('www.example.co.uk'), 'example.co.uk');
      expect(registrableDomain('a.b.example.com'), 'example.com');
      expect(isNonPublicHost('host.internal'), isTrue);
      expect(isNonPublicHost('example.com'), isFalse);
    });

    test('favicon store key ignores trailing dot, port and www', () {
      expect(FaviconStore.keyFor('WWW.Example.com.'), 'example.com');
      expect(FaviconStore.keyFor('example.com:8443'), 'example.com');
      expect(FaviconStore.keyFor('[::1]:8080'), '::1');
    });
  });

  group('OX-036/OX-046 auto-shred matching', () {
    test('longest entry wins regardless of order, trailing dot matches', () {
      expect(
        autoShredDomainFor('sub.example.com.', [
          'example.com',
          'sub.example.com',
        ]),
        'sub.example.com',
      );
      expect(
        autoShredDomainFor('sub.example.com', [
          'sub.example.com',
          'example.com',
        ]),
        'sub.example.com',
      );
      expect(autoShredDomainFor('notexample.com', ['example.com']), isNull);
    });
  });

  group('OX-041/OX-048/OX-180 downloads', () {
    test('custom filter file names do not collide', () {
      expect(
        customFileName('https://a.example.org/list.txt'),
        isNot(customFileName('https://b.example.org/list.txt')),
      );
      expect(
        customFileName('https://a.example.org/list.txt'),
        customFileName('https://a.example.org/list.txt'),
      );
    });

    test('file name sanitiser strips traversal and separators', () {
      expect(sanitizeDownloadFileName('../../etc/passwd'), 'passwd');
      expect(sanitizeDownloadFileName('..\\..\\evil.exe'), 'evil.exe');
      expect(sanitizeDownloadFileName('...'), 'download');
      expect(sanitizeDownloadFileName('report.pdf'), 'report.pdf');
    });

    test('live entry identity includes viaTor', () {
      const tor = LiveEntry(
        url: 'https://x.example.org/f',
        fileName: 'f',
        viaTor: true,
      );
      const direct = LiveEntry(
        url: 'https://x.example.org/f',
        fileName: 'f',
        viaTor: false,
      );
      expect(tor.same(direct), isFalse);
      expect(tor.same(tor), isTrue);
    });
  });

  group('OX-172/OX-181 omnibox and address display', () {
    test('@ in a path is an address, not a search', () {
      final r = OmniboxResolver.resolve('youtube.com/@somechannel');
      expect(r.isSearch, isFalse);
      expect(r.url, contains('youtube.com/@somechannel'));
    });

    test('localhost is not https-forced', () {
      final r = OmniboxResolver.resolve('localhost:3000');
      expect(r.isSearch, isFalse);
      expect(r.url, startsWith('http://localhost:3000'));
    });

    test('display host shows non-default port and IPv6 brackets', () {
      expect(
        urlDisplayParts('https://example.com:8443/a').host,
        'example.com:8443',
      );
      expect(urlDisplayParts('https://example.com/a').host, 'example.com');
      expect(urlDisplayParts('http://[::1]:8080/a').host, '[::1]:8080');
    });

    test('request policy exempts local http hosts only', () {
      expect(isLocalHttpHost('localhost'), isTrue);
      expect(isLocalHttpHost('192.168.0.5'), isTrue);
      expect(isLocalHttpHost('printer.lan.'), isTrue);
      expect(isLocalHttpHost('example.com'), isFalse);
      expect(isLocalHttpHost('8.8.8.8'), isFalse);
    });
  });

  group('OX-166/OX-175/OX-177 misc pure logic', () {
    test('log redaction removes hosts, paths and email local parts', () {
      final out = redactForLog(
        'failed https://secret.example.org/path?q=1 for me@example.org',
      );
      expect(out, isNot(contains('secret.example.org')));
      expect(out, isNot(contains('/path')));
      expect(out, isNot(contains('me@example.org')));
    });

    test('bridge validation rejects endpoints Tor would reject', () {
      expect(BridgeLines.parse('1.2.3.4:99999').lines, isEmpty);
      expect(BridgeLines.parse('01.2.3.4:443').lines, isEmpty);
      expect(BridgeLines.parse('1.2.3.4:443').lines, hasLength(1));
    });

    test('print refusal allows only standard http(s) pages', () {
      expect(printRefusal(TabKind.standard, 'https://example.com/'), isNull);
      expect(printRefusal(TabKind.standard, 'about:blank'), isNotNull);
      expect(printRefusal(TabKind.standard, 'file:///etc/passwd'), isNotNull);
      expect(
        printRefusal(TabKind.privateTab, 'https://example.com/'),
        isNotNull,
      );
    });
  });
}
