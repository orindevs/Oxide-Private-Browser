import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/search_suggestions.dart';
import 'package:oxide_browser/services/youtube_ad_script.dart';

void main() {
  group('YouTube ad script (13, 14.9)', () {
    test('is empty when Shields are disabled', () {
      expect(youtubeAdScriptFor(level: ShieldLevel.disabled, shieldOffHosts: const {}), isEmpty);
    });

    test('is limited to YouTube hosts and skips sites with Shields off', () {
      final js = youtubeAdScriptFor(level: ShieldLevel.standard, shieldOffHosts: {'YouTube.com'});
      expect(js, contains(r'/(^|\.)youtube(-nocookie)?\.com$/'));
      expect(js, contains('["youtube.com"]'), reason: 'hosts are lower-cased before they are embedded');
      expect(js, contains('__oxideYtAds'), reason: 'runs once per page');
    });

    test('prunes ad keys deeply from player data (14.11, hardened Dec 2026)', () {
      final js = youtubeAdScriptFor(level: ShieldLevel.aggressive, shieldOffHosts: const {});
      expect(js, contains("var AD_KEYS = ['adPlacements', 'playerAds', 'adSlots', 'adBreakHeartbeatParams']"));
      expect(js, contains('JSON.parse = function'));
      expect(js, contains('Response.prototype.json = function'));
      // Deep walk, not the old looks-like-a-player gate: current player
      // data nests ad keys under arrays and prefetch endpoints.
      expect(js, contains('textMayCarryAds'));
      expect(js, isNot(contains('looksLikePlayer')));
      // First-load globals and the XHR path are pruned too.
      expect(js, contains("'ytInitialPlayerResponse', 'ytInitialData'"));
      expect(js, contains('xhrProto.send = function'));
    });

    test('skips the ad and hides ad containers without any network call', () {
      final js = youtubeAdScriptFor(level: ShieldLevel.aggressive, shieldOffHosts: const {});
      expect(js, contains('ad-showing'));
      expect(js, contains('ytp-ad-skip-button'));
      expect(js, contains('display:none!important'));
      // Hooks only: the script itself makes no network call.
      expect(js, isNot(contains('fetch(')));
      expect(js, isNot(contains('new XMLHttpRequest')));
    });

    test('writes the script for a syntax check when OXIDE_YT_JS_OUT is set', () {
      final out = Platform.environment['OXIDE_YT_JS_OUT'];
      if (out == null || out.isEmpty) return;
      File(out).writeAsStringSync(
        youtubeAdScriptFor(level: ShieldLevel.aggressive, shieldOffHosts: {'example.com'}),
      );
    });
  });

  group('Search suggestions through Tor (14.10)', () {
    const engine = SearchEngine(
      id: SearchEngineId.duckduckgo,
      name: 'DuckDuckGo',
      subtitle: 'Default',
      templateUrl: 'https://duckduckgo.com/?q=%s',
    );

    test('with Tor on and no native proxy, there are no suggestions (fail closed)', () async {
      // The platform channel is not present in tests, so the native call reports not ok.
      final list = await SearchSuggestions.fetchFor(engine, 'oxide', viaTor: true);
      expect(list, isEmpty);
    });

    test('parses the OpenSearch shape and drops the typed text', () {
      const body = '["oxide", ["oxide browser", "oxide", "oxide tor"]]';
      final list = SearchSuggestions.parse(body, query: 'oxide');
      expect(list, ['oxide browser', 'oxide tor']);
    });

    test('bad bodies give an empty list', () {
      expect(SearchSuggestions.parse('not json', query: 'a'), isEmpty);
      expect(SearchSuggestions.parse('["a", 5]', query: 'a'), isEmpty);
    });

    test('the DuckDuckGo endpoint is unchanged; a blank query has none', () {
      expect(SearchSuggestions.endpointFor(engine, 'tor')?.host, 'duckduckgo.com');
      expect(SearchSuggestions.endpointFor(engine, '  ')?.host, isNull);
    });
  });
}
