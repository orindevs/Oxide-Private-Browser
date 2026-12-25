// Regression tests for the 2026-12-24 security audit findings in
// lib/services (confirmed/primitive + cross-unit). Each group names
// the finding it covers.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/anti_fingerprint.dart';
import 'package:oxide_browser/services/backup_service.dart';
import 'package:oxide_browser/services/bookmark_io.dart';
import 'package:oxide_browser/services/bounded_http.dart';
import 'package:oxide_browser/services/command_palette.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/services/diagnostic_console.dart';
import 'package:oxide_browser/services/extension_permissions.dart';
import 'package:oxide_browser/services/favicon_store.dart';
import 'package:oxide_browser/services/filter_lists.dart';
import 'package:oxide_browser/services/host_classification.dart';
import 'package:oxide_browser/services/load_error_text.dart';
import 'package:oxide_browser/services/local_suggestions.dart';
import 'package:oxide_browser/services/location_privacy.dart';
import 'package:oxide_browser/services/login_capture.dart';
import 'package:oxide_browser/services/media_sniffer.dart';
import 'package:oxide_browser/services/notes_store.dart';
import 'package:oxide_browser/services/p2_features.dart';
import 'package:oxide_browser/services/page_guard.dart';
import 'package:oxide_browser/services/request_policy.dart';
import 'package:oxide_browser/services/sync_engine.dart';
import 'package:oxide_browser/services/vault_csv.dart';
import 'package:oxide_browser/services/vault_store.dart';

void main() {
  group('F-1a0403e6eb octal IPv4 HTTPS exemption', () {
    test('non-canonical IPv4 spellings are not local', () {
      expect(isLocalHttpHost('010.1.2.3'), isFalse); // octal 8.1.2.3
      expect(isLocalHttpHost('0177.0.0.1'), isFalse);
      expect(isLocalHttpHost('10.0.0.256'), isFalse);
      expect(isLocalHttpHost('2130706433'), isFalse); // 127.0.0.1 as int
      expect(isLocalHttpHost('0x7f000001'), isFalse);
      expect(isLocalHttpHost('8.8.8.8'), isFalse);
    });
    test('canonical private addresses stay local', () {
      expect(isLocalHttpHost('10.1.2.3'), isTrue);
      expect(isLocalHttpHost('192.168.1.1'), isTrue);
      expect(isLocalHttpHost('172.16.0.1'), isTrue);
      expect(isLocalHttpHost('127.0.0.1'), isTrue);
      expect(isLocalHttpHost('nas'), isTrue);
      expect(isLocalHttpHost('printer.local'), isTrue);
    });
  });

  group('onion trailing-dot + userinfo (several findings)', () {
    test('isOnionHost normalises case and trailing dots', () {
      expect(isOnionHost('Example.ONION.'), isTrue);
      expect(isOnionHost('onion'), isTrue);
      expect(isOnionHost('example.com'), isFalse);
      expect(isOnionUrlString('https://x.onion./p'), isTrue);
    });

    test('F-167859a6c8 bookmark import/export drops credentials', () {
      final rows = BookmarkIo.parse(
        jsonEncode({
          'bookmarks': [
            {'url': 'https://user:pass@example.com/', 'title': 'x'},
            {'url': 'https://ok.example/', 'title': 'y'},
          ],
        }),
      );
      expect(rows.map((r) => r['url']), ['https://ok.example/']);
      final exported = BookmarkIo.exportJson([
        {'url': 'https://user:pass@example.com/', 'title': 'x'},
      ]);
      expect(exported.contains('pass'), isFalse);
      expect(exported.contains('https://example.com/'), isTrue);
    });

    test('F-b1adf180b2 command palette refuses onion./credentials', () {
      final results = CommandPalette.resultsFor(
        '@history example',
        context: const CommandContext(kind: CommandTabKind.standard),
        tabs: const [],
        history: [
          {'url': 'https://example.onion./', 'title': 'example onion'},
          {'url': 'https://user:pass@example.com/', 'title': 'example creds'},
          {'url': 'https://example.com/', 'title': 'example ok'},
        ],
      );
      expect(results.map((r) => r.url), ['https://example.com/']);
    });

    test('F-5b257c8a67 local suggestions refuse onion./credentials', () {
      final r = LocalSuggestions.rank(
        'example',
        history: [
          {'url': 'https://example.onion./', 'title': 'example'},
          {'url': 'https://user:pass@example.com/', 'title': 'example'},
          {'url': 'https://example.com/', 'title': 'example'},
        ],
        bookmarks: const [],
        dials: const [],
      );
      expect(r.map((s) => s.url), ['https://example.com/']);
    });

    test('F-126bf64202 notes source check', () {
      expect(NotesStore.isClippableUrl('https://x.onion./p'), isFalse);
      expect(NotesStore.isClippableUrl('https://u:p@example.com/'), isFalse);
      expect(NotesStore.isClippableUrl('https://example.com/'), isTrue);
    });

    test('X-72e0b91a4b/X-a5800ea843 sync sanitisers refuse onion.', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      final sent = SyncEngine.sanitiseSentTabs([
        {'id': '1', 'url': 'https://x.onion./', 'title': 't', 'at': now},
        {'id': '2', 'url': 'https://example.com/', 'title': 't', 'at': now},
      ], now);
      expect(sent.map((r) => r['id']), ['2']);
      final payload = SyncEngine.buildPayload(
        types: {SyncTypes.bookmarks, SyncTypes.tabs, SyncTypes.speedDial},
        bookmarks: [
          {'url': 'https://x.onion./', 'title': 't', 'at': now},
          {'url': 'https://example.com/', 'title': 't', 'at': now},
        ],
        speedDials: [
          {'url': 'https://x.onion./', 'title': 't'},
        ],
        settings: const {},
        settingsAt: 0,
        tabs: [
          {'url': 'https://x.onion./', 'title': 't'},
        ],
        now: now,
      );
      expect(payload.contains('onion'), isFalse);
    });
  });

  group('F-f3dec3987b backup restore floor', () {
    test('weakening settings are dropped, strengthening kept', () {
      final clean = BackupService.sanitiseSettings({
        'shieldLevel': 'disabled',
        'httpsMode': 'off',
        'siteCamera': 'Allowed',
        'antiFingerprinting': false,
        'blockLocalNetworkAccess': false,
        'coreFilterLists': '',
        'themeMode': 'system',
        'shieldLevel2': 'x',
      });
      expect(clean, {'themeMode': 'system'});
      final strong = BackupService.sanitiseSettings({
        'shieldLevel': 'aggressive',
        'httpsMode': 'strict',
        'siteCamera': 'Blocked',
        'antiFingerprinting': true,
      });
      expect(strong.length, 4);
    });
  });

  group('F-a455f1be1d/X-e4c8c5896f diagnostic redaction', () {
    test('bare secret assignments and bearer tokens are redacted', () {
      expect(
        redactForLog('login failed password=hunter2 retry'),
        'login failed password=<redacted> retry',
      );
      expect(
        redactForLog('api_key: abc123, next'),
        'api_key: <redacted>, next',
      );
      expect(
        redactForLog('Authorization: Bearer xyz.token-1 done'),
        'Authorization: <redacted> done',
      );
      expect(redactForLog('sent Bearer abc.def'), 'sent Bearer <redacted>');
      expect(redactForLog('no secrets here'), 'no secrets here');
    });
  });

  group('F-44c3ab9b5b extension origin review', () {
    test('broad patterns are high risk', () {
      for (final origin in [
        'https://*/*',
        'http://*/*',
        '*://*.com/*',
        '*://*.co.uk/*',
        'file:///*',
      ]) {
        expect(
          ExtensionPermissions.describeOrigin(origin).risk,
          PermissionRisk.high,
          reason: origin,
        );
      }
      expect(
        ExtensionPermissions.describeOrigin('https://*/*').title,
        'Access all websites',
      );
      expect(
        ExtensionPermissions.describeOrigin('*://*.example.com/*').risk,
        PermissionRisk.notable,
      );
    });
  });

  group('F-4491ce3ae8 RSS cap', () {
    test('oversized feed body is truncated before parsing', () {
      const item =
          '<item><title>T</title><link>https://example.com/</link></item>';
      final xml = '<rss>${'x' * (kMaxFeedChars + 100)}$item</rss>';
      expect(parseFeed(xml), isEmpty);
      expect(parseFeed('<rss>$item</rss>').length, 1);
    });
  });

  group('F-ec76d52f82 vault CSV formula injection', () {
    VaultEntry e(String site, String user, String pass) => VaultEntry(
      id: site,
      site: site,
      username: user,
      password: pass,
      updatedAt: 0,
    );
    test('formula fields are guarded and round-trip exactly', () {
      final csv = VaultCsv.encode([
        e('example.com', '=2+5', '=cmd|calc'),
        e('shop.example', 'bob', "'=not-a-formula"),
        e('bank.example', '@alice', '+1234'),
      ]);
      expect(csv.contains("'=cmd"), isTrue);
      expect(csv.contains('\n=cmd'), isFalse);
      final back = VaultCsv.decode(csv);
      expect(back[0].username, '=2+5');
      expect(back[0].password, '=cmd|calc');
      expect(back[1].password, "'=not-a-formula");
      expect(back[2].username, '@alice');
      expect(back[2].password, '+1234');
    });
  });

  group('bounded HTTP body (F-9e09bd0f64/F-4d073f4023/F-513c1dc10e/'
      'F-8e086011f2)', () {
    test('cap is enforced while streaming', () async {
      final body = Stream.fromIterable([
        List<int>.filled(10, 1),
        List<int>.filled(10, 2),
      ]);
      await expectLater(
        readBoundedBody(
          body,
          maxBytes: 15,
          timeout: const Duration(seconds: 5),
        ),
        throwsA(isA<HttpException>()),
      );
    });
    test('slow drip hits the overall deadline', () async {
      final controller = StreamController<List<int>>();
      final future = readBoundedBody(
        controller.stream,
        maxBytes: 1024,
        timeout: const Duration(milliseconds: 50),
      );
      controller.add([1]);
      await expectLater(future, throwsA(isA<TimeoutException>()));
      await controller.close();
    });
    test('normal body passes through', () async {
      final bytes = await readBoundedBody(
        Stream.fromIterable([
          [104, 105],
        ]),
        maxBytes: 10,
        timeout: const Duration(seconds: 5),
      );
      expect(utf8.decode(bytes), 'hi');
    });
  });

  group('F-1742327b93 favicon dimensions', () {
    Uint8List png(int w, int h) {
      final b = List<int>.filled(24, 0);
      b.setRange(0, 8, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      b[18] = (w >> 8) & 0xff;
      b[19] = w & 0xff;
      b[22] = (h >> 8) & 0xff;
      b[23] = h & 0xff;
      return Uint8List.fromList(b);
    }

    test('huge declared dimensions are refused', () {
      expect(FaviconStore.dimensionsOk(png(64, 64)), isTrue);
      expect(FaviconStore.dimensionsOk(png(10000, 10000)), isFalse);
      expect(FaviconStore.dimensionsOk(Uint8List.fromList([1, 2, 3])), isFalse);
      // GIF 300x10
      final gif = Uint8List.fromList([
        0x47,
        0x49,
        0x46,
        0x38,
        0x39,
        0x61,
        44,
        1,
        10,
        0,
      ]);
      expect(FaviconStore.imageDimensions(gif), (300, 10));
      expect(FaviconStore.dimensionsOk(gif), isFalse);
    });
  });

  group('X-21cd099a58 custom filter list cap', () {
    test('urls are deduped and capped', () {
      final many = [
        for (var i = 0; i < 50; i++) 'https://example.com/$i.txt',
        'https://example.com/0.txt',
      ].join('\n');
      final s = const SettingsState().copyWith(customFilterUrls: many);
      expect(customFilterUrls(s).length, kMaxCustomFilterLists);
      expect(filterDownloadItems(s).length, lessThan(50));
    });
  });

  group('X-87e87c0b5e certificate error precedence', () {
    test('cert failure in a Tor tab is a TLS warning', () {
      expect(
        loadErrorMessage(-11, tor: true),
        contains('certificate could not be verified'),
      );
      expect(
        loadErrorMessage(-11, onion: true),
        contains('certificate could not be verified'),
      );
      expect(loadErrorMessage(-6, tor: true), contains('Tor could not'));
    });
  });

  group('X-c7f0b9b70e never-save subdomains', () {
    test('listed site covers subdomains, public suffix does not', () {
      expect(
        LoginCapture.isNeverSaved('https://login.example.com', ['example.com']),
        isTrue,
      );
      expect(
        LoginCapture.isNeverSaved('https://example.com.evil.example', [
          'example.com',
        ]),
        isFalse,
      );
      expect(
        LoginCapture.isNeverSaved('https://foo.co.uk', ['co.uk']),
        isFalse,
      );
      expect(LoginCapture.isNeverSaved('https://co.uk', ['co.uk']), isTrue);
    });
  });

  group('X-a0b04de475 media file name extension', () {
    test('saved extension is forced to the classified format', () {
      const media = SniffedMedia(
        url: 'https://cdn.example/movie.apk',
        kind: SniffedMediaKind.video,
        format: 'mp4',
      );
      expect(media.suggestedFileName, 'movie.mp4');
      const bidi = SniffedMedia(
        url: 'https://cdn.example/movie\u202Eapk.mp4',
        kind: SniffedMediaKind.video,
        format: 'mp4',
      );
      expect(bidi.suggestedFileName.contains('\u202E'), isFalse);
    });
  });

  group('X-782a5e63cd page guard names', () {
    test('guard expression derives the name from the origin', () {
      final js = pageGuardJs('af');
      expect(js, contains('location.host'));
      expect(js, contains('location.protocol'));
      // No fixed per-launch suffix is embedded as the property name.
      expect(RegExp(r"__af_[a-z0-9]{8,}").hasMatch(js), isFalse);
    });
  });

  group('F-0dd48d2fa7 worker-realm native targets', () {
    test('timezone/hardware mocks enable native targets', () {
      const config = AntiFingerprintConfig(timezone: true, hardware: true);
      expect(
        config.nativeFppOverrides(),
        '+JSDateTimeUTC,+NavigatorHWConcurrency',
      );
      const off = AntiFingerprintConfig(enabled: false);
      expect(off.nativeFppOverrides(), '');
      expect(off.nativeFppOverrides(torConnected: true), '+JSDateTimeUTC');
      const max = AntiFingerprintConfig(preset: 'maximum');
      expect(max.nativeFppOverrides(), '+AllTargets,-JSLocale');
    });
  });

  group('F-41db7584f7 mock-location worker wrap', () {
    test('script wraps blob workers with the timezone patch', () {
      const config = LocationPrivacyConfig(
        mode: LocationMode.mock,
        timezone: 'Europe/Zurich',
        timezoneMatch: true,
      );
      final script = config.scriptFor();
      expect(script, contains('WrappedWorker'));
      expect(script, contains('blob:'));
      expect(script, contains('WORKER_TZ_PATCH'));
    });
  });

  group('X-a5800ea843/F-ee8aad0d31 DataStore onion + clear', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });
    test('onion history/bookmarks/session are not persisted', () async {
      await DataStore.addHistory(
        url: 'http://example.onion./',
        title: 'onion',
        isPrivate: false,
        burnOnExit: false,
      );
      await DataStore.addHistory(
        url: 'https://example.com/',
        title: 'ok',
        isPrivate: false,
        burnOnExit: false,
      );
      final history = await DataStore.history();
      expect(history.map((h) => h['url']), ['https://example.com/']);
      expect(
        await DataStore.addBookmark(url: 'http://x.onion./', title: 'x'),
        isFalse,
      );
      expect(await DataStore.bookmarks(), isEmpty);
      await DataStore.saveSessionTabs([
        {'url': 'http://x.onion./', 'title': 'x'},
        {'url': 'https://example.com/', 'title': 'ok'},
      ], burnOnExit: false);
      final session = await DataStore.sessionTabs();
      expect(session.tabs.map((t) => t['url']), ['https://example.com/']);
    });
  });
}
