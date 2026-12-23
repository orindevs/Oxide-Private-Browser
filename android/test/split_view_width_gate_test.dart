import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/page_context.dart';
import 'package:oxide_browser/state/split_view.dart';
import 'package:oxide_browser/widgets/peek_preview.dart';

void main() {
  group('split view width gate (tablet/foldable only)', () {
    test('phones are below the gate, tablets/foldables above it', () {
      expect(kSplitViewMinWidth, 600);
      expect(splitViewSupported(360), isFalse); // phone portrait
      expect(splitViewSupported(412), isFalse); // large phone portrait
      expect(splitViewSupported(599), isFalse);
      expect(splitViewSupported(600), isTrue); // boundary: medium class
      expect(splitViewSupported(673), isTrue); // foldable unfolded
      expect(splitViewSupported(800), isTrue); // tablet portrait
      expect(splitViewSupported(1280), isTrue); // tablet landscape
    });

    test('peek drops Open in split when split is unsupported', () {
      const url = 'https://example.com/a';
      expect(peekActionsFor(TabKind.standard, url, splitSupported: false), [
        PeekAction.open,
        PeekAction.save,
        PeekAction.copyClean,
      ]);
      expect(peekActionsFor(TabKind.privateTab, url, splitSupported: false), [
        PeekAction.open,
        PeekAction.copyClean,
      ]);
      expect(
        peekActionsFor(TabKind.standard, url, splitSupported: true),
        contains(PeekAction.openInSplit),
      );
    });

    testWidgets('peek card hides Open in split on a phone-width window', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PeekPreviewCard(
              data: PeekPreviewData.fromTarget(
                const PageContextTarget(linkUrl: 'https://example.com/a'),
                source: TabKind.standard,
              ),
              onAction: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('Open'), findsOneWidget);
      expect(find.text('Open in split'), findsNothing);

      tester.view.physicalSize = const Size(800, 1280);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PeekPreviewCard(
              data: PeekPreviewData.fromTarget(
                const PageContextTarget(linkUrl: 'https://example.com/a'),
                source: TabKind.standard,
              ),
              onAction: (_) {},
            ),
          ),
        ),
      );
      expect(find.text('Open in split'), findsOneWidget);
    });

    test('every entry point is gated and the grid opens real split', () {
      final browser = File('lib/screens/browser_screen.dart')
          .readAsStringSync();
      // Overflow row, picker, render path and Peek action all check width.
      expect(
        'splitViewSupported'.allMatches(browser).length,
        greaterThanOrEqualTo(4),
      );
      final grid = File('lib/screens/tab_grid_screen.dart').readAsStringSync();
      expect(grid, contains('splitViewSupported'));
      // The old fake dialog (focus-only, never started split) is gone;
      // the grid picker opens the dual-live pair.
      expect(grid, isNot(contains('Tap to focus this pane')));
      expect(grid, contains('.open(primary.id, candidate.id)'));
      final customise = File('lib/screens/customise_screen.dart')
          .readAsStringSync();
      expect(customise, contains("id != 'splitView'"));
    });
  });
}
