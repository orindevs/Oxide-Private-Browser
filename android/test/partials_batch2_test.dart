import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/request_policy.dart';
import 'package:oxide_browser/services/top_sites.dart';

void main() {
  group('Top Sites', () {
    test('ranks by frecency, excludes onion and dial hosts', () {
      final now = 1700000000000;
      Map<String, dynamic> r(String url, int daysAgo) => {
        'url': url,
        'title': url,
        'at': now - daysAgo * 86400000,
      };
      final sites = rankTopSites(
        [
          r('https://example.com/a', 0),
          r('https://www.example.com/b', 1),
          r('https://news.site/x', 60),
          r('https://abc.onion/', 0),
          r('https://dial.site/', 0),
        ],
        excludeHosts: {'dial.site'},
        nowMs: now,
      );
      expect(sites.first.host, 'example.com');
      expect(sites.first.visits, 2);
      expect(sites.map((s) => s.host), isNot(contains('abc.onion')));
      expect(sites.map((s) => s.host), isNot(contains('dial.site')));
    });

    test('displayName is the website/page name, domain as fallback', () {
      final now = 1700000000000;
      Map<String, dynamic> r(String url, String title, int daysAgo) => {
        'url': url,
        'title': title,
        'at': now - daysAgo * 86400000,
      };
      final sites = rankTopSites([
        // Deep page visited most recently, homepage title still wins.
        r('https://en.wikipedia.org/wiki/Privacy', 'Privacy - Wikipedia', 0),
        r('https://en.wikipedia.org/', 'Wikipedia', 2),
        // No real title recorded: domain shows.
        r('https://example.com/a', '', 0),
        r('https://example.com/', 'example.com', 1),
        // Address-like title never replaces a real one.
        r('https://news.site/', 'https://news.site/', 0),
        r('https://news.site/story', 'Big Story - News Site', 3),
      ], nowMs: now);
      final byHost = {for (final s in sites) s.host: s};
      expect(byHost['en.wikipedia.org']!.displayName, 'Wikipedia');
      expect(byHost['example.com']!.displayName, 'example.com');
      expect(byHost['news.site']!.displayName, 'Big Story - News Site');
    });

    test('displayName truncates long titles and cleans whitespace', () {
      const site = TopSite(
        'example.com',
        'https://example.com/',
        '  A   very long page title that keeps going and going on  ',
        1,
      );
      expect(site.displayName.length, lessThanOrEqualTo(42));
      expect(site.displayName, endsWith('…'));
      expect(site.displayName, startsWith('A very long page title'));
      const untitled = TopSite('example.com', 'https://example.com/', '  ', 1);
      expect(untitled.displayName, 'example.com');
    });
  });

  group('AMP redirect', () {
    test('google cache, suffix, subdomain, param', () {
      expect(
        RequestPolicy.deAmp(
          Uri.parse('https://www.google.com/amp/s/example.com/story'),
        ).toString(),
        'https://example.com/story',
      );
      expect(
        RequestPolicy.deAmp(Uri.parse('https://example.com/story/amp'))
            .toString(),
        'https://example.com/story',
      );
      expect(
        RequestPolicy.deAmp(Uri.parse('https://amp.example.com/story?amp=1'))
            .toString(),
        'https://example.com/story',
      );
      expect(
        RequestPolicy.deAmp(Uri.parse('https://example.com/amphetamine'))
            .toString(),
        'https://example.com/amphetamine',
      );
    });
    test('prepare respects toggle', () {
      const off = RequestPolicy(deAmpLinks: false);
      expect(off.prepare('https://example.com/a/amp').uri.path, '/a/amp');
      const on = RequestPolicy();
      expect(on.prepare('https://example.com/a/amp').uri.path, '/a');
    });
  });

  test('Brave Search engine exists and GPC default on', () {
    expect(kSearchEngines.any((e) => e.id == SearchEngineId.brave), isTrue);
    const s = SettingsState();
    expect(s.globalPrivacyControl, isTrue);
    expect(s.showTopSites, isTrue);
    expect(s.deAmpLinks, isTrue);
    expect(const RequestPolicy().headers['Sec-GPC'], '1');
  });
}
