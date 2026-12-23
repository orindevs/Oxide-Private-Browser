// Phase 60 (18 Dec 2026): critical browsing stability. Regression tests for the navigation and loading state.
// Covers Home -> A -> Home -> B, rapid URL changes, redirects, failed navigation, Stop, Back and Forward, and
// stale events. Behaviour tests run on BrowserNotifier. Source pins keep the native guards in place.
// Device behaviour is NOT covered here: it still needs a real device run.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/state/browser_provider.dart';

BrowserNotifier _notifier() {
  final n = BrowserNotifier();
  return n;
}

String _read(String path) => File(path).readAsStringSync();

const _kt = 'android/app/src/main/kotlin/org/oxide/browser';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Home -> A -> Home -> B', () {
    test('the second address replaces the first in full: no A host or path under B', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      n.navigateTab(id, 'https://a.example.org/alpha/page');
      n.updateTabFromWebView(id, url: 'https://a.example.org/alpha/page', isLoading: false, progress: 1.0);
      n.navigateTab(id, 'https://b.example.net/beta');
      final tab = n.state.tabs.first;
      expect(tab.url, contains('b.example.net'));
      expect(tab.displayHost, 'b.example.net');
      expect(tab.displayPath, isNot(contains('alpha')));
      expect(tab.url, isNot(contains('a.example.org')));
      expect(tab.isLoading, isTrue, reason: 'the new load is running');
    });
  });

  group('rapid URL changes', () {
    test('three addresses in a row end on the last one, still loading', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      n.navigateTab(id, 'https://one.example.com/');
      n.navigateTab(id, 'https://two.example.com/');
      n.navigateTab(id, 'https://three.example.com/');
      final tab = n.state.tabs.first;
      expect(tab.displayHost, 'three.example.com');
      expect(tab.url, contains('three.example.com'));
      expect(tab.isLoading, isTrue);
    });
  });

  group('redirects', () {
    test('a redirect replaces the URL and the load goes on until its stop', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      n.navigateTab(id, 'https://start.example.com/');
      n.updateTabFromWebView(id, url: 'https://final.example.org/landing');
      final tab = n.state.tabs.first;
      expect(tab.displayHost, 'final.example.org');
      expect(tab.isLoading, isTrue, reason: 'a redirect is not the end of the load');
      n.updateTabFromWebView(id, isLoading: false, progress: 1.0);
      expect(n.state.tabs.first.isLoading, isFalse);
    });

    test('an about:blank event never replaces the address (17 Dec rule)', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      n.navigateTab(id, 'https://keep.example.com/');
      n.updateTabFromWebView(id, url: 'about:blank');
      expect(n.state.tabs.first.url, contains('keep.example.com'));
      expect(n.state.tabs.first.displayHost, 'keep.example.com');
    });
  });

  group('failed navigation', () {
    test('an error ends the load, clears the slow flag, and keeps the address', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      n.navigateTab(id, 'https://broken.example.com/');
      n.setTabSlow(id, true);
      n.setTabLoadingProgress(id, 1.0);
      final tab = n.state.tabs.first;
      expect(tab.isLoading, isFalse);
      expect(tab.isSlow, isFalse);
      expect(tab.progress, 1.0);
      expect(tab.url, contains('broken.example.com'), reason: 'the error card keeps the failed address');
    });
  });

  group('Stop', () {
    test('a stop ends the load and the bar at once, whatever the progress was', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      n.navigateTab(id, 'https://stop.example.com/');
      n.updateTabFromWebView(id, progress: 0.4);
      n.updateTabFromWebView(id, isLoading: false, progress: 1.0);
      expect(n.state.tabs.first.isLoading, isFalse);
      expect(n.state.tabs.first.progress, 1.0);
    });
  });

  group('Back and Forward', () {
    test('availability changes do not start or end a load', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      n.navigateTab(id, 'https://history.example.com/');
      n.updateTabFromWebView(id, isLoading: false, progress: 1.0);
      n.updateTabFromWebView(id, canGoBack: true, canGoForward: false);
      expect(n.state.tabs.first.canGoBack, isTrue);
      expect(n.state.tabs.first.canGoForward, isFalse);
      expect(n.state.tabs.first.isLoading, isFalse);
      n.updateTabFromWebView(id, canGoBack: false, canGoForward: true);
      expect(n.state.tabs.first.canGoForward, isTrue);
      expect(n.state.tabs.first.isLoading, isFalse);
    });
  });

  group('slow pages are not frozen', () {
    test('a slow flag never completes a load, and a new navigation clears it', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      n.navigateTab(id, 'https://slow.example.com/');
      n.setTabSlow(id, true);
      expect(n.state.tabs.first.isLoading, isTrue);
      expect(n.state.tabs.first.isSlow, isTrue);
      n.navigateTab(id, 'https://next.example.com/');
      expect(n.state.tabs.first.isSlow, isFalse);
      expect(n.state.tabs.first.isLoading, isTrue);
    });
  });

  group('source pins for the stale-event and no-blind-reload guards', () {
    final provider = _read('lib/state/browser_provider.dart');
    final screen = _read('lib/screens/browser_screen.dart');
    final tabManager = _read('$_kt/TabManager.kt');
    final engine = _read('$_kt/GeckoEngine.kt');

    test('no Dart timer completes a load', () {
      expect(provider.contains('loadStallTimeout'), isFalse);
      expect(provider.contains('_syncLoadStall'), isFalse);
      expect(provider.contains('no progress for'), isFalse);
      expect(provider.contains('Dart never sets'), isTrue);
    });

    test('the native watchdog reports a slow page and never restarts it', () {
      expect(tabManager.contains('restart(tab, "watchdog")'), isFalse);
      expect(tabManager.contains('emit(mapOf("type" to "slow", "tabId" to tab.id, "nav" to seq))'), isTrue);
      // 19 Dec 2026 (round 2): stop and error cancel the stall timer; progress re-arms it.
      expect(tabManager.contains('"stop", "error" -> {'), isTrue);
      expect(tabManager.contains('if (tab.loading) armWatchdog(tab)'), isTrue);  // 20 Dec 2026: progress block also traces
    });

    test('the screen router handles the slow event', () {
      expect(screen.contains("case 'slow':"), isTrue);
      expect(screen.contains('setTabSlow(tab.id, true)'), isTrue);
    });

    test('a disposed page sends no events to a newer page', () {
      expect(engine.contains('disposed = true'), isTrue);
      expect(engine.contains('if (!disposed) sink(event)'), isTrue);
      expect(engine.contains('fun dispose() {\n        disposed = true'), isTrue);
    });

    test('TabManager still drops events from a replaced page', () {
      expect(tabManager.contains('if (tabs[id]?.page === self) onPageEvent(id, event)'), isTrue);
    });
  });
}
