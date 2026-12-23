// 16 Dec 2026: downloads that the app started are remembered. After a restart they show as Interrupted
// (with Retry and Remove) instead of disappearing. Failed jobs get Retry too.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/download_item.dart';
import 'package:oxide_browser/screens/downloads_screen.dart';

const _platform = MethodChannel('org.oxide.browser/platform');

final List<String> _calls = [];

void _mock({List<Map<String, dynamic>> jobs = const []}) {
  _calls.clear();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_platform, (call) async {
    _calls.add(call.method);
    switch (call.method) {
      case 'downloadStatus':
        return {'ok': true, 'jobs': jobs};
      case 'downloadStorage':
        return {
          'ok': true,
          'free': 10 * 1024 * 1024 * 1024,
          'total': 128 * 1024 * 1024 * 1024,
        };
      case 'downloadThumb':
        return {'ok': false};
      case 'downloadCancel':
      case 'downloadDelete':
        return {'ok': true};
    }
    return <String, Object?>{'ok': false, 'available': false, 'status': 'off'};
  });
}

Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _pump(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    const ProviderScope(child: MaterialApp(home: DownloadsScreen())),
  );
  await _settle(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

Future<List<Object?>> _savedLive() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString('downloads_live_v1');
  return raw == null ? [] : (jsonDecode(raw) as List);
}

Map<String, dynamic> _job({
  required int id,
  required String status,
  String fileName = 'report.pdf',
  String url = 'https://example.com/report.pdf',
  String? error,
  bool viaTor = false,
}) => {
  'id': id,
  'fileName': fileName,
  'url': url,
  'status': status,
  'error': error,
  'downloaded': 0,
  'total': 1024,
  'resumable': false,
  'savedTo': null,
  'savedUri': null,
  'viaTor': viaTor,
};

String _entry(String url, String name, {bool tor = false}) =>
    jsonEncode(LiveEntry(url: url, fileName: name, viaTor: tor).toJson());

void main() {
  group('reconcileLive', () {
    const a = LiveEntry(
      url: 'https://a.test/x.zip',
      fileName: 'x.zip',
      viaTor: false,
    );
    const b = LiveEntry(
      url: 'https://b.test/y.pdf',
      fileName: 'y.pdf',
      viaTor: true,
    );

    test('an entry with no native job is interrupted and kept', () {
      final r = reconcileLive([a], []);
      expect(r.interrupted.single.same(a), isTrue);
      expect(r.stored.single.same(a), isTrue);
    });

    test('an entry whose job is still running is kept and not interrupted', () {
      final r = reconcileLive(
        [a],
        [_job(id: 1, status: 'running', url: a.url, fileName: a.fileName)],
      );
      expect(r.interrupted, isEmpty);
      expect(r.stored.single.same(a), isTrue);
    });

    test('paused and waiting-for-Wi-Fi jobs keep their entry too', () {
      for (final status in ['paused', 'waiting_wifi', 'pending']) {
        final r = reconcileLive(
          [a],
          [_job(id: 2, status: status, url: a.url, fileName: a.fileName)],
        );
        expect(r.interrupted, isEmpty, reason: status);
        expect(r.stored, hasLength(1), reason: status);
      }
    });

    test('a finished, failed, or cancelled job drops its entry (its own card or the library shows it)', () {
      for (final status in ['done', 'failed', 'cancelled']) {
        // OX-180: viaTor is part of a live entry's identity, so the job must be
        // on the same route as entry b (Tor) to claim it.
        final r = reconcileLive(
          [b],
          [
            _job(
              id: 3,
              status: status,
              url: b.url,
              fileName: b.fileName,
              viaTor: b.viaTor,
            ),
          ],
        );
        expect(r.stored, isEmpty, reason: status);
        expect(r.interrupted, isEmpty, reason: status);
      }
      // OX-180: a finished direct job never drops a Tor entry; it stays
      // interrupted so Retry cannot silently switch it to a direct download.
      final mismatched = reconcileLive(
        [b],
        [_job(id: 3, status: 'done', url: b.url, fileName: b.fileName)],
      );
      expect(mismatched.stored.single.same(b), isTrue);
      expect(mismatched.interrupted.single.same(b), isTrue);
    });

    test('matching uses URL and name together', () {
      final r = reconcileLive(
        [a],
        [_job(id: 4, status: 'running', url: a.url, fileName: 'other.zip')],
      );
      expect(r.interrupted.single.same(a), isTrue);
    });
  });

  group('LiveEntry storage', () {
    test('round-trips through JSON and drops corrupt entries', () {
      const e = LiveEntry(
        url: 'https://a.test/x.zip',
        fileName: 'x.zip',
        viaTor: true,
      );
      final back = LiveEntry.fromJson(
        jsonDecode(jsonEncode(e.toJson())) as Map<String, dynamic>,
      );
      expect(back?.same(e), isTrue);
      expect(back?.viaTor, isTrue);
      expect(LiveEntry.fromJson({'url': '', 'fileName': 'x'}), isNull);
      expect(
        LiveEntry.fromJson({'url': 'https://a.test', 'fileName': 3}),
        isNull,
      );
    });

    test('addLive does not add the same download twice', () {
      const e = LiveEntry(
        url: 'https://a.test/x.zip',
        fileName: 'x.zip',
        viaTor: false,
      );
      final once = addLive(const [], e);
      expect(addLive(once, e), hasLength(1));
    });
  });

  group('Downloads screen: interrupted and failed', () {
    testWidgets(
      'a saved download with no native job shows as Interrupted, with Retry and Remove',
      (tester) async {
        _mock();
        await _pump(
          tester,
          prefs: {
            'downloads_live_v1': '[${_entry('https://a.test/x.zip', 'x.zip')}]',
          },
        );
        expect(find.text('x.zip'), findsOneWidget);
        expect(
          find.text('Interrupted. Retry to download it again.'),
          findsOneWidget,
        );
        expect(find.text('Retry'), findsOneWidget);
        expect(find.text('Remove'), findsOneWidget);
        await _unmount(tester);
      },
    );

    testWidgets('Remove on an interrupted download forgets it for good', (
      tester,
    ) async {
      _mock();
      await _pump(
        tester,
        prefs: {
          'downloads_live_v1': '[${_entry('https://a.test/x.zip', 'x.zip')}]',
        },
      );
      await tester.tap(find.text('Remove'));
      await _settle(tester, 8);
      expect(find.text('x.zip'), findsNothing);
      expect(await _savedLive(), isEmpty);
      await _unmount(tester);
    });

    testWidgets(
      'a failed job shows Retry and Remove, and the reason in plain words',
      (tester) async {
        _mock(
          jobs: [_job(id: 9, status: 'failed', error: 'http_404')],
        );
        await _pump(tester);
        // The expanded download error table (OX-128 native codes) spells the
        // status out as HTTP; the reason is still shown in plain words.
        expect(
          find.text('Failed: the server returned HTTP 404'),
          findsOneWidget,
        );
        expect(find.text('Retry'), findsOneWidget);
        expect(find.text('Remove'), findsOneWidget);
        await _unmount(tester);
      },
    );

    testWidgets(
      'cancelling a running transfer forgets it, so it does not come back as Interrupted',
      (tester) async {
        final running = _job(
          id: 5,
          status: 'running',
          url: 'https://a.test/x.zip',
          fileName: 'x.zip',
        );
        running['downloaded'] = 512;
        running['total'] = 1024;
        _mock(jobs: [running]);
        await _pump(
          tester,
          prefs: {
            'downloads_live_v1': '[${_entry('https://a.test/x.zip', 'x.zip')}]',
          },
        );
        expect(
          find.text('Interrupted. Retry to download it again.'),
          findsNothing,
        );
        await tester.tap(find.text('Cancel'));
        await _settle(tester, 8);
        expect(_calls, contains('downloadCancel'));
        expect(await _savedLive(), isEmpty);
        await _unmount(tester);
      },
    );
  });
}
