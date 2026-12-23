// 19 Dec 2026 (round 2). Each group is labelled:
//  - [Dart unit]  runs Dart code directly. No GeckoView, no device.
//  - [source pin] reads source text. It proves the code is present, not that it behaves correctly on a phone.
// Nothing in this file runs GeckoView. Device behaviour is listed in AUDIT.md (Round 2) as device-unverified.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/gecko_engine.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  group('[Dart unit] stalled error card text (item 1)', () {
    test('a normal tab that stalls after its retry gets a Retry message', () {
      expect(
        geckoErrorMessage('stalled'),
        'This page stopped loading. Try again.',
      );
    });

    test('an onion tab that stalls offers a new circuit too', () {
      expect(
        geckoErrorMessage('stalled', onion: true),
        'Tor stopped loading this page. Try again, or get a new circuit.',
      );
    });
  });

  group('[source pin] route.js (item 4)', () {
    final route = _read('android/app/src/main/assets/oxide_tor_route/route.js');
    final manifest = _read(
      'android/app/src/main/assets/oxide_tor_route/manifest.json',
    );

    test('manifest declares the tabs permission', () {
      expect(manifest, contains('"tabs"'));
    });

    test('tabs.onRemoved cleans up per-tab state', () {
      expect(route, contains('browser.tabs.onRemoved.addListener'));
    });

    test('native reconnect triggers a resync', () {
      expect(route, contains('function resync()'));
      expect(route, contains('type: "resynced"'));
    });

    test('tabless counts carry no URL', () {
      final start = route.indexOf('function countTabless(details)');
      expect(start, greaterThan(-1));
      final end = route.indexOf('function resync()', start);
      final body = route.substring(start, end);
      expect(body, contains('details.incognito'));
      expect(body, contains('cookieStoreId'));
      expect(body, isNot(contains('details.url')));
    });
  });

  group('[source pin] DebugLog (item 6)', () {
    final log = _read(
      'android/app/src/main/kotlin/org/oxide/browser/DebugLog.kt',
    );

    test('persist defaults to true, and private or Tor lines pass false', () {
      expect(
        log,
        contains(
          'fun add(category: String, message: String, persist: Boolean = true)',
        ),
      );
    });

    test('file I/O runs on one bounded background executor', () {
      expect(log, contains('ThreadPoolExecutor'));
      expect(log, contains('DiscardPolicy'));
    });

    test(
      'the in-app label no longer says "In memory only" for file-backed logs',
      () {
        final screen = _read('lib/screens/debug_logs_screen.dart');
        expect(screen, isNot(contains("subtitle: 'In memory only")));
        expect(screen, contains('Private and Tor events stay in memory only.'));
      },
    );
  });

  group('[source pin] TabManager recovery and privacy (items 1, 2, 3, 5)', () {
    final tabs = _read(
      'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
    );

    test('no automatic reload (20 Dec 2026) and a shared budget of two recoveries per minute', () {
      expect(tabs, isNot(contains('AUTO_RETRY_LIMIT')));
      expect(tabs, isNot(contains('autoRetries')));
      expect(tabs, contains('const val RECOVERY_LIMIT = 2'));
      expect(tabs, contains('const val RECOVERY_WINDOW_MS = 60_000L'));
    });

    test('a silent page gets a slow notice, with no reload, no error and no end of loading (20 Dec 2026)', () {
      expect(
        tabs,
        contains(
          'emit(mapOf("type" to "slow", "tabId" to tab.id, "nav" to seq))',
        ),
      );
      expect(tabs, isNot(contains('"category" to "stalled"')));
      expect(tabs, isNot(contains('tab.page?.reload()')));
    });

    test('every PRIVATE tab shares one context id', () {
      expect(
        tabs,
        contains('const val PRIVATE_CONTEXT_ID = "oxide-private-shared"'),
      );
    });

    test('eviction keeps the session state for non-Tor kinds only', () {
      expect(
        tabs,
        contains(
          'tab.savedState = if (tab.kind == Kind.TOR) null else page.savedState',
        ),
      );
    });
  });

  group('[source pin] Dart Tor controls (item 8)', () {
    test('the slow card offers New circuit on onion tabs only', () {
      final screen = _read('lib/screens/browser_screen.dart');
      expect(
        screen,
        contains("'Slow connection. Retry, or try a new Tor connection.'"),
      );
      expect(screen, contains("ValueKey('slow-new-circuit')"));
    });

    test('the circuit sheet wires New identity through a confirmation to the Tor burn + fresh tab', () {
      final sheet = _read('lib/widgets/onion_circuit_sheet.dart');
      expect(sheet, contains("ValueKey('tor-new-identity')"));
      expect(sheet, contains('_confirmNewIdentity'));
      // Same semantics as Tor Home: burn onion tabs, rotate via the Tor
      // notifier, open a fresh onion tab. Not the native newIdentity,
      // which kept the same tabs/URLs and reloaded the shown page.
      expect(sheet, contains('runNewTorIdentity(ref)'));
      expect(sheet, isNot(contains('createTab(kind: TabKind.onion)')));
      expect(sheet, isNot(contains('PlatformService.instance.newIdentity()')));
      final platform = _read('lib/services/platform_service.dart');
      expect(platform, contains("_invoke('newIdentity')"));
    });

    test('native newIdentity is still handled by MainActivity', () {
      final activity = _read(
        'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
      );
      expect(activity, contains('"newIdentity" ->'));
    });
  });
}
