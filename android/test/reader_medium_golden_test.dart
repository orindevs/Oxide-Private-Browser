// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/reader_view.dart';

/// Golden: Reader Mode on a Medium member-only story (25 Dec 2026
/// phone report). Only the loaded preview extracts; gate copy and
/// the recommended rail are absent and the honest gated note shows
/// because Medium never loads the rest for non-members. Regenerate:
/// flutter test --update-goldens test/reader_medium_golden_test.dart
void main() {
  testWidgets('reader medium member-only golden', (tester) async {
    tester.view.physicalSize = const Size(1080, 2700);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    const para =
        'A life packed in a suitcase. A consulting life where you miss '
        'out on everything and everyone in life, except spreadsheets. '
        'A fancy business life we are taught to be ideal slaves of, at '
        'top business schools whose degrees we are proud to hold.';
    await tester.pumpWidget(
      MaterialApp(
        // App font for Material chips too (test env has no Roboto).
        theme: ThemeData(fontFamily: 'GoogleSansFlex'),
        home: const Scaffold(
          body: ReaderView(
            article: ReaderArticle(
              title: 'How quitting my corporate job changed my life',
              byline: 'Ali Mese',
              host: 'medium.com',
              gated: true,
              blocks: [
                ReaderBlock('p', para),
                ReaderBlock(
                  'p',
                  'After a few hours of sleep, the private driver was '
                      'taking me to the airport. Upon arrival, I was '
                      'checking in to a fancy five-star hotel and '
                      'heading to my client office afterwards.',
                ),
              ],
            ),
            loading: false,
            fallbackTitle: 'How quitting my corporate job changed my life',
            fallbackHost: 'medium.com',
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
      matchesGoldenFile('goldens/reader_medium.png'),
    );
  });
}

void _noop(ReaderPrefs _) {}
void _noop0() {}
