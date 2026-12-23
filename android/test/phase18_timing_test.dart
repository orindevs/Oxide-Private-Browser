import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/webview_manager.dart';

void main() {
  test('a page that started and settled logs one OxideTiming line with no URL', () {
    final lines = <String>[];
    final saved = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) lines.add(message);
    };
    addTearDown(() => debugPrint = saved);

    final m = WebViewManager();
    m.markNavStart('t1');
    m.pageSettled('t1');
    expect(lines.length, 1);
    expect(lines.single, startsWith('OxideTiming: page ready in '));
    expect(lines.single.contains('http'), isFalse);
  });

  test('a settle with no start logs nothing, and the clock is cleared after use', () {
    final lines = <String>[];
    final saved = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) lines.add(message);
    };
    addTearDown(() => debugPrint = saved);

    final m = WebViewManager();
    m.pageSettled('t2');
    expect(lines, isEmpty);
    m.markNavStart('t2');
    m.pageSettled('t2');
    m.pageSettled('t2');
    expect(lines.length, 1);
  });
}
