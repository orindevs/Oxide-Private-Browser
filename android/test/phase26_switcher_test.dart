import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/state/browser_provider.dart';

/// Tab Switcher (14 Dec 2026): Undo restores a closed tab under its own id and index,
/// edge drops place standard tabs, and the Tor mode is kept by the switcher.

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

Future<BrowserNotifier> _notifier() async {
  SharedPreferences.setMockInitialValues(const {});
  final n = BrowserNotifier();
  await _settle();
  return n;
}

List<String> _urls(BrowserNotifier n) =>
    n.state.tabs.where((t) => t.kind == TabKind.standard && !t.url.startsWith('oxide://')).map((t) => t.url).toList();

void main() {
  group('restoreTab (Undo)', () {
    test('puts a closed tab back under the same id at its old index', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final a = n.createTab(url: 'https://a.example/');
      final b = n.createTab(url: 'https://b.example/');
      final c = n.createTab(url: 'https://c.example/');
      final snapshot = n.state.tabs.firstWhere((t) => t.id == b);
      final index = n.state.tabs.indexWhere((t) => t.id == b);

      n.closeTab(b, remember: false);
      expect(_urls(n), ['https://a.example/', 'https://c.example/']);

      n.restoreTab(snapshot, index);
      expect(_urls(n), ['https://a.example/', 'https://b.example/', 'https://c.example/']);
      expect(n.state.tabs.where((t) => t.id == b), hasLength(1));
      expect(n.state.tabs.any((t) => t.id == a) && n.state.tabs.any((t) => t.id == c), isTrue);
    });

    test('does nothing when the tab is already open', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      n.createTab(url: 'https://a.example/');
      final b = n.createTab(url: 'https://b.example/');
      final snapshot = n.state.tabs.firstWhere((t) => t.id == b);
      final before = n.state.tabs.length;
      n.restoreTab(snapshot, 0);
      expect(n.state.tabs.length, before);
    });

    test('clamps an index past the end', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      n.createTab(url: 'https://a.example/');
      final b = n.createTab(url: 'https://b.example/');
      final snapshot = n.state.tabs.firstWhere((t) => t.id == b);
      n.closeTab(b, remember: false);
      n.restoreTab(snapshot, 999);
      expect(n.state.tabs.last.id, b);
    });
  });

  group('placeTab (edge drop)', () {
    test('places a standard tab before or after another standard tab', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final a = n.createTab(url: 'https://a.example/');
      final b = n.createTab(url: 'https://b.example/');
      final c = n.createTab(url: 'https://c.example/');

      expect(n.placeTab(a, c, after: true), isTrue);
      expect(_urls(n), ['https://b.example/', 'https://c.example/', 'https://a.example/']);

      expect(n.placeTab(a, b, after: false), isTrue);
      expect(_urls(n), ['https://a.example/', 'https://b.example/', 'https://c.example/']);
    });

    test('refuses private tabs and unknown ids', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final std = n.createTab(url: 'https://a.example/');
      final priv = n.createTab(kind: TabKind.privateTab, url: 'https://secret.example/');
      expect(n.placeTab(std, priv, after: true), isFalse);
      expect(n.placeTab(priv, std, after: false), isFalse);
      expect(n.placeTab(std, 'missing', after: true), isFalse);
      expect(n.placeTab(std, std, after: true), isFalse);
    });
  });

  group('Tor mode in the switcher', () {
    test('setTabSwitcherMode keeps Tor instead of mapping it to Private', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      n.setTabSwitcherMode(TabKind.onion);
      expect(n.state.tabSwitcherMode, TabKind.onion);
    });

    test('creating a Tor tab switches the switcher to Tor', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      n.setTabSwitcherMode(TabKind.standard);
      n.createTab(kind: TabKind.onion);
      expect(n.state.tabSwitcherMode, TabKind.onion);
    });

    test('selecting a Tor tab switches the switcher to Tor', () async {
      final n = await _notifier();
      addTearDown(n.dispose);
      final tor = n.createTab(kind: TabKind.onion);
      n.setTabSwitcherMode(TabKind.standard);
      n.selectTab(tor);
      expect(n.state.tabSwitcherMode, TabKind.onion);
    });
  });
}
