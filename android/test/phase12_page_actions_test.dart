import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/page_actions.dart';
import 'package:oxide_browser/widgets/link_actions_sheet.dart';

void main() {
  group('Long-press link menu (12.1)', () {
    test('only http and https links get the menu', () {
      expect(isMenuLink('https://example.com/a?b=1'), isTrue);
      expect(isMenuLink('http://example.com/'), isTrue);
      expect(isMenuLink('mailto:someone@example.com'), isFalse);
      expect(isMenuLink('intent://scan/#Intent;scheme=zxing;end'), isFalse);
      expect(isMenuLink('javascript:alert(1)'), isFalse);
      expect(isMenuLink('oxide://settings'), isFalse);
      expect(isMenuLink('https://'), isFalse);
      expect(isMenuLink(''), isFalse);
    });

    test('standard tab: all five actions, in order', () {
      expect(linkActionsFor(TabKind.standard), [
        LinkAction.openNewTab,
        LinkAction.openPrivateTab,
        LinkAction.download,
        LinkAction.copy,
        LinkAction.share,
      ]);
    });

    test('private tab: no private-tab or download actions; new tab stays private', () {
      expect(linkActionsFor(TabKind.privateTab), [LinkAction.openNewTab, LinkAction.copy, LinkAction.share]);
    });

    test('onion tab: no private-tab or download actions; new tab stays onion', () {
      expect(linkActionsFor(TabKind.onion), [LinkAction.openNewTab, LinkAction.copy, LinkAction.share]);
    });

    testWidgets('the sheet lists the actions for the tab and runs the one tapped', (tester) async {
      LinkAction? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showLinkActionsSheet(
                  ctx,
                  url: 'https://example.com/page',
                  source: TabKind.standard,
                  onAction: (a) => picked = a,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('https://example.com/page'), findsOneWidget);
      expect(find.text('Open in private tab'), findsOneWidget);
      expect(find.text('Download link'), findsOneWidget);

      await tester.tap(find.text('Download link'));
      await tester.pumpAndSettle();
      expect(picked, LinkAction.download);
    });

    testWidgets('a private tab shows no download row', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () => showLinkActionsSheet(
                  ctx,
                  url: 'https://example.com/',
                  source: TabKind.privateTab,
                  onAction: (_) {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Download link'), findsNothing);
      expect(find.text('Open in private tab'), findsNothing);
      expect(find.text('Copy link'), findsOneWidget);
    });
  });

  group('Print or save as PDF (12.2)', () {
    test('private and onion tabs are refused, like Save Offline', () {
      expect(printRefusal(TabKind.privateTab, 'https://example.com/'), contains('private and onion'));
      expect(printRefusal(TabKind.onion, 'http://abcdefghij.onion/'), contains('private and onion'));
    });

    test('a new-tab page or an internal page is refused with a hint', () {
      expect(printRefusal(TabKind.standard, 'oxide://newtab'), 'Open a page before printing it.');
      expect(printRefusal(TabKind.standard, ''), 'Open a page before printing it.');
    });

    test('a loaded standard page is allowed', () {
      expect(printRefusal(TabKind.standard, 'https://example.com/'), isNull);
    });
  });
}
