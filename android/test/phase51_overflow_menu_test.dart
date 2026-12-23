// 16 Dec 2026: bottom-right ⋮ menu for one-handed use. Settings at the top, quick actions at the
// bottom, 44 dp rows, 10 dp quick-action labels in equal columns, Extensions wired, and an opaque card.
import 'dart:ui' show SemanticsFlag;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/widgets/overflow_menu_sheet.dart';
import 'package:oxide_browser/widgets/oxide_glass.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';

Widget _host({
  bool extensions = true,
  bool pageActionsEnabled = true,
  bool isReaderMode = false,
  bool isBookmarked = false,
  VoidCallback? onNewTab,
}) {
  return MaterialApp(
    home: Scaffold(
      body: OverflowMenuSheet(
        anchorRect: const Rect.fromLTWH(340, 780, 40, 40),
        bottomClearance: 56,
        pageActionsEnabled: pageActionsEnabled,
        isReaderMode: isReaderMode,
        isBookmarked: isBookmarked,
        onOpenSettings: () {},
        onNewTab: onNewTab ?? () {},
        onNewPrivateTab: () {},
        onNewOnionTab: () {},
        onOpenBookmarks: () {},
        onOpenHistory: () {},
        onOpenDownloads: () {},
        onOpenExtensions: extensions ? () {} : null,
        onSaveToReadingList: () {},
        onTranslatePage: () {},
        onFullPageScreenshot: () {},
        onArchivePage: () {},
        onDownloadMedia: () {},
        onSaveClipping: () {},
        onOpenPageArchives: () {},
        onAddToHome: () {},
        onFillPassword: () {},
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
  bool extensions = true,
  bool pageActionsEnabled = true,
  bool isReaderMode = false,
  bool isBookmarked = false,
  VoidCallback? onNewTab,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    _host(
      extensions: extensions,
      pageActionsEnabled: pageActionsEnabled,
      isReaderMode: isReaderMode,
      isBookmarked: isBookmarked,
      onNewTab: onNewTab,
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
}

double _dy(WidgetTester tester, String label) =>
    tester.getTopLeft(find.text(label).first).dy;

Finder _rowSizedBox(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byWidgetPredicate((w) => w is SizedBox && w.height == 44),
);

void main() {
  group('Menu order (16 Dec 2026)', () {
    testWidgets(
      'Settings is at the top and the quick actions are at the bottom',
      (tester) async {
        await _pump(tester);
        expect(_dy(tester, 'Settings'), lessThan(_dy(tester, 'New tab')));
        expect(
          _dy(tester, 'New tab'),
          lessThan(_dy(tester, 'New private tab')),
        );
        expect(
          _dy(tester, 'New private tab'),
          lessThan(_dy(tester, 'Find in page')),
        );
        expect(
          _dy(tester, 'Find in page'),
          lessThan(_dy(tester, 'Site controls')),
        );
        expect(
          _dy(tester, 'Site controls'),
          lessThan(_dy(tester, 'Extensions')),
        );
        expect(_dy(tester, 'Extensions'), lessThan(_dy(tester, 'Bookmarks')));
        // The quick actions share one row. The list scrolls above them, so Downloads can sit below the
        // fold. The quick row is pinned, and it stays below the top rows.
        expect(_dy(tester, 'Reload'), closeTo(_dy(tester, 'Share'), 0.5));
        expect(_dy(tester, 'Reload'), greaterThan(_dy(tester, 'Settings')));
      },
    );

    testWidgets('tapping New tab fires onNewTab', (tester) async {
      var taps = 0;
      await _pump(tester, onNewTab: () => taps++);
      await tester.tap(find.text('New tab'));
      await tester.pump();
      expect(taps, 1);
    });
  });

  group('Row height and alignment (16 Dec 2026)', () {
    testWidgets('every menu row is 44 dp tall (minimum touch target)', (
      tester,
    ) async {
      await _pump(tester);
      for (final label in [
        'Settings',
        'New tab',
        'New private tab',
        'New onion tab',
        'Recently closed',
        'Find in page',
        'Reader Mode',
        'Desktop site',
        'Site controls',
        'Extensions',
        'Bookmarks',
        'History',
        'Downloads',
      ]) {
        expect(_rowSizedBox(label), findsOneWidget, reason: label);
        expect(tester.getSize(_rowSizedBox(label)).height, 44, reason: label);
      }
    });

    testWidgets('the History icon sits on the same line as its label', (
      tester,
    ) async {
      await _pump(tester);
      final row = find
          .ancestor(of: find.text('History'), matching: find.byType(Row))
          .first;
      final icon = find
          .descendant(of: row, matching: find.byType(OxideIcon))
          .first;
      final iconCentre = tester.getCenter(icon).dy;
      final labelCentre = tester.getCenter(find.text('History')).dy;
      expect((iconCentre - labelCentre).abs(), lessThan(1.0));
    });
  });

  group('Quick actions (16 Dec 2026)', () {
    testWidgets(
      'the five actions sit in equal Expanded columns with 10 dp labels',
      (tester) async {
        await _pump(tester);
        final widths = <double>[];
        for (final label in [
          'Reload',
          'Forward',
          'Bookmark',
          'Save',
          'Share',
        ]) {
          final column = find
              .ancestor(of: find.text(label), matching: find.byType(Expanded))
              .first;
          widths.add(tester.getSize(column).width);
          final text = tester.widget<Text>(find.text(label));
          expect(text.style?.fontSize, 10, reason: label);
        }
        for (final w in widths) {
          expect((w - widths.first).abs(), lessThan(0.5));
        }
      },
    );

    testWidgets('Extensions opens from the menu only when a handler is given', (
      tester,
    ) async {
      await _pump(tester);
      expect(find.text('Extensions'), findsOneWidget);
      await _pump(tester, extensions: false);
      expect(find.text('Extensions'), findsNothing);
    });
  });

  group('Ember glass card (19 Dec 2026)', () {
    testWidgets('the card is faux glass over web, behind a 40% black scrim', (
      tester,
    ) async {
      await _pump(tester);
      final card = find.byType(OxideGlassBox);
      expect(card, findsOneWidget);
      final box = tester.widget<OxideGlassBox>(card);
      expect(box.overWeb, isTrue);
      expect(box.radius, 20);

      final scrim = find.byWidgetPredicate(
        (w) => w is ColoredBox && w.color == const Color(0x66000000),
      );
      expect(scrim, findsOneWidget);
    });

    testWidgets('the card is 276 dp wide', (tester) async {
      await _pump(tester);
      expect(tester.getSize(find.byType(ClipRRect).first).width, 276);
    });
  });

  group('TalkBack semantics', () {
    testWidgets('rows and quick actions are labelled buttons', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester);
      for (final label in [
        'Settings',
        'Find in page',
        'Reload',
        'Share',
        'Close menu',
      ]) {
        final node = tester.getSemantics(find.bySemanticsLabel(label));
        expect(node.label, label, reason: label);
        expect(node.hasFlag(SemanticsFlag.isButton), isTrue, reason: label);
        expect(node.hasFlag(SemanticsFlag.isEnabled), isTrue, reason: label);
      }
      handle.dispose();
    });

    testWidgets('no page (Home): page-only rows and quick actions are hidden, '
        'library rows stay', (tester) async {
      await _pump(tester, pageActionsEnabled: false);
      for (final label in [
        'Find in page',
        'Reader Mode',
        'Save to Reading List',
        'Translate page',
        'Full-page screenshot',
        'Archive page (local)',
        'Share as QR code',
        'Download media',
        'Save clipping to Notes',
        'Add to Home screen',
        'Desktop site',
        'Picture-in-Picture',
        'Fill password',
        'Site controls',
        'Reload',
        'Forward',
        'Bookmark',
        'Save',
        'Share',
      ]) {
        expect(find.text(label), findsNothing, reason: label);
        expect(find.bySemanticsLabel(label), findsNothing, reason: label);
      }
      for (final label in [
        'Settings',
        'New tab',
        'New private tab',
        'New onion tab',
        'Recently closed',
        'Page archives',
        'Extensions',
        'Bookmarks',
        'History',
        'Downloads',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
    });

    testWidgets('with a page, page-only rows are present', (tester) async {
      await _pump(tester);
      for (final label in [
        'Find in page',
        'Reader Mode',
        'Translate page',
        'Desktop site',
        'Site controls',
        'Reload',
        'Share',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      // Share-as-QR row removed (owner, 20 Dec 2026): the Share quick
      // action above opens Clean Share, where the QR code lives.
      expect(find.text('Share as QR code'), findsNothing);
      expect(find.bySemanticsLabel('Share as QR code'), findsNothing);
    });

    testWidgets('Reader row announces toggled state; bookmark label flips', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, isReaderMode: true, isBookmarked: true);
      final reader = tester.getSemantics(find.bySemanticsLabel('Reader Mode'));
      expect(reader.hasFlag(SemanticsFlag.isToggled), isTrue);
      expect(find.bySemanticsLabel('Remove bookmark'), findsOneWidget);
      handle.dispose();
    });
  });
}
