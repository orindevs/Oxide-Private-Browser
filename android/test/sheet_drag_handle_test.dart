// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/widgets/oxide_glass.dart';

/// Drag-handle close: the handle sits over the sheet's scroll view,
/// which used to win the gesture, so dragging the pill scrolled the
/// content instead of closing. The handle now tracks the pointer
/// directly and dismisses past the threshold.
void main() {
  Future<void> openSheet(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => OxideGlassSheet(
                    margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                    padding: EdgeInsets.zero,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 420),
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            const SizedBox(height: 28),
                            for (var i = 0; i < 30; i++)
                              ListTile(title: Text('Row $i')),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byType(OxideSheetDragHandle), findsOneWidget);
  }

  testWidgets('dragging handle down past threshold closes sheet', (
    tester,
  ) async {
    await openSheet(tester);
    await tester.drag(
      find.byType(OxideSheetDragHandle),
      const Offset(0, 180),
    );
    await tester.pumpAndSettle();
    expect(find.byType(OxideSheetDragHandle), findsNothing);
    expect(find.text('Row 0'), findsNothing);
  });

  testWidgets('short drag snaps back, sheet stays open', (tester) async {
    await openSheet(tester);
    // Slow short drag: below distance and velocity thresholds.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(OxideSheetDragHandle)),
    );
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(
        const Offset(0, 6),
        timeStamp: Duration(milliseconds: 100 * (i + 1)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await gesture.up(timeStamp: const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(find.byType(OxideSheetDragHandle), findsOneWidget);
    expect(find.text('Row 0'), findsOneWidget);
  });

  testWidgets('standalone handle inside a scroll view closes', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (ctx) => SingleChildScrollView(
                    child: Column(
                      children: [
                        Center(
                          child: OxideSheetDragHandle(
                            onDismiss: () => Navigator.of(ctx).pop(),
                          ),
                        ),
                        for (var i = 0; i < 30; i++)
                          ListTile(title: Text('Item $i')),
                      ],
                    ),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.drag(
      find.byType(OxideSheetDragHandle),
      const Offset(0, 180),
    );
    await tester.pumpAndSettle();
    expect(find.text('Item 0'), findsNothing);
  });
}
