import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// 19 Dec 2026: diagnostics for the DuckDuckGo "no page" and black-screen reports. These are source pins only.
// They check that every stage the next debug report needs is written, and that none of them carries an address.
String _read(String path) => File(path).readAsStringSync();

/// The text of a Kotlin function body, from [start] to the next line that closes a four-space member.
String _member(String src, String start) {
  final at = src.indexOf(start);
  if (at < 0) return '';
  final end = src.indexOf('\n    }\n', at);
  return end < 0 ? src.substring(at) : src.substring(at, end);
}

void main() {
  const kt = 'android/app/src/main/kotlin/org/oxide/browser';

  group('Black-screen and missing-load diagnostics (19 Dec 2026)', () {
    test('[source pin] a dropped duplicate load is traced, not dropped silently', () {
      final tabs = _read('$kt/TabManager.kt');
      expect(tabs, contains('val queued = tab.page?.hasQueuedLoad(url) == true'));
      expect(tabs, contains('navTrace(tab, if (queued) "2_kt_loadUri_queued" else "2_kt_loadUri_dup")'));
    });

    test('[source pin] a load that waits for the session attach leaves a stage line', () {
      final gecko = _read('$kt/GeckoEngine.kt');
      final load = _member(gecko, '    fun load(url: String, fromAutoRetry: Boolean = false) {');
      expect(load, contains('DebugLog.navStage(traceTab, "2b_waiting_attach"'));
      expect(load.indexOf('2b_waiting_attach'), lessThan(load.indexOf('PageScripts.gate')));
    });

    test('[source pin] the queued address leaves a stage line when it is actually sent', () {
      final gecko = _read('$kt/GeckoEngine.kt');
      final flush = _member(gecko, '    private fun flushPendingLoad() {');
      expect(flush, contains('DebugLog.navStage(traceTab, "2c_attached_send"'));
    });

    test('[source pin] first paint logs the state of the view', () {
      final gecko = _read('$kt/GeckoEngine.kt');
      expect(gecko, contains('surface?.paintState("fcp")'));
      final state = _member(gecko, '    fun paintState(reason: String) {');
      expect(state, contains('[surface] paint state reason=\$reason'));
      expect(state, contains('v.isShown'));
      expect(state, contains('v.isAttachedToWindow'));
      expect(state, contains('v.alpha'));
      expect(state, contains('v.visibility'));
    });

    test('[source pin] the paint-state line carries no address, title or page text', () {
      final gecko = _read('$kt/GeckoEngine.kt');
      final state = _member(gecko, '    fun paintState(reason: String) {');
      expect(state, isNot(contains('url')));
      expect(state, isNot(contains('title')));
      expect(state, isNot(contains('uri')));
    });

    test('[source pin] the new stages are written with the tab id only, and private or Tor stages stay in memory', () {
      final gecko = _read('$kt/GeckoEngine.kt');
      for (final stage in ['"2b_waiting_attach"', '"2c_attached_send"']) {
        final at = gecko.indexOf(stage);
        expect(at, greaterThan(0), reason: stage);
        final line = gecko.substring(at, gecko.indexOf('\n', at));
        expect(line, contains('persist = !isolated()'), reason: stage);
      }
    });
  });
}
