import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/media_sniffer.dart';

SniffedMedia item(
  String url, {
  String pageUrl = 'https://site.test/watch',
  SniffedMediaKind kind = SniffedMediaKind.video,
  String format = 'mp4',
  int contentLength = -1,
  int seenAtMs = 0,
}) => SniffedMedia(
  url: url,
  pageUrl: pageUrl,
  kind: kind,
  format: format,
  contentLength: contentLength,
  seenAtMs: seenAtMs,
);

void main() {
  group('MediaSniffer.classify', () {
    test('direct files by extension, query and case ignored', () {
      expect(
        MediaSniffer.classify('https://cdn.test/Movie.MP4?token=1')?.kind,
        SniffedMediaKind.video,
      );
      expect(
        MediaSniffer.classify('https://cdn.test/clip.webm')?.format,
        'webm',
      );
      expect(
        MediaSniffer.classify('https://cdn.test/song.mp3')?.kind,
        SniffedMediaKind.audio,
      );
      expect(MediaSniffer.classify('https://cdn.test/song.m4a')?.format, 'm4a');
      expect(
        MediaSniffer.classify('https://cdn.test/song.ogg')?.kind,
        SniffedMediaKind.audio,
      );
    });

    test('manifests and segments are streams; pages are not media', () {
      final hls = MediaSniffer.classify('https://cdn.test/live/index.m3u8');
      expect(hls?.kind, SniffedMediaKind.stream);
      expect(hls?.format, 'hls');
      expect(
        MediaSniffer.classify('https://cdn.test/manifest.mpd')?.format,
        'dash',
      );
      // Segments are flagged (proof of streaming), never downloadable.
      expect(
        MediaSniffer.classify('https://cdn.test/seg-42.ts')?.format,
        'segment',
      );
      expect(
        MediaSniffer.classify('https://cdn.test/chunk.m4s')?.kind,
        SniffedMediaKind.stream,
      );
      expect(MediaSniffer.classify('https://cdn.test/page.html'), isNull);
    });

    test('wider formats and CDN patterns classify', () {
      expect(MediaSniffer.classify('https://cdn.test/v.mov')?.format, 'mov');
      expect(
        MediaSniffer.classify('https://cdn.test/a.opus')?.kind,
        SniffedMediaKind.audio,
      );
      expect(
        MediaSniffer.classify(
          'https://cdn.test/play',
          contentType: 'video/quicktime',
        )?.format,
        'mov',
      );
      expect(
        MediaSniffer.classify(
          'https://cdn.test/proxy/https://origin.test/movie.mp4/extra',
        )?.format,
        'mp4',
      );
      expect(
        MediaSniffer.classify('https://cdn.test/play?mime=video%2Fwebm')
            ?.format,
        'webm',
      );
      expect(
        MediaSniffer.classify('https://cdn.test/play?format=m3u8')?.format,
        'hls',
      );
      expect(
        MediaSniffer.classify(
          'https://cdn.test/hls/abc/playlist',
          contentType: 'application/octet-stream',
        )?.format,
        'hls',
      );
    });

    test('content type wins; unknown type falls back to extension', () {
      expect(
        MediaSniffer.classify(
          'https://cdn.test/play?id=9',
          contentType: 'video/mp4; codecs="avc1"',
        )?.format,
        'mp4',
      );
      expect(
        MediaSniffer.classify(
          'https://cdn.test/a.ogg',
          contentType: 'video/ogg',
        )?.kind,
        SniffedMediaKind.video,
      );
      expect(
        MediaSniffer.classify(
          'https://cdn.test/a.mp3',
          contentType: 'application/octet-stream',
        )?.format,
        'mp3',
      );
    });
  });

  group('MediaSniffer.isExcluded', () {
    test('onion, YouTube, DRM and non-web URLs are excluded', () {
      expect(MediaSniffer.isExcluded('https://abc.onion/v.mp4'), isTrue);
      expect(
        MediaSniffer.isExcluded(
          'https://cdn.test/v.mp4',
          pageUrl: 'https://abc.onion/watch',
        ),
        isTrue,
      );
      expect(
        MediaSniffer.isExcluded(
          'https://rr1.googlevideo.com/videoplayback',
          pageUrl: 'https://www.youtube.com/watch?v=x',
        ),
        isTrue,
      );
      expect(
        MediaSniffer.isExcluded(
          'https://cdn.test/v.mp4',
          pageUrl: 'https://youtu.be/x',
        ),
        isTrue,
      );
      expect(
        MediaSniffer.isExcluded('https://cdn.test/widevine/license'),
        isTrue,
      );
      expect(MediaSniffer.isExcluded('blob:https://site.test/123'), isTrue);
      expect(
        MediaSniffer.isExcluded(
          'https://cdn.test/v.mp4',
          pageUrl: 'https://site.test/watch',
        ),
        isFalse,
      );
    });
  });

  group('parse / dedupe / filter / sort', () {
    test('parseItems drops excluded, unknown and mismatched items', () {
      final items = MediaSniffer.parseItems([
        {
          'url': 'https://cdn.test/movie.mp4',
          'pageUrl': 'https://site.test/watch',
          'tabId': 7,
          'kind': 'video',
          'format': 'mp4',
          'contentType': 'video/mp4',
          'contentLength': 123,
          'seenAtMs': 5,
        },
        {
          'url': 'https://abc.onion/movie.mp4',
          'pageUrl': 'https://abc.onion/',
          'kind': 'video',
        },
        {'url': 'https://cdn.test/movie.mp4', 'kind': 'audio'}, // mismatch
        {'url': 'https://cdn.test/app.js', 'kind': 'video'},
        'junk',
      ]);
      expect(items, hasLength(1));
      expect(items.single.contentLength, 123);
      expect(items.single.downloadable, isTrue);
      expect(MediaSniffer.parseItems(null), isEmpty);
    });

    test('dedupe merges the richest fields per URL', () {
      final merged = MediaSniffer.dedupe([
        item('https://cdn.test/movie.mp4', seenAtMs: 1),
        item('https://cdn.test/movie.mp4', contentLength: 999, seenAtMs: 2),
        item(
          'https://cdn.test/song.mp3',
          kind: SniffedMediaKind.audio,
          format: 'mp3',
        ),
      ]);
      expect(merged, hasLength(2));
      final movie = merged.firstWhere((i) => i.format == 'mp4');
      expect(movie.contentLength, 999);
      expect(movie.seenAtMs, 2);
    });

    test('dedupe collapses segments, manifest makes them redundant', () {
      final collapsed = MediaSniffer.dedupe([
        item(
          'https://cdn.test/seg-1.ts',
          kind: SniffedMediaKind.stream,
          format: 'segment',
        ),
        item(
          'https://cdn.test/seg-2.ts',
          kind: SniffedMediaKind.stream,
          format: 'segment',
        ),
        item(
          'https://site.test/watch',
          kind: SniffedMediaKind.stream,
          format: 'mse',
        ),
      ]);
      expect(collapsed.map((i) => i.format), containsAll(['segment', 'mse']));
      expect(collapsed, hasLength(2));
      final withManifest = MediaSniffer.dedupe([
        ...collapsed,
        item(
          'https://cdn.test/index.m3u8',
          kind: SniffedMediaKind.stream,
          format: 'hls',
        ),
      ]);
      expect(withManifest.map((i) => i.format), isNot(contains('segment')));
    });

    test('parseItems accepts mse sightings and matchedTab embeds', () {
      final items = MediaSniffer.parseItems([
        {
          'url': 'https://site.test/watch',
          'pageUrl': 'https://site.test/watch',
          'kind': 'stream',
          'format': 'mse',
          'label': 'Streamed video on this page',
        },
        {
          'url': 'https://cdn.test/embed.mp4',
          'pageUrl': 'https://player.embed.test/v/1',
          'kind': 'video',
          'format': 'mp4',
          'matchedTab': true,
        },
      ]);
      expect(items, hasLength(2));
      expect(items.first.downloadable, isFalse);
      expect(items.first.suggestedFileName, 'Streamed video on this page');
      expect(items.first.streamReason, contains('chunks'));
      // Embedded-player find survives the per-page filter via matchedTab.
      expect(
        MediaSniffer.filterForPage(items, 'https://site.test/watch'),
        hasLength(2),
      );
    });

    test('filterForPage matches page host; excluded page yields none', () {
      final items = [
        item('https://cdn.test/a.mp4'),
        item('https://cdn.test/b.mp4', pageUrl: 'https://other.test/watch'),
      ];
      expect(
        MediaSniffer.filterForPage(items, 'https://site.test/other-page'),
        hasLength(1),
      );
      expect(
        MediaSniffer.filterForPage(items, 'https://abc.onion/watch'),
        isEmpty,
      );
      expect(
        MediaSniffer.filterForPage(items, 'https://www.youtube.com/watch?v=x'),
        isEmpty,
      );
    });

    test('sortForDisplay: video, audio, stream; larger first', () {
      final sorted = MediaSniffer.sortForDisplay([
        item(
          'https://cdn.test/index.m3u8',
          kind: SniffedMediaKind.stream,
          format: 'hls',
          contentLength: 10,
        ),
        item('https://cdn.test/small.mp4', contentLength: 10),
        item(
          'https://cdn.test/song.mp3',
          kind: SniffedMediaKind.audio,
          format: 'mp3',
          contentLength: 500,
        ),
        item('https://cdn.test/big.mp4', contentLength: 900),
      ]);
      expect(sorted.map((i) => i.url.split('/').last), [
        'big.mp4',
        'small.mp4',
        'song.mp3',
        'index.m3u8',
      ]);
      expect(sorted.last.downloadable, isFalse);
    });
  });

  group('SniffedMedia', () {
    test('suggestedFileName keeps a good name, adds a missing extension', () {
      expect(
        item('https://cdn.test/My Movie.mp4?x=1').suggestedFileName,
        contains('.mp4'),
      );
      expect(
        item('https://cdn.test/play/12345').suggestedFileName,
        '12345.mp4',
      );
    });

    test('download refuses streams without touching the downloader', () async {
      final result = await MediaSniffer.download(
        item(
          'https://cdn.test/index.m3u8',
          kind: SniffedMediaKind.stream,
          format: 'hls',
        ),
        settings: const SettingsState(),
      );
      expect(result.started, isFalse);
      expect(result.message, contains('streaming playlist'));
    });
  });

  test('node check of the background script passes (skipped without node)', () {
    final node = Process.runSync('which', ['node']);
    if (node.exitCode != 0) {
      markTestSkipped('node not installed');
      return;
    }
    final r = Process.runSync('node', ['tools/media_sniffer_check.js']);
    expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
    expect(r.stdout.toString(), contains('0 failed'));
  });

  test('manifest is private-excluded and non-blocking', () {
    final manifest = File(
      'android/app/src/main/assets/oxide_media_sniffer/manifest.json',
    ).readAsStringSync();
    expect(manifest, contains('"incognito": "not_allowed"'));
    expect(manifest, contains('"webRequest"'));
    expect(manifest, contains('"tabs"'));
    expect(manifest, isNot(contains('webRequestBlocking')));
    final js = File(
      'android/app/src/main/assets/oxide_media_sniffer/background.js',
    ).readAsStringSync();
    expect(js, contains('details.incognito'));
    expect(js, contains('googlevideo.com'));
  });
}
