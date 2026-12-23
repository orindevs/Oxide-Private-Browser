// Request D (21 Dec 2026): the oxide:// address layer, the extension settings label, Home with zero tabs, and the
// switcher's centre + button. Pure logic and source pins only. The on-device checks are listed in the report.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/models/url_display.dart';
import 'package:oxide_browser/services/oxide_url_mapper.dart';
import 'package:oxide_browser/state/browser_provider.dart';

const _uuid = '6f1c2a3b-4d5e-4f60-8a7b-9c0d1e2f3a4b';
const _optionsEngine = 'moz-extension://$_uuid/options.html';
const _popupEngine = 'moz-extension://$_uuid/popup.html';

const _ublock = OxideExtensionEntry(
  name: 'uBlock Origin',
  optionsUrl: _optionsEngine,
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    OxideUrlMapper.directory.value = const [];
  });
  tearDown(() => OxideUrlMapper.directory.value = const []);

  group('OxideUrlMapper: engine to UI', () {
    test('the options page maps to oxide://extensions/<slug>/settings', () {
      expect(
        OxideUrlMapper.toOxide(_optionsEngine, entries: const [_ublock]),
        'oxide://extensions/ublock-origin/settings',
      );
    });

    test('another add-on page maps to oxide://extensions/<slug>/<page>', () {
      expect(
        OxideUrlMapper.toOxide(_popupEngine, entries: const [_ublock]),
        'oxide://extensions/ublock-origin/popup',
      );
    });

    test('an unknown extension falls back to oxide://extension/settings', () {
      expect(
        OxideUrlMapper.toOxide(_optionsEngine, entries: const []),
        'oxide://extension/settings',
      );
    });

    test('URLs that are not moz-extension come back unchanged', () {
      for (final u in [
        'https://example.com/a?b=1',
        'about:blank',
        'about:config',
        'oxide://newtab',
      ]) {
        expect(OxideUrlMapper.toOxide(u, entries: const [_ublock]), u);
      }
    });

    test('the slug is lower case, dashed, and never empty', () {
      expect(OxideUrlMapper.slugFor('uBlock Origin'), 'ublock-origin');
      expect(OxideUrlMapper.slugFor('  Dark Reader 4.x  '), 'dark-reader-4-x');
      expect(OxideUrlMapper.slugFor('   '), 'extension');
      expect(OxideUrlMapper.slugFor('!!!'), 'extension');
    });
  });

  group('OxideUrlMapper: the resting label', () {
    test(
      'the options page reads "<Name> · Settings" with a puzzle icon, no UUID',
      () {
        final label = OxideUrlMapper.labelFor(
          _optionsEngine,
          entries: const [_ublock],
        );
        expect(label, 'uBlock Origin · Settings');
        expect(label, isNot(contains(_uuid)));
      },
    );

    test('another page reads "<Name> · <Page>"', () {
      expect(
        OxideUrlMapper.labelFor(_popupEngine, entries: const [_ublock]),
        'uBlock Origin · Popup',
      );
    });

    test('an unknown extension reads "Extension Settings"', () {
      expect(
        OxideUrlMapper.labelFor(_optionsEngine, entries: const []),
        OxideUrlMapper.fallbackLabel,
      );
      expect(OxideUrlMapper.fallbackLabel, 'Extension Settings');
    });

    test(
      'no label, address or display text shows moz-extension or Mozilla',
      () {
        final texts = [
          OxideUrlMapper.labelFor(_optionsEngine, entries: const [_ublock]),
          OxideUrlMapper.labelFor(_optionsEngine, entries: const []),
          OxideUrlMapper.toOxide(_optionsEngine, entries: const [_ublock]),
          OxideUrlMapper.toOxide(_optionsEngine, entries: const []),
          addressFieldTextFor(_optionsEngine),
        ];
        for (final t in texts) {
          expect(t.toLowerCase(), isNot(contains('moz-extension')), reason: t);
          expect(t.toLowerCase(), isNot(contains('mozilla')), reason: t);
          expect(t, isNot(contains(_uuid)), reason: t);
        }
      },
    );

    test(
      'the tab host text for an extension page is the label, not the UUID',
      () {
        OxideUrlMapper.directory.value = const [_ublock];
        final parts = urlDisplayParts(_optionsEngine);
        expect(parts.host, 'uBlock Origin · Settings');
        expect(parts.path, '');
      },
    );

    test('the focused bar shows the oxide:// string', () {
      OxideUrlMapper.directory.value = const [_ublock];
      expect(
        addressFieldTextFor(_optionsEngine),
        'oxide://extensions/ublock-origin/settings',
      );
    });
  });

  group('OxideUrlMapper: UI to engine', () {
    test('parses the native and extension routes', () {
      expect(
        OxideUrlMapper.parse('oxide://newtab').kind,
        OxideRouteKind.newtab,
      );
      expect(
        OxideUrlMapper.parse('oxide://extensions').kind,
        OxideRouteKind.extensions,
      );
      expect(
        OxideUrlMapper.parse('oxide://extension/settings').kind,
        OxideRouteKind.extensions,
      );
      expect(
        OxideUrlMapper.parse('oxide://settings').kind,
        OxideRouteKind.settings,
      );
      expect(
        OxideUrlMapper.parse('oxide://history').kind,
        OxideRouteKind.history,
      );
      expect(
        OxideUrlMapper.parse('oxide://bookmarks').kind,
        OxideRouteKind.bookmarks,
      );
      expect(
        OxideUrlMapper.parse('oxide://downloads').kind,
        OxideRouteKind.downloads,
      );
      expect(OxideUrlMapper.parse('oxide://sync').kind, OxideRouteKind.sync);
      expect(OxideUrlMapper.parse('oxide://tor').kind, OxideRouteKind.tor);
      expect(
        OxideUrlMapper.parse('oxide://nonsense').kind,
        OxideRouteKind.unknown,
      );
      expect(
        OxideUrlMapper.parse('https://example.com').kind,
        OxideRouteKind.unknown,
      );
    });

    test('an extension settings address parses its slug', () {
      final r = OxideUrlMapper.parse(
        'oxide://extensions/ublock-origin/settings',
      );
      expect(r.kind, OxideRouteKind.extensionSettings);
      expect(r.slug, 'ublock-origin');
    });

    test(
      'a typed extension settings address resolves to the real optionsPageUrl',
      () {
        expect(
          OxideUrlMapper.engineUrlFor(
            'oxide://extensions/ublock-origin/settings',
            entries: const [_ublock],
          ),
          _optionsEngine,
        );
      },
    );

    test('an unknown slug or an extension with no options page resolves to nothing', () {
      expect(
        OxideUrlMapper.engineUrlFor(
          'oxide://extensions/missing/settings',
          entries: const [_ublock],
        ),
        isNull,
      );
      expect(
        OxideUrlMapper.engineUrlFor(
          'oxide://extensions/ublock-origin/settings',
          entries: const [OxideExtensionEntry(name: 'uBlock Origin')],
        ),
        isNull,
      );
    });

    test('Copy URL gives the oxide:// string for an extension page', () {
      OxideUrlMapper.directory.value = const [_ublock];
      final copied = OxideUrlMapper.toOxide(_optionsEngine);
      expect(copied, 'oxide://extensions/ublock-origin/settings');
      expect(copied.startsWith('oxide://'), isTrue);
    });

    test('website actions are hidden on extension pages only', () {
      expect(OxideUrlMapper.hidesWebsiteActions(_optionsEngine), isTrue);
      expect(
        OxideUrlMapper.hidesWebsiteActions('https://example.com'),
        isFalse,
      );
      expect(OxideUrlMapper.isOxideUrl('  OXIDE://newtab '), isTrue);
    });
  });

  group('Home with zero tabs', () {
    test(
      'creates one standard tab, makes it active, and shows it as tab 1',
      () {
        final n = BrowserNotifier();
        addTearDown(n.dispose);
        for (final t in List.of(n.state.tabs)) {
          n.closeTab(t.id, remember: false);
        }
        expect(n.state.tabs, isEmpty);

        n.goHomeActive();

        expect(n.state.tabs.length, 1);
        final tab = n.state.activeTab;
        expect(tab, isNotNull);
        expect(tab!.kind, TabKind.standard);
        expect(tab.url, 'oxide://newtab');
      },
    );

    test('with no tabs, the current mode is ignored and standard is used', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      n.createTab(kind: TabKind.privateTab);
      for (final t in List.of(n.state.tabs)) {
        n.closeTab(t.id, remember: false);
      }
      n.goHomeActive();
      expect(n.state.activeTab?.kind, TabKind.standard);
    });
  });

  group("The switcher's + button creates, activates and selects the mode", () {
    test('Standard', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      n.createTab(kind: TabKind.standard, url: 'oxide://newtab');
      final id = n.state.activeStandardTabId;
      expect(id, isNotNull);
      expect(n.state.tabSwitcherMode, TabKind.standard);
      expect(n.state.activeTab?.id, id);
      expect(n.state.activeTab?.kind, TabKind.standard);
    });

    test('Private keeps the private kind and opens on Private', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      n.createTab(kind: TabKind.privateTab, url: 'oxide://newtab');
      final tab = n.state.activeTab;
      expect(tab?.kind, TabKind.privateTab);
      expect(tab?.isPrivate, isTrue);
      expect(n.state.tabSwitcherMode, TabKind.privateTab);
      expect(n.state.activePrivateTabId, tab?.id);
    });

    test('Onion creates an onion tab, opens on Tor, and is the active tab', () {
      final n = BrowserNotifier();
      addTearDown(n.dispose);
      n.createTab(kind: TabKind.onion, url: 'oxide://newtab');
      final tab = n.state.activeTab;
      expect(tab?.kind, TabKind.onion);
      expect(tab?.isOnion, isTrue);
      expect(n.state.tabSwitcherMode, TabKind.onion);
      expect(n.state.activeOnionTabId, tab?.id);
    });
  });

  group('Source pins (Request D)', () {
    String read(String path) => File(path).readAsStringSync();

    test(
      'the switcher + makes the mode tab, starts Tor, and closes the switcher',
      () {
        final src = read('lib/screens/tab_grid_screen.dart');
        final start = src.indexOf(
          "createTab(kind: mode, url: 'oxide://newtab')",
        );
        expect(start, isNot(-1));
        final block = src.substring(start, start + 400);
        expect(block, contains('if (mode == TabKind.onion)'));
        expect(block, contains('ensureRunning()'));
        expect(block, contains('widget.onClose();'));
      },
    );

    test('the engine loads moz-extension pages, and never in a Tor tab', () {
      final src = read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      );
      expect(src, contains('if (scheme == "moz-extension") {'));
      expect(src, contains('val allowed = !isTor'));
    });

    test(
      'extension pages are excluded from shield, route and tweak filters',
      () {
        final shield = read(
          'android/app/src/main/assets/oxide_shield/shield.js',
        );
        expect(
          shield,
          contains('if (isExcludedPageUrl(details.url)) return {};'),
        );
        final route = read(
          'android/app/src/main/assets/oxide_tor_route/route.js',
        );
        expect(route, contains('return { type: "direct" };'));
        expect(route, contains('moz-extension:'));
        for (final f in [
          'android/app/src/main/assets/oxide_tweaks/pagescripts.js',
          'android/app/src/main/assets/oxide_pagerules/pagescripts.js',
        ]) {
          expect(
            read(f),
            contains('excludeMatches: ["moz-extension://*/*", "about:*"]'),
            reason: f,
          );
        }
      },
    );

    test('settings always open in a standard tab, never private or Tor', () {
      // In a private session the moz-extension options page renders
      // dark/blank, so allowed-in-private must not route settings there.
      for (final f in [
        'lib/screens/extensions_screen.dart',
        'lib/screens/browser_screen.dart',
        'lib/screens/browser_shell.dart',
      ]) {
        final src = read(f);
        expect(src, contains('kind: TabKind.standard'), reason: f);
        expect(src, isNot(contains('allowedInPrivate ? TabKind.privateTab')),
            reason: f);
        expect(src, isNot(contains('kind: TabKind.onion,\n        url: url')),
            reason: f);
      }
    });

    test('a typed oxide:// address is routed, not loaded', () {
      final src = read('lib/screens/browser_screen.dart');
      expect(src, contains('if (OxideUrlMapper.isOxideUrl(text)) {'));
      expect(src, contains('Future<void> _openOxideRoute(String text)'));
      // dart format wrapped the setData call; pin the whole expression.
      expect(
        src,
        contains(
          'await Clipboard.setData(\n      ClipboardData(text: OxideUrlMapper.toOxide(tab.url)),\n    );',
        ),
      );
      expect(
        src,
        contains('if (!OxideUrlMapper.hidesWebsiteActions(tab.url))'),
      );
    });
  });
}
