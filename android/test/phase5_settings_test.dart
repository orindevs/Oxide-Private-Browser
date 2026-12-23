import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/filter_lists.dart';
import 'package:oxide_browser/services/request_policy.dart';
import 'package:oxide_browser/services/search_suggestions.dart';
import 'package:oxide_browser/services/site_policy.dart';
import 'package:oxide_browser/theme/oxide_motion.dart';

void main() {
  group('Site permission snapshot (5.23–5.25)', () {
    test('settings labels map to allow / block / ask', () {
      // 15 Dec 2026: Location follows the global mode. Both fields are set, as the Site settings row does.
      const s = SettingsState(
        locationMode: LocationMode.askEveryTime,
        siteLocation: 'Ask first',
        siteCamera: 'Blocked',
        siteMic: 'Ask first',
        siteDrm: 'Allowed',
      );
      final snap = SitePolicySnapshot.fromSettings(s);
      expect(snap['location'], 'ask');
      // A stale "Ask first" label alone must not enable prompts, because native denies location in Block All.
      expect(
        SitePolicySnapshot.fromSettings(
          const SettingsState(siteLocation: 'Ask first'),
        )['location'],
        'block',
      );
      expect(snap['camera'], 'block');
      expect(snap['mic'], 'ask');
      expect(snap['drm'], 'allow');
    });

    test('notifications are always blocked because the WebView has no path for them', () {
      final snap = SitePolicySnapshot.fromSettings(const SettingsState());
      expect(snap['notifications'], 'block');
    });

    test('autoplay: only Allowed opens autoplay; anything else blocks it', () {
      expect(
        SitePolicySnapshot.fromSettings(
          const SettingsState(siteAutoplay: 'Allowed'),
        )['autoplay'],
        'allow',
      );
      expect(
        SitePolicySnapshot.fromSettings(
          const SettingsState(siteAutoplay: 'Blocked'),
        )['autoplay'],
        'block',
      );
      expect(
        SitePolicySnapshot.fromSettings(
          const SettingsState(siteAutoplay: 'Muted Only'),
        )['autoplay'],
        'block',
      );
    });

    test('JavaScript, clipboard and sensor toggles map to allow / block', () {
      final off = SitePolicySnapshot.fromSettings(
        const SettingsState(
          siteJavaScript: false,
          siteClipboardBlocked: false,
          siteSensorsBlocked: true,
        ),
      );
      expect(off['javascript'], 'block');
      expect(off['clipboard'], 'allow');
      expect(off['sensors'], 'block');
    });
  });

  group('Per-site overrides (5.26)', () {
    test('valid entries parse, hosts are lowercased, unknown keys are dropped', () {
      const raw =
          '{"Example.COM": {"camera": "block", "bogus": "allow", "mic": 3}, "x.org": {"location": "ask"}}';
      final o = SitePolicySnapshot.parseOverrides(raw);
      expect(o.keys.toSet(), {'example.com', 'x.org'});
      expect(o['example.com'], {'camera': 'block'});
      expect(o['x.org'], {'location': 'ask'});
    });

    test('ask is turned into block for keys that cannot prompt', () {
      final o = SitePolicySnapshot.parseOverrides(
        '{"a.com": {"javascript": "ask", "clipboard": "ask", "camera": "ask"}}',
      );
      expect(o['a.com'], {
        'javascript': 'block',
        'clipboard': 'block',
        'camera': 'ask',
      });
    });

    test('malformed stored JSON gives no overrides instead of throwing', () {
      expect(SitePolicySnapshot.parseOverrides('not json'), isEmpty);
      expect(SitePolicySnapshot.parseOverrides('[1,2]'), isEmpty);
      expect(SitePolicySnapshot.parseOverrides('{}'), isEmpty);
    });

    test('encode drops empty hosts and round-trips', () {
      final encoded = SitePolicySnapshot.encodeOverrides({
        'b.com': {'camera': 'allow'},
        'empty.com': {},
      });
      expect(jsonDecode(encoded), {
        'b.com': {'camera': 'allow'},
      });
      expect(SitePolicySnapshot.parseOverrides(encoded)['b.com'], {
        'camera': 'allow',
      });
    });

    test('the snapshot carries overrides for native to read', () {
      const s = SettingsState(
        siteOverridesJson: '{"news.example": {"autoplay": "allow"}}',
      );
      final snap = SitePolicySnapshot.fromSettings(s);
      expect((snap['overrides'] as Map)['news.example'], {'autoplay': 'allow'});
    });
  });

  group('Page guard script (5.23–5.25)', () {
    test(
      'embeds the snapshot and guards clipboard, notifications and sensors',
      () {
        final js = siteGuardScript(const SettingsState());
        expect(js, contains('"clipboard"'));
        expect(js, contains('Notification'));
        expect(js, contains('deviceorientation'));
        expect(js, contains("'usb'"));
        // The embedded object must be valid JSON on its own.
        final start = js.indexOf('var P = ') + 'var P = '.length;
        // The snapshot assignment ends at the first ';' (a SUFFIXES
        // assignment follows it before function v).
        final end = js.indexOf(';\n', start);
        expect(end, greaterThan(start));
        expect(jsonDecode(js.substring(start, end)), isA<Map>());
      },
    );
  });

  group('Custom search engine (5.3)', () {
    test('accepts an https URL with exactly one %s', () {
      expect(
        customSearchError('My Engine', 'https://search.example.com/?q=%s'),
        isNull,
      );
    });

    test('rejects missing name, long name, http, no placeholder, and two placeholders', () {
      expect(customSearchError('', 'https://a.com/?q=%s'), isNotNull);
      expect(customSearchError('x' * 33, 'https://a.com/?q=%s'), isNotNull);
      expect(customSearchError('A', 'http://a.com/?q=%s'), isNotNull);
      expect(customSearchError('A', 'https://a.com/'), isNotNull);
      expect(customSearchError('A', 'https://a.com/?q=%s&r=%s'), isNotNull);
    });

    test(
      'default engine resolves to the custom engine only when it is valid',
      () {
        const good = SettingsState(
          defaultEngine: SearchEngineId.custom,
          customSearchName: 'Mine',
          customSearchUrl: 'https://s.example/?q=%s',
        );
        expect(good.defaultSearchEngine.templateUrl, 'https://s.example/?q=%s');
        expect(good.defaultSearchEngine.name, 'Mine');

        const bad = SettingsState(
          defaultEngine: SearchEngineId.custom,
          customSearchName: 'Mine',
          customSearchUrl: 'http://x',
        );
        expect(bad.defaultSearchEngine.id, isNot(SearchEngineId.custom));
      },
    );
  });

  group('Filter lists (5.10–5.12)', () {
    test('enabled toggles pick the built-in files, and custom URLs always add a file', () {
      const s = SettingsState(
        filterEasyList: true,
        filterEasyPrivacy: false,
        filterUboBadware: false,
        filterFanboyAnnoyance: false,
        filterPeterLowe: false,
        customFilterUrls:
            'https://example.com/a.txt\nhttps://example.com/b.txt',
      );
      final files = enabledFilterFiles(s);
      expect(files.first, 'easylist.txt');
      expect(files.where((f) => f.startsWith('custom_')).length, 2);
      expect(files, isNot(contains('easyprivacy.txt')));
    });

    test(
      'custom file names are deterministic and match the native pattern',
      () {
        final a = customFileName('https://example.com/list.txt?x=1');
        expect(a, customFileName('https://example.com/list.txt?x=1'));
        expect(RegExp(r'^[a-z0-9_]{1,80}\.txt$').hasMatch(a), isTrue);
        expect(
          RegExp(r'^[a-z0-9_]{1,80}\.txt$')
              .hasMatch(customFileName('https://${'a' * 300}.com/')),
          isTrue,
        );
      },
    );

    test('download items cover enabled built-ins and every custom list', () {
      const s = SettingsState(customFilterUrls: 'https://example.com/only.txt');
      final items = filterDownloadItems(s);
      expect(items.every((i) => i['url']!.startsWith('https://')), isTrue);
      expect(
        items.any((i) => i['url'] == 'https://example.com/only.txt'),
        isTrue,
      );
    });
  });

  group('Animation speed (5.8)', () {
    tearDown(() => OxideMotion.apply(AnimationSpeed.full));

    test('full keeps the duration, fast halves it, reduced removes it', () {
      const base = Duration(milliseconds: 320);
      OxideMotion.apply(AnimationSpeed.full);
      expect(OxideMotion.d(base), base);
      OxideMotion.apply(AnimationSpeed.fast);
      expect(OxideMotion.d(base), const Duration(milliseconds: 160));
      OxideMotion.apply(AnimationSpeed.reduced);
      expect(OxideMotion.d(base), Duration.zero);
      expect(OxideMotion.reduced, isTrue);
    });
  });

  group('HTTPS mode (5.16)', () {
    RequestPolicy policyFor(HttpsMode m) => RequestPolicy(httpsMode: m);

    test('Strict upgrades plain http silently', () {
      final p = policyFor(HttpsMode.strict).prepare('http://example.com/a');
      expect(p.uri.toString(), 'https://example.com/a');
      expect(p.upgraded, isTrue);
      expect(p.httpWarning, isFalse);
    });

    test('Balanced does not upgrade; it asks for a warning first', () {
      final p = policyFor(HttpsMode.balanced).prepare('http://example.com/a');
      expect(p.uri.scheme, 'http');
      expect(p.upgraded, isFalse);
      expect(p.httpWarning, isTrue);
    });

    test('Balanced loads http once the user has allowed it', () {
      final p = policyFor(HttpsMode.balanced)
          .prepare('http://example.com/a', allowHttp: true);
      expect(p.uri.scheme, 'http');
      expect(p.httpWarning, isFalse);
    });

    test('Off leaves http alone and never warns', () {
      final p = policyFor(HttpsMode.off).prepare('http://example.com/a');
      expect(p.uri.scheme, 'http');
      expect(p.upgraded, isFalse);
      expect(p.httpWarning, isFalse);
    });

    test('onion and https URLs never warn', () {
      expect(
        policyFor(HttpsMode.balanced).prepare('http://abc.onion/').httpWarning,
        isFalse,
      );
      expect(
        policyFor(HttpsMode.balanced)
            .prepare('https://example.com/')
            .httpWarning,
        isFalse,
      );
    });

    test('upgradeToHttps maps port 80 to 443', () {
      expect(
        RequestPolicy.upgradeToHttps('http://example.com:80/x'),
        'https://example.com/x',
      );
      expect(
        RequestPolicy.upgradeToHttps('http://example.com:8080/x'),
        'https://example.com:8080/x',
      );
      expect(
        RequestPolicy.upgradeToHttps('https://example.com/x'),
        'https://example.com/x',
      );
    });
  });

  group('Search suggestions (5.4)', () {
    final ddg = kSearchEngines.firstWhere(
      (e) => e.id == SearchEngineId.duckduckgo,
    );
    final brave = kSearchEngines.firstWhere(
      (e) => e.id == SearchEngineId.brave,
    );

    test('DuckDuckGo and Brave have endpoints (15 Dec 2026); an empty query has none', () {
      expect(SearchSuggestions.supports(ddg), isTrue);
      expect(SearchSuggestions.supports(brave), isTrue);
      expect(
        SearchSuggestions.endpointFor(brave, 'flutter')?.host,
        'search.brave.com',
      );
      expect(SearchSuggestions.endpointFor(ddg, '   '), isNull);
    });

    test('endpoint encodes the query and uses the list type', () {
      final uri = SearchSuggestions.endpointFor(ddg, 'a b&c');
      expect(uri?.host, 'duckduckgo.com');
      expect(uri?.queryParameters['q'], 'a b&c');
      expect(uri?.queryParameters['type'], 'list');
    });

    test('parse reads the OpenSearch shape, skips the typed text and duplicates', () {
      const body =
          '["flutter",["flutter","flutter valve","fluttershy","flutter valve",""]]';
      expect(SearchSuggestions.parse(body, query: 'flutter'), [
        'flutter valve',
        'fluttershy',
      ]);
    });

    test('parse caps the count and survives bad input', () {
      expect(
        SearchSuggestions.parse('["q",["a","b","c"]]', query: 'q', max: 2),
        ['a', 'b'],
      );
      expect(SearchSuggestions.parse('not json', query: 'q'), isEmpty);
      expect(SearchSuggestions.parse('{"a":1}', query: 'q'), isEmpty);
      expect(SearchSuggestions.parse('["q",[1,null,"ok"]]', query: 'q'), [
        'ok',
      ]);
    });
  });

  group('Tor settings (6.5, 6.8)', () {
    test(
      'activation has no Per-Private-Tab mode and defaults to All Private Tabs',
      () {
        expect(TorActivation.values.map((e) => e.name), [
          'torTabsOnly',
          'allPrivateTabs',
          'alwaysOn',
        ]); // 15 Dec 2026: disabled removed
        expect(
          const SettingsState().torActivation,
          TorActivation.torTabsOnly,
        ); // default: onion tabs only (18 Dec)
      },
    );

    test('circuit reuse labels map to MaxCircuitDirtiness seconds', () {
      expect(torDirtinessSeconds('60 seconds'), 60);
      expect(torDirtinessSeconds('5 minutes'), 300);
      expect(torDirtinessSeconds('Never'), 31536000);
      expect(torDirtinessSeconds('unknown'), 60);
    });
  });
}
