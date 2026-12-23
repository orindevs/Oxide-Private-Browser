// Phase 62 (19 Dec 2026): the open Phase 1 items. Native activate and load report reasons, a failed load is
// reported and not kept as a silent pending address, calls for one tab keep their order, and the debug log and
// the Tor route never carry a web address.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/gecko_engine.dart';
import 'package:oxide_browser/services/webview_manager.dart';

const _channel = MethodChannel('org.oxide.browser/gecko');

String _read(String path) => File(path).readAsStringSync();

void main() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(_channel, null));

  group('activate reports what happened', () {
    test('"shown" and "pending" are the two successful results', () async {
      messenger.setMockMethodCallHandler(
        _channel,
        (call) async => call.method == 'activate' ? 'shown' : null,
      );
      expect(await GeckoPageChannel.activate('a'), GeckoActivation.shown);
      messenger.setMockMethodCallHandler(_channel, (call) async => 'pending');
      expect(await GeckoPageChannel.activate('a'), GeckoActivation.pending);
    });

    test(
      'a failed activate throws with its code, so it is never a silent success',
      () async {
        messenger.setMockMethodCallHandler(_channel, (call) async {
          throw PlatformException(
            code: 'no_page',
            message: 'page could not be created',
          );
        });
        await expectLater(
          GeckoPageChannel.activate('a'),
          throwsA(
            isA<PlatformException>().having((e) => e.code, 'code', 'no_page'),
          ),
        );
      },
    );
  });

  group('a failed load is reported, a missing tab keeps its address', () {
    TabModel tab() => TabModel(
      id: 'a',
      title: 'a',
      url: 'https://old.example/',
      displayHost: 'old.example',
    );

    test('no_tab keeps the new address for when the page opens', () async {
      messenger.setMockMethodCallHandler(_channel, (call) async {
        throw PlatformException(code: 'no_tab', message: 'tab is not open');
      });
      final m = WebViewManager();
      m.ensureTab(tab());
      await m.load('a', 'https://new.example/');
      expect(m.startUrlFor(tab()), 'https://new.example/');
    });

    test('no_page is not kept as a pending address, and the error card is left to the native error event', () async {
      messenger.setMockMethodCallHandler(_channel, (call) async {
        throw PlatformException(
          code: 'no_page',
          message: 'page could not be created',
        );
      });
      final m = WebViewManager();
      var reported = 0;
      m.onLoadError = (_, __, ___, ____) => reported++;
      m.ensureTab(tab());
      await m.load('a', 'https://new.example/');
      expect(m.startUrlFor(tab()), 'https://old.example/');
      expect(reported, 0);
    });

    test('any other failure is reported to the tab with its URL', () async {
      messenger.setMockMethodCallHandler(_channel, (call) async {
        throw PlatformException(code: 'bad_args', message: 'boom');
      });
      final m = WebViewManager();
      String? seenTab;
      String? seenUrl;
      m.onLoadError = (t, code, description, url) {
        seenTab = t;
        seenUrl = url;
      };
      m.ensureTab(tab());
      await m.load('a', 'https://new.example/');
      expect(seenTab, 'a');
      expect(seenUrl, 'https://new.example/');
      expect(m.startUrlFor(tab()), 'https://old.example/');
    });

    test('no native side (MissingPluginException) keeps the address for later, as before', () async {
      final m = WebViewManager();
      m.ensureTab(tab());
      await m.load('a', 'https://new.example/');
      expect(m.startUrlFor(tab()), 'https://new.example/');
    });
  });

  group('calls for one tab keep their order', () {
    test('a slow openTab is not overtaken by the activate and load after it, and other tabs are not held up', () async {
      final calls = <String>[];
      final gate = Completer<void>();
      messenger.setMockMethodCallHandler(_channel, (call) async {
        final id = (call.arguments as Map)['tabId'];
        calls.add('${call.method}:$id');
        if (call.method == 'openTab' && id == 'a') await gate.future;
        if (call.method == 'activate') return 'shown';
        return null;
      });

      final opened = GeckoPageChannel.openTab('a', url: 'https://a.example/');
      final activated = GeckoPageChannel.activate('a');
      final loaded = GeckoPageChannel.load('a', 'https://b.example/');
      await GeckoPageChannel.activate('b');
      expect(calls, [
        'openTab:a',
        'activate:b',
      ], reason: 'tab b is not held up by tab a');

      gate.complete();
      await opened;
      await activated;
      await loaded;
      expect(calls, ['openTab:a', 'activate:b', 'activate:a', 'load:a']);
    });

    test('a failed call does not block the calls after it', () async {
      messenger.setMockMethodCallHandler(_channel, (call) async {
        if (call.method == 'load') {
          throw PlatformException(code: 'no_page', message: 'x');
        }
        return call.method == 'activate' ? 'shown' : null;
      });
      await expectLater(
        GeckoPageChannel.load('a', 'https://b.example/'),
        throwsA(isA<PlatformException>()),
      );
      expect(await GeckoPageChannel.activate('a'), GeckoActivation.shown);
    });
  });

  group('source pins (19 Dec 2026)', () {
    test(
      'the native bridge replies with reason codes and reports failures',
      () {
        final bridge = _read(
          'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
        );
        expect(bridge, contains('result.error("no_tab"'));
        expect(bridge, contains('result.error("no_page"'));
        expect(bridge, contains('result.success("shown")'));
        expect(bridge, contains('result.success("pending")'));
        expect(bridge, contains('TabManager.reportViewFailure(tabId)'));
        expect(bridge, contains('TabManager.activate(id)'));
        final tabs = _read(
          'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
        );
        expect(tabs, contains('fun reportViewFailure(id: String)'));
        expect(tabs, contains('"category" to "view"'));
      },
    );

    test('the Dart channel serializes calls per tab and never returns a bool for activate', () {
      final engine = _read('lib/services/gecko_engine.dart');
      // OX-043: _inOrder gained the close/stop deadlock guard (waitTimeout,
      // _closeWait) and the epoch guard (ifClosed) so queued calls cannot
      // resurrect a closed tab; pin the new signature, not just the name.
      expect(
        engine,
        contains('static Future<T> _inOrder<T>(\n    String tabId,'),
      );
      expect(engine, contains('Duration? waitTimeout,'));
      expect(engine, contains('T Function()? ifClosed,'));
      expect(
        engine,
        contains('static const Duration _closeWait = Duration(seconds: 2);'),
      );
      expect(engine, contains("'openTab', {"));
      // Split view added a pane parameter (default primary, so existing
      // callers are unchanged); the return type is still GeckoActivation.
      expect(
        engine,
        contains(
          'static Future<GeckoActivation> activate(\n'
          '    String tabId, {\n'
          "    String pane = 'primary',\n"
          '  })',
        ),
      );
      expect(engine, contains("'pane': pane,"));
      expect(engine, isNot(contains('static Future<bool> activate')));
      expect(
        engine,
        contains(
          "return r == 'shown' ? GeckoActivation.shown : GeckoActivation.pending;",
        ),
      );
    });

    test('a failed load is handled by its code in WebViewManager', () {
      final wm = _read('lib/services/webview_manager.dart');
      expect(wm, contains('} on PlatformException catch (e) {'));
      expect(wm, contains("if (e.code == 'no_tab') {"));
      expect(wm, contains("} else if (e.code != 'no_page') {"));
    });

    test('the Tor route sends only the proxy error code, never the text that quotes a request', () {
      final route = _read(
        'android/app/src/main/assets/oxide_tor_route/route.js',
      );
      expect(route, contains('NS_ERROR_[A-Z_]+'));
      expect(route, contains('message: code ? code[0] : "proxy error"'));
      expect(route, isNot(contains('text.slice(0, 300)')));
    });

    test(
      'the debug log redacts URLs and hosts before it is kept or written',
      () {
        final log = _read(
          'android/app/src/main/kotlin/org/oxide/browser/DebugLog.kt',
        );
        expect(log, contains('internal fun redact(message: String): String'));
        expect(
          log,
          contains(
            'val line = "\${timeStamp()} [\$category] \${redact(message)}"',
          ),
        );
        expect(log, isNot(contains('host only, no path')));
        expect(log, isNot(contains('In memory only')));
      },
    );

    test('a released non-Tor tab keeps GeckoView state in memory and restores it, while Tor tabs always reload cleanly', () {
      final tabs = _read(
        'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
      );
      final gecko = _read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      );
      expect(
        gecko,
        contains(
          'override fun onSessionStateChange(session: GeckoSession, state: GeckoSession.SessionState)',
        ),
      );
      expect(gecko, contains('session.restoreState(state)'));
      expect(
        tabs,
        contains(
          'tab.savedState = if (tab.kind == Kind.TOR) null else page.savedState',
        ),
      );
      expect(tabs, contains('if (saved != null && page.restore(saved)) {'));
      expect(tabs, contains('} else if (tab.url.isNotEmpty()) {'));
      // Home and every wipe drop the state.
      expect(
        tabs,
        contains(
          'fun goHome(id: String) {\n        val tab = tabs[id] ?: return',
        ),
      );
      expect(
        tabs,
        contains('        tab.savedState = null\n        tab.url = ""'),
      );
      expect(
        tabs,
        contains(
          'private fun wipe(tab: Tab, done: (List<String>) -> Unit = {}) {\n        tab.savedState = null',
        ),
      );
      // Nothing about saved state is written to disk.
      expect(tabs, isNot(contains('savedState.toString()')));
    });

    test('a restored page that never starts is watched by the slow diagnosis, not reloaded on a timer', () {
      final tabs = _read(
        'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
      );
      expect(
        tabs,
        contains(
          'armWatchdog(tab)\n                emit(mapOf("type" to "restored"',
        ),
      );
      final screen = _read('lib/screens/browser_screen.dart');
      // dart format braced the one-line if; the slow-banner choice is intact.
      expect(
        screen,
        contains(
          'if (err == null) {\n        return tab.isSlow ? _withSlowBanner(web, tab, manager) : web;\n      }',
        ),
      );
    });

    test('the shield reports its WebRTC outcome and the app logs it, with no address', () {
      final shield = _read(
        'android/app/src/main/assets/oxide_shield/shield.js',
      );
      expect(shield, contains('type: "webrtc", applied:'));
      expect(shield, contains('function reportWebRtc(applied, reason)'));
      expect(shield, contains('function () { reportWebRtc(true, ""); }'));
      final shieldKt = _read(
        'android/app/src/main/kotlin/org/oxide/browser/ShieldExtension.kt',
      );
      expect(shieldKt, contains('json.optString("type") == "webrtc"'));
      expect(
        shieldKt,
        contains(
          'DebugLog.add("shield", "WebRTC off applied=\$applied (\$reason)")',
        ),
      );
    });

    test('every queued native call replies on every branch (so the per-tab queue cannot stall)', () {
      final bridge = _read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
      );
      for (final branch in [
        '"openTab", "newTab" ->',
        '"activate", "showTab" ->',
        '"load" ->',
        '"reload" ->',
        '"goHome" ->',
      ]) {
        final start = bridge.indexOf(branch);
        expect(start, greaterThan(-1), reason: branch);
        final end = bridge.indexOf('\n            "', start + branch.length);
        final body = bridge.substring(start, end < 0 ? bridge.length : end);
        expect(body, contains('result.'), reason: 'branch $branch must reply');
      }
    });

    test('the debug screen describes the log as it is kept', () {
      final screen = _read('lib/screens/debug_logs_screen.dart');
      expect(screen, isNot(contains('In memory only')));
      expect(screen, contains('Web addresses are never recorded.'));
    });
  });
}
