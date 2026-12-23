import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';

// 18.2: at start-up only the logos that the browser screen shows are fetched.
// 15 Dec 2026: the one-tap row under the address bar is DDG, Brave, Google, SearXNG and Wikipedia.
void main() {
  test('the one-tap search row is exactly the five engines in order', () {
    expect(kQuickSearchOrder, [
      SearchEngineId.duckduckgo,
      SearchEngineId.brave,
      SearchEngineId.google,
      SearchEngineId.searxng,
      SearchEngineId.wikipedia,
    ]);
    expect(kQuickSearchEngineIds, kQuickSearchOrder.toSet());
  });

  test('every one-tap id resolves to a real https engine', () {
    const settings = SettingsState();
    for (final id in kQuickSearchOrder) {
      final e = settings.engineFor(id);
      expect(e.templateUrl.contains('%s'), isTrue, reason: '${e.name} has no %s');
      expect(e.templateUrl.startsWith('https://'), isTrue, reason: '${e.name} is not https');
    }
  });

  test('the quick row keeps the startup logo list small', () {
    final inStandardList = kSearchEngines.map((e) => e.id).toSet();
    final pills = kQuickSearchOrder.where(inStandardList.contains).toList();
    expect(pills.length, 4);
  });
}
