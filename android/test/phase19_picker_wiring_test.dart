import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/widgets/floating_nav_dock.dart';

void main() {
  group('Phase 19 picker wiring', () {
    test('hasNamedContainers is false when every slot is empty', () {
      expect(hasNamedContainers(const ['', '', '', '', '']), isFalse);
      expect(hasNamedContainers(const ['', 'Bank', '', '', '']), isTrue);
    });

    testWidgets('no named containers: opens a plain new tab, no sheet', (
      tester,
    ) async {
      var plain = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showContainerPickerSheet(
                  context,
                  containerNames: const ['', '', '', '', ''],
                  onNewTab: () => plain++,
                  onNewContainerTab: (_) {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(plain, 1);
      expect(find.text('New Tab'), findsNothing);
    });

    testWidgets(
      'named containers: the sheet lists them and picks the tapped slot',
      (tester) async {
        final picked = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showContainerPickerSheet(
                    context,
                    containerNames: const ['Work', '', 'Shop', '', ''],
                    onNewTab: () {},
                    onNewContainerTab: picked.add,
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.text('New Tab'), findsOneWidget);
        expect(find.text('Work'), findsOneWidget);
        expect(find.text('Shop'), findsOneWidget);
        await tester.tap(find.text('Shop'));
        await tester.pumpAndSettle();
        expect(picked, equals([2]));
      },
    );

    test('source: overflow menu, dock and shell all use the shared picker', () {
      final overflow = File('lib/widgets/overflow_menu_sheet.dart')
          .readAsStringSync();
      expect(
        overflow.replaceAll(RegExp(r'\s+'), ' '),
        contains("label: 'New tab in \${widget.containerNames[slot]}'"),
      );
      expect(overflow, contains('final List<String> containerNames;'));
      final dock = File('lib/widgets/floating_nav_dock.dart')
          .readAsStringSync();
      expect(dock, contains("'New tab in \${containerNames[slot]}'"));
      expect(dock, contains('Future<void> showContainerPickerSheet('));
      final shell = File('lib/screens/browser_shell.dart').readAsStringSync();
      expect(shell, contains('showContainerPickerSheet('));
      final screen = File('lib/screens/browser_screen.dart').readAsStringSync();
      expect(screen, contains('onNewContainerTab: (slot) {'));
      expect(screen, contains('containerSlot: slot'));
    });
  });
}
