import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/theme/oxide_typography.dart';
import 'package:oxide_browser/widgets/addon_install_sheet.dart';
import 'package:oxide_browser/widgets/clean_share_sheet.dart';
import 'package:oxide_browser/widgets/dialog_controllers.dart';
import 'package:oxide_browser/widgets/motion_transitions.dart';
import 'package:oxide_browser/widgets/oxide_toast.dart';

void _applyPalette(OxidePalette palette) {
  OxideColors.apply(
    palette,
    accent: const Color(0xFFFF6B2B),
    accentDark: const Color(0xFFE55A1F),
    gradientStart: const Color(0xFFFF8533),
    gradientEnd: const Color(0xFFE04F16),
  );
}

void main() {
  group('Batch B fixes', () {
    tearDown(() => _applyPalette(OxidePalette.oledMatte));

    test('OX-018: typography colour follows the current palette', () {
      _applyPalette(OxidePalette.oledMatte);
      final darkColour = OxideTypography.screenHeader.color;
      expect(darkColour, OxideColors.textPrimary);

      _applyPalette(OxidePalette.light);
      // The same style must now resolve to the light palette's text colour,
      // not the colour frozen at first access.
      expect(OxideTypography.screenHeader.color, OxideColors.textPrimary);
      expect(OxideTypography.screenHeader.color, isNot(darkColour));
      expect(OxideTypography.settingTitle.color, OxideColors.textPrimary);
    });

    test('OX-094: menu surface follows the current palette', () {
      _applyPalette(OxidePalette.oledMatte);
      final darkSurface = OxideColors.surfaceMenu;
      _applyPalette(OxidePalette.light);
      expect(OxideColors.surfaceMenu, isNot(darkSurface));
      // Light surface pairs with light-palette (dark) text.
      expect(OxideColors.surfaceMenu.computeLuminance(), greaterThan(0.5));
      expect(OxideColors.textPrimary.computeLuminance(), lessThan(0.5));
    });

    test('OX-019: unknown add-on permissions are kept, not dropped', () {
      final summary = summarizeAddonPermissions(
        ['tabs', 'someFuturePowerfulPermission'],
        ['file:///*', 'not a pattern'],
      );
      expect(summary.unknown, contains('someFuturePowerfulPermission'));
      expect(summary.unknown, contains('not a pattern'));
      // file:// access is labelled, never silently dropped either.
      expect(
        summary.permissions.any((label) => label.contains('file')),
        isTrue,
      );
      // A summary with only unknowns must not look like "no permissions".
      final onlyUnknown = summarizeAddonPermissions([
        'mysteryPermission',
      ], const []);
      expect(onlyUnknown.permissions, isEmpty);
      expect(onlyUnknown.unknown, ['mysteryPermission']);
    });

    testWidgets('OX-205: hidden AnimatedReveal child is not tappable', (
      tester,
    ) async {
      var taps = 0;
      Widget tree(bool visible) => MaterialApp(
        home: Scaffold(
          body: AnimatedReveal(
            visible: visible,
            child: ElevatedButton(
              onPressed: () => taps++,
              child: const Text('Hidden action'),
            ),
          ),
        ),
      );
      await tester.pumpWidget(tree(true));
      await tester.pumpAndSettle();
      // Collapse it; mid-animation the child is still in the tree but must
      // already be non-interactive.
      await tester.pumpWidget(tree(false));
      await tester.pump(const Duration(milliseconds: 50));
      final ignorePointer = tester.widget<IgnorePointer>(
        find.descendant(
          of: find.byType(AnimatedReveal),
          matching: find.byType(IgnorePointer),
        ),
      );
      expect(ignorePointer.ignoring, isTrue);
      await tester.tap(find.text('Hidden action'), warnIfMissed: false);
      await tester.pump();
      expect(taps, 0);
      await tester.pumpAndSettle();
      expect(find.text('Hidden action'), findsNothing);
    });

    testWidgets('OX-203: long URL shows QR fallback instead of blank box', (
      tester,
    ) async {
      final longUrl = 'https://example.com/${'a' * 2100}';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () =>
                    showCleanShare(context, url: longUrl, title: 'Example'),
                child: const Text('Share'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      expect(
        find.text('Link too long for a QR code. Use Copy or Share instead.'),
        findsOneWidget,
      );
    });

    testWidgets('OX-202: replacing a toast tears the old one down once', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  OxideToast.show(context, 'first toast');
                  OxideToast.show(context, 'second toast');
                },
                child: const Text('Toast'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Toast'));
      await tester.pump();
      expect(find.text('first toast'), findsNothing);
      expect(find.text('second toast'), findsOneWidget);
      // Let it expire and fade; no double-remove assertion.
      await tester.pump(const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('second toast'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('OX-204: dialog controllers disposed after exit animation', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'hello');
      disposeWhenDone(Future<Object?>.value(), [controller]);
      await tester.pump();
      // Still usable immediately after the route future completes.
      controller.text = 'still alive';
      expect(controller.text, 'still alive');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(() => controller.addListener(() {}), throwsFlutterError);
    });
  });
}
