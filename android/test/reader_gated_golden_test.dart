// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/reader_view.dart';

/// Golden: Reader Mode on a gated page whose full article was loaded
/// under a "create an account" overlay. Fixture article text (same as
/// tools/reader_overlay_check.js); overlay copy is absent and the
/// honest gated note shows. Regenerate:
/// flutter test --update-goldens test/reader_gated_golden_test.dart
void main() {
  testWidgets('reader gated article golden', (tester) async {
    tester.view.physicalSize = const Size(1080, 2700);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    const para =
        'The council voted on Tuesday to rebuild the harbour wall after '
        'the winter storms. Engineers said the new barrier would protect '
        'the old town for at least fifty years, and fishing crews '
        'welcomed the decision while asking for moorings to stay open '
        'during the works.';
    await tester.pumpWidget(
      MaterialApp(
        // App font for Material chips too (test env has no Roboto).
        theme: ThemeData(fontFamily: 'GoogleSansFlex'),
        home: const Scaffold(
          body: ReaderView(
            article: ReaderArticle(
              title: 'Harbour wall gets the go-ahead',
              byline: 'A. Reporter',
              host: 'news.example',
              gated: true,
              blocks: [
                ReaderBlock('p', para),
                ReaderBlock(
                  'p',
                  'The mayor promised a public timetable and monthly '
                      'reports until the project ends, with the first '
                      'section of wall due to be finished before next '
                      'winter.',
                ),
              ],
            ),
            loading: false,
            fallbackTitle: 'Harbour wall gets the go-ahead',
            fallbackHost: 'news.example',
            prefs: ReaderPrefs(),
            onPrefsChanged: _noop,
            onBackToPage: _noop0,
          ),
        ),
      ),
    );
    await tester.pump();
    await expectLater(
      find.byType(ReaderView),
      matchesGoldenFile('goldens/reader_gated.png'),
    );
  });
}

void _noop(ReaderPrefs _) {}
void _noop0() {}
