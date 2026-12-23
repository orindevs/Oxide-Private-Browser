import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/batch_b_models.dart';
import 'package:oxide_browser/screens/batch_b_screens.dart';
import 'package:oxide_browser/screens/reader_view.dart';
import 'package:oxide_browser/services/batch_b_logic.dart';
import 'package:oxide_browser/services/data_store.dart';
import 'package:oxide_browser/widgets/clean_share_sheet.dart';
import 'package:oxide_browser/widgets/overflow_menu_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('tab search', () {
    test('every token must match title, url or host', () {
      expect(
        tabSearchMatches(
          title: 'Privacy - Wikipedia',
          url: 'https://en.wikipedia.org/wiki/Privacy',
          host: 'en.wikipedia.org',
          query: 'wiki privacy',
        ),
        isTrue,
      );
      expect(
        tabSearchMatches(
          title: 'Privacy - Wikipedia',
          url: 'https://en.wikipedia.org/wiki/Privacy',
          host: 'en.wikipedia.org',
          query: 'wiki cooking',
        ),
        isFalse,
      );
      expect(
        tabSearchMatches(
          title: 'A',
          url: 'https://a.example',
          host: 'a',
          query: '  ',
        ),
        isTrue,
      );
    });
  });

  group('archived tabs store', () {
    test('round-trip, dedupe to top, remove, onion refused', () async {
      expect(
        await DataStore.addArchivedTab(
          const ArchivedTab(
            url: 'https://example.com/a',
            title: 'A',
            archivedAt: 1,
            containerSlot: 2,
          ),
        ),
        isTrue,
      );
      expect(
        await DataStore.addArchivedTab(
          const ArchivedTab(url: 'https://x.onion/', title: 'O', archivedAt: 2),
        ),
        isFalse,
      );
      await DataStore.addArchivedTab(
        const ArchivedTab(
          url: 'https://example.com/b',
          title: 'B',
          archivedAt: 3,
        ),
      );
      await DataStore.addArchivedTab(
        const ArchivedTab(
          url: 'https://example.com/a',
          title: 'A2',
          archivedAt: 4,
        ),
      );
      var items = await DataStore.archivedTabs();
      expect(items.map((i) => i.title), ['A2', 'B']);
      expect(items.first.containerSlot, isNull);
      expect(
        await DataStore.removeArchivedTab('https://example.com/a'),
        isTrue,
      );
      items = await DataStore.archivedTabs();
      expect(items.single.title, 'B');
    });

    test('burn on exit keeps archived tabs off disk', () async {
      SharedPreferences.setMockInitialValues({'burn_on_exit': true});
      expect(
        await DataStore.addArchivedTab(
          const ArchivedTab(
            url: 'https://example.com/',
            title: 'A',
            archivedAt: 1,
          ),
        ),
        isFalse,
      );
      expect(await DataStore.archivedTabs(), isEmpty);
    });
  });

  group('page archives store', () {
    test('round-trip, replace same url, caps, remove', () async {
      final big = 'x' * (PageArchive.maxTextChars + 10);
      expect(
        await DataStore.addPageArchive(
          PageArchive(
            id: '1',
            url: 'https://example.com/a',
            title: 'A',
            savedAt: 1,
            text: big,
            html: '<p>hi</p>',
          ),
        ),
        isTrue,
      );
      await DataStore.addPageArchive(
        const PageArchive(
          id: '2',
          url: 'https://example.com/a',
          title: 'A newer',
          savedAt: 2,
          text: 'hello world',
          html: '<p>hello</p>',
        ),
      );
      final items = await DataStore.pageArchives();
      expect(items.length, 1);
      expect(items.single.title, 'A newer');
      expect(items.single.matches('hello'), isTrue);
      expect(await DataStore.removePageArchive('2'), isTrue);
      expect(await DataStore.pageArchives(), isEmpty);
    });

    test('private/onion-style urls refused by the model', () {
      expect(isArchivableUrl('https://example.com'), isTrue);
      expect(isArchivableUrl('https://x.onion'), isFalse);
      expect(isArchivableUrl('oxide://newtab'), isFalse);
      expect(isArchivableUrl('file:///etc/passwd'), isFalse);
    });
  });

  group('reader TTS chunking', () {
    test('splits long text without dropping words or exceeding cap', () {
      final text = List.filled(200, 'Sentence number here.').join(' ');
      final chunks = splitForTts(text, maxChars: 200);
      expect(chunks.length, greaterThan(1));
      expect(chunks.every((c) => c.length <= 200), isTrue);
      expect(chunks.join(' '), text);
    });

    test('title first, code blocks skipped, block index kept', () {
      final chunks = readerTtsChunks(
        title: 'My Article',
        blocks: const [
          (kind: 'p', text: 'First paragraph.'),
          (kind: 'c', text: 'code();'),
          (kind: 'p', text: 'Second paragraph.'),
        ],
      );
      expect(chunks.map((c) => c.blockIndex), [-1, 0, 2]);
      expect(chunks.first.text, 'My Article');
    });
  });

  group('screenshot plan', () {
    test('short page is one shot', () {
      final plan = screenshotPlan(pageHeightCss: 800, viewportCss: 900);
      expect(plan.offsets, [0]);
      expect(plan.truncated, isFalse);
    });

    test('long page stitches viewport steps and lands on the bottom', () {
      final plan = screenshotPlan(pageHeightCss: 5000, viewportCss: 1000);
      expect(plan.offsets, [0, 1000, 2000, 3000, 4000]);
      expect(plan.truncated, isFalse);
    });

    test('huge page is capped and reported truncated', () {
      final plan = screenshotPlan(pageHeightCss: 200000, viewportCss: 1000);
      expect(plan.offsets.length, lessThanOrEqualTo(30));
      expect(plan.truncated, isTrue);
    });
  });

  group('fingerprint evaluation', () {
    const probe = {
      'canvasHash': 'abcd1234',
      'canvasHashRepeat': 'abcd1234',
      'webglVendor': 'ARM',
      'webglRenderer': 'Mali-G715',
      'hardwareConcurrency': '4',
      'deviceMemory': '4',
      'fonts': 'hidden (non-standard fonts unavailable)',
      'timezone': 'Europe/London',
      'userAgent': 'Mozilla/5.0',
    };

    test('spoofed surfaces are protected, timezone info when off', () {
      final results = evaluateFingerprintProbe(
        probe,
        master: true,
        canvas: true,
        webgl: true,
        fonts: true,
        hardware: true,
        timezoneUtc: false,
      );
      final byName = {for (final r in results) r.name: r};
      expect(byName['Canvas readback']!.verdict, FpVerdict.protected);
      expect(byName['WebGL renderer']!.verdict, FpVerdict.protected);
      expect(byName['Timezone']!.verdict, FpVerdict.info);
      expect(byName['Browser identity']!.verdict, FpVerdict.info);
    });

    test('real values are exposed when protection is on', () {
      final results = evaluateFingerprintProbe(
        {...probe, 'hardwareConcurrency': '8', 'timezone': 'Europe/London'},
        master: true,
        canvas: true,
        webgl: true,
        fonts: true,
        hardware: true,
        timezoneUtc: true,
      );
      final byName = {for (final r in results) r.name: r};
      expect(
        byName['CPU cores (hardwareConcurrency)']!.verdict,
        FpVerdict.exposed,
      );
      expect(byName['Timezone']!.verdict, FpVerdict.exposed);
    });

    test('master off reports info, not failure', () {
      final results = evaluateFingerprintProbe(
        probe,
        master: false,
        canvas: true,
        webgl: true,
        fonts: true,
        hardware: true,
        timezoneUtc: true,
      );
      expect(results.where((r) => r.verdict == FpVerdict.exposed), isEmpty);
    });
  });

  test('qr capacity gate', () {
    expect(qrCanEncode('https://example.com'), isTrue);
    expect(qrCanEncode('x' * 2001), isFalse);
    expect(qrCanEncode(''), isFalse);
  });

  testWidgets('Reader shows Listen and rate controls', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderView(
            article: const ReaderArticle(
              title: 'Title',
              byline: '',
              host: 'example.com',
              blocks: [ReaderBlock('p', 'Hello world. This is a test.')],
            ),
            loading: false,
            fallbackTitle: 'Title',
            fallbackHost: 'example.com',
            prefs: const ReaderPrefs(),
            onPrefsChanged: (_) {},
            onBackToPage: () {},
          ),
        ),
      ),
    );
    expect(find.text('Listen'), findsOneWidget);
    expect(find.text('1×'), findsOneWidget);
  });

  testWidgets('overflow menu shows Batch B rows when wired', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: OverflowMenuSheet(
            onOpenSettings: () {},
            onNewTab: () {},
            onNewPrivateTab: () {},
            onOpenBookmarks: () {},
            onOpenHistory: () {},
            onOpenDownloads: () {},
            onFindInPage: () {},
            onToggleReader: () {},
            onToggleDesktop: () {},
            onOpenShields: () {},
            onForward: () {},
            onBookmark: () {},
            onSaveOffline: () {},
            onShareClean: () {},
            onFullPageScreenshot: () {},
            onArchivePage: () {},
            onOpenPageArchives: () {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Full-page screenshot'), findsOneWidget);
    expect(find.text('Archive page (local)'), findsOneWidget);
    // No Share-as-QR row (owner, 20 Dec 2026): QR is in the Clean
    // Share sheet behind the Share quick action, which stays.
    expect(find.text('Share as QR code'), findsNothing);
    expect(find.text('Share'), findsOneWidget);
    expect(find.text('Page archives'), findsOneWidget);
  });

  testWidgets('archived tabs screen lists, searches and restores', (
    tester,
  ) async {
    await DataStore.addArchivedTab(
      const ArchivedTab(
        url: 'https://en.wikipedia.org/wiki/Privacy',
        title: 'Privacy - Wikipedia',
        archivedAt: 1,
      ),
    );
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: ArchivedTabsScreen())),
    );
    await tester.pumpAndSettle();
    expect(find.text('Privacy - Wikipedia'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'cooking');
    await tester.pump();
    expect(find.text('No archived tabs match your search.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'wiki privacy');
    await tester.pump();
    expect(find.text('Privacy - Wikipedia'), findsOneWidget);
  });

  testWidgets('fingerprint self-test explains when no web tab is open', (
    tester,
  ) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: FingerprintSelfTestScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Open example.com'), findsOneWidget);
  });

  testWidgets('clean share offers Share QR image', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showCleanShare(
                context,
                url: 'https://example.com/?utm_source=x',
                title: 'Example',
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Share QR image'), findsOneWidget);
    // Tracking parameter was stripped before encoding.
    expect(find.textContaining('utm_source'), findsNothing);
  });

  test('native wiring pins: TTS, screenshot, page actions', () {
    String read(String path) => File(path).readAsStringSync();
    final tts = read(
      'android/app/src/main/kotlin/org/oxide/browser/ReaderTts.kt',
    );
    expect(tts, contains('TextToSpeech'));
    expect(tts, contains('UtteranceProgressListener'));
    final main = read(
      'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
    );
    for (final name in ['ttsSpeak', 'ttsPause', 'ttsResume', 'ttsStop']) {
      expect(main, contains('"$name"'), reason: name);
    }
    final bridge = read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
    );
    expect(bridge, contains('"fullPageScreenshot"'));
    for (final action in [
      'pageMetrics',
      'scrollToY',
      'pageArchive',
      'fingerprintProbe',
    ]) {
      expect(bridge, contains('"$action"'), reason: action);
    }
    final js = read('android/app/src/main/assets/oxide_logins/logins.js');
    expect(js, contains('wrappedJSObject'));
    expect(js, contains('pageArchive'));
    // Archived content must never carry form values or scripts.
    expect(js, contains('removeAttribute("value")'));
    final engine = read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    );
    expect(engine, contains('fun fullPageScreenshot'));
    expect(engine, contains('isolated()'));
  });
}
