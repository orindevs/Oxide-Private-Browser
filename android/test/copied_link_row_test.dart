import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/widgets/copied_link_row.dart';

void main() {
  group('copiedLinkUrl', () {
    test('accepts exact and bare addresses', () {
      expect(
        copiedLinkUrl('https://example.com/path?q=1'),
        'https://example.com/path?q=1',
      );
      expect(copiedLinkUrl('example.com/path'), 'https://example.com/path');
      expect(copiedLinkUrl('  http://example.com  '), 'http://example.com');
    });

    test('finds a link embedded in a copied message', () {
      expect(
        copiedLinkUrl('look at this https://example.com/x.'),
        'https://example.com/x',
      );
      expect(
        copiedLinkUrl('(https://example.com/a_(b))'),
        'https://example.com/a_(b)',
      );
    });

    test('refuses non-links and unsafe shapes', () {
      expect(copiedLinkUrl(null), isNull);
      expect(copiedLinkUrl(''), isNull);
      expect(copiedLinkUrl('just some copied words'), isNull);
      expect(copiedLinkUrl('javascript:alert(1)'), isNull);
      expect(copiedLinkUrl('https://example.onion/'), isNull);
      expect(copiedLinkUrl('example.onion'), isNull);
      expect(copiedLinkUrl('https://paypal.com@evil.example/'), isNull);
      expect(copiedLinkUrl('oxide://settings'), isNull);
    });
  });

  group('CopiedLinkRow', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var reads = 0;
    String? clipboardText;

    setUp(() {
      reads = 0;
      clipboardText = 'https://example.com/copied';
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          reads++;
          return {'text': clipboardText};
        }
        return null;
      });
    });

    tearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    testWidgets('clipboard is read only on tap, then the link opens', (
      tester,
    ) async {
      String? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: CopiedLinkRow(onOpen: (url) => opened = url)),
        ),
      );
      await tester.pump();
      expect(find.text('Open copied link'), findsOneWidget);
      // No copied content is shown and nothing was read to render the row.
      expect(find.textContaining('example.com'), findsNothing);
      expect(reads, 0);

      await tester.tap(find.byType(CopiedLinkRow));
      await tester.pump();
      expect(reads, 1);
      // The destination is shown first; nothing opens until confirmed.
      expect(opened, isNull);
      expect(find.textContaining('example.com'), findsWidgets);
      await tester.tap(find.text('Open'));
      await tester.pump();
      expect(opened, 'https://example.com/copied');
    });

    testWidgets('non-link clipboard explains instead of opening', (
      tester,
    ) async {
      clipboardText = 'hello there';
      String? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: CopiedLinkRow(onOpen: (url) => opened = url)),
        ),
      );
      await tester.tap(find.byType(CopiedLinkRow));
      await tester.pump();
      expect(opened, isNull);
      expect(find.text("Clipboard doesn't contain a link."), findsOneWidget);
      // Let the toast timers finish inside the test.
      await tester.pump(const Duration(seconds: 3));
    });
  });

  test('omnibox wiring hides the row in private/Tor tabs', () {
    final src = File('lib/screens/browser_screen.dart').readAsStringSync();
    expect(src, contains('if (_omniboxEmpty && !tab.isPrivate)'));
    expect(src, contains('CopiedLinkRow(onOpen: _submitUrl)'));
  });
}
