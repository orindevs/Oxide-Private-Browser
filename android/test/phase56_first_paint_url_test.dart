// Phase 56 (17 Dec 2026): no "about:blank" in the address bar, and replace-not-append for the URL text.
// (The first-paint curtain it once tested was removed on 18 Dec 2026, see phase58.)

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/models/url_display.dart';
import 'package:oxide_browser/state/browser_provider.dart';

BrowserNotifier _notifier() {
  final n = BrowserNotifier();
  addTearDown(n.dispose);
  return n;
}

TabModel _tab(BrowserNotifier n, String id) =>
    n.state.tabs.firstWhere((t) => t.id == id);

void main() {
  group('address text', () {
    test('about:blank is never an address', () {
      expect(isBlankPageUrl('about:blank'), isTrue);
      expect(isBlankPageUrl(''), isTrue);
      expect(isBlankPageUrl('  about:blank '), isTrue);
      expect(isBlankPageUrl('https://example.com/'), isFalse);
      expect(addressFieldTextFor('about:blank'), '');
      expect(
          addressFieldTextFor('https://example.com/'), 'https://example.com/');
    });

    test('about:blank gives empty host and path, never "blank"', () {
      final parts = urlDisplayParts('about:blank');
      expect(parts.host, '');
      expect(parts.path, '');
      expect(parts.path.contains('blank'), isFalse);
      expect(parts.host.contains('about'), isFalse);
    });

    test('host and path come from the URL alone, query included', () {
      final parts =
          urlDisplayParts('https://en.wikipedia.org/wiki/Flutter?oldid=1');
      expect(parts.host, 'en.wikipedia.org');
      expect(parts.path, '/wiki/Flutter?oldid=1');
      final root = urlDisplayParts('https://github.com');
      expect(root.host, 'github.com');
      expect(root.path, '/');
    });
  });

  group('the bar never joins about:blank onto the old page', () {
    test('a blank location change keeps the old address exactly', () {
      final n = _notifier();
      final id = n.createTab(url: 'https://en.wikipedia.org/wiki/Main_Page');
      final before = _tab(n, id);
      expect(before.displayHost, 'en.wikipedia.org');

      n.updateTabFromWebView(id,
          url: 'about:blank', isLoading: true, progress: 0.0);
      final after = _tab(n, id);
      expect(after.url, 'https://en.wikipedia.org/wiki/Main_Page');
      expect(after.displayHost, 'en.wikipedia.org');
      expect(after.displayPath, '/wiki/Main_Page');
      expect(
          '${after.displayHost}${after.displayPath}', isNot(contains('blank')));
    });

    test('a real location change replaces host and path, not joins them', () {
      final n = _notifier();
      final id = n.createTab(url: 'https://en.wikipedia.org/wiki/Main_Page');
      n.updateTabFromWebView(id, url: 'https://github.com/');
      final t = _tab(n, id);
      expect(t.displayHost, 'github.com');
      expect(t.displayPath, '/');
      expect(t.url, 'https://github.com/');
    });

    test(
        'a page that goes through about:blank on the way is shown only by its own URL',
        () {
      final n = _notifier();
      final id = n.createTab(url: 'https://en.wikipedia.org/');
      for (final url in [
        'about:blank',
        'https://en.wikipedia.org/',
        'about:blank',
        'https://en.wikipedia.org/'
      ]) {
        n.updateTabFromWebView(id, url: url);
      }
      final t = _tab(n, id);
      expect(t.displayHost, 'en.wikipedia.org');
      expect(t.displayPath, '/');
      expect('${t.displayHost}${t.displayPath}', 'en.wikipedia.org/');
    });

    test('a new tab on about:blank shows an empty address and a New Tab title',
        () {
      final n = _notifier();
      final id = n.createTab(url: 'about:blank');
      final t = _tab(n, id);
      expect(t.url, 'about:blank');
      expect(t.displayHost, '');
      expect(t.displayPath, '');
      expect(t.title, 'New Tab');
    });
  });

  group('the native side and the screen', () {
    test('GeckoEngine ignores about:blank in onLocationChange', () {
      final ge =
          File('android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt')
              .readAsStringSync();
      final start = ge.indexOf('override fun onLocationChange(');
      final body =
          ge.substring(start, ge.indexOf('override fun onLoadError', start));
      expect(body, contains('if (url == "about:blank") {'));
      expect(body, contains('notePtrLocation(url)'));
      // The guard is before anything is reported or stored.
      expect(body.indexOf('if (url == "about:blank") {'),
          lessThan(body.indexOf('onEvent(mapOf("type" to "url"')));
    });

    test('Home and about:blank never reach the address field', () {
      final screen = File('lib/screens/browser_screen.dart').readAsStringSync();
      expect(screen, contains('String _fieldTextFor(String url) =>'));
      expect(screen,
          contains("url == 'oxide://newtab' ? '' : addressFieldTextFor(url);"));
      expect(screen, contains('final url = _fieldTextFor(tab.url);'));
    });

    test('goHomeActive does not load about:blank (18 Dec 2026 lifecycle)', () {
      final prov = File('lib/state/browser_provider.dart').readAsStringSync();
      final start = prov.indexOf('void goHomeActive()');
      final body = prov.substring(start, prov.indexOf('\n  }\n', start));
      expect(body, isNot(contains("'about:blank'")));
      expect(body, isNot(contains('GeckoPageChannel')));
    });
  });
}
