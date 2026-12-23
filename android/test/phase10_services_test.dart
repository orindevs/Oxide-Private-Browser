import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/download_starter.dart';
import 'package:oxide_browser/services/platform_service.dart';
import 'package:oxide_browser/services/sync_service.dart';
import 'package:oxide_browser/services/thumbnail_store.dart';
import 'package:oxide_browser/services/webview_manager.dart';

const _platform = MethodChannel('org.oxide.browser/platform');
const _gecko = MethodChannel('org.oxide.browser/gecko');

/// Replaces the native side of a channel for one test. [handler] returns the reply for a method name.
void _mock(
  MethodChannel ch,
  Future<Object?> Function(MethodCall call) handler,
) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(ch, handler);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_platform, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_gecko, null);
  });

  group('PlatformService (native bridge)', () {
    test('takeShortcut returns the name when native has one', () async {
      _mock(_platform, (c) async => {'ok': true, 'name': 'burn'});
      expect(await PlatformService.instance.takeShortcut(), 'burn');
    });

    test('takeShortcut returns null when there is no shortcut', () async {
      _mock(_platform, (c) async => {'ok': false, 'name': null});
      expect(await PlatformService.instance.takeShortcut(), isNull);
    });

    test('openCustomTab reports native success and failure', () async {
      _mock(_platform, (c) async => {'ok': true});
      expect(
        await PlatformService.instance.openCustomTab('https://example.com/'),
        isTrue,
      );
      _mock(_platform, (c) async => {'ok': false});
      expect(
        await PlatformService.instance.openCustomTab('https://example.com/'),
        isFalse,
      );
    });

    test(
      'a missing native side is reported as an error, not a crash',
      () async {
        // No handler registered: the channel call fails with MissingPluginException.
        expect(await PlatformService.instance.takeShortcut(), isNull);
        expect(
          await PlatformService.instance.openCustomTab('https://example.com/'),
          isFalse,
        );
        final r = await PlatformService.instance.downloadSha256(1);
        expect(r['ok'], isFalse);
        expect(r['reason'], 'missing_plugin');
      },
    );
  });

  group('DownloadStarter (8.3, 8.4)', () {
    final baseSettings = const SettingsState().copyWith(
      askWhereToSave: false,
      downloadLocation: '',
    );

    test('refuses links that are not http or https', () async {
      var called = false;
      _mock(_platform, (c) async {
        called = true;
        return {'ok': true};
      });
      final r = await DownloadStarter.start(
        settings: baseSettings,
        url: 'file:///sdcard/a.apk',
      );
      expect(r.started, isFalse);
      expect(r.message, 'Enter a full http(s) link.');
      expect(called, isFalse);
    });

    test('refuses an empty or broken link without calling native', () async {
      var called = false;
      _mock(_platform, (c) async {
        called = true;
        return {'ok': true};
      });
      expect(
        (await DownloadStarter.start(settings: baseSettings, url: '')).started,
        isFalse,
      );
      expect(
        (await DownloadStarter.start(
          settings: baseSettings,
          url: 'https://',
        )).started,
        isFalse,
      );
      expect(called, isFalse);
    });

    test(
      'sends the file name from the link and the Wi-Fi and EXIF settings',
      () async {
        MethodCall? seen;
        _mock(_platform, (c) async {
          seen = c;
          return {'ok': true};
        });
        final r = await DownloadStarter.start(
          settings: baseSettings,
          url: 'https://example.com/files/report%20final.pdf',
        );
        expect(r.started, isTrue);
        expect(seen?.method, 'downloadEnqueue');
        final args = seen!.arguments as Map;
        expect(args['fileName'], 'report final.pdf');
        expect(args['wifiOnly'], baseSettings.wifiOnlyLargeDownloads);
        expect(args['stripExif'], baseSettings.stripExif);
      },
    );

    test('reports native refusal as a message', () async {
      _mock(_platform, (c) async => {'ok': false, 'reason': 'no_space'});
      final r = await DownloadStarter.start(
        settings: baseSettings,
        url: 'https://example.com/a.zip',
      );
      expect(r.started, isFalse);
      // downloadErrorText maps known native codes to plain language.
      expect(r.message, 'Could not start: there is not enough storage space.');
    });
  });

  group('ThumbnailStore (3.3)', () {
    setUp(ThumbnailStore.clearAll);

    test('starts empty and forgets unknown tabs', () {
      expect(ThumbnailStore.has('nope'), isFalse);
      expect(ThumbnailStore.bytesFor('nope'), isNull);
      ThumbnailStore.remove('nope'); // no error
      expect(ThumbnailStore.has('nope'), isFalse);
    });

    test(
      'keeps a page capture in memory, and skips the new-tab page',
      () async {
        // Round 3 (item 19): the native reply names the tab it was taken for; the mock echoes the requested id.
        _mock(
          _gecko,
          (c) async => {
            'ok': true,
            'tabId': c.arguments['tabId'],
            'bytes': Uint8List.fromList([1, 2, 3]),
          },
        );
        final manager = WebViewManager();
        final page = TabModel.newTab(
          id: 't1',
          kind: TabKind.standard,
        ).copyWith(url: 'https://example.com/');
        await ThumbnailStore.capture(manager, page);
        expect(ThumbnailStore.has('t1'), isTrue);
        expect(ThumbnailStore.bytesFor('t1'), [1, 2, 3]);

        final blank = TabModel.newTab(id: 't2', kind: TabKind.standard);
        await ThumbnailStore.capture(manager, blank);
        expect(ThumbnailStore.has('t2'), isFalse);

        ThumbnailStore.remove('t1');
        expect(ThumbnailStore.has('t1'), isFalse);
      },
    );

    test(
      'a capture whose reply names another tab is refused (item 19)',
      () async {
        _mock(
          _gecko,
          (c) async => {
            'ok': true,
            'tabId': 'someone-else',
            'bytes': Uint8List.fromList([7]),
          },
        );
        final manager = WebViewManager();
        final page = TabModel.newTab(
          id: 'mine',
          kind: TabKind.standard,
        ).copyWith(url: 'https://example.com/');
        await ThumbnailStore.capture(manager, page);
        expect(ThumbnailStore.has('mine'), isFalse);
        expect(ThumbnailStore.has('someone-else'), isFalse);
      },
    );

    test('clearAll drops every preview (Burn)', () async {
      _mock(
        _gecko,
        (c) async => {
          'ok': true,
          'tabId': c.arguments['tabId'],
          'bytes': Uint8List.fromList([9]),
        },
      );
      final manager = WebViewManager();
      // 21 Dec 2026: Private tabs are never captured (grid crash fix), so this uses a standard tab.
      final page = TabModel.newTab(
        id: 'a',
        kind: TabKind.standard,
      ).copyWith(url: 'https://example.com/');
      await ThumbnailStore.capture(manager, page);
      expect(ThumbnailStore.has('a'), isTrue);
      ThumbnailStore.clearAll();
      expect(ThumbnailStore.has('a'), isFalse);
    });
  });

  group('SyncOutcome (7.12)', () {
    test('a failed round carries its reason and no counts', () {
      final o = SyncOutcome.failed('no_peers');
      expect(o.ok, isFalse);
      expect(o.reason, 'no_peers');
      expect(o.peers, 0);
      expect(o.bookmarksAdded, 0);
      expect(o.settingsApplied, isFalse);
    });

    test('a successful round defaults to zero changes', () {
      const o = SyncOutcome(ok: true, peers: 1);
      expect(o.ok, isTrue);
      expect(o.peers, 1);
      expect(o.speedDialsAdded, 0);
      expect(o.reason, isNull);
    });
  });
}
