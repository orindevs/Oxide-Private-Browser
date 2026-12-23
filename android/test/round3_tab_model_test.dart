// Round 3 item 18 [Dart unit, provider only, no GeckoView]. Not a device test.
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/state/browser_provider.dart';

void main() {
  test('[Dart unit] closing a tab selects its right-hand neighbour in the same group', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(browserProvider.notifier);
    final a = n.createTab(url: 'https://a.example/');
    final b = n.createTab(url: 'https://b.example/');
    final d = n.createTab(url: 'https://d.example/');
    n.selectTab(b);
    n.closeTab(b);
    expect(c.read(browserProvider).activeStandardTabId, d, reason: 'right neighbour, not the last tab');
    expect(c.read(browserProvider).tabs.map((t) => t.id), containsAll([a, d]));
  });

  test('[Dart unit] closing the last tab on the last tab goes to the left neighbour', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(browserProvider.notifier);
    final a = n.createTab(url: 'https://a.example/');
    final b = n.createTab(url: 'https://b.example/');
    n.closeTab(b);
    expect(c.read(browserProvider).activeStandardTabId, a);
  });

  test('[Dart unit] closing the last tab of the shown group moves the switcher to a group with tabs', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(browserProvider.notifier);
    final s = n.createTab(url: 'https://s.example/');
    final p = n.createTab(kind: TabKind.privateTab, url: 'https://p.example/');
    n.setTabSwitcherMode(TabKind.privateTab);
    n.closeTab(p);
    expect(c.read(browserProvider).tabSwitcherMode, TabKind.standard);
    expect(c.read(browserProvider).tabs.any((t) => t.id == s), isTrue);
  });

  test('[Dart unit] duplicates are per kind and per container; new-tab pages are never closed', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(browserProvider.notifier);
    n.createTab(url: 'https://same.example/');
    n.createTab(url: 'https://same.example/');
    n.createTab(url: 'oxide://newtab');
    n.createTab(url: 'oxide://newtab');
    final newTabsBefore = c.read(browserProvider).tabs.where((t) => t.url == 'oxide://newtab').length;
    n.closeDuplicateTabs();
    final urls = c.read(browserProvider).tabs.map((t) => t.url).toList();
    expect(urls.where((u) => u == 'https://same.example/').length, 1);
    expect(urls.where((u) => u == 'oxide://newtab').length, newTabsBefore, reason: 'new-tab pages are kept');
  });

  test('[Dart unit] navigating keeps the tab icon and its shield count', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(browserProvider.notifier);
    final id = n.createTab(url: 'https://one.example/');
    n.setTabFavicon(id, pageHost: 'one.example', png: Uint8List.fromList([1, 2, 3]));
    n.recordTabBlocked(id);
    n.navigateTab(id, 'https://two.example/');
    final tab = c.read(browserProvider).tabs.firstWhere((t) => t.id == id);
    expect(tab.faviconHost, 'one.example');
    expect(tab.favicon, isNotNull);
    expect(tab.blockedCount, 1);
  });

  test('[Dart unit] a new address starts unbookmarked, and navigation reports no container routing here', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(browserProvider.notifier);
    final id = n.createTab(url: 'https://one.example/');
    final routed = n.navigateTab(id, 'https://two.example/');
    expect(routed, isFalse);
    final tab = c.read(browserProvider).tabs.firstWhere((t) => t.id == id);
    expect(tab.isBookmarked, isFalse);
  });
}
