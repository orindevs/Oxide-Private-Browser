// 17 Dec 2026: compact ⋮ menu. The card is 276 dp wide and at most 67% of the screen tall, sits 12 dp
// above the bottom dock and 12 dp from the right edge, and its list scrolls. Rows are 44 dp with 18 dp
// icons. Print moves into the Clean Share dialog. (19 Dec 2026: New tab row restored at the top of the Tabs section.) The quick row keeps all
// five actions, with 10 dp labels.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/widgets/clean_share_sheet.dart';
import 'package:oxide_browser/widgets/overflow_menu_sheet.dart';
import 'package:oxide_browser/widgets/oxide_glass.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';

// The card is an OxideGlassBox now (ember glass), not a flat fill.
const _dock = 56.0; // bottom clearance from the dock, as the caller passes it

Widget _host({bool isLoading = false, bool extensions = true}) {
  return MaterialApp(
    home: Scaffold(
      body: OverflowMenuSheet(
        anchorRect: const Rect.fromLTWH(340, 780, 40, 40),
        bottomClearance: _dock,
        isLoading: isLoading,
        onOpenSettings: () {},
        onNewTab: () {},
        onNewPrivateTab: () {},
        onNewOnionTab: () {},
        onOpenBookmarks: () {},
        onOpenHistory: () {},
        onOpenDownloads: () {},
        onOpenExtensions: extensions ? () {} : null,
        onReload: () {},
        onFindInPage: () {},
        onRecentlyClosed: () {},
        onToggleReader: () {},
        onToggleDesktop: () {},
        onOpenShields: () {},
        onForward: () {},
        onBookmark: () {},
        onSaveOffline: () {},
        onShareClean: () {},
      ),
    ),
  );
}

Future<void> _pump(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  bool isLoading = false,
  bool extensions = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(_host(isLoading: isLoading, extensions: extensions));
  await tester.pump(const Duration(milliseconds: 400));
}

Rect _card(WidgetTester tester) =>
    tester.getRect(find.byType(OxideGlassBox).first);

void main() {
  group('Card size and position', () {
    testWidgets('276 dp wide, 12 dp from the right edge', (tester) async {
      await _pump(tester);
      final card = _card(tester);
      expect(card.width, 276);
      expect(390 - card.right, 12);
    });

    testWidgets('12 dp above the dock, and at most 67% of the screen tall', (
      tester,
    ) async {
      await _pump(tester);
      final card = _card(tester);
      expect(844 - card.bottom, _dock + 12);
      expect(card.height, lessThanOrEqualTo(844 * 0.67 + 0.5));
    });

    testWidgets(
      'on a short screen the card stays under the status bar and the list scrolls',
      (tester) async {
        await _pump(tester, size: const Size(360, 640));
        final card = _card(tester);
        expect(card.height, lessThanOrEqualTo(640 * 0.76 + 0.5));
        expect(card.top, greaterThan(0));
        expect(find.byType(SingleChildScrollView), findsWidgets);
      },
    );
  });

  group('Rows', () {
    testWidgets('New tab is back above New private tab, Settings at top', (
      tester,
    ) async {
      await _pump(tester);
      expect(find.text('New tab'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Settings')).dy,
        lessThan(tester.getTopLeft(find.text('New tab')).dy),
      );
      expect(
        tester.getTopLeft(find.text('New tab')).dy,
        lessThan(tester.getTopLeft(find.text('New private tab')).dy),
      );
      expect(find.text('Print or save as PDF'), findsNothing);
      expect(find.text('Settings'), findsOneWidget);
    });

    testWidgets('row icons are 18 dp', (tester) async {
      await _pump(tester);
      final settingsRow = find
          .ancestor(of: find.text('Settings'), matching: find.byType(Row))
          .first;
      final icon = tester.widget<OxideIcon>(
        find
            .descendant(of: settingsRow, matching: find.byType(OxideIcon))
            .first,
      );
      expect(icon.size, 18);
    });

    testWidgets('row labels are 14 dp', (tester) async {
      await _pump(tester);
      expect(tester.widget<Text>(find.text('Settings')).style?.fontSize, 14);
    });
  });

  group('Quick row', () {
    testWidgets('all five actions are on screen, inside the card', (
      tester,
    ) async {
      await _pump(tester, size: const Size(360, 640));
      final card = _card(tester);
      for (final label in ['Reload', 'Forward', 'Bookmark', 'Save', 'Share']) {
        expect(find.text(label), findsOneWidget, reason: label);
        final r = tester.getRect(find.text(label));
        expect(
          r.left >= card.left && r.right <= card.right,
          isTrue,
          reason: label,
        );
        expect(r.bottom <= card.bottom, isTrue, reason: label);
      }
    });

    testWidgets('labels are 10 dp', (tester) async {
      await _pump(tester);
      expect(tester.widget<Text>(find.text('Bookmark')).style?.fontSize, 10);
    });

    testWidgets('Reload shows on an idle web page at every phone size', (
      tester,
    ) async {
      for (final size in const [
        Size(360, 640),
        Size(360, 780),
        Size(390, 844),
        Size(412, 915),
      ]) {
        await _pump(tester, size: size);
        expect(find.text('Reload'), findsOneWidget, reason: '$size');
      }
    });

    testWidgets('while a page loads, the first slot reads Stop (OX-190)', (
      tester,
    ) async {
      await _pump(tester, isLoading: true);
      expect(find.text('Stop'), findsOneWidget);
      expect(find.text('Reload'), findsNothing);
    });
  });

  group('Print in Clean Share', () {
    Future<void> openShare(WidgetTester tester, {VoidCallback? onPrint}) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showCleanShare(
                  context,
                  url: 'https://example.com/a',
                  title: 'A',
                  showQr: false,
                  onPrint: onPrint,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('the dialog offers Print or save as PDF and runs it', (
      tester,
    ) async {
      var printed = 0;
      await openShare(tester, onPrint: () => printed++);
      expect(find.text('Print or save as PDF'), findsOneWidget);
      await tester.tap(find.text('Print or save as PDF'));
      await tester.pumpAndSettle();
      expect(printed, 1);
      expect(find.text('Clean Share'), findsNothing);
    });

    testWidgets('without a handler the Print button is hidden', (tester) async {
      await openShare(tester);
      expect(find.text('Print or save as PDF'), findsNothing);
      expect(find.text('Clean Share'), findsOneWidget);
    });
  });

  test('source: New tab row is in the menu, Print row is not', () {
    final src = File('lib/widgets/overflow_menu_sheet.dart').readAsStringSync();
    expect(src.contains("label: 'New tab'"), isTrue);
    expect(src.contains('onTap: widget.onNewTab'), isTrue);
    expect(src.contains("label: 'Print or save as PDF'"), isFalse);
    expect(src.contains('const double _kRowHeight = 44;'), isTrue);
    expect(src.contains('const double _kMenuWidth = 276;'), isTrue);
    expect(
      src
          .replaceAll(RegExp(r'\s+'), ' ')
          .contains('const double _kMenuMaxFraction = 0.67;'),
      isTrue,
    );
  });
}
