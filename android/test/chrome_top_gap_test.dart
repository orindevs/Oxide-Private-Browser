// Issue 3: scrolling YouTube hid the top URL bar but left a black
// strip where it had been. The top spacer was a fixed 60dp layout
// box, so the page never reclaimed the bar's space. The fix is the
// Fenix two-toolbar model: the page view extends behind both bars,
// is translated down by the shown part of the top reserve, and
// GeckoView's dynamic-toolbar reserve/clip covers top + bottom, so
// the layout viewport never changes size while scrolling.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/widgets/chrome_scroll_link.dart';

void main() {
  group('dynamic toolbar reserve covers the top bar', () {
    test('top + auto-hide dock: combined reserve, clip tracks slide', () {
      // 60dp top reserve + 86dp dock clearance at dpr 2.
      ({int maxHeightPx, int bottomClipPx}) at(double f) =>
          dynamicToolbarInsets(
            autoHide: true,
            clearanceDp: 86,
            topReserveDp: 60,
            shownFraction: f,
            devicePixelRatio: 2,
          );
      expect(at(1).maxHeightPx, 292);
      expect(at(1).bottomClipPx, 0, reason: 'shown: reserves hold');
      expect(at(0.5).maxHeightPx, 292, reason: 'max never moves: no resize');
      // Half of 292 is 146, quantized to a 4px step mid-slide.
      expect(at(0.5).bottomClipPx, -148);
      expect(at(0).maxHeightPx, 292);
      expect(
        at(0).bottomClipPx,
        -292,
        reason: 'hidden: page fills to the status bar and screen bottom',
      );
    });

    test('fixed dock: only the top reserve is reclaimed', () {
      ({int maxHeightPx, int bottomClipPx}) at(double f) =>
          dynamicToolbarInsets(
            autoHide: false,
            clearanceDp: 86,
            topReserveDp: 60,
            shownFraction: f,
            devicePixelRatio: 2,
          );
      expect(at(1).maxHeightPx, 292);
      expect(at(1).bottomClipPx, 0);
      // Fully hidden top bar: clip is exactly the top reserve, so the
      // fixed dock clearance (86dp) stays reserved above the dock.
      expect(at(0).bottomClipPx, -120);
      expect(at(0.5).bottomClipPx, -60);
    });

    test('layout viewport height is identical to the old spacer model', () {
      // Old: view = H - status - 60 - (autoHide ? 0 : clearance),
      // reserve = autoHide ? clearance : 0.
      // New: view = H - status, reserve = 60 + clearance.
      // Both give layout = H - status - 60 - clearance in every mode,
      // so pages do not reflow when this ships or while scrolling.
      const h = 800.0, status = 24.0, clearance = 86.0, top = 60.0;
      for (final autoHide in [true, false]) {
        final oldLayout =
            h -
            status -
            top -
            (autoHide ? 0 : clearance) -
            (autoHide ? clearance : 0);
        final insets = dynamicToolbarInsets(
          autoHide: autoHide,
          clearanceDp: clearance,
          topReserveDp: top,
          shownFraction: 0.37,
          devicePixelRatio: 1,
        );
        final newLayout = h - status - insets.maxHeightPx;
        expect(newLayout, oldLayout, reason: 'autoHide=$autoHide');
      }
    });

    test('bottom-bar layout / fullscreen keep the old values', () {
      // No top reserve: auto-hide dock behaves exactly as before.
      final bottomBar = dynamicToolbarInsets(
        autoHide: true,
        clearanceDp: 86,
        shownFraction: 0,
        devicePixelRatio: 2,
      );
      expect(bottomBar.maxHeightPx, 172);
      expect(bottomBar.bottomClipPx, -172);
      // Fullscreen passes zero clearance and zero reserve.
      final fullscreen = dynamicToolbarInsets(
        autoHide: false,
        clearanceDp: 0,
        topReserveDp: 0,
        shownFraction: 0,
        devicePixelRatio: 2,
      );
      expect(fullscreen.maxHeightPx, 0);
      expect(fullscreen.bottomClipPx, 0);
    });
  });

  group('browser screen layout (source pins)', () {
    final src = File('lib/screens/browser_screen.dart').readAsStringSync();

    test('top spacer is the status inset only, never the bar height', () {
      expect(src.contains('padding.top + 8 + 52'), isFalse);
      expect(src.contains('52 * v'), isFalse);
    });

    test('page stack translates by the shown top reserve', () {
      expect(src.contains('offset: Offset(0, topReserve * v)'), isTrue);
      expect(src.contains('topReserveDp: topReserve'), isTrue);
      // The bar slides by the same reserve, in step with the page.
      expect(src.contains('top: -topReserve * (1 - v)'), isTrue);
    });

    test('no bottom spacer: page fills behind the dock', () {
      expect(src.contains('SizedBox(height: barClearance)'), isFalse);
      expect(src.contains('hideChrome ? 0 : barClearance'), isTrue);
    });
  });
}
