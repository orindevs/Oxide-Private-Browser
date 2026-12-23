import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/translation_settings_screen.dart';
import 'package:oxide_browser/services/bergamot_translator.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, Object?> rec(
  String type,
  String version,
  String name, {
  String from = 'es',
  String to = 'en',
}) => {
  'fromLang': from,
  'toLang': to,
  'fileType': type,
  'version': version,
  'name': name,
  'attachment': {
    'hash': 'abc$version$type',
    'size': 100,
    'filename': name,
    'location': 'main-workspace/translations-models/$name',
  },
};

void main() {
  test('plan pivots via English', () {
    expect(bergamotPlan('es', 'en'), ['es-en']);
    expect(bergamotPlan('en', 'ar'), ['en-ar']);
    expect(bergamotPlan('es', 'ar'), ['es-en', 'en-ar']);
    expect(bergamotPlan('zh-Hans', 'en'), ['zh-Hans-en']);
    expect(bergamotPlan('en', 'en'), isEmpty);
  });

  test('version compare handles prereleases', () {
    expect(bergamotVersionCompare('2.0', '1.0'), greaterThan(0));
    expect(bergamotVersionCompare('1.0a1', '1.0'), lessThan(0));
    expect(bergamotVersionCompare('1.0a2', '1.0a1'), greaterThan(0));
    expect(bergamotVersionCompare('2.1', '2.1'), 0);
    expect(bergamotVersionCompare('2.10', '2.9'), greaterThan(0));
  });

  test('records parser keeps highest complete same-version pack', () {
    final body = jsonEncode({
      'data': [
        rec('model', '1.0', 'model.old.bin'),
        rec('lex', '1.0', 'lex.old.bin'),
        rec('vocab', '1.0', 'vocab.old.spm'),
        rec('model', '2.0', 'model.esen.bin'),
        rec('lex', '2.0', 'lex.bin'),
        rec('vocab', '2.0', 'vocab.spm'),
      ],
    });
    final packs = parseBergamotRecords(body);
    expect(packs, hasLength(1));
    expect(packs.single.id, 'es-en');
    expect(packs.single.files.map((f) => f.name), [
      'model.esen.bin',
      'lex.bin',
      'vocab.spm',
    ]);
    expect(packs.single.complete, isTrue);
    expect(
      packs.single.files.first.url,
      startsWith('https://firefox-settings-attachments.cdn.mozilla.net/'),
    );
  });

  test('parser never mixes versions or uses unsupported majors', () {
    // 2.0 model without its 2.0 vocab must not borrow the 1.0 vocab;
    // the complete 1.0 pack wins. 3.x (zstd, needs 4.x WASM) is ignored,
    // and prerelease versions do not crash the parser.
    final body = jsonEncode({
      'data': [
        rec('model', '1.0', 'model.1.bin'),
        rec('lex', '1.0', 'lex.1.bin'),
        rec('vocab', '1.0', 'vocab.1.spm'),
        rec('model', '2.0', 'model.2.bin'),
        rec('lex', '2.0', 'lex.2.bin'),
        rec('model', '3.0', 'model.3.bin'),
        rec('lex', '3.0', 'lex.3.bin'),
        rec('vocab', '3.0', 'vocab.3.spm'),
        rec('model', '1.0a1', 'model.a.bin', from: 'fr'),
        rec('lex', '1.0a1', 'lex.a.bin', from: 'fr'),
        rec('vocab', '1.0a1', 'vocab.a.spm', from: 'fr'),
      ],
    });
    final packs = parseBergamotRecords(body);
    final es = packs.singleWhere((p) => p.id == 'es-en');
    expect(es.files.every((f) => f.version == '1.0'), isTrue);
    expect(packs.singleWhere((p) => p.id == 'fr-en').complete, isTrue);
  });

  test('bundled engine is pinned', () {
    expect(BergamotBundledEngine.release, 'v0.6.0');
    expect(BergamotBundledEngine.wasmBytes, 4960506);
    expect(BergamotBundledEngine.wasmSha256, hasLength(64));
    expect(BergamotBundledEngine.maxModelMajor, 2);
  });

  group('pack download', () {
    late Directory root;

    BergamotFile file(String type, String name, List<int> bytes) =>
        BergamotFile(
          fileType: type,
          name: name,
          version: '2.0',
          hash: 'hash-$name',
          size: bytes.length,
          location: 'loc/$name',
        );

    // Deterministic distinct contents per file.
    final contents = <String, List<int>>{
      'model.bin': List.generate(100, (i) => i),
      'lex.bin': List.generate(50, (i) => 200 - i),
      'vocab.spm': List.generate(30, (i) => i * 3),
    };
    BergamotPack pack() => BergamotPack('es', 'en', [
      file('model', 'model.bin', contents['model.bin']!),
      file('lex', 'lex.bin', contents['lex.bin']!),
      file('vocab', 'vocab.spm', contents['vocab.spm']!),
    ]);

    Stream<List<int>> chunks(List<int> bytes, [int size = 10]) =>
        Stream.fromIterable([
          for (var i = 0; i < bytes.length; i += size)
            bytes.sublist(i, i + size > bytes.length ? bytes.length : i + size),
        ]);

    /// Fake CDN: serves [contents] by file name, honoring Range with 206
    /// unless [honorRange] is false (then 200 from byte 0).
    BergamotStreamFetcher serve({
      bool honorRange = true,
      List<(String, int?)>? requests,
    }) {
      return (uri, {rangeStart}) async {
        final name = uri.pathSegments.last;
        requests?.add((name, rangeStart));
        final bytes = contents[name]!;
        if (honorRange && rangeStart != null && rangeStart > 0) {
          return BergamotStreamResponse(
            statusCode: 206,
            body: chunks(bytes.sublist(rangeStart)),
            headers: {
              'content-range':
                  'bytes $rangeStart-${bytes.length - 1}/${bytes.length}',
            },
          );
        }
        return BergamotStreamResponse(statusCode: 200, body: chunks(bytes));
      };
    }

    File inPack(String name) => File('${root.path}/es-en/$name');

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      BergamotModelManager.clearCatalogCache();
      root = await Directory.systemTemp.createTemp('bergamot_test_');
    });

    tearDown(() async {
      BergamotModelManager.clearCatalogCache();
      if (await root.exists()) await root.delete(recursive: true);
    });

    test('streams to .part, reports progress, renames, keeps hash', () async {
      final manager = BergamotModelManager(streamFetcher: serve(), root: root);
      final progress = <BergamotDownloadProgress>[];
      await manager.download(pack(), onProgress: progress.add);

      for (final entry in contents.entries) {
        expect(await inPack(entry.key).readAsBytes(), entry.value);
        expect(await inPack('${entry.key}.part').exists(), isFalse);
      }
      final meta = jsonDecode(
        await inPack('pack.json').readAsString(),
      ) as Map<String, dynamic>;
      expect(meta['pair'], 'es-en');
      expect(meta['version'], '2.0');
      expect(
        (meta['files'] as List).map((f) => (f as Map)['hash']),
        containsAll(['hash-model.bin', 'hash-lex.bin', 'hash-vocab.spm']),
      );
      expect(await manager.isInstalled('es-en'), isTrue);

      expect(progress.first.bytesDone, 0);
      expect(progress.last.bytesDone, 180);
      expect(progress.last.totalBytes, 180);
      expect(progress.last.percent, 100);
      expect(progress.last.fraction, 1);
      for (var i = 1; i < progress.length; i++) {
        expect(
          progress[i].bytesDone,
          greaterThanOrEqualTo(progress[i - 1].bytesDone),
        );
      }
    });

    test('failure keeps .part files; retry resumes with Range', () async {
      Future<BergamotStreamResponse> failing(Uri uri, {int? rangeStart}) async {
        final name = uri.pathSegments.last;
        if (name == 'model.bin') {
          return BergamotStreamResponse(
            statusCode: 200,
            body: () async* {
              yield contents[name]!.sublist(0, 40);
              // Let the sibling files finish before this one dies.
              await Future<void>.delayed(const Duration(milliseconds: 50));
              throw StateError('connection reset');
            }(),
          );
        }
        return serve()(uri, rangeStart: rangeStart);
      }

      final manager = BergamotModelManager(streamFetcher: failing, root: root);
      await expectLater(manager.download(pack()), throwsStateError);
      // Nothing half-installed, but every .part survives for resume.
      expect(await inPack('model.bin').exists(), isFalse);
      expect(await inPack('pack.json').exists(), isFalse);
      expect(await manager.isInstalled('es-en'), isFalse);
      expect(await inPack('model.bin.part').length(), 40);
      expect(await inPack('lex.bin.part').length(), 50);
      expect(await inPack('vocab.spm.part').length(), 30);

      final requests = <(String, int?)>[];
      final retry = BergamotModelManager(
        streamFetcher: serve(requests: requests),
        root: root,
      );
      final progress = <BergamotDownloadProgress>[];
      await retry.download(pack(), onProgress: progress.add);
      // Only the incomplete file is refetched, resuming at byte 40;
      // complete .part files are not requested again.
      expect(requests, [('model.bin', 40)]);
      expect(progress.first.bytesDone, 120); // resumed bytes counted
      expect(await inPack('model.bin').readAsBytes(), contents['model.bin']);
      expect(await retry.isInstalled('es-en'), isTrue);
    });

    test('200 answer to a Range request restarts that file', () async {
      await Directory('${root.path}/es-en').create(recursive: true);
      await inPack('model.bin.part').writeAsBytes(List.filled(40, 0xFF));
      final requests = <(String, int?)>[];
      final manager = BergamotModelManager(
        streamFetcher: serve(honorRange: false, requests: requests),
        root: root,
      );
      await manager.download(pack());
      expect(requests, contains(('model.bin', 40)));
      // Full body replaced the garbage prefix instead of appending to it.
      expect(await inPack('model.bin').readAsBytes(), contents['model.bin']);
    });

    test('416 discards the .part and restarts fresh', () async {
      await Directory('${root.path}/es-en').create(recursive: true);
      await inPack('model.bin.part').writeAsBytes(List.filled(40, 0xFF));
      var modelRequests = 0;
      Future<BergamotStreamResponse> fetcher(Uri uri, {int? rangeStart}) async {
        if (uri.pathSegments.last == 'model.bin' && modelRequests++ == 0) {
          expect(rangeStart, 40);
          return const BergamotStreamResponse(
            statusCode: 416,
            body: Stream.empty(),
            headers: {'content-range': 'bytes */100'},
          );
        }
        return serve()(uri, rangeStart: rangeStart);
      }

      final manager = BergamotModelManager(streamFetcher: fetcher, root: root);
      await manager.download(pack());
      expect(modelRequests, 2);
      expect(await inPack('model.bin').readAsBytes(), contents['model.bin']);
    });

    test('cancel aborts, keeps .part, does not install', () async {
      var aborted = false;
      Future<BergamotStreamResponse> fetcher(Uri uri, {int? rangeStart}) async {
        final name = uri.pathSegments.last;
        if (name == 'model.bin') {
          final controller = StreamController<List<int>>(onListen: () {});
          // Emit a prefix, then stall forever until cancelled.
          scheduleMicrotask(
            () => controller.add(contents[name]!.sublist(0, 40)),
          );
          return BergamotStreamResponse(
            statusCode: 200,
            body: controller.stream,
            abort: () => aborted = true,
          );
        }
        return serve()(uri, rangeStart: rangeStart);
      }

      final manager = BergamotModelManager(streamFetcher: fetcher, root: root);
      final token = BergamotCancelToken();
      final future = manager.download(pack(), cancelToken: token);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      token.cancel();
      await expectLater(
        future.timeout(const Duration(seconds: 5)),
        throwsA(isA<BergamotDownloadCancelled>()),
      );
      expect(aborted, isTrue);
      expect(await inPack('model.bin.part').length(), 40);
      expect(await inPack('pack.json').exists(), isFalse);
      expect(await manager.isInstalled('es-en'), isFalse);
    });

    test('short read fails size verify and keeps .part', () async {
      Future<BergamotStreamResponse> fetcher(Uri uri, {int? rangeStart}) async {
        final name = uri.pathSegments.last;
        if (name == 'model.bin') {
          return BergamotStreamResponse(
            statusCode: 200,
            body: chunks(contents[name]!.sublist(0, 60)),
          );
        }
        return serve()(uri, rangeStart: rangeStart);
      }

      final manager = BergamotModelManager(streamFetcher: fetcher, root: root);
      await expectLater(
        manager.download(pack()),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Size mismatch'),
          ),
        ),
      );
      expect(await inPack('model.bin.part').length(), 60);
      expect(await inPack('model.bin').exists(), isFalse);
      expect(await manager.isInstalled('es-en'), isFalse);
    });

    test('oversize body is rejected and its .part discarded', () async {
      Future<BergamotStreamResponse> fetcher(Uri uri, {int? rangeStart}) async {
        final name = uri.pathSegments.last;
        if (name == 'model.bin') {
          return BergamotStreamResponse(
            statusCode: 200,
            body: chunks([...contents[name]!, 1, 2, 3]),
          );
        }
        return serve()(uri, rangeStart: rangeStart);
      }

      final manager = BergamotModelManager(streamFetcher: fetcher, root: root);
      await expectLater(manager.download(pack()), throwsStateError);
      expect(await inPack('model.bin.part').exists(), isFalse);
      expect(await manager.isInstalled('es-en'), isFalse);
    });

    test('files download in parallel, bounded at 4', () async {
      final gate = Completer<void>();
      var started = 0;
      var maxStartedBeforeRelease = 0;
      Future<BergamotStreamResponse> fetcher(Uri uri, {int? rangeStart}) async {
        started++;
        return BergamotStreamResponse(
          statusCode: 200,
          body: () async* {
            await gate.future;
            yield List.filled(10, 7);
          }(),
        );
      }

      final bigPack = BergamotPack('es', 'en', [
        for (var i = 0; i < 6; i++)
          file('vocab', 'f$i.bin', List.filled(10, 7)),
      ]);
      final manager = BergamotModelManager(streamFetcher: fetcher, root: root);
      final future = manager.download(bigPack);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      maxStartedBeforeRelease = started;
      expect(maxStartedBeforeRelease, 4); // parallel, but bounded
      // Same pack twice at once is refused.
      await expectLater(manager.download(bigPack), throwsStateError);
      gate.complete();
      await future;
      expect(started, 6);
      expect(await manager.isInstalled('es-en'), isTrue);
    });

    test('legacy whole-body fetcher still works and resumes', () async {
      await Directory('${root.path}/es-en').create(recursive: true);
      await inPack('model.bin.part')
          .writeAsBytes(contents['model.bin']!.sublist(0, 40));
      final manager = BergamotModelManager(
        fetcher: (uri) async => contents[uri.pathSegments.last]!,
        root: root,
      );
      await manager.download(pack());
      expect(await inPack('model.bin').readAsBytes(), contents['model.bin']);
    });

    test('catalog is cached for the session; failures are not', () async {
      final body = jsonEncode({
        'data': [
          rec('model', '2.0', 'model.bin'),
          rec('lex', '2.0', 'lex.bin'),
          rec('vocab', '2.0', 'vocab.spm'),
        ],
      });
      var fetches = 0;
      Future<BergamotStreamResponse> fetcher(Uri uri, {int? rangeStart}) async {
        fetches++;
        return BergamotStreamResponse(
          statusCode: 200,
          body: Stream.value(utf8.encode(body)),
        );
      }

      final a = BergamotModelManager(streamFetcher: fetcher, root: root);
      final b = BergamotModelManager(streamFetcher: fetcher, root: root);
      expect((await a.catalog()).single.id, 'es-en');
      expect((await a.catalog()).single.id, 'es-en');
      expect((await b.catalog()).single.id, 'es-en'); // shared session cache
      expect(fetches, 1);
      await a.catalog(forceRefresh: true);
      expect(fetches, 2);

      BergamotModelManager.clearCatalogCache();
      var attempts = 0;
      Future<BergamotStreamResponse> flaky(Uri uri, {int? rangeStart}) async {
        if (attempts++ == 0) throw StateError('offline');
        return fetcher(uri, rangeStart: rangeStart);
      }

      final c = BergamotModelManager(streamFetcher: flaky, root: root);
      await expectLater(c.catalog(), throwsStateError);
      expect((await c.catalog()).single.id, 'es-en');
    });

    test('progress percent/fraction', () {
      const p = BergamotDownloadProgress(
        pair: 'es-en',
        bytesDone: 25,
        totalBytes: 200,
      );
      expect(p.fraction, 0.125);
      expect(p.percent, 12.5);
      const unknown = BergamotDownloadProgress(
        pair: 'es-en',
        bytesDone: 5,
        totalBytes: 0,
      );
      expect(unknown.fraction, isNull);
      expect(unknown.percent, 0);
    });
  });

  testWidgets('settings row shows progress bar, MB text and Cancel', (
    tester,
  ) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    BergamotModelManager.clearCatalogCache();
    addTearDown(BergamotModelManager.clearCatalogCache);
    final root = Directory.systemTemp.createTempSync('bergamot_widget_');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    const mb = 1024 * 1024;
    Map<String, Object?> bigRec(String type, String name) => {
      'fromLang': 'ar',
      'toLang': 'en',
      'fileType': type,
      'version': '2.0',
      'name': name,
      'attachment': {
        'hash': 'h-$name',
        'size': 3 * mb,
        'filename': name,
        'location': 'loc/$name',
      },
    };
    final catalogBody = jsonEncode({
      'data': [
        bigRec('model', 'model.bin'),
        bigRec('lex', 'lex.bin'),
        bigRec('vocab', 'vocab.spm'),
      ],
    });

    Future<BergamotStreamResponse> fetcher(Uri uri, {int? rangeStart}) async {
      if (uri.toString() == BergamotModelManager.recordsUrl) {
        return BergamotStreamResponse(
          statusCode: 200,
          body: Stream.value(utf8.encode(catalogBody)),
        );
      }
      // One MB arrives, then the stream stalls until Cancel.
      final controller = StreamController<List<int>>();
      scheduleMicrotask(() => controller.add(List.filled(mb, 1)));
      return BergamotStreamResponse(statusCode: 200, body: controller.stream);
    }

    final manager = BergamotModelManager(streamFetcher: fetcher, root: root);
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(child: MaterialApp(home: TranslationSettingsScreen(manager: manager))),
    );
    await tester.pump();

    // First row is Arabic -> English. Real file IO advances only while
    // runAsync lets the event loop turn, so interleave it with pumps.
    await tester.tap(find.text('Download').first);
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.textContaining('3.0 / 9.0 MB').evaluate().isNotEmpty) break;
    }

    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(3 * mb / (9 * mb), 0.01)); // 1 MB x 3 files
    expect(find.textContaining('3.0 / 9.0 MB'), findsOneWidget);
    expect(find.textContaining('33%'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
    }
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Cancel'), findsNothing);
    // Partial files kept for resume.
    expect(File('${root.path}/ar-en/model.bin.part').lengthSync(), mb);
    // Let the cancellation toast expire so no timers are left pending.
    await tester.pump(const Duration(seconds: 3));
  });
}
