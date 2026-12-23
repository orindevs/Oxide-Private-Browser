import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/widgets/swipe_dismiss.dart';

/// Swipe to close on the tab grid (decided 14 Dec 2026): SwipeDismiss, switched off while a tab is dragged.
void main() {
  Widget host({required bool enabled, required VoidCallback onDismissed}) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 200,
          child: SwipeDismiss(
            enabled: enabled,
            onDismissed: onDismissed,
            background: const ColoredBox(color: Colors.red),
            secondaryBackground: const ColoredBox(color: Colors.red),
            child: const ColoredBox(
              color: Colors.blue,
              child: SizedBox.expand(key: ValueKey('card')),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('a long swipe closes the card when swipe is enabled', (tester) async {
    var dismissed = 0;
    await tester.pumpWidget(host(enabled: true, onDismissed: () => dismissed++));
    await tester.drag(find.byKey(const ValueKey('card')), const Offset(-380, 0));
    await tester.pumpAndSettle();
    expect(dismissed, 1);
  });

  testWidgets('the same swipe does nothing while swipe is disabled', (tester) async {
    var dismissed = 0;
    await tester.pumpWidget(host(enabled: false, onDismissed: () => dismissed++));
    await tester.drag(find.byKey(const ValueKey('card')), const Offset(-380, 0));
    await tester.pumpAndSettle();
    expect(dismissed, 0);
    // The card stays where it was.
    expect(tester.getTopLeft(find.byKey(const ValueKey('card'))).dx, closeTo(0, 0.5));
  });
}
