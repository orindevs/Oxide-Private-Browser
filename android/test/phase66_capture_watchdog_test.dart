// 20 Dec 2026 (stability and performance). Each group is labelled:
//  - [Dart unit, mocked channel] runs Dart code with a mocked method channel. No GeckoView, no device.
//  - [source pin] reads source text. It proves the code is present, not that it behaves correctly on a phone.
// Nothing in this file runs GeckoView. Measured capture frequency and tab-switch timing are device-unverified.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/thumbnail_store.dart';
import 'package:oxide_browser/services/webview_manager.dart';

String _read(String path) => File(path).readAsStringSync();

const MethodChannel _gecko = MethodChannel('org.oxide.browser/gecko');

void main() {
  group('[Dart unit, mocked channel] ThumbnailStore runs one capture per tab (20 Dec 2026)', () {
    late List<Completer<Object?>> pending;

    setUp(() {
      ThumbnailStore.clearAll();
      pending = <Completer<Object?>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_gecko, (call) {
            if (call.method != 'snapshot') return Future<Object?>.value(null);
            final c = Completer<Object?>();
            pending.add(c);
            return c.future;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_gecko, null);
    });

    TabModel page(String id) => TabModel.newTab(
      id: id,
      kind: TabKind.standard,
    ).copyWith(url: 'https://example.com/');

    test('requests made while a capture runs share it, and at most one more pass follows', () async {
      final manager = WebViewManager();
      final tab = page('t1');
      final a = ThumbnailStore.capture(manager, tab);
      final b = ThumbnailStore.capture(manager, tab);
      final c = ThumbnailStore.capture(manager, tab);
      await pumpEventQueue();
      expect(
        pending.length,
        1,
        reason: 'only one native capture is in flight for the tab',
      );

      pending[0].complete(<String, Object?>{
        'ok': true,
        'tabId': 't1',
        'bytes': Uint8List.fromList([1, 2]),
      });
      await pumpEventQueue();
      expect(
        pending.length,
        2,
        reason: 'one more pass runs for the requests that arrived meanwhile',
      );

      pending[1].complete(<String, Object?>{
        'ok': true,
        'tabId': 't1',
        'bytes': Uint8List.fromList([3, 4]),
      });
      await Future.wait([a, b, c]);
      await pumpEventQueue();
      expect(
        pending.length,
        2,
        reason: 'the burst ends after two passes, even with more requests',
      );
      expect(ThumbnailStore.bytesFor('t1'), [3, 4]);
    });

    test(
      'a capture that finishes after its tab was removed keeps nothing',
      () async {
        final manager = WebViewManager();
        final f = ThumbnailStore.capture(manager, page('t2'));
        await pumpEventQueue();
        ThumbnailStore.remove('t2');
        pending[0].complete(<String, Object?>{
          'ok': true,
          'tabId': 't2',
          'bytes': Uint8List.fromList([9]),
        });
        await f;
        expect(ThumbnailStore.has('t2'), isFalse);
      },
    );

    test('a capture that finishes after Burn keeps nothing', () async {
      final manager = WebViewManager();
      final f = ThumbnailStore.capture(manager, page('t3'));
      await pumpEventQueue();
      ThumbnailStore.clearAll();
      pending[0].complete(<String, Object?>{
        'ok': true,
        'tabId': 't3',
        'bytes': Uint8List.fromList([9]),
      });
      await f;
      expect(ThumbnailStore.has('t3'), isFalse);
    });

    test('the new-tab page makes no native call', () async {
      final manager = WebViewManager();
      await ThumbnailStore.capture(
        manager,
        TabModel.newTab(id: 't4', kind: TabKind.standard),
      );
      expect(pending, isEmpty);
    });
  });

  group('[source pin] native capture and watchdog (20 Dec 2026)', () {
    final engine = _read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    );
    final worker = _read(
      'android/app/src/main/kotlin/org/oxide/browser/SnapshotWorker.kt',
    );
    final tabs = _read(
      'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
    );
    final pageScripts = _read(
      'android/app/src/main/kotlin/org/oxide/browser/PageScriptExtension.kt',
    );
    final screen = _read('lib/screens/browser_screen.dart');

    test('thumbnails are encoded on one bounded worker, not a new Thread per capture', () {
      expect(worker, contains('ArrayBlockingQueue<Runnable>(QUEUE_LIMIT)'));
      expect(worker, contains('private const val QUEUE_LIMIT = 4'));
      expect(worker, contains('RejectedExecutionHandler'));
      final snapshot = engine.substring(
        engine.indexOf('fun snapshot(rawOnDone'),
        engine.indexOf('/** Save Offline'),
      );
      expect(snapshot, contains('SnapshotWorker.submit('));
      expect(snapshot, isNot(contains('Thread {')));
    });

    test('a rejected capture recycles its bitmap and answers null', () {
      final snapshot = engine.substring(
        engine.indexOf('fun snapshot(rawOnDone'),
        engine.indexOf('/** Save Offline'),
      );
      expect(snapshot, contains('onRejected = {'));
      expect(snapshot, contains('if (!bmp.isRecycled) bmp.recycle()'));
      // OX-224: the worker never recycles the caller's bitmap, only its scaled copy.
      expect(worker, contains('small.recycle()'));
      expect(worker, isNot(contains('bmp.recycle()')));
    });

    test(
      'the watchdog sends a slow notice and never reloads or fails the load',
      () {
        expect(
          tabs,
          contains(
            'emit(mapOf("type" to "slow", "tabId" to tab.id, "nav" to seq))',
          ),
        );
        expect(tabs, isNot(contains('tab.page?.reload()')));
        expect(tabs, isNot(contains('restart(tab, "watchdog")')));
      },
    );

    test('the page-script gate waits for both extensions, each with its own deadline', () {
      expect(pageScripts, contains('fun gate(action: () -> Unit) {'));
      expect(pageScripts, contains('rules.whenReady(step)'));
      expect(pageScripts, contains('tweaks.whenReady(step)'));
      expect(pageScripts, contains('READY_TIMEOUT_MS = 2000L'));
      expect(pageScripts, isNot(contains('gateHandler')));
    });

    test(
      'the switcher snapshot after a load is taken once, by WebViewProvider',
      () {
        expect(screen, isNot(contains('ThumbnailStore.capture(manager, tab)')));
        expect(screen, contains('manager.onPageFinished?.call(tab.id);'));
      },
    );
  });
}
