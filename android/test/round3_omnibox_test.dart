// Round 3 item 25 [Dart unit]: omnibox rejects unsafe schemes and user@host. Not a device test.
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/omnibox_resolver.dart';

void main() {
  bool isSearch(String input) => OmniboxResolver.resolve(input).isSearch;

  test('[Dart unit] javascript:, data:, vbscript:, file:, intent: are searches, never URLs', () {
    for (final input in [
      'javascript:alert(1)',
      'javascript:alert.example.com',
      'data:text/html,hi.example.com',
      'vbscript:msgbox.example.com',
      'file:///etc/passwd',
      'file:example.com',
      'intent://example.com#Intent;scheme=http;end',
      'intent:example.com',
    ]) {
      expect(isSearch(input), isTrue, reason: 'should be a search: $input');
      final url = OmniboxResolver.resolve(input).url;
      expect(url.startsWith('https://duckduckgo.com/') || url.contains('?q='), isTrue, reason: url);
    }
  });

  test('[Dart unit] any scheme without // is a search', () {
    expect(isSearch('mailto:someone.example.com'), isTrue);
    expect(isSearch('ftp:example.com'), isTrue);
  });

  test('[Dart unit] user@host is a search, not an address', () {
    expect(isSearch('user@example.com'), isTrue);
    expect(isSearch('paypal.com@evil.example'), isTrue);
  });

  test('[Dart unit] host and port inputs still open as addresses', () {
    expect(OmniboxResolver.resolve('example.com:8080').url, 'https://example.com:8080');
    expect(isSearch('example.com:8080'), isFalse);
    expect(isSearch('localhost:3000'), isFalse);
    expect(OmniboxResolver.resolve('https://example.com/a').url, 'https://example.com/a');
    expect(OmniboxResolver.resolve('example.com').url, 'https://example.com');
  });
}
