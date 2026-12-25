import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/engine_icons.dart';

void main() {
  final base = Uri.parse('https://search.example.com/');

  test('picks a same-site PNG icon link', () {
    const html =
        '<link rel="icon" type="image/png" href="https://cdn.search.example.com/serp/favicon-96x96.png">';
    expect(
      EngineIcons.pickIconLink(html, base).toString(),
      'https://cdn.search.example.com/serp/favicon-96x96.png',
    );
  });

  test('refuses SVG icons', () {
    const html = '<link rel="icon" type="image/svg+xml" href="/icon.svg">';
    expect(EngineIcons.pickIconLink(html, base), isNull);
  });

  test('refuses a link to another site', () {
    const html = '<link rel="icon" href="https://evil.example/icon.png">';
    expect(EngineIcons.pickIconLink(html, base), isNull);
  });

  test('refuses plain http', () {
    const html = '<link rel="icon" href="http://search.example.com/icon.png">';
    expect(EngineIcons.pickIconLink(html, base), isNull);
  });

  test('resolves a relative href and accepts single-quoted attributes', () {
    const html = "<link rel='shortcut icon' href='/fav.png'>";
    expect(
      EngineIcons.pickIconLink(html, base).toString(),
      'https://search.example.com/fav.png',
    );
  });
}
