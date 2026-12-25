// Item 7: import/export parsers (Firefox/Chrome bookmark JSON,
// Takeout/CSV history, Bitwarden JSON passwords, dedupe), tab
// hygiene (duplicates + tidy suggestions) and PDF depth logic
// (match/link parsing, annotation payload, link safety).
import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/services/bookmark_io.dart';
import 'package:oxide_browser/services/history_io.dart';
import 'package:oxide_browser/services/pdf_tools.dart';
import 'package:oxide_browser/services/tab_hygiene.dart';
import 'package:oxide_browser/services/vault_csv.dart';

TabModel _tab(
  String id,
  String url, {
  TabKind kind = TabKind.standard,
  String? groupId,
  String? spaceId,
  bool isPinned = false,
  int? containerSlot,
}) => TabModel(
  id: id,
  title: id,
  url: url,
  displayHost: Uri.tryParse(url)?.host ?? '',
  kind: kind,
  groupId: groupId,
  spaceId: spaceId,
  isPinned: isPinned,
  containerSlot: containerSlot,
);

void main() {
  group('bookmark JSON trees', () {
    test('Firefox backup keeps folders, drops place:/onion/javascript', () {
      final text = jsonEncode({
        'guid': 'root________',
        'title': '',
        'type': 'text/x-moz-place-container',
        'children': [
          {
            'guid': 'menu________',
            'title': 'menu',
            'root': 'placesRoot',
            'type': 'text/x-moz-place-container',
            'children': [
              {
                'title': 'News',
                'type': 'text/x-moz-place-container',
                'children': [
                  {
                    'title': 'Example',
                    'type': 'text/x-moz-place',
                    'uri': 'https://example.com/a',
                    'dateAdded': 1700000000000000,
                    'tags': 'Daily, news',
                  },
                  {
                    'title': 'Onion',
                    'type': 'text/x-moz-place',
                    'uri': 'http://abc.onion/',
                  },
                  {
                    'title': 'Smart',
                    'type': 'text/x-moz-place',
                    'uri': 'place:sort=8&maxResults=10',
                  },
                ],
              },
            ],
          },
        ],
      });
      final parsed = BookmarkIo.parse(text);
      expect(parsed, hasLength(1));
      expect(parsed.single['url'], 'https://example.com/a');
      expect(parsed.single['folder'], 'News');
      expect(parsed.single['at'], 1700000000000);
      expect(parsed.single['tags'], ['daily', 'news']);
    });

    test('Chrome/Brave Bookmarks file keeps folders and dates', () {
      final text = jsonEncode({
        'roots': {
          'bookmark_bar': {
            'type': 'folder',
            'name': 'Bookmarks bar',
            'children': [
              {
                'type': 'folder',
                'name': 'Dev',
                'children': [
                  {
                    'type': 'url',
                    'name': 'Dart',
                    'url': 'https://dart.dev/',
                    // 2023-11-14 in Chrome epoch microseconds.
                    'date_added': '13344473600000000',
                  },
                ],
              },
              {'type': 'url', 'name': 'Bad', 'url': 'javascript:alert(1)'},
            ],
          },
          'other': {'type': 'folder', 'name': 'Other', 'children': []},
        },
        'version': 1,
      });
      final parsed = BookmarkIo.parse(text);
      expect(parsed, hasLength(1));
      expect(parsed.single['folder'], 'Dev');
      expect(parsed.single['at'], 1700000000000);
    });
  });

  group('history import', () {
    test('Google Takeout BrowserHistory.json, deduped newest first', () {
      final text = jsonEncode({
        'Browser History': [
          {
            'title': 'Old visit',
            'url': 'https://example.com/a',
            'time_usec': 1700000000000000,
          },
          {
            'title': 'New visit',
            'url': 'https://example.com/a',
            'time_usec': 1700003600000000,
          },
          {
            'title': 'Onion',
            'url': 'http://abc.onion/',
            'time_usec': 1700003600000000,
          },
          {'title': 'No url', 'time_usec': 1700003600000000},
        ],
      });
      final parsed = HistoryIo.parse(text, now: 1700010000000)!;
      expect(parsed.format, 'takeout');
      expect(parsed.rows, hasLength(1));
      expect(parsed.rows.single['title'], 'New visit');
      expect(parsed.rows.single['at'], 1700003600000);
      expect(parsed.duplicates, 1);
      expect(parsed.skipped, 2);
    });

    test('CSV history with quoted titles; unknown layout refused', () {
      const csv =
          'url,title,last_visit_time\n'
          'https://example.com/x,"Hello, world",1700000000\n'
          'https://user:pass@example.com/y,Creds,1700000000\n';
      final parsed = HistoryIo.parse(csv, now: 1700010000000)!;
      expect(parsed.format, 'csv');
      expect(parsed.rows, hasLength(1));
      expect(parsed.rows.single['title'], 'Hello, world');
      expect(parsed.rows.single['at'], 1700000000000);
      expect(parsed.skipped, 1);
      expect(HistoryIo.parse('just some text'), isNull);
      expect(HistoryIo.parse('{not json'), isNull);
    });

    test('future timestamps fall back to import time', () {
      final parsed = HistoryIo.parse(
        '[{"url":"https://example.com/","title":"X","at":99999999999999}]',
        now: 1700010000000,
      )!;
      expect(parsed.rows.single['at'], 1700010000000);
    });
  });

  group('password import dedupe + Bitwarden JSON', () {
    test('CSV duplicate site+username keeps the later row', () {
      const csv =
          'name,url,username,password\n'
          'Example,https://example.com,alice,old\n'
          'Example,https://example.com,alice,new\n'
          'Example,https://example.com,bob,other\n';
      final parsed = VaultCsv.decodeImport(csv);
      expect(parsed.rows, hasLength(2));
      expect(parsed.duplicates, 1);
      expect(
        parsed.rows.firstWhere((r) => r.username == 'alice').password,
        'new',
      );
    });

    test('Bitwarden JSON export, non-logins skipped', () {
      final text = jsonEncode({
        'items': [
          {
            'type': 1,
            'name': 'Example',
            'login': {
              'username': 'alice',
              'password': 'secret',
              'uris': [
                {'uri': 'https://example.com/login'},
                {'uri': 'android://com.example'},
              ],
            },
          },
          {'type': 2, 'name': 'Note', 'notes': 'hi'},
          {
            'type': 1,
            'login': {'username': 'x', 'password': '', 'uris': []},
          },
        ],
      });
      final parsed = VaultCsv.decodeImport(text);
      expect(parsed.format, 'bitwarden');
      expect(parsed.rows, hasLength(1));
      expect(parsed.rows.single.site, 'https://example.com');
      expect(parsed.skipped, 2);
    });

    test('Firefox logins.json (encrypted) is refused, not misread', () {
      expect(
        () => VaultCsv.decodeImport(
          '{"nextId":2,"logins":[{"hostname":"https://example.com",'
          '"encryptedUsername":"x","encryptedPassword":"y"}]}',
        ),
        throwsFormatException,
      );
    });
  });

  group('tab hygiene', () {
    test('duplicates mirror the provider rule', () {
      final tabs = [
        _tab('a', 'https://example.com/', spaceId: 'mine'),
        _tab('b', 'https://example.com/', spaceId: 'mine'),
        _tab('c', 'https://example.com/', containerSlot: 1, spaceId: 'mine'),
        _tab('d', 'oxide://newtab'),
        _tab('e', 'oxide://newtab'),
        _tab('f', 'https://example.com/', kind: TabKind.privateTab),
        _tab('g', 'https://example.com/', kind: TabKind.privateTab),
        _tab('h', 'https://example.com/', spaceId: 'other'),
      ];
      final standard = duplicateTabs(
        tabs,
        kind: TabKind.standard,
        activeSpaceId: 'mine',
      );
      // b duplicates a; c is another container; h is another Space.
      expect(standard.map((t) => t.id), ['b']);
      final private = duplicateTabs(tabs, kind: TabKind.privateTab);
      expect(private.map((t) => t.id), ['g']);
    });

    test('tidy suggests 3+ ungrouped same-site standard tabs only', () {
      final tabs = [
        _tab('a', 'https://www.example.com/1'),
        _tab('b', 'https://example.com/2'),
        _tab('c', 'https://example.com/3'),
        _tab('d', 'https://example.com/4', groupId: 'g1'),
        _tab('e', 'https://example.com/5', isPinned: true),
        _tab('f', 'https://news.example.org/1'),
        _tab('g', 'https://news.example.org/2'),
        _tab('h', 'https://example.com/6', kind: TabKind.privateTab),
        _tab('i', 'oxide://newtab'),
      ];
      final suggestions = tidySuggestions(tabs);
      expect(suggestions, hasLength(1));
      expect(suggestions.single.host, 'example.com');
      expect(suggestions.single.tabs.map((t) => t.id), ['a', 'b', 'c']);
    });
  });

  group('pdf tools', () {
    test('matches and links parse, unsafe links dropped', () {
      final matches = parsePdfMatches([
        {
          'page': 2,
          'bounds': [
            [10.0, 20.0, 110.0, 40.0],
          ],
        },
        {'page': -1, 'bounds': []},
        'junk',
      ]);
      expect(matches, hasLength(1));
      expect(matches.single.page, 2);
      expect(matches.single.bounds.single.width, 100);

      final links = parsePdfLinks(
        [
          {
            'uri': 'https://example.com/',
            'bounds': [
              [0.0, 0.0, 50.0, 10.0],
            ],
          },
          {
            'uri': 'javascript:alert(1)',
            'bounds': [
              [0.0, 0.0, 50.0, 10.0],
            ],
          },
          {
            'uri': 'https://user:pass@example.com/',
            'bounds': [
              [0.0, 0.0, 50.0, 10.0],
            ],
          },
        ],
        [
          {
            'page': 4,
            'bounds': [
              [0.0, 20.0, 50.0, 30.0],
            ],
          },
        ],
      );
      expect(links, hasLength(2));
      expect(links.first.uri, 'https://example.com/');
      expect(links.last.destPage, 4);
      expect(isOpenablePdfLink('mailto:a@example.com'), isTrue);
      expect(isOpenablePdfLink('file:///etc/passwd'), isFalse);
      expect(isOnionPdfLink('http://abc.onion/'), isTrue);
    });

    test('annotation payload clamps and drops tiny marks', () {
      final payload = pdfAnnotationPayload(
        strokes: [
          const PdfStroke(
            page: 0,
            points: [Offset(-0.5, 0.5), Offset(0.5, 0.5), Offset(1.5, 0.5)],
          ),
          const PdfStroke(page: 0, points: [Offset(0.1, 0.1)]),
        ],
        highlights: [
          const PdfHighlight(page: 1, rect: Rect.fromLTRB(0.1, 0.1, 0.9, 0.2)),
          const PdfHighlight(
            page: 1,
            rect: Rect.fromLTRB(0.1, 0.1, 0.101, 0.101),
          ),
        ],
      );
      final strokes = payload['strokes'] as List;
      expect(strokes, hasLength(1));
      expect((strokes.single['points'] as List).first, [0.0, 0.5]);
      expect(payload['highlights'] as List, hasLength(1));
    });

    test('rect scaling and stroke simplification', () {
      final scaled = scalePdfRect(
        const Rect.fromLTRB(61.2, 79.2, 122.4, 158.4),
        const Size(612, 792),
        const Size(360, 466),
      );
      expect(scaled.left, closeTo(36, 0.01));
      expect(scaled.top, closeTo(46.6, 0.01));
      final simplified = simplifyStroke([
        const Offset(0, 0),
        const Offset(0.0005, 0),
        const Offset(0.001, 0),
        const Offset(0.5, 0),
        const Offset(1, 0),
      ]);
      expect(simplified.length, lessThan(5));
      expect(simplified.first, Offset.zero);
      expect(simplified.last, const Offset(1, 0));
    });
  });

  group('inactive tabs settings', () {
    test('defaults: inactive after 21 days, auto-close after 3 months', () {
      const settings = SettingsState();
      expect(settings.inactiveTabsAfter, InactiveTabsAfter.after21Days);
      expect(settings.autoCloseTabs, AutoCloseTabs.after90Days);
      expect(
        inactiveThresholdFor(settings.inactiveTabsAfter),
        const Duration(days: 21),
      );
      expect(autoCloseWindow(settings.autoCloseTabs), const Duration(days: 90));
      expect(inactiveThresholdFor(InactiveTabsAfter.never), isNull);
    });

    test('saved choices survive upgrade; missing keys take new defaults', () {
      final saved = settingsStateFromJson({
        'autoCloseTabs': 'never',
        'inactiveTabsAfter': 'after7Days',
      }, const SettingsState());
      expect(saved.autoCloseTabs, AutoCloseTabs.never);
      expect(saved.inactiveTabsAfter, InactiveTabsAfter.after7Days);
      final fresh = settingsStateFromJson({}, const SettingsState());
      expect(fresh.autoCloseTabs, AutoCloseTabs.after90Days);
      expect(fresh.inactiveTabsAfter, InactiveTabsAfter.after21Days);
      final roundTrip = settingsStateFromJson(
        const SettingsState(
          autoCloseTabs: AutoCloseTabs.after90Days,
          inactiveTabsAfter: InactiveTabsAfter.never,
        ).toJson(),
        const SettingsState(),
      );
      expect(roundTrip.autoCloseTabs, AutoCloseTabs.after90Days);
      expect(roundTrip.inactiveTabsAfter, InactiveTabsAfter.never);
    });
  });
}
