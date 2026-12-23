// Debug/logs are hidden from the user UI (22 Dec 2026): no Settings
// row or search hit, no dot-menu row, and no menu-customisation entry.
// The diagnostic code itself stays for internal use.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/customise_layout.dart';

void main() {
  test('no debug entry in Settings, dot menu, or menu customisation', () {
    for (final path in [
      'lib/screens/settings_screen.dart',
      'lib/screens/browser_screen.dart',
      'lib/widgets/overflow_menu_sheet.dart',
      'lib/services/customise_layout.dart',
    ]) {
      final src = File(path).readAsStringSync();
      expect(src, isNot(contains('Debug logs')), reason: path);
      expect(src, isNot(contains('debugLogs')), reason: path);
      expect(src, isNot(contains('onOpenDebugLogs')), reason: path);
      expect(src, isNot(contains('DebugLogsScreen')), reason: path);
    }
    expect(kMenuItemIds, isNot(contains('debugLogs')));
    expect(kMenuItemLabels.keys, isNot(contains('debugLogs')));
  });

  test('a stored layout naming debugLogs drops it on parse', () {
    final layout = parseCustomiseLayout(
      '{"menuOrder":["debugLogs","settings","downloads"],'
      '"menuHidden":["debugLogs"]}',
    );
    expect(layout.menuOrder, isNot(contains('debugLogs')));
    expect(layout.menuHidden, isNot(contains('debugLogs')));
    expect(layout.menuOrder, containsAll(['settings', 'downloads']));
  });
}
