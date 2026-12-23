// 16 Dec 2026: Downloads manager. Pure logic (kinds, formatting, speed/ETA, library entries), the Tor gate
// in DownloadStarter, and the screen: empty state, active card, completed ⋮ menu, filters, delete.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/download_item.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/download_settings_screen.dart';
import 'package:oxide_browser/screens/downloads_screen.dart';
import 'package:oxide_browser/services/download_starter.dart';

const _platform = MethodChannel('org.oxide.browser/platform');

final List<String> _calls = [];
Map<String, dynamic> _statusReply = {'ok': true, 'jobs': <Object>[]};

void _mockChannels({List<Map<String, dynamic>> jobs = const []}) {
  _calls.clear();
  _statusReply = {'ok': true, 'jobs': jobs};
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_platform, (call) async {
    _calls.add(call.method);
    switch (call.method) {
      case 'downloadStatus':
        return _statusReply;
      case 'downloadStorage':
        return {
          'ok': true,
          'free': 10 * 1024 * 1024 * 1024,
          'total': 128 * 1024 * 1024 * 1024
        };
      case 'downloadThumb':
        return {'ok': false, 'reason': 'no_thumb'};
      case 'downloadDelete':
      case 'downloadCancel':
        return {'ok': true};
    }
    return <String, Object?>{'ok': false, 'available': false, 'status': 'off'};
  });
  for (final name in const [
    'org.oxide.browser/shield_events',
    'org.oxide.browser/tor_events',
    'org.oxide.browser/permission_events',
    'org.oxide.browser/gecko',
    'org.oxide.browser/gecko_events',
  ]) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
      return <String, Object?>{
        'ok': false,
        'available': false,
        'status': 'off'
      };
    });
  }
  messenger.setMockStreamHandler(
    const EventChannel('org.oxide.browser/addon_events'),
    MockStreamHandler.inline(onListen: (args, events) {}, onCancel: (args) {}),
  );
}

Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _pumpScreen(WidgetTester tester, Widget page,
    {Map<String, Object> prefs = const {}}) async {
  SharedPreferences.setMockInitialValues(prefs);
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(ProviderScope(child: MaterialApp(home: page)));
  await _settle(tester);
}

/// Unmounts the tree so the state's polling timer (if any) is cancelled before the test ends.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

String _libraryJson(List<Map<String, Object>> items) => jsonEncode(items);

void main() {
  group('download kinds and domains', () {
    test('kind comes from the extension, case-insensitively', () {
      expect(downloadKindFor('photo.JPG'), DownloadKind.image);
      expect(downloadKindFor('clip.webm'), DownloadKind.video);
      expect(downloadKindFor('report.pdf'), DownloadKind.document);
      expect(downloadKindFor('app-release.apk'), DownloadKind.apk);
      expect(downloadKindFor('archive.zip'), DownloadKind.other);
      expect(downloadKindFor('README'), DownloadKind.other);
      expect(downloadKindFor('trailing.'), DownloadKind.other);
    });

    test('card icons follow the kind', () {
      expect(downloadKindIcon(DownloadKind.image), 'image');
      expect(downloadKindIcon(DownloadKind.video), 'film');
      expect(downloadKindIcon(DownloadKind.apk), 'package');
      expect(downloadKindIcon(DownloadKind.other), 'file');
    });

    test('source domain drops www and keeps the rest', () {
      expect(
          downloadDomainFor('https://www.example.com/a/b.zip'), 'example.com');
      expect(downloadDomainFor('https://cdn.example.org/x'), 'cdn.example.org');
      expect(downloadDomainFor('not a url'), 'not a url');
    });
  });

  group('formatting', () {
    test('bytes, speed, and ETA', () {
      expect(formatBytes(512), '512 B');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(4 * 1024 * 1024), '4.0 MB');
      expect(formatBytes(250 * 1024 * 1024), '250 MB');
      expect(formatBytes(-1), 'Unknown size');
      expect(formatSpeed(0), '0 B/s');
      expect(formatSpeed(2 * 1024 * 1024), '2.0 MB/s');
      expect(formatEta(const Duration(seconds: 45)), '45s');
      expect(formatEta(const Duration(seconds: 190)), '3m 10s');
      expect(formatEta(const Duration(seconds: 3720)), '1h 2m');
    });
  });

  group('TransferMeter', () {
    test(
        'first sample has no speed; later samples smooth toward the measured rate',
        () {
      final meter = TransferMeter();
      final t0 = DateTime(2026, 12, 16, 10);
      expect(meter.update(1, 0, t0), 0);
      final first = meter.update(1, 1000, t0.add(const Duration(seconds: 1)));
      expect(first, closeTo(1000, 0.001));
      final second = meter.update(1, 1000, t0.add(const Duration(seconds: 2)));
      expect(second, lessThan(first));
      expect(second, closeTo(700, 0.001));
    });

    test('a byte count that goes down (restart) resets the speed', () {
      final meter = TransferMeter();
      final t0 = DateTime(2026, 12, 16, 10);
      meter.update(2, 5000, t0);
      meter.update(2, 9000, t0.add(const Duration(seconds: 1)));
      expect(meter.speedOf(2), greaterThan(0));
      expect(meter.update(2, 100, t0.add(const Duration(seconds: 2))), 0);
    });

    test('ETA needs a known total, a speed, and bytes still to come', () {
      expect(TransferMeter.eta(total: -1, downloaded: 10, speed: 5), isNull);
      expect(TransferMeter.eta(total: 100, downloaded: 10, speed: 0), isNull);
      expect(TransferMeter.eta(total: 100, downloaded: 100, speed: 5), isNull);
      expect(TransferMeter.eta(total: 100, downloaded: 50, speed: 10),
          const Duration(seconds: 5));
    });
  });

  group('DownloadItem library entries', () {
    test('round-trips through JSON', () {
      const item = DownloadItem(
        fileName: 'a.png',
        savedUri: 'content://media/external/downloads/1',
        url: 'https://example.com/a.png',
        viaTor: true,
        sizeBytes: 2048,
        completedAtMs: 1000,
      );
      final back = DownloadItem.fromJson(
          jsonDecode(jsonEncode(item.toJson())) as Map<String, dynamic>);
      expect(back?.fileName, 'a.png');
      expect(back?.savedUri, item.savedUri);
      expect(back?.viaTor, isTrue);
      expect(back?.sizeBytes, 2048);
      expect(back?.kind, DownloadKind.image);
    });

    test('an entry without a name or URI is dropped, not shown', () {
      expect(DownloadItem.fromJson({'fileName': '', 'savedUri': 'x'}), isNull);
      expect(DownloadItem.fromJson({'fileName': 'a.zip'}), isNull);
    });
  });

  group('Tor gate in DownloadStarter', () {
    final onSettings = const SettingsState()
        .copyWith(askWhereToSave: false, downloadLocation: '');
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_platform, (call) async {
        calls.add(call);
        return {'ok': true, 'id': 1};
      });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_platform, null);
    });

    test('a Tor tab download asks the engine to use Tor', () async {
      final r = await DownloadStarter.start(
        settings: onSettings,
        url: 'https://example.com/a.zip',
        viaTor: true,
      );
      expect(r.started, isTrue);
      expect(calls.single.method, 'downloadEnqueue');
      expect((calls.single.arguments as Map)['viaTor'], isTrue);
    });

    test(
        'with the toggle off, a Tor tab download is refused and never reaches the engine',
        () async {
      final off = onSettings.copyWith(downloadViaTor: false);
      final r = await DownloadStarter.start(
          settings: off, url: 'https://example.com/a.zip', viaTor: true);
      expect(r.started, isFalse);
      expect(r.message, contains('Route Tor Tab Downloads Through Tor Proxy'));
      expect(calls, isEmpty);
    });

    test('a normal download is not affected by the Tor toggle', () async {
      final off = onSettings.copyWith(downloadViaTor: false);
      final r = await DownloadStarter.start(
          settings: off, url: 'https://example.com/a.zip');
      expect(r.started, isTrue);
      expect((calls.single.arguments as Map)['viaTor'], isFalse);
    });

    test('when Tor is not connected the engine refuses and the user sees why',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_platform, (call) async {
        return {'ok': false, 'reason': 'tor_not_connected'};
      });
      final r = await DownloadStarter.start(
          settings: onSettings, url: 'https://example.com/a.zip', viaTor: true);
      expect(r.started, isFalse);
      expect(r.message, 'Tor is not connected. The download was not started.');
    });

    test('the default setting routes Tor tab downloads through Tor', () {
      expect(const SettingsState().downloadViaTor, isTrue);
    });
  });

  group('Downloads screen', () {
    testWidgets(
        'empty state: header, storage line, chips, and Paste Link to Download',
        (tester) async {
      _mockChannels();
      await _pumpScreen(tester, const DownloadsScreen());
      expect(find.text('Downloads'), findsOneWidget);
      expect(find.text('Paste URL'), findsOneWidget);
      expect(
          find.textContaining('Free space · Downloads/Oxide'), findsOneWidget);
      expect(find.textContaining('free of'), findsOneWidget);
      for (final label in [
        'All',
        'Active',
        'Images',
        'Videos',
        'Documents',
        'APKs'
      ]) {
        expect(find.widgetWithText(ChoiceChip, label), findsOneWidget);
      }
      expect(find.text('No downloads yet'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Paste Link to Download'),
          findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('the ⚙️ button opens Download Settings with the Tor toggle',
        (tester) async {
      _mockChannels();
      await _pumpScreen(tester, const DownloadsScreen());
      await tester.tap(find.byTooltip('Download settings'));
      await _settle(tester, 10);
      expect(find.byType(DownloadSettingsScreen), findsOneWidget);
      expect(find.text('Route Tor Tab Downloads Through Tor Proxy'),
          findsOneWidget);
      expect(find.text('Ask Where to Save Each File'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets(
        'an active transfer shows progress, the byte count, and Pause, Cancel',
        (tester) async {
      _mockChannels(jobs: [
        {
          'id': 7,
          'fileName': 'movie.mp4',
          'url': 'https://video.example.com/movie.mp4',
          'status': 'paused',
          'error': null,
          'downloaded': 1024 * 1024,
          'total': 4 * 1024 * 1024,
          'resumable': true,
          'savedTo': null,
          'savedUri': null,
          'viaTor': false,
        },
      ]);
      await _pumpScreen(tester, const DownloadsScreen());
      expect(find.text('movie.mp4'), findsOneWidget);
      expect(find.text('Paused · 25% · 1.0 MB of 4.0 MB'), findsOneWidget);
      expect(find.text('Resume'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsWidgets);
      await _unmount(tester);
    });

    testWidgets(
        'a completed file shows its source domain and a ⋮ menu with the five actions',
        (tester) async {
      _mockChannels();
      final item = _libraryJson([
        {
          'fileName': 'photo.jpg',
          'savedUri': 'content://media/external/downloads/42',
          'url': 'https://www.example.com/photo.jpg',
          'viaTor': false,
          'sizeBytes': 2 * 1024 * 1024,
          'completedAtMs': 1000,
        },
      ]);
      await _pumpScreen(tester, const DownloadsScreen(),
          prefs: {'downloads_library_v1': item});
      expect(find.text('photo.jpg'), findsOneWidget);
      expect(find.text('2.0 MB · example.com'), findsOneWidget);
      await tester.tap(find.byTooltip('More'));
      await _settle(tester, 4);
      for (final label in [
        'Open',
        'Share',
        'Copy Source URL',
        'SHA-256 Checksum',
        'Delete'
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      await tester.tapAt(const Offset(4, 4));
      await _settle(tester, 4);
      await _unmount(tester);
    });

    testWidgets(
        'the Videos chip hides an image and says so when nothing matches',
        (tester) async {
      _mockChannels();
      final item = _libraryJson([
        {
          'fileName': 'photo.jpg',
          'savedUri': 'content://media/external/downloads/42',
          'url': '',
          'viaTor': false,
          'sizeBytes': 10,
          'completedAtMs': 1000,
        },
      ]);
      await _pumpScreen(tester, const DownloadsScreen(),
          prefs: {'downloads_library_v1': item});
      expect(find.text('photo.jpg'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Videos'));
      await _settle(tester, 4);
      expect(find.text('photo.jpg'), findsNothing);
      expect(find.text('No Videos downloads'), findsOneWidget);
      await _unmount(tester);
    });

    testWidgets('Paste URL opens the paste dialog', (tester) async {
      _mockChannels();
      await _pumpScreen(tester, const DownloadsScreen());
      await tester.tap(find.text('Paste URL'));
      await _settle(tester, 4);
      expect(find.widgetWithText(AlertDialog, 'Paste Link to Download'),
          findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _settle(tester, 4);
      await _unmount(tester);
    });

    testWidgets(
        'Delete asks first, then removes the file and its library entry',
        (tester) async {
      _mockChannels();
      final item = _libraryJson([
        {
          'fileName': 'notes.pdf',
          'savedUri': 'content://media/external/downloads/9',
          'url': '',
          'viaTor': false,
          'sizeBytes': 100,
          'completedAtMs': 1000,
        },
      ]);
      await _pumpScreen(tester, const DownloadsScreen(),
          prefs: {'downloads_library_v1': item});
      await tester.tap(find.byTooltip('More'));
      await _settle(tester, 12);
      await tester.tap(find.text('Delete'));
      await _settle(tester, 12);
      expect(find.text('Delete this file?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Delete'));
      await _settle(tester, 8);
      expect(_calls, contains('downloadDelete'));
      expect(find.text('notes.pdf'), findsNothing);
      expect(find.text('No downloads yet'), findsOneWidget);
      final saved = await DataStoreReader.library();
      expect(saved, isEmpty);
      await _unmount(tester);
    });
  });
}

/// Reads the library key the screen writes, without reaching into private store code.
class DataStoreReader {
  static Future<List<Object?>> library() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('downloads_library_v1');
    return raw == null ? [] : (jsonDecode(raw) as List);
  }
}
