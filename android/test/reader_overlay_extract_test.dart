// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/reader_view.dart';

/// Reader extraction (25 Dec 2026): extract the article already
/// loaded in the page, with paywall/subscribe overlays removed from
/// the result. Nothing beyond the loaded content: no fetching an
/// unlocked copy, no archive/cache services, no cookie or referrer
/// tricks. The existing Bypass Paywalls Clean toggle only hides
/// overlay elements on the page (CSS), off by default.
void main() {
  final reader = File('android/app/src/main/assets/oxide_reader/reader.js')
      .readAsStringSync();
  // The LIVE extractor is background.js extractInPage (run via
  // tabs.executeScript); reader.js is not wired in the manifest.
  // Pin both so the improved logic cannot land in dead code again.
  // Behavioural proof: node tools/reader_overlay_check.js (17 checks).
  final bg = File('android/app/src/main/assets/oxide_reader/background.js')
      .readAsStringSync();

  test('overlay and subscribe gates are skipped during extraction', () {
    for (final src in [reader, bg]) {
      expect(src, contains('OVERLAY_SELECTOR'));
      expect(src, contains('[class*="subscribe" i]'));
      expect(src, contains('CTA_RE'));
      expect(src, contains('gated'));
      // [class*="meter"] would also skip diameter/parameter content.
      expect(src, isNot(contains('[class*="meter" i]')));
    }
    expect(bg, contains('extractInPage'));
    expect(bg, contains('paragraphScore'));
    expect(reader, contains('OVERLAY_SELECTOR'));
    expect(reader, contains('[class*="paywall" i]'));
    expect(reader, contains('[class*="subscribe" i]'));
    expect(reader, contains('CTA_RE'));
    expect(reader, contains('isSkipped(el, root)'));
  });

  test('best article root wins over a teaser card', () {
    expect(reader, contains('paragraphScore'));
    expect(reader, contains('[itemprop="articleBody"]'));
    expect(reader, contains('bestScore >= bodyScore * 0.6'));
  });

  test('loaded content only: no fetch, archive or unlock tricks', () {
    for (final banned in [
      'fetch(',
      'XMLHttpRequest',
      'archive.',
      'google.com/cache',
      'document.cookie',
      'referrer',
    ]) {
      expect(reader, isNot(contains(banned)), reason: banned);
      expect(bg, isNot(contains(banned)), reason: 'bg: $banned');
    }
  });

  test('paywall toggle stays overlay-hiding only, honestly labelled', () {
    final ext = File('lib/screens/extensions_screen.dart').readAsStringSync();
    expect(ext, contains('Hides paywall overlays on the page.'));
    expect(ext, contains('neither '));
    expect(ext, contains('unlocks content the site has not loaded.'));
    final tweaks = File('lib/services/web_extensions.dart').readAsStringSync();
    expect(tweaks, contains('_paywallSelectors'));
    expect(tweaks, contains('display:none !important'));
  });

  test('private manual Reader bound, probe refused (background binding)', () {
    expect(bg, contains('expectedUrl'));
    expect(bg, contains('wantIncognito === true'));
    expect(bg, contains('incognito_refused'));
  });

  test('medium member-only gate copy pinned in both extractors', () {
    for (final src in [reader, bg]) {
      expect(src, contains('member-only'));
      expect(src, contains('read the full (story|article)'));
      expect(src, contains('artScore'));
    }
  });

  test('readText fallback: medium preview kept, gate + rail dropped', () {
    final para =
        'A life packed in a suitcase, missing everything and everyone '
        'in life except spreadsheets and fancy business hotels.';
    final r = readerFallbackBlocks(
      'Member-only story\n\n$para\n\n$para Again.\n\n$para Once more.\n\n'
      'Read the full story\n\n'
      'Join Medium to read this story and thousands of others today.\n\n'
      'More from The Startup\n\n'
      'A recommended story description that is not part of this article.',
    );
    expect(r.gated, isTrue);
    expect(r.blocks.length, 3);
    final joined = r.blocks.map((b) => b.text).join();
    expect(joined, isNot(contains('Read the full story')));
    expect(joined, isNot(contains('recommended story')));
  });

  test('gated flag round-trips through ReaderArticle JSON', () {
    final a = ReaderArticle.fromJson(
      '{"title":"T","byline":"","host":"h","gated":true,'
      '"blocks":[{"t":"p","x":"Loaded paragraph text here."}]}',
    );
    expect(a, isNotNull);
    expect(a!.gated, isTrue);
    expect(ReaderArticle.fromJson(a.encode()!)!.gated, isTrue);
  });

  test('readText fallback drops gate CTAs, keeps loaded paragraphs', () {
    final para =
        'The council voted on Tuesday to rebuild the harbour '
        'wall after the winter storms damaged the old town defences.';
    final r = readerFallbackBlocks(
      '$para\n\nCreate an account to continue reading.\n\n'
      'Subscribe to continue reading this story.\n\n$para Again.',
    );
    expect(r.gated, isTrue);
    expect(r.blocks.length, 2);
    expect(
      r.blocks.map((b) => b.text).join(),
      isNot(contains('Create an account')),
    );
  });

  test('readText fallback drops merged nav chrome, keeps prose', () {
    final para =
        'The council voted on Tuesday to rebuild the harbour '
        'wall after the winter storms damaged the old town defences.';
    final nav = [
      'Skip to main content',
      'Skip to navigation',
      'Will you support us?',
      'News',
      'Opinion',
      'Sport',
      'Culture',
      'Lifestyle',
      'Search',
      'Support us',
      'Newsletters',
      'Download the app',
    ].join('\n');
    final r = readerFallbackBlocks('$nav\n\n$para\n\n$para Again.');
    expect(r.blocks.length, 2);
    expect(r.blocks.map((b) => b.text).join(), isNot(contains('Skip to')));
    expect(r.gated, isFalse);
  });

  testWidgets('Reader shows honest gated note, article still readable', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderView(
            article: const ReaderArticle(
              title: 'Harbour wall gets the go-ahead',
              byline: 'A. Reporter',
              host: 'news.example',
              gated: true,
              blocks: [
                ReaderBlock(
                  'p',
                  'The council voted on Tuesday to rebuild the harbour '
                      'wall after the winter storms.',
                ),
              ],
            ),
            loading: false,
            fallbackTitle: 'Harbour wall gets the go-ahead',
            fallbackHost: 'news.example',
            prefs: const ReaderPrefs(),
            onPrefsChanged: (_) {},
            onBackToPage: () {},
          ),
        ),
      ),
    );
    expect(find.textContaining('subscribe or sign-in prompt'), findsOneWidget);
    expect(find.textContaining('anything the site held back'), findsOneWidget);
    expect(find.textContaining('council voted'), findsOneWidget);
  });
}
