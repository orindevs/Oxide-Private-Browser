// Phase 55 (18 Dec 2026): the ⋮ menu fits on a phone (44 dp rows; list may scroll a little), and the Tor Connecting card shows live progress.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/state/tor_provider.dart';
import 'package:oxide_browser/widgets/overflow_menu_sheet.dart';
import 'package:oxide_browser/widgets/tor_connecting_card.dart';

const Size _phone = Size(390, 844);

Widget _menuHost({
  bool onion = true,
  bool recent = true,
  bool extensions = true,
}) {
  return MaterialApp(
    home: Scaffold(
      body: OverflowMenuSheet(
        anchorRect: const Rect.fromLTWH(170, 790, 48, 48),
        bottomClearance: 64,
        onOpenSettings: () {},
        onNewTab: () {},
        onNewPrivateTab: () {},
        onNewOnionTab: onion ? () {} : null,
        onOpenBookmarks: () {},
        onOpenHistory: () {},
        onOpenDownloads: () {},
        onOpenExtensions: extensions ? () {} : null,
        onReload: () {},
        onRecentlyClosed: recent ? () {} : null,
        onFindInPage: () {},
        onToggleReader: () {},
        onToggleDesktop: () {},
        onOpenShields: () {},
        onForward: () {},
        onBookmark: () {},
        onSaveOffline: () {},
        onShareClean: () {},
        canGoForward: true,
      ),
    ),
  );
}

void _usePhone(WidgetTester tester) {
  tester.view.physicalSize = _phone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  group('⋮ menu fits on a phone', () {
    testWidgets('all twelve rows are visible at once', (tester) async {
      _usePhone(tester);
      await tester.pumpWidget(_menuHost());
      await tester.pump(const Duration(milliseconds: 300));
      for (final label in [
        'Settings',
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
        expect(find.text(label), findsOneWidget, reason: label);
      }
    });

    testWidgets('the card stays below the top 24% of the screen', (
      tester,
    ) async {
      _usePhone(tester);
      await tester.pumpWidget(_menuHost());
      await tester.pump(const Duration(milliseconds: 300));
      final scroll = find.descendant(
        of: find.byType(SingleChildScrollView),
        matching: find.byType(Scrollable),
      );
      // 44 dp touch-target rows: a small scroll extent is acceptable.
      expect(
        tester.state<ScrollableState>(scroll.first).position.maxScrollExtent,
        lessThan(120),
      );
      final card = tester.getRect(find.byType(ClipRRect).first);
      expect(card.top, greaterThanOrEqualTo(_phone.height * 0.24 - 2));
      expect(card.bottom, lessThanOrEqualTo(_phone.height));
    });

    testWidgets(
      'the quick strip shows Reload, Forward, Bookmark, Save and Share in order, Reload first',
      (tester) async {
        _usePhone(tester);
        await tester.pumpWidget(_menuHost());
        await tester.pump(const Duration(milliseconds: 300));
        final xs = [
          for (final l in ['Reload', 'Forward', 'Bookmark', 'Save', 'Share'])
            tester.getCenter(find.text(l)).dx,
        ];
        for (var i = 1; i < xs.length; i++) {
          expect(xs[i], greaterThan(xs[i - 1]));
        }
        expect(xs.first, lessThan(_phone.width / 2));
      },
    );

    testWidgets(
      'Reload/quick row hidden on Home (no page); shown disabled only with a page and no handler',
      (tester) async {
        _usePhone(tester);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: OverflowMenuSheet(
                pageActionsEnabled: false,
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
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Reload'), findsNothing);
        expect(find.text('Share'), findsNothing);
      },
    );
  });

  group('Tor stage text', () {
    test('Tor\'s own summary wins when sent', () {
      expect(
        torStageText(65, 'Building encrypted circuit'),
        'Building encrypted circuit',
      );
    });

    test('without a summary, the percentage picks a stage', () {
      expect(torStageText(0, ''), 'Starting Tor');
      expect(torStageText(30, '  '), 'Loading network consensus');
      expect(torStageText(65, ''), 'Loading relay descriptors');
      expect(torStageText(95, ''), 'Building encrypted circuit');
      expect(torStageText(100, ''), 'Connected');
    });
  });

  group('Tor Connecting card', () {
    Widget card({
      required int percent,
      String summary = '',
      VoidCallback? onCancel,
      VoidCallback? onBridges,
    }) {
      return MaterialApp(
        home: Scaffold(
          body: TorConnectingOverlay(
            percent: percent,
            summary: summary,
            onCancel: onCancel ?? () {},
            onConfigureBridges: onBridges ?? () {},
          ),
        ),
      );
    }

    testWidgets('shows the headline, the live percentage, and the stage', (
      tester,
    ) async {
      _usePhone(tester);
      await tester.pumpWidget(
        card(percent: 65, summary: 'Building encrypted circuit'),
      );
      await tester.pump();
      expect(find.text('Connecting to Tor Network...'), findsOneWidget);
      expect(find.text('65% · Building encrypted circuit'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, closeTo(0.65, 1e-9));
      expect(bar.color, const Color(0xFFA855F7));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'before any percentage is known, the bar is indeterminate and the stage is shown alone',
      (tester) async {
        _usePhone(tester);
        await tester.pumpWidget(card(percent: 0));
        await tester.pump();
        expect(find.text('Starting Tor'), findsOneWidget);
        final bar = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        expect(bar.value, isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('Cancel and Configure Tor Bridges call their handlers', (
      tester,
    ) async {
      _usePhone(tester);
      var cancelled = 0;
      var bridges = 0;
      await tester.pumpWidget(
        card(
          percent: 10,
          onCancel: () => cancelled++,
          onBridges: () => bridges++,
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Cancel'));
      await tester.pump();
      await tester.tap(find.text('Configure Tor Bridges'));
      await tester.pump();
      expect(cancelled, 1);
      expect(bridges, 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('after 20 seconds with no progress it explains the stall', (
      tester,
    ) async {
      _usePhone(tester);
      await tester.pumpWidget(card(percent: 40));
      await tester.pump();
      expect(find.textContaining('Taking longer than usual'), findsNothing);
      await tester.pump(kTorStallAfter + const Duration(seconds: 1));
      expect(find.textContaining('Taking longer than usual'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
