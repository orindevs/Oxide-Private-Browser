// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/home_screen.dart';
import 'package:oxide_browser/services/backup_service.dart';
import 'package:oxide_browser/services/omnibox_resolver.dart';
import 'package:oxide_browser/services/search_suggestions.dart';
import 'package:oxide_browser/services/sync_engine.dart';

/// Brave Search removed everywhere (25 Dec 2026, no AI search).
/// Anyone who had it selected — saved settings, a sync peer, or an
/// old backup — migrates to DuckDuckGo, never to a dead engine.
void main() {
  test('no Brave Search engine, quick row, dial, bang or endpoint', () {
    for (final e in [...kSearchEngines, kDdgOnionEngine, kWikipediaEngine]) {
      expect(e.name, isNot(contains('Brave')), reason: e.name);
      expect(e.templateUrl, isNot(contains('brave.com')), reason: e.name);
    }
    expect(kQuickSearchOrder.first, SearchEngineId.duckduckgo);
    expect(kPrivateSpeedDial.any((d) => d.url.contains('brave.com')), isFalse);
    expect(
      SearchSuggestions.fixedEndpoints.keys,
      isNot(contains('search.brave.com')),
    );
    final bang = OmniboxResolver.resolve('!brave cats');
    expect(bang.url, isNot(contains('brave.com')));
  });

  test('saved Brave settings migrate to DuckDuckGo', () {
    final s = settingsStateFromJson({
      'defaultEngine': 'brave',
      'privateEngine': 'brave',
      'torEngine': 'brave',
    }, const SettingsState());
    expect(s.defaultEngine, SearchEngineId.duckduckgo);
    expect(s.privateEngine, SearchEngineId.duckduckgo);
    expect(s.torEngine, SearchEngineId.duckduckgo);
    expect(s.defaultSearchEngine.name, 'DuckDuckGo');
  });

  test('sync peer and old backup Brave migrate to DuckDuckGo', () {
    const incoming = {
      'defaultEngine': 'brave',
      'privateEngine': 'brave',
      'torEngine': 'brave',
    };
    expect(SyncEngine.sanitiseSettings(incoming), {
      'defaultEngine': 'duckduckgo',
      'privateEngine': 'duckduckgo',
      'torEngine': 'duckduckgo',
    });
    expect(BackupService.sanitiseSettings(incoming), {
      'defaultEngine': 'duckduckgo',
      'privateEngine': 'duckduckgo',
      'torEngine': 'duckduckgo',
    });
  });
}
