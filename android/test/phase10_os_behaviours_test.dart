import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/keyboard_shortcuts.dart';

void main() {
  group('Keyboard shortcuts (10.17)', () {
    test('Ctrl+T, Ctrl+W, Ctrl+L and Ctrl+R', () {
      expect(browserKeyAction('T', ctrl: true, shift: false), BrowserKeyAction.newTab);
      expect(browserKeyAction('W', ctrl: true, shift: false), BrowserKeyAction.closeTab);
      expect(browserKeyAction('L', ctrl: true, shift: false), BrowserKeyAction.focusAddress);
      expect(browserKeyAction('r', ctrl: true, shift: false), BrowserKeyAction.reload);
    });

    test('Ctrl+Shift+N opens a private tab', () {
      expect(browserKeyAction('N', ctrl: true, shift: true), BrowserKeyAction.newPrivateTab);
    });

    test('plain keys and other combinations do nothing', () {
      expect(browserKeyAction('T', ctrl: false, shift: false), isNull);
      expect(browserKeyAction('N', ctrl: true, shift: false), isNull);
      expect(browserKeyAction('T', ctrl: true, shift: true), isNull);
      expect(browserKeyAction('Q', ctrl: true, shift: false), isNull);
      expect(browserKeyAction('', ctrl: true, shift: false), isNull);
    });
  });
}
