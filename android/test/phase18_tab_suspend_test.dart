// 18 Dec 2026, rewritten 19 Dec 2026 (round 2, item 9). The Dart suspendBackgroundTabs closed background pages and
// dropped their back-stacks. Native TabManager now handles memory pressure (trim keeps each tab's address and state),
// so the Dart path was removed. These are source pins: they do not run GeckoView.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  test('Dart no longer closes background pages (native trim replaces it)', () {
    final webview = _read('lib/services/webview_manager.dart');
    final main = _read('lib/main.dart');
    expect(webview, isNot(contains('suspendBackgroundTabs')));
    expect(main, isNot(contains('suspendBackgroundTabs')));
    expect(main, isNot(contains('didHaveMemoryPressure')));
    expect(main, isNot(contains('_lowRam')));
  });

  test('the native trim keeps non-Tor tab state and never closes the shown tab', () {
    final tabs = _read('android/app/src/main/kotlin/org/oxide/browser/TabManager.kt');
    expect(tabs, contains('tab.savedState = if (tab.kind == Kind.TOR) null else page.savedState'));
    // Split view: neither shown pane (primary or secondary) is ever a trim candidate.
    expect(tabs, contains('it.page != null && !isShown(it.id) &&'));
    expect(tabs, contains('fun isShown(id: String): Boolean = id == shownId || id == secondaryId'));
  });
}
