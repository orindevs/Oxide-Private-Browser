import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/state/browser_provider.dart';

/// Tab-grid drag and drop (12 Dec 2026): reordering standard tabs in the in-memory list.
/// The default oxide://newtab tab is left out of the order checks.

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

Future<BrowserNotifier> _notifier() async {
  SharedPreferences.setMockInitialValues(const {});
  final n = BrowserNotifier();
  await _settle();
  return n;
}

List<String> _standardOrder(BrowserNotifier n) =>
    n.state.tabs.where((t) => t.kind == TabKind.standard && !t.url.startsWith('oxide://')).map((t) => t.url).toList();

void main() {
  group('reorderTab', () {
    test('dragging back lands before the target; forward lands after it', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final a = n.createTab(url: 'https://a.example/');
      final b = n.createTab(url: 'https://b.example/');
      final c = n.createTab(url: 'https://c.example/');
      expect(_standardOrder(n), ['https://a.example/', 'https://b.example/', 'https://c.example/']);

      // Forward: drag a onto c, so a lands after c.
      expect(n.reorderTab(a, c), isTrue);
      expect(_standardOrder(n), ['https://b.example/', 'https://c.example/', 'https://a.example/']);

      // Back: drag a onto b, so a lands before b.
      expect(n.reorderTab(a, b), isTrue);
      expect(_standardOrder(n), ['https://a.example/', 'https://b.example/', 'https://c.example/']);
    });

    test('a tab dropped on itself or on an unknown tab changes nothing', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final a = n.createTab(url: 'https://a.example/');
      n.createTab(url: 'https://b.example/');
      expect(n.reorderTab(a, a), isFalse);
      expect(n.reorderTab(a, 'no-such-tab'), isFalse);
      expect(_standardOrder(n), ['https://a.example/', 'https://b.example/']);
    });

    test('private tabs cannot be reordered with standard tabs', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final std = n.createTab(url: 'https://a.example/');
      final priv = n.createTab(kind: TabKind.privateTab, url: 'https://secret.example/');
      expect(n.reorderTab(std, priv), isFalse);
      expect(n.reorderTab(priv, std), isFalse);
    });
  });
}
