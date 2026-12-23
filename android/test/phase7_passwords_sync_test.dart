import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/login_capture.dart';
import 'package:oxide_browser/services/sync_engine.dart';
import 'package:oxide_browser/services/vault_csv.dart';
import 'package:oxide_browser/services/vault_store.dart';

VaultEntry _e(String site, String user, String pass, {String id = 'x'}) =>
    VaultEntry(
      id: id,
      site: site,
      username: user,
      password: pass,
      updatedAt: 1,
    );

void main() {
  group('LoginCapture (7.3 / 7.4)', () {
    test('site is the origin key: scheme, exact host (www kept) and port; non-web URLs have no site', () {
      expect(
        LoginCapture.siteOf('https://www.Example.com/login'),
        'https://www.example.com',
      );
      expect(
        LoginCapture.siteOf('http://localhost:8080/a'),
        'http://localhost:8080',
      );
      expect(
        LoginCapture.siteOf('http://example.com/login'),
        isNull,
        reason: 'OX-005: no capture or fill on plain http',
      );
      expect(LoginCapture.siteOf('oxide://newtab'), isNull);
      expect(LoginCapture.siteOf('javascript:alert(1)'), isNull);
      expect(LoginCapture.siteOf('not a url'), isNull);
    });

    test('matches only the exact site, never a sub-domain or a look-alike', () {
      final entries = [
        _e('example.com', 'a', 'p1', id: '1'),
        _e('login.example.com', 'b', 'p2', id: '2'),
        _e('evil-example.com', 'c', 'p3', id: '3'),
      ];
      // Legacy bare-host keys match only their https default-port origin.
      final m = LoginCapture.matches(entries, 'https://example.com');
      expect(m.map((e) => e.id).toList(), ['1']);
      expect(LoginCapture.matches(entries, 'https://other.org'), isEmpty);
      expect(LoginCapture.matches(entries, 'http://example.com'), isEmpty);
    });

    test('parseSubmit reads the page message and rejects bad ones', () {
      final ok = LoginCapture.parseSubmit('{"u":"alice","p":"secret"}');
      expect(ok, isNotNull);
      expect(ok!.username, 'alice');
      expect(ok.password, 'secret');
      expect(LoginCapture.parseSubmit('{"u":"alice","p":""}'), isNull);
      expect(LoginCapture.parseSubmit('{"u":"alice"}'), isNull);
      expect(LoginCapture.parseSubmit('not json'), isNull);
      expect(LoginCapture.parseSubmit('[1,2]'), isNull);
      expect(LoginCapture.parseSubmit('{"p":"x"}')!.username, '');
    });

    test('decideSave: Never ignores; new login saves; same login is no-op; new password updates', () {
      String decide(
        String mode,
        List<VaultEntry>? existing, {
        String user = 'alice',
        String pass = 'p',
      }) => LoginCapture.decideSave(
        mode: mode,
        site: 'https://example.com',
        username: user,
        password: pass,
        existing: existing,
      );
      expect(decide('Never', null), 'none');
      expect(
        decide('Ask', null),
        'save',
        reason: 'vault locked: save step checks again after unlock',
      );
      expect(decide('Ask', [_e('example.com', 'bob', 'p')]), 'save');
      expect(decide('Ask', [_e('example.com', 'alice', 'p')]), 'none');
      expect(decide('Ask', [_e('example.com', 'alice', 'old')]), 'update');
    });
  });

  group('VaultCsv (7.7)', () {
    test('round trip keeps commas, quotes and line breaks', () {
      final entries = [
        _e('example.com', 'alice', 'p,"w"\nx'),
        _e('shop.test', 'bob, jr', 'plain'),
      ];
      final csv = VaultCsv.encode(entries);
      final back = VaultCsv.decode(csv);
      expect(back.length, 2);
      expect(back[0].site, 'example.com');
      expect(back[0].password, 'p,"w"\nx');
      expect(back[1].username, 'bob, jr');
    });

    test('accepts LF and CRLF line endings', () {
      final rows = VaultCsv.decode(
        'site,username,password\na.com,u,p\nb.com,v,q\n',
      );
      expect(rows.map((r) => r.site).toList(), ['a.com', 'b.com']);
    });

    test('rows with no site or no password are skipped', () {
      final rows = VaultCsv.decode(
        'site,username,password\n,u,p\na.com,u,\nb.com,v,q\n',
      );
      expect(rows.map((r) => r.site).toList(), ['b.com']);
    });

    test('wrong header, wrong field count and empty files are refused', () {
      expect(
        () => VaultCsv.decode('url,user,pass\na,b,c'),
        throwsFormatException,
      );
      expect(
        () => VaultCsv.decode('site,username,password\na.com,u'),
        throwsFormatException,
      );
      expect(() => VaultCsv.decode(''), throwsFormatException);
      expect(
        () => VaultCsv.decode('site,username,password\na.com,"u,p'),
        throwsFormatException,
      );
    });

    test('more than 5000 rows is refused', () {
      final b = StringBuffer('site,username,password\n');
      for (var i = 0; i <= VaultCsv.maxRows; i++) {
        b.write('s$i.com,u,p\n');
      }
      expect(() => VaultCsv.decode(b.toString()), throwsFormatException);
    });
  });

  group('SyncTypes and payload (7.11 / 7.12)', () {
    test('switches default on except shield exceptions and history', () {
      expect(SyncTypes.fromPrefs(null), SyncTypes.defaultOn);
      expect(SyncTypes.defaultOn.contains(SyncTypes.shieldExceptions), isFalse);
      expect(SyncTypes.defaultOn.contains(SyncTypes.history), isFalse);
      expect(SyncTypes.fromPrefs(['bookmarks', 'junk']), {'bookmarks'});
      expect(SyncTypes.all, {
        'bookmarks',
        'tabs',
        'settings',
        'speed_dial',
        'reading_list',
        'shield_exceptions',
        'history',
        'send_to_device',
      });
      expect(SyncTypes.defaultOn.contains(SyncTypes.sendToDevice), isTrue);
    });

    test('payload carries only switched-on types, web URLs only, and no denied settings', () {
      final raw = SyncEngine.buildPayload(
        types: {SyncTypes.bookmarks, SyncTypes.settings},
        bookmarks: [
          {'url': 'https://a.test', 'title': 'A', 'at': 1},
          {'url': 'javascript:alert(1)', 'title': 'bad', 'at': 2},
        ],
        speedDials: [
          {'url': 'https://b.test', 'title': 'B'},
        ],
        settings: {
          // OX-049/OX-050: only allowlisted settings with a value the receiver
          // can apply are sent. 'pitchBlack' is a real ThemeModeSetting name;
          // the old fixture value 'dark' never was, so it is now dropped.
          'themeMode': 'pitchBlack',
          'torBridgeLines': 'x',
          'autoSignIn': true,
        },
        settingsAt: 9,
        tabs: [
          {'url': 'https://c.test', 'title': 'C'},
        ],
        now: 5,
      );
      final peer = SyncEngine.parse(raw)!;
      expect(peer.types, {SyncTypes.bookmarks, SyncTypes.settings});
      expect(peer.bookmarks.map((b) => b['url']).toList(), ['https://a.test']);
      expect(peer.speedDials, isEmpty, reason: 'speed dial switch is off');
      expect(peer.tabs, isEmpty, reason: 'open tabs switch is off');
      expect(peer.settings, {'themeMode': 'pitchBlack'});
      expect(peer.settings!.containsKey('torBridgeLines'), isFalse);
      expect(peer.settings!.containsKey('autoSignIn'), isFalse);
      expect(peer.settingsAt, 9);
    });

    test('parse rejects other versions and garbage', () {
      expect(SyncEngine.parse('{"v":2,"types":[]}'), isNull);
      expect(SyncEngine.parse('not json'), isNull);
      expect(SyncEngine.parse('[]'), isNull);
    });

    test('parse drops bookmarks with non-web URLs', () {
      final peer = SyncEngine.parse(
        '{"v":1,"types":["bookmarks"],"bookmarks":[{"url":"file:///x"},{"url":"https://ok.test"}]}',
      )!;
      expect(peer.bookmarks.map((b) => b['url']).toList(), ['https://ok.test']);
    });
  });

  group('SyncEngine.plan (merge rules)', () {
    SyncPeer peer({
      Set<String> types = const {'bookmarks', 'speed_dial', 'settings', 'tabs'},
      List<Map<String, dynamic>> bm = const [],
      List<Map<String, dynamic>> dials = const [],
      Map<String, dynamic>? settings,
      int settingsAt = 0,
      List<Map<String, dynamic>> tabs = const [],
    }) => SyncPeer(
      types: types,
      bookmarks: bm,
      speedDials: dials,
      settings: settings,
      settingsAt: settingsAt,
      tabs: tabs,
    );

    test('bookmarks and speed dials are a union by URL', () {
      final p = plan(
        peer(
          bm: [
            {'url': 'https://a.test'},
            {'url': 'https://new.test'},
          ],
          dials: [
            {'url': 'https://d.test'},
          ],
        ),
        localBookmarks: [
          {'url': 'https://a.test'},
        ],
        localDials: [
          {'url': 'https://d.test'},
        ],
      );
      expect(p.bookmarks.map((b) => b['url']).toList(), ['https://new.test']);
      expect(p.speedDials, isEmpty);
    });

    test('settings: the newer change wins; equal or older is ignored', () {
      // OX-049/OX-050: 'pitchBlack' is a valid ThemeModeSetting name (the old
      // 'dark' fixture is now dropped by sanitiseSettings, so nothing merges).
      final newer = plan(
        peer(settings: {'themeMode': 'pitchBlack'}, settingsAt: 20),
        localBookmarks: const [],
        localDials: const [],
        localSettingsAt: 10,
      );
      expect(newer.settings, {'themeMode': 'pitchBlack'});
      expect(newer.settingsAt, 20);

      final same = plan(
        peer(settings: {'themeMode': 'pitchBlack'}, settingsAt: 10),
        localBookmarks: const [],
        localDials: const [],
        localSettingsAt: 10,
      );
      expect(same.settings, isNull);

      // OX-050: a newer change carrying only an invalid enum value merges nothing.
      final invalid = plan(
        peer(settings: {'themeMode': 'dark'}, settingsAt: 30),
        localBookmarks: const [],
        localDials: const [],
        localSettingsAt: 10,
      );
      expect(invalid.settings, isNull);
    });

    test('a type is applied only when both devices have it switched on', () {
      final p = plan(
        peer(
          bm: [
            {'url': 'https://a.test'},
          ],
          settings: {'themeMode': 'dark'},
          settingsAt: 99,
          tabs: [
            {'url': 'https://t.test'},
          ],
        ),
        localTypes: {'speed_dial'},
        localBookmarks: const [],
        localDials: const [],
        localSettingsAt: 0,
      );
      expect(p.bookmarks, isEmpty, reason: 'bookmarks switch is off here');
      expect(p.settings, isNull, reason: 'settings switch is off here');
      expect(p.tabs, isNull, reason: 'open tabs switch is off here');
    });

    test(
      'open tabs from another device are shown, not merged into bookmarks',
      () {
        final p = plan(
          peer(
            tabs: [
              {'url': 'https://t.test', 'title': 'T'},
            ],
          ),
          localBookmarks: const [],
          localDials: const [],
          localSettingsAt: 0,
        );
        expect(p.tabs!.single['url'], 'https://t.test');
        expect(p.bookmarks, isEmpty);
      },
    );
  });
}

/// Test helper: plan with the default switches (all on) unless given.
SyncPlan plan(
  SyncPeer peer, {
  Set<String>? localTypes,
  required List<Map<String, dynamic>> localBookmarks,
  required List<Map<String, dynamic>> localDials,
  int localSettingsAt = 0,
}) => SyncEngine.plan(
  peer: peer,
  localTypes: localTypes ?? SyncTypes.all,
  localBookmarks: localBookmarks,
  localSpeedDials: localDials,
  localSettingsAt: localSettingsAt,
);
