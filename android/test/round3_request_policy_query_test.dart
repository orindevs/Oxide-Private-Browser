// Round 3 item 24 [Dart unit]: tracking parameters are removed from the raw query. Nothing else is re-encoded.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/request_policy.dart';

void main() {
  rawQueryPins();
  RequestPolicy policy() => const RequestPolicy(httpsMode: HttpsMode.strict, stripTrackingParams: true);

  test('[Dart unit] prepare keeps a spaced and plus-encoded query exactly', () {
    final out = policy().prepare('https://a.example/s?q=a+b%20c&x=1%2F2&utm_source=mail').uri.toString();
    expect(out, 'https://a.example/s?q=a+b%20c&x=1%2F2');
  });

  test('[Dart unit] prepare removes only tracking names and keeps the rest', () {
    final out = policy().prepare('https://a.example/p?fbclid=abc&keep=%C3%A9&gclid=zz').uri.toString();
    expect(out, 'https://a.example/p?keep=%C3%A9');
  });

  test('[Dart unit] prepare with only tracking names drops the whole query', () {
    final out = policy().prepare('https://a.example/p?utm_medium=x&fbclid=1#top').uri.toString();
    expect(out, 'https://a.example/p#top');
  });

  test('[Dart unit] prepare leaves a query alone when nothing is tracking', () {
    final r = policy().prepare('https://a.example/p?q=a+b');
    expect(r.strippedParams, 0);
    expect(r.uri.toString(), 'https://a.example/p?q=a+b');
  });

  test('[Dart unit] cleanForShare keeps the raw query and counts removed names', () {
    final r = RequestPolicy.cleanForShare('https://a.example/x?q=a+b%26c&utm_campaign=y&si=abc', extraParams: {'si'});
    expect(r.url, 'https://a.example/x?q=a+b%26c');
    expect(r.removed, 2);
  });

  test('[Dart unit] cleanForShare keeps the fragment as typed', () {
    final r = RequestPolicy.cleanForShare('https://a.example/x?utm_source=a&k=v+w#sec%20one');
    expect(r.url, 'https://a.example/x?k=v+w#sec%20one');
  });

  test('[Dart unit] cleanForShare with nothing to remove returns the input trimmed', () {
    final r = RequestPolicy.cleanForShare('  https://a.example/x?q=a+b  ');
    expect(r.url, 'https://a.example/x?q=a+b');
    expect(r.removed, 0);
  });
}

// Round 3 (item 24) [source pin]: the raw query is split and kept byte for byte. It is not decoded and re-encoded.
void rawQueryPins() {
  test('[source pin] request policy keeps the raw query and does not re-encode it', () {
    final src = File('lib/services/request_policy.dart').readAsStringSync();
    final start = src.indexOf('static ({String? query, int removed}) _stripRawQuery(');
    expect(start, isNonNegative);
    final body = src.substring(start, src.indexOf('\n  }\n', start));
    expect(body, contains("rawQuery.split('&')"));
    expect(body, isNot(contains('queryParameters')), reason: 'no decode and re-encode through queryParameters');
    expect(src, contains('_rawWithQuery(trimmed, cut.query)'));
  });
}
