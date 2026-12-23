// Phase 59 (18 Dec 2026): slow, stuck and blank tabs, and Tor and private leaks (see AUDIT.md).
// Source pins for the native TabManager, the platform view bridge, the Tor route, and the Dart side.
// Behaviour is covered on device; these tests keep the agreed shape from drifting.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/widgets/glass_blur.dart';
import 'package:flutter/widgets.dart';

String _read(String path) => File(path).readAsStringSync();

const _kt = 'android/app/src/main/kotlin/org/oxide/browser';

void main() {
  final tabManager = _read('$_kt/TabManager.kt');
  final engine = _read('$_kt/GeckoEngine.kt');
  final bridge = _read('$_kt/GeckoPageBridge.kt');
  final activity = _read('$_kt/MainActivity.kt');
  final torRoute = _read('$_kt/TorRouteExtension.kt');
  final debugLog = _read('$_kt/DebugLog.kt');
  final route = _read('android/app/src/main/assets/oxide_tor_route/route.js');

  group('TabManager owns every page', () {
    test('no fixed live cap (19 Dec 2026), and the watchdog timeouts', () {
      expect(tabManager, isNot(contains('LIVE_CAP')));
      expect(tabManager, contains('const val WATCHDOG_MS = 20_000L'));
      expect(tabManager, contains('const val WATCHDOG_TOR_MS = 90_000L'));
    });

    test('three kinds, and a stable context per private or Tor tab', () {
      expect(tabManager, contains('enum class Kind { NORMAL, PRIVATE, TOR }'));
      expect(tabManager, contains('ownContextId = tab.contextId'));
    });

    test('closes the least recently used background page first', () {
      expect(tabManager, contains('sortedByDescending { it.lastUsed }'));
      // Split view: neither shown pane (primary or secondary) is ever released.
      expect(tabManager, contains('it.page != null && !isShown(it.id)'));
      expect(tabManager, contains('fun isShown(id: String): Boolean = id == shownId || id == secondaryId'));
    });

    test('memory pressure releases background pages progressively and never wipes private storage (19 Dec 2026, round 2)', () {
      expect(tabManager, contains('fun onMemoryPressure(level: Int)'));
      expect(tabManager, isNot(contains('fun wipePrivateBackground()')));
      expect(tabManager, contains('clearDataForSessionContext(contextId)'));
    });

    test('New identity wipes Tor tabs', () {
      expect(tabManager, contains('fun clearTorTabs()'));
      expect(activity, contains('"newIdentity" ->'));
      expect(activity, contains('TabManager.clearTorTabs()'));
    });

    test('a crashed or killed page is recreated for the shown tab', () {
      expect(tabManager, contains('"crash", "kill" ->'));
      expect(tabManager, contains('restart(tab, event["type"] as String)'));
    });

    test('events from a replaced page are dropped', () {
      expect(
        tabManager,
        contains('if (tabs[id]?.page === self) onPageEvent(id, event)'),
      );
    });
  });

  group('page view and bridge', () {
    test('the page view reports crash and kill to TabManager', () {
      expect(engine, contains('override fun onCrash(session: GeckoSession)'));
      expect(engine, contains('override fun onKill(session: GeckoSession)'));
    });

    test('private and Tor sessions use private mode in one context id', () {
      expect(
        engine,
        contains('internal val session = if (ownContextId != null) {'),
      );
      expect(
        engine,
        contains('fun isolated(): Boolean = ownContextId != null'),
      );
      // The old per-session random Tor context is gone.
      expect(engine, isNot(contains('contextId("oxide-tor-"')));
    });

    test('a Tor tab does not load until the route is ready', () {
      expect(
        engine,
        contains('TorRouteExtension.whenReady(this) { flushPendingLoad() }'),
      );
      expect(torRoute, contains('desiredPort > 0 && ackedPort == desiredPort'));
    });

    test('the bridge hands tabs to TabManager and reads the private flag', () {
      expect(bridge, contains('TabManager.open('));
      expect(bridge, contains('call.argument<Boolean>("private")'));
      expect(bridge, contains('"showTab"'));
      expect(bridge, contains('"closeTab"'));
      expect(bridge, isNot(contains('views[')));
    });

    test('the page log never carries a host or URL', () {
      expect(engine, isNot(contains('host=\${loadHost')));
      expect(
        engine,
        contains('DebugLog.add("page", "load \${ms} ms ok=\$success")'),
      );
    });

    test('the session log keeps 100 lines', () {
      expect(debugLog, contains('MAX_ENTRIES = 100'));
    });
  });

  group('Tor route', () {
    // OX-033: with no Tor tab a tabless request goes direct, as does a known
    // normal-context (incognito:false) one. A tabless incognito:true or unknown
    // request while a Tor tab is open fails closed: it cannot be told apart
    // from a Tor tab's service-worker request.
    test(
      'a tabless private/unknown request fails closed while a Tor tab is open',
      () {
        expect(route, contains('details.tabId < 0'));
        expect(
          route,
          contains(
            // OX-163: direct only when no Tor tab is registered AND no
            // re-registration is outstanding after a background restart.
            'if ((!torTabIds || torTabIds.size === 0) && !awaitingReregistration) return { type: "direct" };',
          ),
        );
        expect(
          route,
          contains(
            'if (details && details.incognito === false) return { type: "direct" };',
          ),
        );
        expect(route, contains('return FAIL_CLOSED;'));
      },
    );
  });

  group('Dart side', () {
    test('a private tab tells the native side it is private', () {
      final dart = _read('lib/services/gecko_engine.dart');
      final page = _read('lib/widgets/gecko_page.dart');
      final screen = _read('lib/screens/browser_screen.dart');
      expect(dart, contains("'private': isPrivate"));
      expect(page, contains('isPrivate: widget.isPrivate'));
      expect(screen, contains('isPrivate: tab.kind == TabKind.privateTab'));
    });

    test('no blur sits above the web view by default', () {
      final screen = _read('lib/screens/browser_screen.dart');
      final dock = _read('lib/widgets/floating_nav_dock.dart');
      expect(screen, isNot(contains('BackdropFilter(')));
      expect(dock, isNot(contains('BackdropFilter(')));
      expect(screen, contains('glassBlur('));
      expect(dock, contains('OxideGlass'));
    });

    test('the blur switch is off, and glassBlur passes the child through', () {
      expect(blurAboveWebView, isFalse);
      const child = SizedBox(key: ValueKey('child'));
      expect(identical(glassBlur(sigma: 10, child: child), child), isTrue);
    });
  });
}
