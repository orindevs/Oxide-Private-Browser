// Phase 61 (19 Dec 2026): session retention, Home -> new URL, navigation identity and loading state.
// Behaviour: GeckoLoadTracker (stale events, monotonic progress), BrowserNotifier (Home -> A -> Home -> B).
// Source pins: the native TabManager policy, the bridge and MainActivity wiring. The native behaviour itself
// (GeckoView sessions, memory signals, crash recovery) is NOT run here; see AUDIT.md for the device tests.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/services/gecko_engine.dart';
import 'package:oxide_browser/state/browser_provider.dart';

GeckoPageEvent _ev(
  String type, {
  int nav = 0,
  String? url,
  double? value,
  String? category,
}) => GeckoPageEvent(
  tabId: 't',
  type: type,
  nav: nav,
  url: url,
  value: value,
  category: category,
);

BrowserNotifier _notifier() => BrowserNotifier();

String _read(String path) => File(path).readAsStringSync();

const _kt = 'android/app/src/main/kotlin/org/oxide/browser';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('GeckoLoadTracker: navigation identity', () {
    test('an event of an older navigation is stale and changes nothing', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', nav: 1, url: 'https://a.example/'));
      t.apply(_ev('start', nav: 2, url: 'https://b.example/'));
      // The late stop of navigation 1 arrives after navigation 2 started.
      expect(t.isStale(_ev('stop', nav: 1)), isTrue);
      final late = t.apply(_ev('stop', nav: 1));
      expect(
        late.isLoading,
        isNull,
        reason: 'a stale stop must not end the newer load',
      );
      // Navigation 2 is still loading: a progress event of it is accepted.
      final mid = t.apply(_ev('progress', nav: 2, value: 40));
      expect(mid.isLoading, isTrue);
      expect(mid.progress, closeTo(0.4, 1e-9));
    });

    test('a stale progress event cannot raise the bar of the newer load', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', nav: 1));
      t.apply(_ev('progress', nav: 1, value: 20));
      t.apply(_ev('start', nav: 2));
      final stale = t.apply(_ev('progress', nav: 1, value: 90));
      expect(stale.progress, isNull);
      final fresh = t.apply(_ev('progress', nav: 2, value: 10));
      expect(
        fresh.progress,
        closeTo(0.1, 1e-9),
        reason: 'the new load starts from zero',
      );
    });

    test('a new start resets progress to 0.05 (20 Dec 2026)', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', nav: 1));
      t.apply(_ev('progress', nav: 1, value: 80));
      final next = t.apply(_ev('start', nav: 2, url: 'https://next.example/'));
      expect(next.progress, 0.05);
      expect(next.isLoading, isTrue);
    });
  });

  group('GeckoLoadTracker: truthful progress', () {
    test('progress only rises within one navigation', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', nav: 1));
      expect(
        t.apply(_ev('progress', nav: 1, value: 60)).progress,
        closeTo(0.6, 1e-9),
      );
      expect(
        t.apply(_ev('progress', nav: 1, value: 30)).progress,
        closeTo(0.6, 1e-9),
        reason: 'progress never goes down',
      );
    });

    test('progress 100 ends the load (20 Dec 2026; the page stop still ends a load that never reports 100)', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', nav: 1));
      final done = t.apply(_ev('progress', nav: 1, value: 100));
      expect(done.progress, 1.0);
      expect(
        done.isLoading,
        isFalse,
        reason: 'progress 100 is the end of the load (20 Dec 2026)',
      );
      final stop = t.apply(_ev('stop', nav: 1));
      expect(stop.isLoading, isFalse);
    });

    test('an error ends the load', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', nav: 1));
      final err = t.apply(_ev('error', nav: 1, category: 'network'));
      expect(err.isLoading, isFalse);
    });

    test('a slow report does not end or complete the load', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', nav: 1));
      final slow = t.apply(_ev('slow', nav: 1));
      expect(slow.isLoading, isNull);
      expect(slow.progress, isNull);
    });

    test('progress with no start is ignored', () {
      final t = GeckoLoadTracker();
      expect(t.apply(_ev('progress', nav: 0, value: 50)).isLoading, isNull);
    });

    test('a title or URL event of the current navigation is passed on', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start', nav: 3));
      final title = t.apply(
        GeckoPageEvent(tabId: 't', type: 'title', nav: 3, title: 'Hello'),
      );
      expect(title.title, 'Hello');
    });
  });

  group('Home -> A -> Home -> B (19 Dec 2026)', () {
    test(
      'the address follows B in full and the old page does not stay in the tab',
      () {
        final n = _notifier();
        final id = n.state.tabs.first.id;
        n.navigateTab(id, 'https://a.example.org/alpha/page');
        n.updateTabFromWebView(
          id,
          url: 'https://a.example.org/alpha/page',
          isLoading: false,
          progress: 1.0,
        );
        n.goHomeActive();
        expect(
          n.state.tabs.first.url,
          isNot(contains('a.example.org')),
          reason: 'Home clears the old address',
        );
        n.navigateTab(id, 'https://b.example.net/beta');
        final tab = n.state.tabs.first;
        expect(tab.displayHost, 'b.example.net');
        expect(tab.url, contains('b.example.net'));
        expect(tab.url, isNot(contains('a.example.org')));
        expect(tab.displayPath, isNot(contains('alpha')));
        expect(tab.isLoading, isTrue);
      },
    );

    test('the cycle repeats: Home -> URL -> Home -> URL gives the newest site each time', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      const sites = [
        'https://one.example.com/',
        'https://two.example.org/',
        'https://three.example.net/',
      ];
      for (final site in sites) {
        n.navigateTab(id, site);
        n.updateTabFromWebView(id, isLoading: false, progress: 1.0);
        n.goHomeActive();
        n.navigateTab(id, '$site?again');
        final tab = n.state.tabs.first;
        expect(
          tab.url,
          contains(site.replaceAll('https://', '').replaceAll('/', '')),
        );
        expect(tab.url, endsWith('?again'));
      }
    });

    test('a failed load after Home is an error, not the old page', () {
      final n = _notifier();
      final id = n.state.tabs.first.id;
      n.navigateTab(id, 'https://old.example.com/');
      n.goHomeActive();
      n.navigateTab(id, 'https://broken.example.com/');
      n.setTabLoadingProgress(id, 1.0);
      final tab = n.state.tabs.first;
      expect(tab.isLoading, isFalse);
      expect(tab.url, contains('broken.example.com'));
    });
  });

  group('source pins: native retention and navigation identity', () {
    final tabManager = _read('$_kt/TabManager.kt');
    final bridge = _read('$_kt/GeckoPageBridge.kt');
    final activity = _read('$_kt/MainActivity.kt');
    final page = _read('lib/widgets/gecko_page.dart');
    final provider = _read('lib/state/browser_provider.dart');
    final engine = _read('lib/services/gecko_engine.dart');

    test(
      'no fixed live cap; release is progressive and keeps the shown tab',
      () {
        expect(tabManager, isNot(contains('LIVE_CAP')));
        expect(tabManager, contains('fun onMemoryPressure(level: Int)'));
        expect(tabManager, contains('sortedByDescending { it.lastUsed }'));
        // Split view: both visible panes are protected, not just the active
        // tab. isShown covers shownId and secondaryId.
        expect(
          tabManager,
          contains('it.page != null && !isShown(it.id) &&'),
        );
        expect(
          tabManager,
          contains(
            'fun isShown(id: String): Boolean = id == shownId || id == secondaryId',
          ),
        );
        expect(tabManager, contains('fun enforceMemory()'));
        expect(
          tabManager,
          contains('LOW_AVAILABLE_BYTES = 256L * 1024 * 1024'),
        );
      },
    );

    test(
      'a released tab is recreated and marked as restored, not kept as live',
      () {
        expect(tabManager, contains('"type" to "restored"'));
        expect(tabManager, contains('if (!wasLive) {'));
        expect(
          tabManager,
          contains('if (saved != null && page.restore(saved)) {'),
        );
        expect(tabManager, contains('} else if (tab.url.isNotEmpty()) {'));
      },
    );

    test(
      'crash recovery has a budget and reports an error instead of looping',
      () {
        expect(
          tabManager,
          contains('const val RECOVERY_LIMIT = 2'),
        ); // 19 Dec 2026 (round 2): was RESTART_LIMIT 3
        expect(
          tabManager,
          contains('private fun allowRecovery(tab: Tab): Boolean'),
        );
        expect(tabManager, contains('"category" to "crash"'));
        expect(tabManager, contains('if (!allowRecovery(tab)) {'));
      },
    );

    test('the native address follows Dart: load records it before loading', () {
      expect(
        tabManager,
        contains('fun load(id: String, url: String): Boolean'),
      );
      expect(
        tabManager,
        contains('tab.url = url\n        navTrace(tab, "2_kt_loadUri")'),
      ); // 20 Dec 2026
      expect(bridge, contains('TabManager.load(tabId, url)'));
      expect(bridge, isNot(contains('page.load(url)')));
    });

    test('Home resets the page history and clears its address; the session stays attached (20 Dec 2026, 21 Dec 2026)', () {
      expect(tabManager, contains('fun goHome(id: String)'));
      expect(tabManager, contains('tab.page?.resetForHome()'));
      expect(bridge, contains('"goHome" ->'));
      expect(engine, contains("'goHome'"));
      expect(
        _read('lib/state/go_home.dart'),
        contains('GeckoPageChannel.goHome(id)'),
      );
      // Home itself no longer routes through goHome (it IS Home).
      expect(_read('lib/screens/home_screen.dart'),
          isNot(contains('goHomeActiveTab(ref);')));
      for (final screen in [
        'lib/screens/browser_screen.dart',
        'lib/screens/browser_shell.dart',
        'lib/screens/tab_grid_screen.dart',
      ]) {
        expect(
          _read(screen),
          contains('goHomeActiveTab(ref);'),
          reason: screen,
        );
        expect(
          _read(screen),
          isNot(contains('browserProvider.notifier).goHomeActive()')),
          reason: screen,
        );
      }
      expect(provider, isNot(contains('GeckoPageChannel')));
    });

    test(
      'every event carries the navigation counter, and the watchdog checks it',
      () {
        expect(tabManager, contains('tab.navSeq++'));
        expect(
          tabManager,
          contains(
            'mapOf("tabId" to id, "nav" to tab.navSeq, "tabKind" to kindLabel(tab))',
          ),
        );
        expect(tabManager, contains('emit(event + extra)'));
        expect(tabManager, contains('tab.navSeq != seq'));
      },
    );

    test('the Dart widget uses one loading tracker and drops stale events', () {
      expect(page, contains('final tracker = GeckoLoadTracker();'));
      expect(page, contains('if (tracker.isStale(event)) return;'));
      expect(page, isNot(contains('GeckoPageUpdate.fromEvent(event)')));
    });

    test(
      'a slow load shows Stop and Retry, and the bar shows real progress',
      () {
        final screen = _read('lib/screens/browser_screen.dart');
        expect(
          screen.replaceAll(RegExp(r'\s+'), ' '),
          contains(
            'if (err == null) { return tab.isSlow ? _withSlowBanner(web, tab, manager) : web; }',
          ),
        );
        expect(screen, contains("ValueKey('slow-stop')"));
        expect(screen, contains("ValueKey('slow-retry')"));
        expect(screen, contains('onPressed: () => manager.stop(tab.id)'));
        expect(screen, contains('onPressed: () => manager.reload(tab.id)'));
        // The bar was extracted to SmoothProgressBar: the screen passes the
        // real progress/loading state, and the widget keeps the old rule —
        // indeterminate below 0.08, determinate value clamped to [0.08, 1.0].
        expect(screen, contains('SmoothProgressBar('));
        expect(screen, contains('isLoading: tab.isLoading,'));
        expect(screen, contains('progress: tab.progress,'));
        final bar = _read('lib/widgets/smooth_progress_bar.dart');
        expect(bar, contains('static const double indeterminateBelow = 0.08;'));
        expect(
          bar,
          contains('widget.progress >= SmoothProgressBar.indeterminateBelow'),
        );
        expect(
          bar,
          contains(
            'widget.progress.clamp(SmoothProgressBar.indeterminateBelow, 1.0)',
          ),
        );
        expect(bar, contains('value: null,')); // indeterminate below 0.08
        expect(screen, isNot(contains('value: tab.isLoading ? null : 1.0')));
      },
    );

    test('memory pressure reaches TabManager at every level from RUNNING_MODERATE, and at low memory', () {
      expect(activity, contains('TabManager.onMemoryPressure(level)'));
      expect(activity, contains('TabManager.onLowMemory()'));
      expect(activity, isNot(contains('TabManager.trim()')));
    });
  });
}
