import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/webview_manager.dart';

/// Undo keeps a closed tab's page for 10 s (decided 14 Dec 2026). A burn releases pages at once.
void main() {
  const channel = MethodChannel('org.oxide.browser/gecko');
  late List<String> closed;

  setUp(() {
    closed = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'close') closed.add((call.arguments as Map)['tabId'] as String);
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('a closed tab keeps its page for 10 s, then the page is released', (tester) async {
    final m = WebViewManager();
    m.ensureTab(TabModel.newTab(id: 't1', kind: TabKind.standard));
    var released = 0;
    m.releaseLater('t1', then: () => released++);
    await tester.pump(const Duration(seconds: 9));
    expect(closed, isEmpty);
    expect(released, 0);
    await tester.pump(const Duration(seconds: 2));
    expect(closed, ['t1']);
    expect(released, 1);
  });

  testWidgets('Undo within 10 s keeps the page: no release, no preview removal', (tester) async {
    final m = WebViewManager();
    m.ensureTab(TabModel.newTab(id: 't1', kind: TabKind.standard));
    var released = 0;
    m.releaseLater('t1', then: () => released++);
    await tester.pump(const Duration(seconds: 3));
    m.keepHeld('t1'); // the tab came back
    await tester.pump(const Duration(seconds: 30));
    expect(closed, isEmpty);
    expect(released, 0);
  });

  testWidgets('a burn releases a held page at once', (tester) async {
    final m = WebViewManager();
    // A tab is registered first, as the app does when its page is built.
    m.ensureTab(TabModel.newTab(id: 't1', kind: TabKind.standard));
    m.ensureTab(TabModel.newTab(id: 't2', kind: TabKind.standard));
    m.releaseLater('t1');
    m.disposeAll();
    await tester.pump();
    // Every registered page closes at once, the held one included.
    expect(closed.toSet(), {'t1', 't2'});
    // After a burn, a closed tab is released at once too, until a new tab is opened.
    closed.clear();
    m.releaseLater('t3');
    await tester.pump();
    expect(closed, ['t3']);
  });
}
