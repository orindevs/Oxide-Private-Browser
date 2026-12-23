// Round 3 items 16 and 26 [Dart unit, shared_preferences mock]. Not a device test.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:oxide_browser/services/data_store.dart';

const _hist = 'history_v1';
const _bak = 'history_v1_bak';
const _speed = 'speed_dials_v1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<String?> raw(String key) async =>
      (await SharedPreferences.getInstance()).getString(key);

  test('[Dart unit] a finished write leaves no lock behind, so a later write is not queued behind it', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await DataStore.saveSpeedDials([
      {'url': 'https://one.example/', 'title': 'One'},
    ]);
    expect(DataStore.pendingLockCount, 0);
    await DataStore.saveSpeedDials([
      {'url': 'https://two.example/', 'title': 'Two'},
    ]);
    expect(DataStore.pendingLockCount, 0);
    expect(await raw(_speed), contains('two.example'));
  });

  test(
    '[Dart unit] a corrupt history is never overwritten by a new visit',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _hist: '{not json',
      });
      await DataStore.addHistory(
        url: 'https://a.example/',
        title: 'A',
        isPrivate: false,
        burnOnExit: false,
      );
      expect(await raw(_hist), '{not json');
    },
  );

  test(
    '[Dart unit] a failed read blocks ordinary writes to that key',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _speed: 'garbage',
      });
      await DataStore.saveSpeedDials([
        {'url': 'https://x.example/', 'title': 'X'},
      ]);
      expect(await raw(_speed), 'garbage');
    },
  );

  test(
    '[Dart unit] a full clear still goes through after a bad read',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        _hist: '{bad',
        'bookmarks_v1': '{bad',
      });
      await DataStore.clearAll();
      expect(await raw(_hist), '[]');
      expect(await raw('bookmarks_v1'), '[]');
    },
  );

  test('[Dart unit] the previous good value is kept under the backup key before a change', () async {
    await DataStore.addHistory(
      url: 'https://one.example/',
      title: 'One',
      isPrivate: false,
      burnOnExit: false,
    );
    final before = await raw(_hist);
    await DataStore.addHistory(
      url: 'https://two.example/',
      title: 'Two',
      isPrivate: false,
      burnOnExit: false,
    );
    expect(await raw(_bak), before);
  });

  test(
    '[Dart unit] a corrupt current value does not replace a good backup',
    () async {
      await DataStore.addHistory(
        url: 'https://one.example/',
        title: 'One',
        isPrivate: false,
        burnOnExit: false,
      );
      final good = await raw(_hist);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_bak, good!);
      await prefs.setString(_hist, '{corrupt');
      await DataStore.addHistory(
        url: 'https://two.example/',
        title: 'Two',
        isPrivate: false,
        burnOnExit: false,
      );
      // OX-047: the good backup is kept, and the corrupt main value is repaired
      // to the recovered rows plus the new visit instead of freezing forever.
      expect(await raw(_bak), good);
      final repaired = jsonDecode((await raw(_hist))!) as List;
      expect(repaired.map((e) => e['url']), [
        'https://two.example/',
        'https://one.example/',
      ]);
    },
  );

  test(
    '[Dart unit] concurrent writes to one key are queued, none is lost',
    () async {
      await Future.wait([
        for (var i = 0; i < 6; i++)
          DataStore.addHistory(
            url: 'https://site$i.example/',
            title: 'S$i',
            isPrivate: false,
            burnOnExit: false,
          ),
      ]);
      final items = jsonDecode((await raw(_hist))!) as List;
      expect(items.length, 6);
    },
  );

  test('[Dart unit] a repeat of a recent address is not added twice and keeps its place', () async {
    await DataStore.addHistory(
      url: 'https://a.example/',
      title: 'First',
      isPrivate: false,
      burnOnExit: false,
    );
    await DataStore.addHistory(
      url: 'https://b.example/',
      title: 'B',
      isPrivate: false,
      burnOnExit: false,
    );
    await DataStore.addHistory(
      url: 'https://a.example/',
      title: 'Same',
      isPrivate: false,
      burnOnExit: false,
    );
    final items = await DataStore.history();
    expect(items.length, 2);
    expect(items.last['url'], 'https://a.example/');
    expect(items.last['title'], 'Same', reason: 'title updated in place');
  });

  test(
    '[Dart unit] a repeat with the same title refreshes its timestamp (OX-039)',
    () async {
      // Seed an old row so the refresh is observable regardless of clock speed.
      const oldAt = 1000000000000;
      SharedPreferences.setMockInitialValues(<String, Object>{
        _hist: jsonEncode([
          {'url': 'https://a.example/', 'title': 'T', 'at': oldAt},
        ]),
      });
      await DataStore.addHistory(
        url: 'https://a.example/',
        title: 'T',
        isPrivate: false,
        burnOnExit: false,
      );
      final items = await DataStore.history();
      expect(items.length, 1, reason: 'a repeat is not added twice');
      expect(
        items.single['at'] as int,
        greaterThan(oldAt),
        reason: 'the visit time moves, so a time-ranged clear cannot miss it',
      );
    },
  );

  test('[Dart unit] a private or burn-on-exit visit writes nothing', () async {
    await DataStore.addHistory(
      url: 'https://p.example/',
      title: 'P',
      isPrivate: true,
      burnOnExit: false,
    );
    await DataStore.addHistory(
      url: 'https://q.example/',
      title: 'Q',
      isPrivate: false,
      burnOnExit: true,
    );
    expect(await raw(_hist), isNull);
  });
}
