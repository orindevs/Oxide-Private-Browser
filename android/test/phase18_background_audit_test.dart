import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';

// 18.2: at start-up only the logos that the browser screen shows are fetched.
// 25 Dec 2026: Brave Search removed; one-tap row is DDG, Google, SearXNG and Wikipedia.
void main() {
  test('the one-tap search row is exactly the four engines in order', () {
    expect(kQuickSearchOrder, [
      SearchEngineId.duckduckgo,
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
      expect(
        e.templateUrl.contains('%s'),
        isTrue,
        reason: '${e.name} has no %s',
      );
      expect(
        e.templateUrl.startsWith('https://'),
        isTrue,
        reason: '${e.name} is not https',
      );
    }
  });

  test('the quick row keeps the startup logo list small', () {
    final inStandardList = kSearchEngines.map((e) => e.id).toSet();
    final pills = kQuickSearchOrder.where(inStandardList.contains).toList();
    expect(pills.length, 3);
  });
}
