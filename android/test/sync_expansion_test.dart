import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/sync_engine.dart';
import 'package:oxide_browser/services/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const now = 1700000000000;
  String payload({
    Set<String> types = SyncTypes.all,
    List<Map<String, dynamic>> reading = const [],
    List<String> shield = const [],
    List<Map<String, dynamic>> history = const [],
    List<Map<String, dynamic>> sentTabs = const [],
    Map<String, dynamic> settings = const {},
  }) => SyncEngine.buildPayload(
    types: types,
    bookmarks: const [],
    speedDials: const [],
    settings: settings,
    settingsAt: now,
    tabs: const [],
    now: now,
    readingList: reading,
    shieldExceptions: shield,
    history: history,
    sentTabs: sentTabs,
  );

  test('reading list syncs without article text or onion rows', () {
    final peer = SyncEngine.parse(
      payload(
        reading: [
          {
            'url': 'https://a.example/x',
            'title': 'A',
            'at': now,
            'article': 'secret',
          },
          {'url': 'https://abc.onion/x', 'title': 'O', 'at': now},
          {'url': 'javascript:alert(1)', 'title': 'J', 'at': now},
        ],
      ),
      nowMs: now,
    )!;
    expect(peer.readingList.length, 1);
    expect(peer.readingList.single.containsKey('article'), isFalse);
  });

  test('shield exceptions accept bare hosts only', () {
    final peer = SyncEngine.parse(
      payload(
        shield: [
          'Example.COM',
          'https://evil.example/path',
          '*.example.com',
          'host.example:8080',
          'abc.onion',
          '192.168.1.1',
          'ok.example.co.uk',
        ],
      ),
      nowMs: now,
    )!;
    expect(peer.shieldExceptions, ['example.com', 'ok.example.co.uk']);
  });

  test('history capped at 500 newest, onion dropped', () {
    final peer = SyncEngine.parse(
      payload(
        history: [
          for (var i = 0; i < 600; i++)
            {'url': 'https://h$i.example/', 'title': 't', 'at': now - i},
          {'url': 'https://abc.onion/', 'title': 'o', 'at': now},
        ],
      ),
      nowMs: now,
    )!;
    expect(peer.history.length, 500);
    expect(peer.history.first['url'], 'https://h0.example/');
  });

  test('plan gates each new type on both sides', () {
    final peer = SyncEngine.parse(
      payload(
        reading: [
          {'url': 'https://a.example/', 'title': 'A', 'at': now, 'readAt': now},
        ],
        shield: ['a.example'],
        history: [
          {'url': 'https://b.example/', 'title': 'B', 'at': now},
        ],
      ),
      nowMs: now,
    )!;
    final off = SyncEngine.plan(
      peer: peer,
      localTypes: SyncTypes.defaultOn,
      localBookmarks: const [],
      localSpeedDials: const [],
      localSettingsAt: 0,
      nowMs: now,
    );
    expect(off.readingList.length, 1);
    expect(off.shieldExceptions, isEmpty);
    expect(off.history, isEmpty);
    final on = SyncEngine.plan(
      peer: peer,
      localTypes: SyncTypes.all,
      localBookmarks: const [],
      localSpeedDials: const [],
      localSettingsAt: 0,
      nowMs: now,
      localReadingList: [
        {'url': 'https://a.example/', 'title': 'A', 'at': now},
      ],
    );
    expect(on.shieldExceptions, ['a.example']);
    expect(on.history.length, 1);
    // Read-state OR: local unread + peer read is planned for merge.
    expect(on.readingList.length, 1);
  });

  test('container names/colours sync, domain rules never do', () {
    final clean = SyncEngine.sanitiseSettings({
      'containerNames': ['Work', 'x' * 40, 42],
      'containerColors': ['blue', 'evil', 'rose'],
      'containerIcons': ['briefcase', 'evil'],
      'containerDomainsJson': '{"bank.example":1}',
    });
    expect(clean.containsKey('containerDomainsJson'), isFalse);
    expect((clean['containerNames'] as List).length, 5);
    expect((clean['containerNames'] as List)[1].toString().length, 20);
    expect((clean['containerColors'] as List)[1], 'emerald');
    expect((clean['containerIcons'] as List)[1], 'user');
  });

  group('send-to-device sent_tabs', () {
    Map<String, dynamic> row(String id, String url) => {
      'id': id,
      'url': url,
      'title': 'T',
      'at': now,
      'from': 'Desktop',
    };

    test('sanitise: web only, no onion/userinfo, caps, id dedupe', () {
      final peer = SyncEngine.parse(
        payload(
          sentTabs: [
            row('a', 'https://a.example/x'),
            row('a', 'https://dup.example/'),
            row('b', 'https://abc.onion/x'),
            row('c', 'https://user:pass@evil.example/'),
            row('d', 'javascript:alert(1)'),
            row('', 'https://noid.example/'),
            row('x' * 65, 'https://longid.example/'),
            {
              'id': 'e',
              'url': 'https://e.example/',
              'title': 't' * 600,
              'at': now + 60 * 60 * 1000,
              'from': 'f' * 100,
            },
            for (var i = 0; i < 30; i++) row('n$i', 'https://n$i.example/'),
          ],
        ),
        nowMs: now,
      )!;
      expect(peer.sentTabs.length, SyncEngine.maxSentTabs);
      expect(peer.sentTabs.first['url'], 'https://a.example/x');
      final urls = peer.sentTabs.map((s) => s['url']).toList();
      expect(urls, isNot(contains('https://dup.example/')));
      expect(urls.any((u) => u.toString().contains('onion')), isFalse);
      expect(urls.any((u) => u.toString().contains('user:pass')), isFalse);
      final e = peer.sentTabs.firstWhere((s) => s['id'] == 'e');
      expect((e['title'] as String).length, 512);
      expect((e['from'] as String).length, 64);
      expect(e['at'], 0, reason: 'far-future stamp is dropped');
    });

    test('payload section gated by the type switch on the sender', () {
      final off = jsonDecode(
        payload(
          types: {SyncTypes.bookmarks},
          sentTabs: [row('a', 'https://a.example/')],
        ),
      ) as Map;
      expect(off.containsKey('sent_tabs'), isFalse);
      final on = jsonDecode(
        payload(sentTabs: [row('a', 'https://a.example/')]),
      ) as Map;
      expect((on['sent_tabs'] as List).single['id'], 'a');
    });

    test('plan exposes sent tabs only when both sides enabled', () {
      final peer = SyncEngine.parse(
        payload(sentTabs: [row('a', 'https://a.example/')]),
        nowMs: now,
      )!;
      SyncPlan planFor(Set<String> local) => SyncEngine.plan(
        peer: peer,
        localTypes: local,
        localBookmarks: const [],
        localSpeedDials: const [],
        localSettingsAt: 0,
        nowMs: now,
      );
      expect(planFor(SyncTypes.defaultOn).sentTabs.length, 1);
      expect(
        planFor({...SyncTypes.defaultOn}..remove(SyncTypes.sendToDevice))
            .sentTabs,
        isEmpty,
      );
      // Peer without the type on: nothing exposed even if rows present.
      final peerOff = SyncPeer(
        types: const {'bookmarks'},
        bookmarks: const [],
        speedDials: const [],
        settings: null,
        settingsAt: 0,
        tabs: const [],
        sentTabs: [row('a', 'https://a.example/')],
      );
      expect(
        SyncEngine.plan(
          peer: peerOff,
          localTypes: SyncTypes.all,
          localBookmarks: const [],
          localSpeedDials: const [],
          localSettingsAt: 0,
          nowMs: now,
        ).sentTabs,
        isEmpty,
      );
    });

    test('queueSentTab persists pending, refuses onion/userinfo', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await SyncService.queueSentTab('https://a.example/', 'A'), isTrue);
      expect(
        await SyncService.queueSentTab('https://abc.onion/', 'O'),
        isFalse,
      );
      expect(
        await SyncService.queueSentTab('https://u:p@a.example/', 'U'),
        isFalse,
      );
      final prefs = await SharedPreferences.getInstance();
      final pending =
          jsonDecode(prefs.getString(SyncService.pendingKey)!) as List;
      expect(pending.length, 1);
      expect(pending.single['url'], 'https://a.example/');
      expect((pending.single['id'] as String).length, lessThanOrEqualTo(64));
      expect(pending.single['from'], 'Oxide Android');
    });

    test(
      'effectiveTypes defaults send-to-device on for old stored lists',
      () async {
        SharedPreferences.setMockInitialValues({
          'sync_types_v1': ['bookmarks'],
        });
        var prefs = await SharedPreferences.getInstance();
        expect(
          await SyncService.effectiveTypes(prefs),
          contains(SyncTypes.sendToDevice),
        );
        // Once defaulted, a stored list without it means the user turned
        // it off: it stays off.
        await prefs.setStringList('sync_types_v1', ['bookmarks']);
        expect(
          await SyncService.effectiveTypes(prefs),
          isNot(contains(SyncTypes.sendToDevice)),
        );
        // A list already containing it is marked too: switching it off
        // afterwards sticks.
        SharedPreferences.setMockInitialValues({
          'sync_types_v1': ['bookmarks', 'send_to_device'],
        });
        prefs = await SharedPreferences.getInstance();
        await SyncService.effectiveTypes(prefs);
        await prefs.setStringList('sync_types_v1', ['bookmarks']);
        expect(
          await SyncService.effectiveTypes(prefs),
          isNot(contains(SyncTypes.sendToDevice)),
        );
        // All-off stays all-off.
        SharedPreferences.setMockInitialValues({'sync_types_v1': <String>[]});
        prefs = await SharedPreferences.getInstance();
        expect(await SyncService.effectiveTypes(prefs), isEmpty);
      },
    );
  });

  test('old peer payload and unknown types parse cleanly', () {
    final old = jsonEncode({
      'v': 1,
      'at': now,
      'types': ['bookmarks', 'future_type'],
      'bookmarks': [
        {'url': 'https://a.example/', 'title': 'A', 'at': now},
      ],
      'future_key': {'x': 1},
    });
    final peer = SyncEngine.parse(old, nowMs: now)!;
    expect(peer.types, {'bookmarks'});
    expect(peer.bookmarks.length, 1);
    expect(peer.readingList, isEmpty);
  });
}
