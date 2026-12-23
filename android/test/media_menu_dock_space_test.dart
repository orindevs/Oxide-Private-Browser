// 19 Dec 2026: Download media must always be in the menu on a standard
// web page (compulsory, cannot be customised away), its sheet answers
// honestly when nothing was found, and the auto-hide dock's GeckoView
// bottom clip tracks the slide so hidden space is reclaimed.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/services/customise_layout.dart';
import 'package:oxide_browser/services/media_sniffer.dart';
import 'package:oxide_browser/widgets/chrome_scroll_link.dart';
import 'package:oxide_browser/widgets/download_media_sheet.dart';
import 'package:oxide_browser/widgets/overflow_menu_sheet.dart';

Widget _menu(CustomiseLayout layout) => MaterialApp(
  home: Scaffold(
    body: OverflowMenuSheet(
      anchorRect: const Rect.fromLTWH(340, 780, 40, 40),
      bottomClearance: 56,
      layout: layout,
      onOpenSettings: () {},
      onNewTab: () {},
      onNewPrivateTab: () {},
      onNewOnionTab: () {},
      onOpenBookmarks: () {},
      onOpenHistory: () {},
      onOpenDownloads: () {},
      onDownloadMedia: () {},
      onReload: () {},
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
);

void main() {
  group('Download media menu row is compulsory', () {
    test('protected from customise hiding, stored or constructed', () {
      expect(kMenuProtectedIds, contains('downloadMedia'));
      final parsed = parseCustomiseLayout(
        '{"menuHidden":["downloadMedia","history"]}',
      );
      expect(parsed.menuHidden, {'history'});
      expect(parsed.menuVisible('downloadMedia'), isTrue);
      const constructed = CustomiseLayout(menuHidden: {'downloadMedia'});
      expect(constructed.menuVisible('downloadMedia'), isTrue);
    });

    test('default order puts it with the early page actions', () {
      expect(
        kMenuItemIds.indexOf('downloadMedia'),
        lessThan(kMenuItemIds.indexOf('reader')),
      );
    });

    testWidgets('row renders even when layout tried to hide it', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        _menu(const CustomiseLayout(menuHidden: {'downloadMedia'})),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Download media'), findsOneWidget);
    });

    test('caller gates on standard + web page, not archivable-only', () {
      final src = File('lib/screens/browser_screen.dart').readAsStringSync();
      expect(
        src.contains(
          'onDownloadMedia: (tab.kind == TabKind.standard && hasWebPage)',
        ),
        isTrue,
      );
      expect(src.contains('showDownloadMediaSheet('), isTrue);
    });
  });

  group('Download media sheet is honest', () {
    Future<void> pumpSheet(
      WidgetTester tester, {
      required List<SniffedMedia> items,
      required String pageUrl,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                onPressed: () =>
                    showDownloadMediaSheet(ctx, items: items, pageUrl: pageUrl),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('empty: sheet says none found, with guidance', (tester) async {
      await pumpSheet(
        tester,
        items: const [],
        pageUrl: 'https://example.com/watch',
      );
      expect(find.text('Download media'), findsOneWidget);
      expect(find.text('No downloadable media found yet'), findsOneWidget);
      expect(find.textContaining('Press play'), findsOneWidget);
    });

    testWidgets('empty on YouTube: says streams cannot download', (
      tester,
    ) async {
      await pumpSheet(
        tester,
        items: const [],
        pageUrl: 'https://www.youtube.com/shorts/abc',
      );
      expect(find.textContaining('YouTube streams'), findsOneWidget);
    });

    testWidgets('finds listed; stream flagged cannot download', (tester) async {
      await pumpSheet(
        tester,
        items: const [
          SniffedMedia(
            url: 'https://cdn.example.com/movie.mp4',
            pageUrl: 'https://example.com/watch',
            kind: SniffedMediaKind.video,
            format: 'mp4',
            contentLength: 10485760,
          ),
          SniffedMedia(
            url: 'https://cdn.example.com/live.m3u8',
            pageUrl: 'https://example.com/watch',
            kind: SniffedMediaKind.stream,
            format: 'hls',
          ),
        ],
        pageUrl: 'https://example.com/watch',
      );
      expect(find.text('movie.mp4'), findsOneWidget);
      expect(find.textContaining('MP4 · 10.0 MB'), findsOneWidget);
      expect(find.textContaining('HLS streaming playlist'), findsOneWidget);
      expect(find.textContaining('1 downloadable'), findsOneWidget);
    });

    testWidgets('stream-only page says so, with the real reason', (
      tester,
    ) async {
      await pumpSheet(
        tester,
        items: const [
          SniffedMedia(
            url: 'https://example.com/watch',
            pageUrl: 'https://example.com/watch',
            kind: SniffedMediaKind.stream,
            format: 'mse',
            label: 'Streamed video on this page',
          ),
        ],
        pageUrl: 'https://example.com/watch',
      );
      expect(find.text('Streamed video on this page'), findsOneWidget);
      expect(find.textContaining('Streamed in chunks'), findsOneWidget);
      expect(find.textContaining('Streaming only'), findsOneWidget);
    });
  });

  group('Dock hide reclaims bottom space', () {
    test('clip is negative hidden amount, max stays clearance', () {
      final shown = dynamicToolbarInsets(
        autoHide: true,
        clearanceDp: 80,
        shownFraction: 1,
        devicePixelRatio: 2,
      );
      expect(shown.maxHeightPx, 160);
      expect(
        shown.bottomClipPx,
        0,
        reason: 'shown: maxHeight reserves, clip 0',
      );

      final half = dynamicToolbarInsets(
        autoHide: true,
        clearanceDp: 80,
        shownFraction: 0.5,
        devicePixelRatio: 2,
      );
      expect(half.maxHeightPx, 160);
      expect(half.bottomClipPx, -80);

      final hidden = dynamicToolbarInsets(
        autoHide: true,
        clearanceDp: 80,
        shownFraction: 0,
        devicePixelRatio: 2,
      );
      expect(hidden.maxHeightPx, 160);
      expect(
        hidden.bottomClipPx,
        -160,
        reason: 'hidden: fixed bars drop to real bottom',
      );
    });

    test('auto-hide off: clearance still reserved, never reclaimed', () {
      // The page extends behind the fixed dock in every mode, so the
      // clearance stays in the reserve with clip 0 (fixed site bars
      // rest above the dock). Fullscreen passes clearance 0 instead.
      for (final f in [0.0, 0.5, 1.0]) {
        final off = dynamicToolbarInsets(
          autoHide: false,
          clearanceDp: 80,
          shownFraction: f,
          devicePixelRatio: 2,
        );
        expect(off.maxHeightPx, 160);
        expect(off.bottomClipPx, 0);
      }
      final fullscreen = dynamicToolbarInsets(
        autoHide: false,
        clearanceDp: 0,
        shownFraction: 0,
        devicePixelRatio: 2,
      );
      expect(fullscreen.maxHeightPx, 0);
      expect(fullscreen.bottomClipPx, 0);
    });

    test('browser screen feeds slide fraction into the clip', () {
      final src = File('lib/screens/browser_screen.dart').readAsStringSync();
      expect(src.contains('shownFraction: v'), isTrue);
      expect(src.contains('bottomClipPx: insets.bottomClipPx'), isTrue);
      expect(
        src.contains('bottom: autoHideDock ? barClearance * v : barClearance'),
        isTrue,
      );
      // Page fills behind the dock in every mode (no bottom spacer
      // resizing GeckoView); the reserve above keeps it clear.
      expect(src.contains('SizedBox(height: barClearance)'), isFalse);
    });
  });
}
