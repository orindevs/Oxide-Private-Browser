import 'dart:io';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/webview_manager.dart';
import 'package:oxide_browser/state/burn_scope.dart';
import 'package:oxide_browser/theme/oxide_motion.dart';
import 'package:oxide_browser/widgets/burn_progress_sheet.dart';

void main() {
  test('burn progress fractions advance by real stage', () {
    expect(const BurnProgress(BurnStage.closingTabs).fraction, lessThan(0.5));
    expect(const BurnProgress(BurnStage.clearingSiteData).fraction, 0.55);
    expect(const BurnProgress(BurnStage.done).fraction, 1.0);
  });

  test('burn summary shows real counts', () {
    expect(
      burnSummaryFor(
        BurnScope.standard,
        const BurnProgress(BurnStage.done, tabsClosed: 3, historyEntries: 12),
      ),
      contains('Burned 3 tabs · 12 history entries'),
    );
    expect(
      burnSummaryFor(
        BurnScope.private,
        const BurnProgress(BurnStage.done, tabsClosed: 1),
      ),
      contains('Burned 1 tab'),
    );
  });

  test('standard burn clears traces and checks every result', () {
    final src = File('lib/state/burn_scope.dart').readAsStringSync();
    expect(src, contains('forgetClosedTabs(since: since)'));
    expect(src, contains('clearArchivedTabs()'));
    expect(src, contains('resetShieldTotals()'));
    expect(
      src,
      contains('ok = await DataStore.clearHistory(since: since) && ok'),
    );
    expect(src, contains('BurnStage.clearingSiteData'));
  });

  testWidgets('burn sheet shows stage, then done summary', (tester) async {
    final progress = ValueNotifier<BurnProgress>(
      const BurnProgress(BurnStage.clearingSiteData, tabsClosed: 2),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BurnProgressSheet(
            progress: progress,
            scope: BurnScope.standard,
          ),
        ),
      ),
    );
    expect(find.text('Burning…'), findsOneWidget);
    expect(find.text('Clearing cookies, cache & site data…'), findsOneWidget);
    progress.value = const BurnProgress(
      BurnStage.done,
      tabsClosed: 2,
      historyEntries: 5,
    );
    await tester.pump();
    expect(find.text('Burned'), findsOneWidget);
    expect(find.textContaining('Burned 2 tabs · 5 history'), findsOneWidget);
  });

  testWidgets('burn sheet reduced motion renders without ticker', (
    tester,
  ) async {
    OxideMotion.apply(AnimationSpeed.reduced, reduceMotion: true);
    addTearDown(() => OxideMotion.apply(AnimationSpeed.full));
    final progress = ValueNotifier<BurnProgress>(
      const BurnProgress(BurnStage.closingTabs),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BurnProgressSheet(progress: progress, scope: BurnScope.private),
        ),
      ),
    );
    expect(find.text('Burning…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(tester.takeException(), isNull);
  });

  // Burn did not finish (21 Dec 2026): legacy WebView wipe ran on a
  // background executor, native error tags were discarded in Dart, and
  // disposeTabNow had no timeout.
  group('burn failure surfacing', () {
    test('error tags are sanitized, deduped and capped', () {
      expect(
        burnErrorTags([
          'legacy_timeout',
          'cache:delete_failed',
          'legacy_timeout',
          'https://example.com/secret',
          42,
          'a',
          'b',
          'c',
          'd',
        ]),
        ['legacy_timeout', 'cache:delete_failed', 'a', 'b'],
      );
      expect(burnErrorTags(null), isEmpty);
      expect(burnErrorTags('timeout'), isEmpty);
    });

    test('failure notice carries the native tags', () {
      expect(
        burnFailureNotice(BurnScope.standard, const ['legacy_timeout']),
        contains('(legacy_timeout)'),
      );
      expect(
        burnFailureNotice(BurnScope.private, const []),
        'Burn did not finish. Private data may not be wiped.',
      );
    });

    test('legacy framework wipe is main-thread, cache stays on worker', () {
      final kt = File(
        'android/app/src/main/kotlin/org/oxide/browser/BurnManager.kt',
      ).readAsStringSync();
      final body = kt.substring(kt.indexOf('fun clearLegacyWebData'));
      // CookieManager/WebStorage are dispatched to main before use, and
      // never inside the background executor block.
      expect(
        body.indexOf('main.post {'),
        lessThan(body.indexOf('cm.removeAllCookies')),
      );
      expect(
        body.indexOf('legacyWorker.execute'),
        greaterThan(body.indexOf('cm.removeAllCookies')),
      );
      expect(body, contains('LEGACY_TIMEOUT_MS'));
      expect(body, contains('"legacy_timeout"'));
      // A surviving empty directory is not a failure; a surviving file is.
      expect(body, contains('walkTopDown().any { it.isFile }'));
    });

    test('TabManager dispose is guarded and errors propagate', () {
      final kt = File(
        'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
      ).readAsStringSync();
      expect(kt, contains('private fun disposePage(tab: Tab): String?'));
      expect(kt, contains('disposeErrors'));
      // No unguarded dispose left outside disposePage/closeContainerSessions.
      expect('tab.page?.dispose()'.allMatches(kt).length, 0);
      expect(kt, contains('context:main_unavailable'));
    });

    testWidgets('failed sheet shows the error tags', (tester) async {
      final progress = ValueNotifier<BurnProgress>(
        const BurnProgress(
          BurnStage.failed,
          tabsClosed: 1,
          errors: ['legacy_timeout'],
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BurnProgressSheet(
              progress: progress,
              scope: BurnScope.standard,
            ),
          ),
        ),
      );
      expect(find.textContaining('legacy_timeout'), findsOneWidget);
    });
  });

  group('disposeTabNow', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('org.oxide.browser/gecko');
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('native ok:false (wipe_timeout) is not success', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        return {
          'ok': false,
          'errors': ['wipe_timeout'],
        };
      });
      expect(await WebViewManager().disposeTabNow('t-fail'), isFalse);
    });

    test('native ok:true is success', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {'ok': true, 'errors': <String>[]},
      );
      expect(await WebViewManager().disposeTabNow('t-ok'), isTrue);
    });

    test('a lost channel reply times out instead of hanging', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (call) => Completer<Object?>().future,
      );
      expect(
        await WebViewManager().disposeTabNow(
          't-hang',
          timeout: const Duration(milliseconds: 50),
        ),
        isFalse,
      );
    });
  });
}
