// Three fixes from the 14 Dec 2026 build: Home and the web page share one stack, the two popups are anchored
// on the screen, and Speed Dial and History fetch missing site icons (DuckDuckGo first, then Google).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:oxide_browser/services/favicon_fetcher.dart';
import 'package:oxide_browser/services/favicon_store.dart';

Uint8List _png(int n) =>
    Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, ...List.filled(n, 1)]);

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 40));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FaviconStore.resetForTest();
    FaviconFetcher.resetForTest();
  });

  group('icon sources and host rules', () {
    test('DuckDuckGo first, then Google, with the host lower-cased and www removed', () {
      final s = FaviconFetcher.sourcesFor('WWW.GitHub.com');
      expect(
        s[0].toString(),
        'https://icons.duckduckgo.com/ip3/github.com.ico',
      );
      expect(
        s[1].toString(),
        'https://www.google.com/s2/favicons?domain=github.com&sz=128',
      );
    });

    test('only plain domain names are asked about', () {
      expect(FaviconFetcher.isFetchableHost('github.com'), isTrue);
      expect(FaviconFetcher.isFetchableHost('localhost'), isFalse);
      expect(FaviconFetcher.isFetchableHost('192.168.1.1'), isFalse);
      expect(FaviconFetcher.isFetchableHost('github.com/evil'), isFalse);
      // OX-036/OX-181: host:port is normalised to the host (the port is
      // never sent); the public host itself is fetchable.
      expect(FaviconFetcher.isFetchableHost('example.com:8080'), isTrue);
      expect(
        FaviconFetcher.sourcesFor('example.com:8080').join(' '),
        isNot(contains('8080')),
      );
      expect(FaviconFetcher.isFetchableHost(''), isFalse);
    });

    test('only real image bytes are kept (PNG, ICO, GIF, JPEG, WebP, BMP); HTML and SVG are refused', () {
      expect(FaviconFetcher.looksLikeImage(_png(4)), isTrue);
      expect(
        FaviconFetcher.looksLikeImage(Uint8List.fromList([0, 0, 1, 0, 9, 9])),
        isTrue,
      );
      expect(
        FaviconFetcher.looksLikeImage(
          Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 1]),
        ),
        isTrue,
      );
      expect(
        FaviconFetcher.looksLikeImage(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
        ),
        isTrue,
      );
      expect(
        FaviconFetcher.looksLikeImage(Uint8List.fromList([0x42, 0x4D, 1, 2])),
        isTrue,
      );
      final webp = Uint8List.fromList([
        0x52,
        0x49,
        0x46,
        0x46,
        0,
        0,
        0,
        0,
        0x57,
        0x45,
        0x42,
        0x50,
      ]);
      expect(FaviconFetcher.looksLikeImage(webp), isTrue);
      expect(
        FaviconFetcher.looksLikeImage(Uint8List.fromList('<html>'.codeUnits)),
        isFalse,
      );
      expect(
        FaviconFetcher.looksLikeImage(Uint8List.fromList('<svg>'.codeUnits)),
        isFalse,
      );
      expect(FaviconFetcher.looksLikeImage(Uint8List(0)), isFalse);
    });
  });

  group('fetching', () {
    test('nothing is sent while Tor is on (allowed is false)', () async {
      final asked = <Uri>[];
      FaviconFetcher.fetcher = (uri) async {
        asked.add(uri);
        return _png(8);
      };
      FaviconFetcher.allowed = false;
      FaviconFetcher.ensure('github.com');
      await _settle();
      expect(asked, isEmpty);
      expect(FaviconStore.forHost('github.com'), isNull);
    });

    test('DuckDuckGo is asked first, and its icon is kept', () async {
      final asked = <String>[];
      FaviconFetcher.allowed = true;
      FaviconFetcher.fetcher = (uri) async {
        asked.add(uri.host);
        return _png(8);
      };
      FaviconFetcher.ensure('github.com');
      await _settle();
      expect(asked, ['icons.duckduckgo.com']);
      expect(FaviconStore.forHost('github.com'), isNotNull);
    });

    test('Google is the fallback when DuckDuckGo has nothing', () async {
      final asked = <String>[];
      FaviconFetcher.allowed = true;
      FaviconFetcher.fetcher = (uri) async {
        asked.add(uri.host);
        return uri.host == 'icons.duckduckgo.com' ? null : _png(8);
      };
      FaviconFetcher.ensure('example.org');
      await _settle();
      expect(asked, ['icons.duckduckgo.com', 'www.google.com']);
      expect(FaviconStore.forHost('example.org'), isNotNull);
    });

    test('an icon too large to keep moves on to the next source', () async {
      final asked = <String>[];
      FaviconFetcher.allowed = true;
      FaviconFetcher.fetcher = (uri) async {
        asked.add(uri.host);
        return uri.host == 'icons.duckduckgo.com'
            ? _png(FaviconStore.maxBytes)
            : _png(8);
      };
      FaviconFetcher.ensure('big.example.org');
      await _settle();
      expect(asked, ['icons.duckduckgo.com', 'www.google.com']);
      expect(FaviconStore.forHost('big.example.org')?.length, 12);
    });

    test('a page that is not an image is never kept', () async {
      FaviconFetcher.allowed = true;
      FaviconFetcher.fetcher = (uri) async =>
          Uint8List.fromList('<html>'.codeUnits);
      FaviconFetcher.ensure('plain.example.org');
      await _settle();
      expect(FaviconStore.forHost('plain.example.org'), isNull);
    });

    test('a host that failed is not asked again straight away', () async {
      var calls = 0;
      FaviconFetcher.allowed = true;
      FaviconFetcher.fetcher = (uri) async {
        calls++;
        return null;
      };
      FaviconFetcher.ensure('nothing.example.org');
      await _settle();
      expect(calls, 2);
      FaviconFetcher.ensure('nothing.example.org');
      await _settle();
      expect(calls, 2, reason: 'retry waits 30 minutes');
    });

    test('a kept icon is never asked for again', () async {
      var calls = 0;
      FaviconFetcher.allowed = true;
      FaviconFetcher.fetcher = (uri) async {
        calls++;
        return _png(8);
      };
      FaviconFetcher.ensure('kept.example.org');
      await _settle();
      FaviconFetcher.ensure('kept.example.org');
      await _settle();
      expect(calls, 1);
    });

    test('local names and IP addresses are never sent anywhere', () async {
      var calls = 0;
      FaviconFetcher.allowed = true;
      FaviconFetcher.fetcher = (uri) async {
        calls++;
        return _png(8);
      };
      FaviconFetcher.ensure('localhost');
      FaviconFetcher.ensure('10.0.0.1');
      await _settle();
      expect(calls, 0);
    });
  });

  group('source rules for Home, the popups and the icons (14 Dec 2026)', () {
    test('Home and the web page share one stack; a site from Home activates and loads the tab', () {
      final shell = File('lib/screens/browser_shell.dart').readAsStringSync();
      expect(shell, isNot(contains('IndexedStack(')));
      expect(shell, contains('ignoring: !showHome'));
      expect(shell, contains('parked: showHome'));
      expect(shell, contains('onOpenUrl: _openFromHome'));
      expect(shell, contains('unawaited(manager.showAndLoad(id, tab.url));'));
      expect(
        shell,
        isNot(
          contains(
            'AnimatedSwitcher(\n                duration: OxideMotion.d(const Duration(milliseconds: 260)),',
          ),
        ),
      );
    });

    test('showAndLoad activates the tab before it loads the address', () {
      final wm = File('lib/services/webview_manager.dart').readAsStringSync();
      final body = wm.substring(
        wm.indexOf('Future<void> showAndLoad('),
        wm.indexOf('Future<void> reload('),
      );
      expect(body.indexOf('GeckoPageChannel.activate(tabId)'), greaterThan(0));
      expect(
        body.indexOf('GeckoPageChannel.activate(tabId)'),
        lessThan(body.indexOf('await load(tabId, url)')),
      );
    });

    test(
      'a parked page sends no changes, so it cannot pull the tab off Home',
      () {
        final screen = File('lib/screens/browser_screen.dart')
            .readAsStringSync();
        expect(screen, contains('if (widget.parked) return;'));
        expect(
          screen,
          contains(
            'if (!widget.parked) {\n'
            "            _routeGeckoEvent(tab, e, secondary: pane == 'secondary');\n"
            '          }',
          ),
        );
        expect(
          screen,
          contains(
            'return widget.parked ? const SizedBox.shrink() : _buildMockWebContent(tab);',
          ),
        );
      },
    );

    test('the shield panel is right-aligned under the icon with a subtle scrim and a topRight scale', () {
      final shield = File('lib/widgets/shield_popover.dart').readAsStringSync();
      // Directional now (RTL mirrors it): end edge, topRight scale in LTR.
      expect(shield, contains('end: 12'));
      expect(shield, contains('? Alignment.topLeft'));
      expect(shield, contains(': Alignment.topRight'));
      final screen = File('lib/screens/browser_screen.dart').readAsStringSync();
      expect(screen, contains('barrierColor: const Color(0x33000000)'));
    });

    test('the ⋮ menu sits above the bottom bar at the right edge with a bottomRight scale', () {
      final menu = File('lib/widgets/overflow_menu_sheet.dart')
          .readAsStringSync();
      expect(
        menu,
        contains(
          'final menuBottom = fromBottom ? widget.bottomClearance + 12 : 0.0;',
        ),
      );
      expect(menu, contains('final menuRight = fromBottom ? 12.0 : 8.0;'));
      expect(menu, contains('Alignment.bottomRight'));
    });

    test('both popups open as full-screen routes, not centred dialogs', () {
      for (final f in [
        'lib/screens/browser_screen.dart',
        'lib/screens/home_screen.dart',
      ]) {
        final src = File(f).readAsStringSync();
        expect(src, contains('showGeneralDialog<void>('), reason: f);
        expect(
          src,
          isNot(
            contains(
              'showDialog<void>(\n      context: context,\n      barrierColor: Colors.transparent,\n      builder: (context) => OverflowMenuSheet(',
            ),
          ),
          reason: f,
        );
      }
    });

    test('Speed Dial and History fetch missing icons; the letter stays as the placeholder', () {
      expect(
        File('lib/screens/home_screen.dart').readAsStringSync(),
        contains('fetchMissing: true'),
      );
      expect(
        File('lib/screens/history_screen.dart').readAsStringSync(),
        contains('fetchMissing: true'),
      );
      final site = File('lib/widgets/site_icon.dart').readAsStringSync();
      expect(site, contains('FaviconFetcher.ensure(host)'));
      expect(site, contains('if (png == null) return fallback;'));
    });

    test('the shell turns icon fetching off while Tor is on', () {
      final shell = File('lib/screens/browser_shell.dart').readAsStringSync();
      expect(
        shell,
        contains(
          'FaviconFetcher.allowed = ref.read(torProvider).phase == TorPhase.off;',
        ),
      );
    });
  });
}
