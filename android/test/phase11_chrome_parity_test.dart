import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/clear_range.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/widgets/recently_closed_sheet.dart';

BrowserNotifier _notifier() {
  final n = BrowserNotifier();
  addTearDown(n.dispose);
  return n;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Clear browsing data time range (11.1)', () {
    test('labels and order run from the shortest range to All time', () {
      expect(ClearRange.values.map((r) => r.label).toList(),
          ['Last hour', 'Last 24 hours', 'Last 7 days', 'Last 4 weeks', 'All time']);
    });

    test('cut-off times are measured back from now; All time has no limit', () {
      final now = DateTime(2026, 12, 12, 12);
      expect(ClearRange.lastHour.since(now), DateTime(2026, 12, 12, 11));
      expect(ClearRange.last24Hours.since(now), DateTime(2026, 12, 11, 12));
      expect(ClearRange.last7Days.since(now), DateTime(2026, 12, 5, 12));
      expect(ClearRange.last4Weeks.since(now), DateTime(2026, 11, 14, 12));
      expect(ClearRange.allTime.since(now), isNull);
    });

    test('only All time allows cookies, cache, permissions and passwords', () {
      expect(scopeLimitedToAllTime(ClearRange.allTime), isFalse);
      for (final r in ClearRange.values.where((r) => !r.isAllTime)) {
        expect(scopeLimitedToAllTime(r), isTrue, reason: r.label);
      }
    });

    test('a range removes only history rows at or after the cut-off', () async {
      final now = DateTime.now();
      final old = now.subtract(const Duration(days: 3)).millisecondsSinceEpoch;
      final recent = now.subtract(const Duration(minutes: 10)).millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues({
        'history_v1': jsonEncode([
          {'url': 'https://a.example/new', 'title': 'new', 'at': recent},
          {'url': 'https://b.example/old', 'title': 'old', 'at': old},
        ]),
      });
      await DataStore.clearHistory(since: ClearRange.last24Hours.since(now));
      final left = await DataStore.history();
      expect(left.length, 1);
      expect(left.single['url'], 'https://b.example/old');
    });

    test('All time (no cut-off) still empties history, as before', () async {
      SharedPreferences.setMockInitialValues({
        'history_v1': jsonEncode([
          {'url': 'https://a.example/', 'title': 'a', 'at': 1},
        ]),
      });
      await DataStore.clearHistory();
      expect(await DataStore.history(), isEmpty);
    });

    test('host wipe still works without a time range', () async {
      SharedPreferences.setMockInitialValues({
        'history_v1': jsonEncode([
          {'url': 'https://a.example/x', 'title': 'a', 'at': 1},
          {'url': 'https://b.example/y', 'title': 'b', 'at': 2},
        ]),
      });
      await DataStore.clearHistory(host: 'a.example');
      final left = await DataStore.history();
      expect(left.map((e) => e['url']), ['https://b.example/y']);
    });
  });

  group('Recently closed tabs (11.2)', () {
    test('closing a standard page remembers it', () {
      final n = _notifier();
      n.createTab(url: 'https://news.example/story');
      final id = n.state.activeStandardTab!.id;
      n.closeTab(id);
      expect(n.state.recentlyClosed.length, 1);
      expect(n.state.recentlyClosed.single.url, 'https://news.example/story');
    });

    test('private and onion tabs are never remembered', () {
      final n = _notifier();
      final priv = n.createTab(kind: TabKind.privateTab, url: 'https://secret.example/');
      n.closeTab(priv);
      final onion = n.createTab(kind: TabKind.onion, url: 'http://abcdefghij.onion/');
      n.closeTab(onion);
      expect(n.state.recentlyClosed, isEmpty);
    });

    test('new-tab pages and oxide:// pages are not remembered', () {
      final n = _notifier();
      final blank = n.createTab(); // oxide://newtab
      n.closeTab(blank);
      final internal = n.createTab(url: 'oxide://settings');
      n.closeTab(internal);
      expect(n.state.recentlyClosed, isEmpty);
    });

    test('auto-close does not add to the list', () {
      final n = _notifier();
      n.createTab(url: 'https://old.example/');
      final id = n.state.standardTabs.last.id;
      n.closeTab(id, remember: false);
      expect(n.state.recentlyClosed, isEmpty);
    });

    test('the list keeps the newest 10 and drops older ones', () {
      final n = _notifier();
      for (var i = 0; i < 12; i++) {
        final id = n.createTab(url: 'https://site$i.example/');
        n.closeTab(id);
      }
      expect(n.state.recentlyClosed.length, kRecentlyClosedLimit);
      expect(n.state.recentlyClosed.first.url, 'https://site11.example/');
      expect(n.state.recentlyClosed.last.url, 'https://site2.example/');
    });

    test('reopen makes a standard tab with the same address and removes the entry', () {
      final n = _notifier();
      final id = n.createTab(url: 'https://back.example/page');
      n.closeTab(id);
      final item = n.state.recentlyClosed.single;
      final before = n.state.standardTabs.length;
      n.reopenClosedTab(item);
      expect(n.state.standardTabs.length, before + 1);
      expect(n.state.activeStandardTab!.url, 'https://back.example/page');
      expect(n.state.recentlyClosed, isEmpty);
    });

    test('forgetClosedTabs with a cut-off keeps only older entries', () async {
      final n = _notifier();
      n.createTab(url: 'https://one.example/');
      n.closeTab(n.state.standardTabs.last.id);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final cutoff = DateTime.now();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      n.createTab(url: 'https://two.example/');
      n.closeTab(n.state.standardTabs.last.id);
      expect(n.state.recentlyClosed.length, 2);
      n.forgetClosedTabs(since: cutoff);
      expect(n.state.recentlyClosed.map((c) => c.url), ['https://one.example/']);
    });

    test('forgetClosedTabs with no cut-off clears the list', () {
      final n = _notifier();
      n.createTab(url: 'https://x.example/');
      n.closeTab(n.state.standardTabs.last.id);
      n.forgetClosedTabs();
      expect(n.state.recentlyClosed, isEmpty);
    });

    test('burn session empties the list', () async {
      final n = _notifier();
      n.createTab(url: 'https://gone.example/');
      n.closeTab(n.state.standardTabs.last.id);
      expect(n.state.recentlyClosed, isNotEmpty);
      await n.burnSession();
      expect(n.state.recentlyClosed, isEmpty);
    });

    testWidgets('the sheet lists closed tabs and reopens one on tap', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => TextButton(
                  onPressed: () => showRecentlyClosedSheet(ctx),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      final container = ProviderScope.containerOf(tester.element(find.text('open')));
      final notifier = container.read(browserProvider.notifier);
      // Remember one tab, then open the sheet.
      notifier.createTab(url: 'https://sheet.example/read');
      notifier.closeTab(notifier.state.standardTabs.last.id);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('Recently closed'), findsOneWidget);
      expect(find.textContaining('sheet.example'), findsWidgets);

      final before = notifier.state.standardTabs.length;
      await tester.tap(find.textContaining('sheet.example').first);
      await tester.pumpAndSettle();
      expect(notifier.state.standardTabs.length, before + 1);
      expect(notifier.state.recentlyClosed, isEmpty);
    });

    testWidgets('the sheet shows an empty message when nothing was closed', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => TextButton(
                  onPressed: () => showRecentlyClosedSheet(ctx),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('No recently closed tabs'), findsOneWidget);
    });
  });
}
