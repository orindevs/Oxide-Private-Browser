import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/reader_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('offline Reader renders the stored article, no page load', (
    tester,
  ) async {
    var openedOriginal = false;
    const article = ReaderArticle(
      title: 'Saved Story',
      byline: 'A. Writer',
      host: 'example.com',
      blocks: [
        ReaderBlock('p', 'First offline paragraph with enough text.'),
        ReaderBlock('p', 'Second offline paragraph.'),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: OfflineReaderScreen(
          article: article,
          fallbackTitle: 'Saved Story',
          fallbackHost: 'example.com',
          onOpenOriginal: () => openedOriginal = true,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Saved offline'), findsOneWidget);
    expect(find.text('Saved Story'), findsOneWidget);
    expect(
      find.text('First offline paragraph with enough text.'),
      findsOneWidget,
    );
    expect(find.text('Back to list'), findsOneWidget);
    await tester.tap(find.byTooltip('Open original page'));
    expect(openedOriginal, isTrue);
  });

  test('wiring pins: opt-in health check, offline save/open, quiet reader', () {
    final vault = File('lib/screens/vault_screen.dart').readAsStringSync();
    // Opt-in dialog, unlocked-only, results from the shared service.
    expect(vault.contains('Check saved passwords?'), isTrue);
    expect(vault.contains('checkSavedLogins'), isTrue);
    expect(
      vault.contains('if (_healthChecking || !_store.isUnlocked)'),
      isTrue,
    );
    expect(vault.contains('5-character hash prefix'), isTrue);

    final browser = File('lib/screens/browser_screen.dart').readAsStringSync();
    expect(browser.contains('_saveToReadingList'), isTrue);
    expect(browser.contains('attachReadingArticle'), isTrue);
    expect(browser.contains('extractReader(tab.id)'), isTrue);

    final history = File('lib/screens/history_screen.dart').readAsStringSync();
    expect(history.contains('OfflineReaderScreen'), isTrue);
    expect(history.contains("'Offline'"), isTrue);

    // Reader debug logging: noisy lifecycle lines gone, errors kept.
    final reader = File(
      'android/app/src/main/kotlin/org/oxide/browser/ReaderExtension.kt',
    ).readAsStringSync();
    for (final noisy in [
      'background port connected',
      'background hello',
      '"port connected"',
      'reply current=',
      'request probe=',
    ]) {
      expect(reader.contains(noisy), isFalse, reason: noisy);
    }
    expect(reader.contains('background error:'), isTrue);
    expect(reader.contains('oxide_reader install failed'), isTrue);
  });
}
