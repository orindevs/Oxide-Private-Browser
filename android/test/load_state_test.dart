import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/services/gecko_engine.dart';
import 'package:oxide_browser/state/browser_provider.dart';

/// Loading state of the URL bar (16 Dec 2026): the bar must end when a page is done, and must not
/// stay stuck when GeckoView sends no stop. Runs from the project root.

GeckoPageEvent _ev(String type, {String? url, bool? ok, int? value}) =>
    GeckoPageEvent(
      tabId: 't',
      type: type,
      url: url,
      ok: ok,
      value: value?.toDouble(),
    );

BrowserNotifier _notifier() {
  final n = BrowserNotifier();
  addTearDown(n.dispose);
  return n;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('GeckoLoadTracker', () {
    test('start, progress, then stop ends loading', () {
      final t = GeckoLoadTracker();
      final start = t.apply(_ev('start', url: 'https://example.com/'));
      expect(start.isLoading, isTrue);
      expect(start.progress, 0.05); // 20 Dec 2026: a start reports 0.05, not 0
      final mid = t.apply(_ev('progress', value: 40));
      expect(mid.isLoading, isTrue);
      expect(mid.progress, closeTo(0.4, 1e-9));
      final stop = t.apply(_ev('stop', ok: true));
      expect(stop.isLoading, isFalse);
      expect(stop.progress, 1.0);
    });

    test('a failed load (stop with ok false) also ends loading', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', url: 'https://example.com/'));
      final stop = t.apply(_ev('stop', ok: false));
      expect(stop.isLoading, isFalse);
      expect(stop.progress, 1.0);
    });

    test('progress that arrives after the stop cannot bring the bar back', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', url: 'https://khaleejtimes.com/'));
      t.apply(_ev('stop', ok: true));
      final late = t.apply(_ev('progress', value: 20));
      expect(late.isLoading, isNull);
      expect(late.progress, isNull);
    });

    test('progress never goes back down during one load', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', url: 'https://example.com/'));
      expect(t.apply(_ev('progress', value: 60)).progress, closeTo(0.6, 1e-9));
      expect(t.apply(_ev('progress', value: 30)).progress, closeTo(0.6, 1e-9));
    });

    test('progress 100 ends the load (20 Dec 2026; was: only the page stop ends it, 19 Dec 2026)', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', url: 'https://example.com/'));
      final done = t.apply(_ev('progress', value: 100));
      expect(done.isLoading, isFalse);
      expect(done.progress, 1.0);
      expect(t.apply(_ev('stop')).isLoading, isFalse);
    });

    test('a stop with no start still ends loading (never stuck)', () {
      final t = GeckoLoadTracker();
      final stop = t.apply(_ev('stop', ok: true));
      expect(stop.isLoading, isFalse);
      expect(stop.progress, 1.0);
    });
  });

  group('BrowserNotifier slow loads (18 Dec 2026)', () {
    // The 3 s stall timer that completed the bar was removed. A slow load keeps loading and is only flagged.
    test(
      'a slow tab with no progress stays loading: no timer completes it',
      () async {
        final n = _notifier();
        final id = n.state.tabs.first.id;
        n.updateTabFromWebView(id, isLoading: true, progress: 0.0);
        n.setTabSlow(id, true);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(n.state.tabs.first.isLoading, isTrue);
        expect(n.state.tabs.first.progress, 0.0);
        expect(n.state.tabs.first.isSlow, isTrue);
      },
    );

    test(
      'progress from GeckoView clears the slow flag and the load keeps running',
      () {
        final n = _notifier();
        final id = n.state.tabs.first.id;
        n.updateTabFromWebView(id, isLoading: true, progress: 0.0);
        n.setTabSlow(id, true);
        n.updateTabFromWebView(id, progress: 0.5);
        expect(n.state.tabs.first.isSlow, isFalse);
        expect(n.state.tabs.first.isLoading, isTrue);
      },
    );

    test('a stop clears the slow flag and the bar is done at once', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      n.updateTabFromWebView(id, isLoading: true, progress: 0.0);
      n.setTabSlow(id, true);
      n.updateTabFromWebView(id, isLoading: false, progress: 1.0);
      expect(n.state.tabs.first.isLoading, isFalse);
      expect(n.state.tabs.first.isSlow, isFalse);
      expect(n.state.tabs.first.progress, 1.0);
    });
  });

  group('the native side and the error path', () {
    test('about:blank and empty-host loads are not reported; stop is always reported', () {
      final ge = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      ).readAsStringSync();
      expect(ge, contains('private fun isBlankLoad(url: String): Boolean'));
      expect(ge, contains('if (isBlankLoad(url))'));
      expect(
        ge,
        contains(
          'override fun onProgressChange(session: GeckoSession, progress: Int)',
        ),
      );
      // The stop is reported for success and failure alike.
      final stopBody = ge.substring(
        ge.indexOf('override fun onPageStop'),
        ge.indexOf('session.contentDelegate'),
      );
      expect(
        stopBody,
        contains('onEvent(mapOf("type" to "stop", "ok" to success))'),
      );
      // OX-122: a successful stop clears the Tor-error reload marker; the
      // stop event itself (above) is still reported unconditionally.
      expect(stopBody, contains('if (success) {\n                    torErroredUrl = null'));
      expect(stopBody, isNot(contains('if (success) onEvent')));
    });

    test('a failed page ends the loading state on the Flutter side', () {
      final screen = File('lib/screens/browser_screen.dart').readAsStringSync();
      // 21 Dec 2026: scoped to the routing switch. The Home-transition helper has its own case 'error'.
      final routeAt = screen.indexOf('void _routeGeckoEvent(');
      final errorAt = screen.indexOf("case 'error':", routeAt);
      final errorCase = screen.substring(errorAt, errorAt + 400);
      expect(errorCase, contains('setTabLoadingProgress(tab.id, 1.0)'));
    });
  });
}
