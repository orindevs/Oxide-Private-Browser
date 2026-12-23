import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/load_error_text.dart';

// E11 item 2: a .onion address in a standard tab gets its own notice. Onion tabs keep the Tor wording (E11 item 3).
void main() {
  test('isOnionUrl finds .onion hosts only', () {
    expect(isOnionUrl('http://abcdef.onion/'), isTrue);
    expect(isOnionUrl('https://Sub.ABCDEF.onion/path?x=1'), isTrue);
    expect(isOnionUrl('https://onion.example.com/'), isFalse);
    expect(isOnionUrl('https://example.com/?r=abc.onion'), isFalse);
    expect(isOnionUrl(null), isFalse);
    expect(isOnionUrl(''), isFalse);
  });

  test('the standard-tab notice names the onion tab', () {
    expect(onionInStandardTabMessage(), contains('onion tab'));
  });

  test('the Tor-not-ready wording still applies on onion tabs', () {
    expect(loadErrorMessage(-2, onion: true), contains('Check that Tor is connected'));
  });

  test('the browser screen uses the notice for a failed .onion load in a standard tab (E11 item 2)', () {
    // Whitespace is collapsed, so the check does not depend on how dart format wraps the lines.
    final browser = File('lib/screens/browser_screen.dart').readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(browser.contains('final onionHere = !tab.isOnion && isOnionUrl(failedUrl);'), isTrue);
    expect(browser.contains('onionHere ? onionInStandardTabMessage()'), isTrue);
  });
}
