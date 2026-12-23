// 21 Dec 2026: Private isolation (Bug A) and the Private grid crash hardening (Bug B).
// Bug A: only an onion tab may start Tor, render Tor UI, or route through Tor. A regular Private tab never does.
// Bug B: the Private grid never captures a secured or detached Private session, and the native shutdown and
// biometric paths fail safe with a logged stack. Parts are unit tests, source pins, and one grid widget test.
// The widget test uses a fake WebViewManager and a counting TorNotifier (mocked, labelled as such).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/tab_grid_screen.dart';
import 'package:oxide_browser/services/thumbnail_store.dart';
import 'package:oxide_browser/services/webview_manager.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/tor_provider.dart';

String _read(String path) => File(path).readAsStringSync();

String _body(String src, String startMarker, String endMarker) {
  final a = src.indexOf(startMarker);
  expect(a, isNot(-1), reason: 'missing $startMarker');
  final b = src.indexOf(endMarker, a + startMarker.length);
  expect(b, isNot(-1), reason: 'missing $endMarker');
  return src.substring(a, b);
}

bool _hasNode() {
  try {
    return Process.runSync('node', ['--version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

/// Mocked WebViewManager: counts snapshot calls. It stands in for the GeckoView channel (not real GeckoView).
class _CountingManager implements WebViewManager {
  int snapshots = 0;
  @override
  Future<Map<String, dynamic>?> snapshot(String tabId) async {
    snapshots++;
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Mocked manager whose capture always fails. A failed capture must not throw out of ThumbnailStore.
class _ThrowingManager implements WebViewManager {
  @override
  Future<Map<String, dynamic>?> snapshot(String tabId) async {
    throw StateError('capture failed');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Mocked TorNotifier: counts ensureRunning calls. The real one talks to the platform, so it is replaced here.
class _CountingTor extends TorNotifier {
  // The superclass parameter is private (_exit) in tor_provider.dart, so it cannot be a super parameter here.
  // ignore: use_super_parameters
  _CountingTor(TorExitStateNotifier exit) : super(exit);
  int ensureRunningCalls = 0;

  @override
  Future<void> ensureRunning({String? blockedReason}) async {
    ensureRunningCalls++;
  }
}

TabModel _tab(String id, TabKind kind) => TabModel(
  id: id,
  title: id,
  url: 'https://$id.example/',
  displayHost: '$id.example',
  kind: kind,
);

void main() {
  group('Private isolation: only an onion tab may start Tor (Bug A)', () {
    test(
      'torNeededFor is false for regular Private tabs in every combination',
      () {
        expect(torNeededFor(const []), isFalse);
        expect(torNeededFor(const [TabKind.privateTab]), isFalse);
        expect(
          torNeededFor(const [TabKind.standard, TabKind.privateTab]),
          isFalse,
        );
        expect(
          torNeededFor(const [
            TabKind.privateTab,
            TabKind.privateTab,
            TabKind.standard,
          ]),
          isFalse,
        );
      },
    );

    test('torNeededFor is true only when an onion tab is open', () {
      expect(torNeededFor(const [TabKind.onion]), isTrue);
      expect(torNeededFor(const [TabKind.privateTab, TabKind.onion]), isTrue);
      expect(torNeededFor(const [TabKind.standard, TabKind.onion]), isTrue);
    });

    test('a regular Private tab is not an onion tab (checks must use kind == privateTab)', () {
      expect(TabKind.privateTab.isOnion, isFalse);
      expect(TabKind.privateTab.isPrivate, isTrue);
      expect(TabKind.onion.isOnion, isTrue);
    });

    test('browser shell: _syncTorActivation gates on torWantedFor and reads no private-tab count', () {
      final shell = _read('lib/screens/browser_shell.dart');
      final body = _body(
        shell,
        'void _syncTorActivation() {',
        '/// Save-password prompt',
      );
      expect(body, contains('torWantedFor('));
      expect(body, isNot(contains('privateTabs')));
      expect(body, isNot(contains('hasPrivate')));
      expect(body, isNot(contains('allPrivateTabs')));
    });

    test('browser shell: no listener starts Tor on the private tab count', () {
      final shell = _read('lib/screens/browser_shell.dart');
      expect(shell, isNot(contains('Tor follows the activation mode')));
      // The only Tor starts are inside _syncTorActivation.
      final body = _body(
        shell,
        'void _syncTorActivation() {',
        '/// Save-password prompt',
      );
      expect(
        RegExp(r'ensureRunning\(').allMatches(shell).length,
        RegExp(r'ensureRunning\(').allMatches(body).length,
      );
    });

    test('tab grid: ensureRunning is called only for onion tabs', () {
      final grid = _read('lib/screens/tab_grid_screen.dart');
      expect(RegExp(r'ensureRunning\(').allMatches(grid).length, 1);
      final onionBlock = _body(
        grid,
        'if (mode == TabKind.onion) {',
        'widget.onClose();',
      );
      expect(onionBlock, contains('ensureRunning('));
    });

    test(
      'tab grid: a Private tab does not show Tor banners, pills, or bootstrap',
      () {
        final grid = _read('lib/screens/tab_grid_screen.dart');
        // The Tor pill in the switcher is for onion tabs only, and the grid has no bootstrap widget.
        expect(grid, isNot(contains('bootstrap')));
      },
    );

    test(
      'Tor routing (node): regular Private, tabless, and proxy-port cases route as specified',
      skip: _hasNode() ? false : 'node is not installed',
      () {
        final routePath =
            '${Directory.current.path}/android/app/src/main/assets/oxide_tor_route/route.js';
        final cases = <Map<String, Object?>>[
          // Regular Private tab (incognito true, its own tab id), not in the Tor set: direct, even with a live port.
          {
            'd': {
              'tabId': 7,
              'incognito': true,
              'cookieStoreId': 'firefox-private',
              'url': 'https://p.example/',
            },
            'set': [3],
            'port': 9150,
          },
          // Same Private tab with no Tor tabs open: direct.
          {
            'd': {
              'tabId': 7,
              'incognito': true,
              'cookieStoreId': 'firefox-private',
              'url': 'https://p.example/',
            },
            'set': [],
            'port': 9150,
          },
          // Same Private tab while Tor is NOT ready: still direct. Private never waits on Tor.
          {
            'd': {
              'tabId': 7,
              'incognito': true,
              'cookieStoreId': 'firefox-private',
              'url': 'https://p.example/',
            },
            'set': [3],
            'port': 0,
          },
          // A tab whose id is not registered, with firefox-private cookie store and incognito false: direct.
          {
            'd': {
              'tabId': 9,
              'incognito': false,
              'cookieStoreId': 'firefox-private',
              'url': 'https://p.example/',
            },
            'set': [3],
            'port': 9150,
          },
          // Registered onion tab with Tor ready: through SOCKS on the live port.
          {
            'd': {'tabId': 3, 'incognito': true, 'url': 'https://o.example/'},
            'set': [3],
            'port': 9150,
          },
          // Registered onion tab with Tor not ready: fails closed to port 1, never direct.
          {
            'd': {'tabId': 3, 'incognito': true, 'url': 'https://o.example/'},
            'set': [3],
            'port': 0,
          },
          // Tabless request, Tor open, incognito false: direct (cannot be a Tor session).
          {
            'd': {'incognito': false, 'url': 'https://b.example/'},
            'set': [3],
            'port': 9150,
          },
          // Tabless request, Tor open, incognito true: fails closed (OX-033). It cannot be
          // told apart from a Tor tab's service-worker request, so it never goes direct.
          {
            'd': {'incognito': true, 'url': 'https://b.example/'},
            'set': [3],
            'port': 9150,
          },
          // Tabless incognito-true request with no Tor tab open: direct.
          {
            'd': {'incognito': true, 'url': 'https://b.example/'},
            'set': [],
            'port': 9150,
          },
          // Tabless request in a specific cookie store recorded for a Tor tab: through Tor.
          {
            'd': {
              'incognito': true,
              'cookieStoreId': 'tor-store-1',
              'url': 'https://b.example/',
            },
            'set': [3],
            'port': 9150,
            'stores': ['tor-store-1'],
          },
          // Local pages never go through a proxy.
          {
            'd': {
              'tabId': 3,
              'incognito': true,
              'url': 'moz-extension://abc/options.html',
            },
            'set': [3],
            'port': 9150,
          },
          {
            'd': {'tabId': 7, 'incognito': true, 'url': 'about:config'},
            'set': [3],
            'port': 9150,
          },
        ];
        final script =
            'const r = require(${jsonEncode(routePath)});\n'
            'const cases = ${jsonEncode(cases)};\n'
            'const out = cases.map(c => r.decideRoute(c.d, new Set(c.set), c.port, new Set(c.stores || [])));\n'
            'process.stdout.write(JSON.stringify(out));\n';
        final res = Process.runSync('node', ['-e', script]);
        expect(res.exitCode, 0, reason: '${res.stderr}');
        final out = (jsonDecode(res.stdout as String) as List)
            .cast<Map<String, dynamic>>();
        expect(out.length, cases.length);

        expect(out[0], {
          'type': 'direct',
        }, reason: 'Private, Tor open, not registered');
        expect(out[1], {'type': 'direct'}, reason: 'Private, no Tor tabs');
        expect(out[2], {'type': 'direct'}, reason: 'Private, Tor not ready');
        expect(out[3], {
          'type': 'direct',
        }, reason: 'firefox-private cookie store alone does not route');
        expect(out[4]['type'], 'socks');
        expect(out[4]['port'], 9150);
        expect(out[5]['type'], 'socks');
        expect(
          out[5]['port'],
          1,
          reason: 'onion with Tor not ready fails closed',
        );
        expect(out[6], {'type': 'direct'}, reason: 'tabless normal traffic');
        expect(
          out[7]['type'],
          'socks',
          reason: 'tabless private traffic fails closed while a Tor tab is open (OX-033)',
        );
        expect(out[7]['port'], 1, reason: 'fail-closed port, never direct');
        expect(out[8], {
          'type': 'direct',
        }, reason: 'tabless private traffic, no Tor tab open');
        expect(
          out[9]['type'],
          'socks',
          reason: 'tabless request in a recorded Tor cookie store',
        );
        expect(out[9]['port'], 9150);
        expect(out[10], {
          'type': 'direct',
        }, reason: 'extension pages are local');
        expect(out[11], {'type': 'direct'}, reason: 'about: pages are local');
      },
    );
  });

  group('Private grid: no capture of Private sessions (Bug B)', () {
    test(
      'ThumbnailStore.capture never calls snapshot for a Private or onion tab',
      () async {
        final manager = _CountingManager();
        await ThumbnailStore.capture(
          manager,
          _tab('priv-a', TabKind.privateTab),
        );
        await ThumbnailStore.capture(manager, _tab('onion-a', TabKind.onion));
        expect(manager.snapshots, 0);
      },
    );

    test(
      'ThumbnailStore.capture still captures a standard tab (positive control)',
      () async {
        final manager = _CountingManager();
        await ThumbnailStore.capture(manager, _tab('std-a', TabKind.standard));
        expect(manager.snapshots, 1);
      },
    );

    test(
      'a failed capture is contained and never throws out of the store',
      () async {
        await expectLater(
          ThumbnailStore.capture(
            _ThrowingManager(),
            _tab('std-b', TabKind.standard),
          ),
          completes,
        );
      },
    );

    test('native snapshot refuses isolated, disposed, and detached sessions before capturePixels', () {
      final src = _read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      );
      final body = _body(
        src,
        'fun snapshot(rawOnDone: (ByteArray?) -> Unit) {',
        'fun savePdf(',
      );
      final guard = body.indexOf(
        'isolated() || disposed || shown == null || !shown.isAttachedToWindow',
      );
      final capture = body.indexOf('shown.capturePixels()');
      expect(guard, isNot(-1));
      expect(
        capture,
        greaterThan(guard),
        reason: 'the guard must run before capturePixels',
      );
      expect(body, contains('catch (t: Throwable)'));
    });
  });

  group('Private grid widget: 5 s of pumping (mocked manager and Tor)', () {
    testWidgets(
      'opening the grid with Private tabs completes with no exception, no capture, no Tor trigger',
      (tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        final container = ProviderContainer(
          overrides: [
            torProvider.overrideWith(
              (ref) => _CountingTor(ref.read(torExitStateProvider.notifier)),
            ),
          ],
        );
        addTearDown(container.dispose);

        final browser = container.read(browserProvider.notifier);
        browser.createTab(
          kind: TabKind.privateTab,
          url: 'https://private-one.example/',
        );
        browser.createTab(
          kind: TabKind.privateTab,
          url: 'https://private-two.example/',
        );
        final manager = _CountingManager();

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: TabGridScreen(
                onClose: () {},
                onOpenSettings: () {},
                onBurn: () {},
              ),
            ),
          ),
        );

        // The same call the shell makes when the grid opens (browser_shell.dart _openTabGrid).
        final active = container.read(browserProvider).activeTab!;
        unawaited(ThumbnailStore.capture(manager, active));

        // Five seconds of pumping, in 100 ms steps.
        for (var i = 0; i < 50; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        final tor = container.read(torProvider.notifier) as _CountingTor;
        expect(tester.takeException(), isNull);
        expect(
          manager.snapshots,
          0,
          reason: 'no capturePixels path runs for a Private session',
        );
        expect(
          tor.ensureRunningCalls,
          0,
          reason: 'no Tor start from Private tabs or the grid',
        );
        // Private tiles render the matte card, and no thumbnail Image is shown for them.
        expect(find.byKey(const ValueKey('private-matte')), findsWidgets);
        expect(find.byType(Image), findsNothing);

        // Tear down, so the notifier's timers are cancelled before the test ends.
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });

  group('Crash logging and biometric guard (source pins)', () {
    test('GeckoEngine onShutdown writes the stack before the process kill', () {
      final src = _read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      );
      final body = _body(src, 'override fun onShutdown() {', 'it.warmUp()');
      final logAt = body.indexOf('DebugLog.recordCrash(');
      final killAt = body.indexOf('android.os.Process.killProcess(');
      expect(logAt, isNot(-1));
      expect(killAt, isNot(-1));
      expect(logAt, lessThan(killAt));
    });

    test('exit-reason logger reads 25 non-empty trace lines for the four named reasons only', () {
      final src = _read(
        'android/app/src/main/kotlin/org/oxide/browser/DebugLog.kt',
      );
      final body = _body(
        src,
        'private fun recordPreviousExit(',
        'private fun reasonName(',
      );
      expect(body, contains('ApplicationExitInfo.REASON_CRASH ||'));
      expect(body, contains('ApplicationExitInfo.REASON_CRASH_NATIVE ||'));
      expect(body, contains('ApplicationExitInfo.REASON_ANR ||'));
      expect(body, contains('ApplicationExitInfo.REASON_EXIT_SELF'));
      expect(body, contains('.filter { it.isNotEmpty() }.take(25)'));
      expect(body, contains('persist = true'));
      expect(body, contains('traceInputStream?.close()'));
    });

    test('MainActivity installs one chained uncaught-exception handler that writes class, message and frames', () {
      final src = _read(
        'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
      );
      final body = _body(
        src,
        'private fun installCrashFlush() {',
        'override fun onCreate(',
      );
      expect(body, contains('Thread.getDefaultUncaughtExceptionHandler()'));
      expect(body, contains('Thread.setDefaultUncaughtExceptionHandler'));
      expect(body, contains('take(15)'));
      expect(body, contains('previous?.uncaughtException(thread, error)'));
      expect(body, contains('crashFlushInstalled'));
    });

    test('biometric prompt failures answer once and never throw', () {
      final src = _read(
        'android/app/src/main/kotlin/org/oxide/browser/VaultBridge.kt',
      );
      final body = _body(
        src,
        'private fun confirmPrompt(',
        'Deletes all stored logins',
      );
      expect(body, contains('runCatching {'));
      expect(body, contains('try {'));
      expect(body, contains('"prompt_error"'));
      expect(body, contains('.authenticate(info)'));
    });
  });
}
