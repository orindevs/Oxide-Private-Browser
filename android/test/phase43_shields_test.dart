// 15 Dec 2026: Oxide Shields redesign. Summary card, segmented level pill, filter list freshness,
// regional lists, custom rules, Strict fingerprinting, and HTTPS-Only in Advanced blocking.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/anti_fingerprint.dart';
import 'package:oxide_browser/services/filter_list_meta.dart';
import 'package:oxide_browser/services/filter_lists.dart';
import 'package:oxide_browser/services/tracker_report.dart';
import 'package:oxide_browser/widgets/shield_widgets.dart';

Map<String, dynamic> _dayStore(DateTime day, {required int trackers, required int ads}) => {
      TrackerReport.dayKey(day): {'trackers': trackers, 'ads': ads, 'domains': <String, int>{}},
    };

void main() {
  final now = DateTime(2026, 12, 16, 10, 0);
  DateTime daysAgo(int n) => DateTime(now.year, now.month, now.day - n);

  group('number formatting', () {
    test('bytes are whole numbers in KB or MB', () {
      expect(formatBytesShort(0), '0 KB');
      expect(formatBytesShort(10), '1 KB');
      expect(formatBytesShort(2048), '2 KB');
      expect(formatBytesShort(5 * 1024 * 1024), '5 MB');
    });

    test('durations are whole numbers in seconds, minutes or hours', () {
      expect(formatDurationShort(0), '0 s');
      expect(formatDurationShort(38), '38 s');
      expect(formatDurationShort(240), '4 min');
      expect(formatDurationShort(7200), '2 h');
    });

    test('thousands separators', () {
      expect(FilterListMeta.groupDigits(999), '999');
      expect(FilterListMeta.groupDigits(1234), '1,234');
      expect(FilterListMeta.groupDigits(1234567), '1,234,567');
      expect(FilterListMeta.groupDigits(-1234), '-1,234');
    });
  });

  group('tracker report, seven days', () {
    test('daily totals run oldest first and cover seven days', () {
      final store = {
        ..._dayStore(now, trackers: 3, ads: 0),
        ..._dayStore(daysAgo(5), trackers: 1, ads: 1),
      };
      final daily = TrackerReport.weekDaily(store, now);
      expect(daily.length, 7);
      expect(daily.last, 3, reason: 'today is last');
      expect(daily[1], 2, reason: 'five days ago is index 1');
      expect(daily.fold<int>(0, (a, b) => a + b), 5);
    });

    test('days older than seven are not counted', () {
      final store = _dayStore(daysAgo(8), trackers: 50, ads: 50);
      expect(TrackerReport.weekDaily(store, now).fold<int>(0, (a, b) => a + b), 0);
      expect(TrackerReport.weekEstimates(store, now).blocked, 0);
    });

    test('estimates are whole numbers from the stated per-block assumptions', () {
      final store = _dayStore(now, trackers: 60, ads: 40);
      final e = TrackerReport.weekEstimates(store, now);
      expect(e.blocked, 100);
      expect(e.bytesSaved, 100 * TrackerReport.kEstBytesPerBlock);
      expect(e.secondsSaved, (100 * TrackerReport.kEstMsPerBlock) ~/ 1000);
      expect(e.secondsSaved, 4);
    });

    test('the byte estimate matches the native engine (2 KB per block)', () {
      expect(TrackerReport.kEstBytesPerBlock, 2048);
    });
  });

  group('filter list freshness', () {
    test('never updated when there is no record', () {
      expect(FilterListMeta.summary(rules: null, at: null), 'Never updated. Downloads the enabled lists now.');
    });

    test('shows the rule count and the time of the last update', () {
      final at = DateTime(2026, 12, 15, 3, 10);
      expect(FilterListMeta.summary(rules: 12345, at: at), '12,345 rules · Last updated 15 Dec 2026, 03:10');
    });

    test('fromJson reads the saved record', () {
      final ms = DateTime(2026, 12, 15, 3, 10).millisecondsSinceEpoch;
      final m = FilterListMeta.fromJson({'rules': 900, 'at': ms});
      expect(m.rules, 900);
      expect(m.at?.hour, 3);
      expect(FilterListMeta.fromJson(null).rules, isNull);
    });
  });

  group('regional and language lists', () {
    test('unknown ids are dropped', () {
      const s = SettingsState(regionalFilterLists: 'de, xx ,fr');
      expect(regionalFilterIds(s), ['de', 'fr']);
    });

    test('an enabled regional list is loaded and downloaded', () {
      const s = SettingsState(regionalFilterLists: 'de');
      expect(enabledFilterFiles(s), contains('regional_de.txt'));
      final item = filterDownloadItems(s).firstWhere((e) => e['file'] == 'regional_de.txt');
      expect(item['url'], 'https://easylist.to/easylistgermany/easylistgermany.txt');
    });

    test('regional lists are off by default', () {
      expect(enabledFilterFiles(const SettingsState()).where((f) => f.startsWith('regional_')), isEmpty);
    });

    test('every regional file name matches the native name rule', () {
      final rule = RegExp(r'^[a-z0-9_]{1,80}\.txt$');
      for (final r in kRegionalFilterLists) {
        expect(rule.hasMatch(r.file), isTrue, reason: r.file);
        expect(r.url.startsWith('https://'), isTrue, reason: r.url);
      }
    });
  });

  group('custom rules', () {
    test('counts rule lines and skips comments, headers and blank lines', () {
      const text = '||ads.example^\n! a comment\n\n[Adblock Plus 2.0]\n@@||cdn.example^\n';
      expect(customRuleLines(text), 2);
    });

    test('the size limit matches the native limit', () {
      expect(kCustomRulesMaxChars, 262144);
    });

    test('the custom rules text is in the settings JSON', () {
      const s = SettingsState(customRules: '||ads.example^');
      final json = s.toJson();
      expect(json['customRules'], '||ads.example^');
      expect(settingsStateFromJson(json, const SettingsState()).customRules, '||ads.example^');
    });
  });

  group('fingerprinting and HTTPS-Only', () {
    test('Strict adds timezone spoofing; Standard does not', () {
      expect(AntiFingerprintConfig.fromSettings(const SettingsState(fingerprintStrict: false)).timezone, isFalse);
      expect(AntiFingerprintConfig.fromSettings(const SettingsState(fingerprintStrict: true)).timezone, isTrue);
    });

    test('Strict is off by default and survives a settings JSON round trip', () {
      expect(const SettingsState().fingerprintStrict, isFalse);
      const s = SettingsState(fingerprintStrict: true);
      expect(settingsStateFromJson(s.toJson(), const SettingsState()).fingerprintStrict, isTrue);
    });

    test('HTTPS-Only in Advanced blocking maps to the existing HTTPS mode', () {
      expect(const SettingsState().httpsMode, isNot(HttpsMode.off));
    });
  });

  group('copy', () {
    test('the level hint is one line for each level', () {
      for (final v in ShieldLevel.values) {
        expect(shieldLevelHint(v).contains('\n'), isFalse, reason: v.name);
        expect(shieldLevelHint(v).isNotEmpty, isTrue);
      }
    });
  });

  group('widgets', () {
    testWidgets('the pill shows the selected level and reports a tap on another level', (tester) async {
      ShieldLevel? picked;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: OxideSegmentedPill<ShieldLevel>(
            values: const [ShieldLevel.aggressive, ShieldLevel.standard, ShieldLevel.disabled],
            labelOf: (v) => v.name,
            value: ShieldLevel.aggressive,
            onChanged: (v) => picked = v,
          ),
        ),
      ));
      expect(find.text('standard'), findsOneWidget);
      await tester.tap(find.text('standard'));
      await tester.pump();
      expect(picked, ShieldLevel.standard);
    });

    testWidgets('the summary card shows whole-number metrics and opens on tap', (tester) async {
      var opened = false;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ShieldSummaryCard(
            daily: const [0, 0, 0, 0, 0, 0, 1234],
            blocked: 1234,
            bytesSaved: 1234 * 2048,
            secondsSaved: 49,
            onTap: () => opened = true,
          ),
        ),
      ));
      expect(find.text('1,234'), findsOneWidget);
      expect(find.text('2 MB'), findsOneWidget);
      expect(find.text('49 s'), findsOneWidget);
      expect(find.text('Trackers & Ads Blocked'), findsOneWidget);
      expect(find.text('Est. Data Saved'), findsOneWidget);
      expect(find.text('Time Saved'), findsOneWidget);
      await tester.tap(find.byType(ShieldSummaryCard));
      expect(opened, isTrue);
    });
  });
}
