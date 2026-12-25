import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/backup_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:oxide_browser/services/data_store.dart';

void main() {
  const now = 1800000000000;

  BackupBuild buildSample({
    bool includeHistory = true,
    Map<String, dynamic>? settings,
    List<Map<String, dynamic>>? history,
    List<Map<String, dynamic>>? reading,
  }) => BackupService.build(
    bookmarks: [
      {
        'url': 'https://example.com/',
        'title': 'Example',
        'folder': 'News',
        'tags': ['a'],
        'at': now - 1000,
      },
      {'url': 'https://evil.onion/', 'title': 'Onion', 'at': now},
      {'url': 'https://user:pass@example.org/', 'title': 'Creds', 'at': now},
    ],
    history:
        history ??
        [
          {'url': 'https://a.example/', 'title': 'A', 'at': now - 2000},
          {'url': 'https://b.example/', 'title': 'B', 'at': now - 1000},
        ],
    includeHistory: includeHistory,
    speedDials: [
      {'url': 'https://dial.example/', 'title': 'Dial'},
    ],
    tabGroups: [
      {
        'id': 'g1',
        'name': 'Work',
        'color': 0xFFFF6B2B,
        'collapsed': false,
        'saved': [
          {'url': 'https://saved.example/', 'title': 'Saved', 'at': now},
          {'url': 'https://x.onion/', 'title': 'Onion', 'at': now},
        ],
      },
    ],
    readingList:
        reading ??
        [
          {
            'url': 'https://read.example/article',
            'title': 'Article',
            'at': now - 500,
            'article': '{"blocks":[]}',
          },
        ],
    siteShieldOff: ['Ads.Example.com', 'bad host', 'x.onion', 'ok.example'],
    settings:
        settings ??
        {
          'themeMode': 'pitchBlack',
          'defaultEngine': 'brave',
          'showLocalSuggestions': false,
          'textScale': 1.5,
          // Must never enter a backup:
          'torBridgeLines': 'obfs4 secret',
          'downloadLocation': '/storage/secret',
          'customFilterUrls': 'https://evil.example/list.txt',
          'customRules': '||evil.example^',
          'searxngUrl': 'https://searx.example/?q=%s',
          'neverSaveSites': ['bank.example'],
          'autoSignIn': true,
          'mockLatitude': 1.0,
          'hasCompletedOnboarding': true,
        },
    now: now,
  );

  group('envelope', () {
    test('round-trips sections and drops unsafe rows', () {
      final build = buildSample();
      expect(build.fits, isTrue);
      final data = BackupService.parse(build.json, nowMs: now);
      expect(data, isNotNull);
      expect(data!.bookmarks!.length, 1);
      expect(data.bookmarks!.single['url'], 'https://example.com/');
      expect(data.history!.length, 2);
      expect(data.history!.first['url'], 'https://b.example/');
      expect(data.speedDials!.length, 1);
      expect(data.tabGroups!.length, 1);
      expect(
        (data.tabGroups!.single['saved'] as List).length,
        1,
        reason: 'onion saved tab dropped',
      );
      expect(data.readingList!.length, 1);
      // Shield-off hosts are dropped unless the caller confirms the
      // user was shown the actual hosts (see BackupService.parse).
      expect(data.siteShieldOff, isEmpty);
      final allowed = BackupService.parse(
        build.json,
        nowMs: now,
        allowSiteShieldOffRestore: true,
      );
      expect(allowed!.siteShieldOff, ['ads.example.com', 'ok.example']);
    });

    test('history excluded unless opted in', () {
      final build = buildSample(includeHistory: false);
      expect(build.json.contains('"history"'), isFalse);
      final data = BackupService.parse(build.json, nowMs: now);
      expect(data!.history, isNull);
    });

    test('rejects wrong format, version, truncated and oversized', () {
      expect(BackupService.parse('not json'), isNull);
      expect(
        BackupService.parse(
          jsonEncode({
            'format': 'oxide-vault',
            'version': 1,
            'exportedAt': now,
          }),
        ),
        isNull,
      );
      expect(
        BackupService.parse(
          jsonEncode({
            'format': 'oxide-backup',
            'version': 2,
            'exportedAt': now,
          }),
        ),
        isNull,
      );
      final good = buildSample().json;
      expect(BackupService.parse(good.substring(0, good.length ~/ 2)), isNull);
      expect(
        BackupService.parse('x' * (BackupService.maxPlaintextChars + 1)),
        isNull,
      );
    });

    test('hostile rows are dropped, not stored raw', () {
      final raw = jsonEncode({
        'format': 'oxide-backup',
        'version': 1,
        'exportedAt': now,
        'bookmarks': [
          {'url': 'javascript:alert(1)', 'title': 'x'},
          {'url': 'https://ok.example/', 'title': 42, 'at': 'soon'},
          'garbage',
        ],
        'settings': {'themeMode': 'pitchBlack', 'torBridgeLines': 'x'},
      });
      final data = BackupService.parse(raw, nowMs: now);
      expect(data!.bookmarks!.length, 1);
      expect(data.bookmarks!.single['title'], '');
      expect(data.settings, {'themeMode': 'pitchBlack'});
    });

    test('oversize trims article bodies then oldest history, reported', () {
      final bigArticle = 'a' * 100000;
      final reading = [
        for (var i = 0; i < 30; i++)
          {
            'url': 'https://read$i.example/',
            'title': 'R$i',
            'at': now - i,
            'article': bigArticle,
          },
      ];
      final build = buildSample(reading: reading);
      expect(build.fits, isTrue);
      expect(build.articleBodiesDropped, greaterThan(0));
      final data = BackupService.parse(build.json, nowMs: now);
      expect(data!.readingList!.length, 30);
      expect(data.readingList!.every((r) => !r.containsKey('article')), isTrue);
    });
  });

  group('settings allowlist', () {
    test('excluded keys never enter and are dropped on restore', () {
      final build = buildSample();
      for (final key in BackupService.settingsExcluded) {
        expect(build.json.contains('"$key"'), isFalse, reason: key);
      }
      final clean = BackupService.sanitiseSettings({
        for (final key in BackupService.settingsExcluded) key: true,
        'themeMode': 'system',
      });
      expect(clean, {'themeMode': 'system'});
    });

    test('allowlist and excluded sets do not overlap', () {
      expect(
        BackupService.settingsAllowed.intersection(
          BackupService.settingsExcluded,
        ),
        isEmpty,
      );
    });

    test('invalid values dropped, valid kept, ranges clamped', () {
      final clean = BackupService.sanitiseSettings({
        'themeMode': 'neon',
        'defaultEngine': 'custom',
        'privateEngine': 'searxng',
        'torEngine': 'ddgOnion',
        'showLocalSuggestions': 'yes',
        'textScale': 99,
        'regionalFilterLists': 'de,xx,fr,de',
        'containerNames': ['Work', ''],
        'unknownFutureKey': true,
      });
      expect(clean.containsKey('themeMode'), isFalse);
      expect(clean.containsKey('defaultEngine'), isFalse);
      expect(clean.containsKey('privateEngine'), isFalse);
      expect(clean['torEngine'], 'ddgOnion');
      expect(clean.containsKey('showLocalSuggestions'), isFalse);
      expect(clean['textScale'], 2.0);
      expect(clean['regionalFilterLists'], 'de,fr');
      expect(clean['containerNames'], ['Work', '']);
      expect(clean.containsKey('unknownFutureKey'), isFalse);
    });
  });

  group('DataStore backup merges', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('history merge unions, newer wins, snapshot replace exact', () async {
      await DataStore.mergeHistoryBackup([
        {'url': 'https://a.example/', 'title': 'Old', 'at': 1000},
      ]);
      final merged = await DataStore.mergeHistoryBackup([
        {'url': 'https://a.example/', 'title': 'New', 'at': 2000},
        {'url': 'https://b.example/', 'title': 'B', 'at': 1500},
      ]);
      expect(merged.persisted, isTrue);
      expect(merged.added, 1);
      var history = await DataStore.history();
      expect(history.length, 2);
      expect(history.first['title'], 'New');

      final snap = await DataStore.backupSection('history');
      expect(snap.ok, isTrue);
      await DataStore.mergeHistoryBackup([
        {'url': 'https://c.example/', 'title': 'C', 'at': 3000},
      ]);
      expect((await DataStore.history()).length, 3);
      // Rollback path: exact snapshot replace.
      expect(
        await DataStore.replaceBackupSection('history', snap.items),
        isTrue,
      );
      history = await DataStore.history();
      expect(history.length, 2);
      expect(history.any((e) => e['url'] == 'https://c.example/'), isFalse);
    });

    test('reading merge keeps article and read state', () async {
      await DataStore.mergeReadingBackup([
        {
          'url': 'https://r.example/',
          'title': 'R',
          'at': 1000,
          'article': '{"blocks":[1]}',
        },
      ]);
      final merged = await DataStore.mergeReadingBackup([
        {'url': 'https://r.example/', 'title': 'R', 'at': 1000, 'readAt': 2000},
        {'url': 'https://s.example/', 'title': 'S', 'at': 1000},
      ]);
      expect(merged.added, 1);
      final list = await DataStore.readingList();
      final r = list.firstWhere((e) => e.url == 'https://r.example/');
      expect(r.articleJson, isNotNull);
      expect(r.isRead, isTrue);
    });

    test('empty snapshot replace clears section and backup key', () async {
      await DataStore.mergeHistoryBackup([
        {'url': 'https://a.example/', 'title': 'A', 'at': 1000},
      ]);
      expect(await DataStore.replaceBackupSection('history', []), isTrue);
      expect(await DataStore.history(), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('history_v1_bak'), isNull);
    });
  });
}
