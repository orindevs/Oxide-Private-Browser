// Media playlist offline downloads + VirusTotal quarantine before save.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/download_item.dart';
import 'package:oxide_browser/screens/downloads_screen.dart';
import 'package:oxide_browser/screens/p2_screens.dart';
import 'package:oxide_browser/services/p2_features.dart';
import 'package:oxide_browser/services/virustotal.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _platform = MethodChannel('org.oxide.browser/platform');

void main() {
  group('media item offline state', () {
    test('json round-trips local + pending fields', () {
      const item = MediaItem(
        'clip.mp4',
        'https://example.com/clip.mp4',
        localUri: 'content://media/external/downloads/7',
        localFileName: 'clip.mp4',
        localSizeBytes: 1234,
        downloadedAtMs: 99,
      );
      final back = MediaItem.fromJson(item.toJson())!;
      expect(back.localUri, item.localUri);
      expect(back.localSizeBytes, 1234);
      expect(back.hasLocalFile, isTrue);
      final pending = item.copyWith(
        clearLocal: true,
        pendingJobId: 42,
        pendingFileName: 'clip.mp4',
        pendingSinceMs: 100,
      );
      final back2 = MediaItem.fromJson(pending.toJson())!;
      expect(back2.hasLocalFile, isFalse);
      expect(back2.pendingJobId, 42);
      expect(back2.downloadPending, isTrue);
    });

    test('crafted localUri / non-http url are rejected', () {
      final crafted = MediaItem.fromJson({
        'title': 'x',
        'url': 'https://example.com/v.mp4',
        'localUri': 'file:///data/data/org.oxide.browser/files/vault',
        'localFileName': 'vault',
      })!;
      // file:// is a legitimate old-Android saved-download shape; native
      // provenance still gates open/delete. Non-file/content schemes drop.
      expect(crafted.localUri, startsWith('file://'));
      final dropped = MediaItem.fromJson({
        'title': 'x',
        'url': 'https://example.com/v.mp4',
        'localUri': 'javascript:alert(1)',
        'localFileName': 'v.mp4',
      })!;
      expect(dropped.hasLocalFile, isFalse);
      expect(dropped.localFileName, isNull);
      expect(
        MediaItem.fromJson({'title': 'x', 'url': 'httpfoo://e.com/v.mp4'}),
        isNull,
      );
      expect(
        MediaItem.fromJson({'title': 'x', 'url': 'https://e.com/v.mp4'}),
        isNotNull,
      );
    });

    test('file name prefers media extension, never invents one', () {
      expect(
        mediaFileNameFor(const MediaItem('My Song', 'https://e.com/a/b.mp3')),
        'b.mp3',
      );
      expect(
        mediaFileNameFor(
          const MediaItem('track.flac', 'https://e.com/stream?id=1'),
        ),
        'track.flac',
      );
      expect(
        mediaFileNameFor(const MediaItem('Watch', 'https://e.com/watch')),
        'watch',
      );
    });
  });

  group('matchMediaDownload', () {
    const pending = MediaItem(
      'clip.mp4',
      'https://example.com/clip.mp4',
      pendingJobId: 42,
      pendingFileName: 'clip.mp4',
      pendingSinceMs: 1000,
    );

    test('exact job id wins; done/quarantined/failed map through', () {
      final done = matchMediaDownload(pending, [
        {
          'id': 41,
          'url': pending.url,
          'fileName': 'clip.mp4',
          'status': 'failed',
          'error': 'http_500',
        },
        {
          'id': 42,
          'url': pending.url,
          'fileName': 'clip.mp4',
          'status': 'done',
          'savedUri': 'content://media/external/downloads/9',
          'total': 2048,
          'downloaded': 2048,
          'viaTor': true,
        },
      ], []);
      expect(done.state, MediaDownloadState.done);
      expect(done.savedUri, endsWith('/9'));
      expect(done.sizeBytes, 2048);
      expect(done.viaTor, isTrue);

      final held = matchMediaDownload(pending, [
        {
          'id': 42,
          'url': pending.url,
          'fileName': 'clip.mp4',
          'status': 'quarantined',
          'vtVerdict': 'unknown',
          'vtMalicious': 0,
          'vtSuspicious': 0,
        },
      ], []);
      expect(held.state, MediaDownloadState.quarantined);
      expect(held.vtVerdict, 'unknown');

      final blocked = matchMediaDownload(pending, [
        {
          'id': 42,
          'url': pending.url,
          'fileName': 'clip.mp4',
          'status': 'failed',
          'error': 'virustotal_malicious',
        },
      ], []);
      expect(blocked.state, MediaDownloadState.failed);
      expect(blocked.error, 'virustotal_malicious');
    });

    test('library fallback only adopts downloads from this attempt', () {
      final old = matchMediaDownload(pending, [], [
        {
          'url': pending.url,
          'fileName': 'clip.mp4',
          'savedUri': 'content://media/external/downloads/1',
          'sizeBytes': 10,
          'completedAtMs': 500,
        },
      ]);
      expect(old.state, MediaDownloadState.none);
      final fresh = matchMediaDownload(pending, [], [
        {
          'url': pending.url,
          'fileName': 'clip.mp4',
          'savedUri': 'content://media/external/downloads/2',
          'sizeBytes': 10,
          'completedAtMs': 1500,
        },
      ]);
      expect(fresh.state, MediaDownloadState.done);
      expect(fresh.savedUri, endsWith('/2'));
    });
  });

  group('quarantine policy', () {
    test('clean releases, malicious blocks, rest hold for consent', () {
      expect(vtQuarantineAction(VtVerdict.clean), VtQuarantineAction.release);
      expect(vtQuarantineAction(VtVerdict.malicious), VtQuarantineAction.block);
      for (final v in [
        VtVerdict.unknown,
        VtVerdict.suspicious,
        VtVerdict.error,
      ]) {
        expect(vtQuarantineAction(v), VtQuarantineAction.holdForConsent);
      }
      expect(vtVerdictFromName('checking'), isNull);
      expect(vtVerdictFromName('unknown'), VtVerdict.unknown);
      expect(vtHeldText(VtVerdict.unknown), contains('not saved'));
    });

    test('quarantined job is live, not interrupted', () {
      const entry = LiveEntry(
        url: 'https://example.com/clip.mp4',
        fileName: 'clip.mp4',
        viaTor: false,
      );
      final r = reconcileLive(
        [entry],
        [
          {
            'url': entry.url,
            'fileName': entry.fileName,
            'viaTor': false,
            'status': 'quarantined',
          },
        ],
      );
      expect(r.interrupted, isEmpty);
      expect(r.stored, [entry]);
    });

    test('error text names the quarantine outcomes', () {
      expect(
        downloadErrorText('virustotal_malicious'),
        contains('blocked and deleted'),
      );
      expect(downloadErrorText('quarantine_declined'), contains('deleted'));
    });
  });

  group('native quarantine wiring (source pins)', () {
    String read(String path) => File(path).readAsStringSync();

    test('engine holds in staging before export, blocks malicious', () {
      final engine = read(
        'android/app/src/main/kotlin/org/oxide/browser/DownloadEngine.kt',
      );
      expect(engine, contains('finishOrQuarantine(ctx, job, staging)'));
      expect(engine, contains('job.status = "quarantined"'));
      expect(engine, contains('markFailed(job, "virustotal_malicious")'));
      // Release only for consent verdicts; checking/malicious cannot pass.
      expect(engine, contains('setOf("unknown", "suspicious", "error")'));
      // Hash-only lookup, direct, no redirect carrying the key, no Tor.
      expect(engine, contains('https://www.virustotal.com/api/v3/files/'));
      expect(engine, contains('Proxy.NO_PROXY'));
      expect(engine, contains('instanceFollowRedirects = false'));
      expect(engine, contains('TorRouteExtension.isTorActive()'));
      expect(engine, contains('malicious >= 3'));
      // Key dropped for Tor jobs and cleared after the check.
      expect(engine, contains('if (proxy == null) vtApiKey'));
      expect(engine, contains('job.vtApiKey = null'));
    });

    test('channel + starter agree, key only when check applies', () {
      final main = read(
        'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
      );
      final platform = read('lib/services/platform_service.dart');
      final starter = read('lib/services/download_starter.dart');
      for (final name in [
        'downloadQuarantineRelease',
        'downloadQuarantineDiscard',
      ]) {
        expect(main, contains('"$name"'));
        expect(platform, contains("'$name'"));
      }
      expect(main, contains('if (viaTor) null else'));
      expect(starter, contains('vtShouldCheck('));
      // Downloads screen no longer warns after saving.
      final downloads = read('lib/screens/downloads_screen.dart');
      expect(downloads, isNot(contains('no quarantine in this flow')));
      expect(downloads, contains("'Save Anyway'"));
    });
  });

  group('playlist offline flow (widget)', () {
    final calls = <MethodCall>[];
    var enqueued = false;
    var released = false;
    var heldMode = false;

    setUp(() {
      calls.clear();
      enqueued = false;
      released = false;
      heldMode = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_platform, (call) async {
            calls.add(call);
            switch (call.method) {
              case 'downloadEnqueue':
                enqueued = true;
                return {'ok': true, 'id': 42};
              case 'downloadQuarantineRelease':
                released = true;
                return {'ok': true};
              case 'downloadStatus':
                if (heldMode && !released) {
                  return {
                    'ok': true,
                    'jobs': [
                      {
                        'id': 42,
                        'url': 'https://example.com/clip.mp4',
                        'fileName': 'clip.mp4',
                        'status': 'quarantined',
                        'vtVerdict': 'unknown',
                        'vtMalicious': 0,
                        'vtSuspicious': 0,
                        'downloaded': 2048,
                        'total': 2048,
                        'viaTor': false,
                      },
                    ],
                  };
                }
                if (enqueued || released) {
                  return {
                    'ok': true,
                    'jobs': [
                      {
                        'id': 42,
                        'url': 'https://example.com/clip.mp4',
                        'fileName': 'clip.mp4',
                        'status': 'done',
                        'savedUri': 'content://media/external/downloads/9',
                        'downloaded': 2048,
                        'total': 2048,
                        'viaTor': false,
                      },
                    ],
                  };
                }
                return {'ok': true, 'jobs': <Object?>[]};
              case 'downloadStorage':
                return {'ok': true, 'free': 1000000, 'total': 2000000};
              default:
                return {'ok': true};
            }
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_platform, null);
    });

    Future<void> pumpPlaylist(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(home: MediaPlaylistScreen(onOpen: (_) {})),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('download stores local file, plays offline, deletes file', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'media_playlist_v1': jsonEncode([
          {'title': 'clip.mp4', 'url': 'https://example.com/clip.mp4'},
        ]),
      });
      await pumpPlaylist(tester);
      expect(find.text('clip.mp4'), findsOneWidget);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Download for offline'));
      await tester.pumpAndSettle();

      final enqueue = calls.firstWhere((c) => c.method == 'downloadEnqueue');
      final args = (enqueue.arguments as Map).cast<String, dynamic>();
      expect(args['url'], 'https://example.com/clip.mp4');
      expect(args['fileName'], 'clip.mp4');
      // VirusTotal off by default: no key leaves Dart.
      expect(args['vtApiKey'], isNull);
      expect(find.textContaining('tap to play offline'), findsOneWidget);
      final stored = await P2Store.media();
      expect(stored.single.localUri, 'content://media/external/downloads/9');
      expect(stored.single.downloadPending, isFalse);

      // Tap plays the local file, not the online link.
      await tester.tap(find.text('clip.mp4'));
      await tester.pumpAndSettle();
      final open = calls.firstWhere((c) => c.method == 'downloadOpen');
      expect(
        (open.arguments as Map)['uri'],
        'content://media/external/downloads/9',
      );

      // Delete the file; the link stays and Download is offered again.
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete downloaded file'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(calls.any((c) => c.method == 'downloadDelete'), isTrue);
      expect((await P2Store.media()).single.hasLocalFile, isFalse);
      expect(find.text('clip.mp4'), findsOneWidget);
    });

    testWidgets('held unknown file asks before saving', (tester) async {
      heldMode = true;
      SharedPreferences.setMockInitialValues({
        'media_playlist_v1': jsonEncode([
          {
            'title': 'clip.mp4',
            'url': 'https://example.com/clip.mp4',
            'pendingJobId': 42,
            'pendingFileName': 'clip.mp4',
            'pendingSinceMs': 1000,
          },
        ]),
      });
      await pumpPlaylist(tester);
      expect(find.textContaining('Held back'), findsOneWidget);
      expect(find.textContaining('tap to play offline'), findsNothing);

      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save anyway'));
      await tester.pumpAndSettle();
      expect(calls.any((c) => c.method == 'downloadQuarantineRelease'), isTrue);
      expect(find.textContaining('tap to play offline'), findsOneWidget);
      expect((await P2Store.media()).single.hasLocalFile, isTrue);
      await tester.pump(const Duration(seconds: 3)); // OxideToast timer
    });

    testWidgets('downloads card offers consent for a held file', (
      tester,
    ) async {
      heldMode = true;
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: DownloadsScreen())),
      );
      await tester.pumpAndSettle();
      expect(find.text('Save Anyway'), findsOneWidget);
      expect(find.text('Delete File'), findsOneWidget);
      expect(find.textContaining('Held back'), findsOneWidget);
    });
  });
}
