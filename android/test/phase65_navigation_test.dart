// 20 Dec 2026 (navigation and session lifecycle). Each group is labelled:
//  - [Dart unit]  runs Dart code with a mocked method channel. No GeckoView, no device.
//  - [source pin] reads source text. It proves the code is present, not that it behaves correctly on a phone.
// Nothing in this file runs GeckoView. Real behaviour (A -> Home -> B on a phone) is device-unverified.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/gecko_engine.dart';

String _read(String path) => File(path).readAsStringSync();

const MethodChannel _gecko = MethodChannel('org.oxide.browser/gecko');

void main() {
  group('[Dart unit] Cold start -> Load A -> Home -> Load B (mocked channel)', () {
    late List<String> calls;

    setUp(() {
      calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_gecko, (call) async {
        final args = call.arguments as Map?;
        final detail = args?['url'] ?? args?['stage'];
        calls.add(detail == null ? call.method : '${call.method}:$detail');
        if (call.method == 'activate') return 'shown';
        return null;
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_gecko, null);
    });

    test('Home, then a new address: the tab is shown before its address is loaded', () async {
      await GeckoPageChannel.openTab('t1', url: 'https://a.example/', tor: false, isPrivate: false,
          containerSlot: null, routable: true);
      await GeckoPageChannel.activate('t1');
      await GeckoPageChannel.load('t1', 'https://a.example/');
      await GeckoPageChannel.goHome('t1');
      await GeckoPageChannel.activate('t1');
      await GeckoPageChannel.load('t1', 'https://b.example/');

      final order = calls.where((c) => c.startsWith('activate') || c.startsWith('load') || c == 'goHome').toList();
      expect(order, ['activate', 'load:https://a.example/', 'goHome', 'activate', 'load:https://b.example/']);
      // The address load for B comes after the activation that attaches the tab's session.
      expect(order.indexOf('activate', 2), lessThan(order.indexOf('load:https://b.example/')));
    });

    test('a trace line carries a stage name and no address', () async {
      await GeckoPageChannel.trace('t1', '1_dart_submit');
      expect(calls, ['trace:1_dart_submit']);
    });
  });

  group('[source pin] native navigation path (20 Dec 2026)', () {
    final tabManager = _read('android/app/src/main/kotlin/org/oxide/browser/TabManager.kt');
    final engine = _read('android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt');
    final bridge = _read('android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt');
    final gecko = _read('lib/services/gecko_engine.dart');
    final screen = _read('lib/screens/browser_screen.dart');
    final shell = _read('lib/screens/browser_shell.dart');

    test('load attaches the shown tab page before it loads', () {
      // Split view: the secondary pane attaches on its own surface; either
      // way the attach happens before page.load(url).
      expect(tabManager, contains(
          'if (tab.id == shownId) showOnSurface(page)\n'
          '        else if (tab.id == secondaryId) showOnSecondarySurface(page)\n'
          '        page.load(url)'));
    });

    test('goHome keeps the tab as the shown tab, so the next load attaches its new page', () {
      // 20 Dec 2026 (second round): goHome no longer detaches the page, so the tab stays the shown one.
      final start = tabManager.indexOf('fun goHome(id: String)');
      final end = tabManager.indexOf('fun reportViewFailure', start);
      final body = tabManager.substring(start, end);
      expect(body, isNot(contains('showOnSurface(null)')));
      expect(body, isNot(contains('dispose()')));
    });

    test('trim never releases the active tab', () {
      // Split view: isShown covers both panes (shownId and secondaryId).
      expect(tabManager, contains('it.page != null && !isShown(it.id) &&'));
      expect(tabManager, contains(
          'fun isShown(id: String): Boolean = id == shownId || id == secondaryId'));
    });

    test('onLoadRequest decides synchronously and falls back to ALLOW for web addresses', () {
      expect(engine, contains('private fun decideLoad('));
      expect(engine, contains('} catch (e: Exception) {'));
      expect(engine, contains('GeckoResult.fromValue(if (web) AllowOrDeny.ALLOW else AllowOrDeny.DENY)'));
    });

    test('all six trace stages are present', () {
      expect(gecko, contains("'trace'"));
      expect(screen, contains("'1_dart_submit'"));
      expect(engine, contains('navStage(traceTab, "4_onLoadRequest"'));
      expect(engine, contains('navStage(page.traceTab, "3_session_attached"'));
      expect(tabManager, contains('navTrace(tab, "2_kt_loadUri")'));
      expect(tabManager, contains('navTrace(tab, "5_onPageStart")'));
      expect(tabManager, contains('navTrace(tab, "6_onProgress'));
    });

    test('the bridge trace handler replies and sends no address', () {
      expect(bridge, contains('"trace" -> {'));
      expect(bridge, contains('DebugLog.navStage(tabId, stage, persist'));
    });

    test('a submit activates the tab before it loads (showAndLoad)', () {
      expect(screen, contains('unawaited(manager.showAndLoad(widget.tab.id, resolved));'));
      expect(shell, contains('unawaited(manager.showAndLoad(id, tab.url));'));
    });

    test('the page stays mounted under Home (parked), so Home does not tear the session down', () {
      expect(screen, contains("if (tab.url != 'oxide://newtab' || widget.parked) {"));
    });
  });
}
