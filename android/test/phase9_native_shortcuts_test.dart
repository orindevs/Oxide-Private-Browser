import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/launcher_shortcuts.dart';

void main() {
  group('Launcher shortcuts (9.6)', () {
    test('each shortcut name maps to its action', () {
      expect(parseLauncherShortcut('new-private-tab'), LauncherShortcut.newPrivateTab);
      expect(parseLauncherShortcut('new-onion-tab'), LauncherShortcut.newOnionTab);
      expect(parseLauncherShortcut('search'), LauncherShortcut.search);
      expect(parseLauncherShortcut('burn'), LauncherShortcut.burn);
    });

    test('unknown or missing names are ignored', () {
      expect(parseLauncherShortcut(null), isNull);
      expect(parseLauncherShortcut(''), isNull);
      expect(parseLauncherShortcut('delete-everything'), isNull);
      expect(parseLauncherShortcut('NEW-PRIVATE-TAB'), isNull);
    });
  });

  group('Custom Tabs (9.8)', () {
    test('allowed only for a standard tab with a web address', () {
      expect(customTabAllowed(TabKind.standard, 'https://accounts.example.com/signin'), isTrue);
      expect(customTabAllowed(TabKind.standard, 'http://example.com/'), isTrue);
    });

    test('never for private or onion tabs', () {
      expect(customTabAllowed(TabKind.privateTab, 'https://example.com/'), isFalse);
      expect(customTabAllowed(TabKind.onion, 'https://example.com/'), isFalse);
    });

    test('never for onion addresses or non-web schemes', () {
      expect(customTabAllowed(TabKind.standard, 'http://abcdef.onion/'), isFalse);
      expect(customTabAllowed(TabKind.standard, 'https://sub.ABCDEF.ONION/'), isFalse);
      expect(customTabAllowed(TabKind.standard, 'file:///sdcard/a.html'), isFalse);
      expect(customTabAllowed(TabKind.standard, 'oxide://newtab'), isFalse);
      expect(customTabAllowed(TabKind.standard, 'not a url'), isFalse);
      expect(customTabAllowed(TabKind.standard, ''), isFalse);
    });
  });
}
