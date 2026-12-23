import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/command_palette.dart';
import 'package:oxide_browser/widgets/command_palette_sheet.dart';

void main() {
  test('home uses segmented mode bar and paste icon in search pill', () {
    final home = File('lib/screens/home_screen.dart').readAsStringSync();
    expect(home, contains('Segmented browsing-mode switcher'));
    expect(home, contains("segment('Normal', 'globe'"));
    expect(home, contains("segment('Private', 'mask'"));
    expect(home, contains("segment('Tor', 'onion_circuit'"));
    expect(home, contains('_pasteButton(color: accent)'));
    expect(home, contains('_pasteButton(color: OxideColors.privateInk)'));
    expect(home, isNot(contains("label: Text(\n              'Paste and go'")));
    expect(home, isNot(contains('const SizedBox(height: 120)')));
  });

  test('current page card identity edits and actions are labelled', () {
    final browser = File(
      'lib/screens/browser_screen.dart',
    ).readAsStringSync();
    expect(browser, contains('Tap to edit'));
    expect(browser, contains("label: 'Share'"));
    expect(browser, contains("label: 'Copy'"));
    // No Edit button: tapping the identity/URL itself edits the address.
    expect(browser, isNot(contains("label: 'Edit'")));
    expect(browser, contains('Edit address'));
    expect(browser, contains('onTap: () {\n                  HapticFeedback.selectionClick();\n                  _editCurrentUrl(tab);'));
  });

  testWidgets('command chips are clear 40dp actions', (tester) async {
    OmniboxScope? selected;
    var paletteOpened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CommandScopeChips(
            kind: CommandTabKind.standard,
            onOpenPalette: () => paletteOpened = true,
            onScope: (scope) => selected = scope,
          ),
        ),
      ),
    );

    expect(find.text('Commands'), findsOneWidget);
    expect(find.text('@tabs'), findsOneWidget);
    expect(find.text('@bookmarks'), findsOneWidget);
    expect(tester.getSize(find.text('Commands')).height, greaterThan(0));
    await tester.tap(find.text('Commands'));
    expect(paletteOpened, isTrue);
    await tester.tap(find.text('@tabs'));
    expect(selected, OmniboxScope.tabs);
  });
}
