// Diagnostic console tests (14 Dec 2026; expanded 20 Dec 2026). Remove with DebugLog.kt and the screen.
// The platform channel is mocked here. These tests do not run GeckoView.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/debug_logs_screen.dart';
import 'package:oxide_browser/services/platform_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _platform = MethodChannel('org.oxide.browser/platform');

void _mock(List<String> lines, {Map<String, dynamic>? snapshot}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platform, (call) async {
    if (call.method == 'getDebugLogs') return {'ok': true, 'lines': lines};
    if (call.method == 'clearDebugLogs') return {'ok': true};
    if (call.method == 'getDiagnosticSnapshot') {
      return snapshot ??
          {
            'ok': true,
            'sdkInt': 34,
            'geckoView': '162.0.20261204170453',
            'activeTabId': 'tab-1',
            'surfaceAttached': true,
            'surfaceSize': '1080 x 2000',
            'liveTabCount': 2,
            'trrMode': 'first',
            'enabledExtensions': ['uBlock0@raymondhill.net'],
            'availMemMb': 1234,
          };
    }
    return {'ok': true};
  });
}

Widget _app() => const ProviderScope(child: MaterialApp(home: DebugLogsScreen()));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The screen now reads settings (CNAME debug toggle). Give preferences an in-memory store so the load
  // finishes and its 3 s bound timer is cancelled.
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platform, null);
  });

  test('getDebugLogs returns the native lines as strings', () async {
    _mock(['10:00:00.000 [page] load 812 ms ok=true']);
    final r = await PlatformService.instance.getDebugLogs();
    expect(r['ok'], isTrue);
    expect(r['lines'], isA<List>());
    expect((r['lines'] as List).single, contains('load 812 ms'));
  });

  testWidgets('screen shows empty state with Copy Full Report disabled', (tester) async {
    _mock([]);
    await tester.pumpWidget(_app());
    await tester.pump();
    expect(find.textContaining('0 lines, showing 0'), findsOneWidget);
    expect(find.textContaining('No log lines yet'), findsOneWidget);
    final copy = tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Copy Full Report'));
    expect(copy.onPressed, isNull);
  });

  testWidgets('screen lists lines, enables Copy Full Report, and shows the live snapshot card', (tester) async {
    _mock(['10:00:00.000 [app] engine configured', '10:00:01.000 [page] load 300 ms ok=true']);
    await tester.pumpWidget(_app());
    await tester.pump();
    expect(find.textContaining('2 lines, showing 2'), findsOneWidget);
    expect(find.textContaining('load 300 ms'), findsOneWidget);
    expect(find.text('Live snapshot'), findsOneWidget);
    expect(find.text('Android SDK: 34'), findsOneWidget);
    expect(find.text('TRR mode: first'), findsOneWidget);
    final copy = tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Copy Full Report'));
    expect(copy.onPressed, isNotNull);
  });

  testWidgets('the filter chips and search narrow the list', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    _mock([
      '10:00:00.000 [nav] [nav-trace] 1_dart_submit tab=t1 +0ms',
      '10:00:01.000 [shield] slow_req ms=220 path=cname',
      '10:00:02.000 [flutter] Null check failed: exception thrown',
    ]);
    await tester.pumpWidget(_app());
    await tester.pump();
    expect(find.textContaining('3 lines, showing 3'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilterChip, 'Errors'));
    await tester.pump();
    expect(find.textContaining('showing 1'), findsOneWidget);
    expect(find.textContaining('exception thrown'), findsOneWidget);
    expect(find.textContaining('slow_req'), findsNothing);

    await tester.tap(find.widgetWithText(FilterChip, 'All'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'slow_req');
    await tester.pump();
    expect(find.textContaining('showing 1'), findsOneWidget);
  });

  testWidgets('the screen refreshes on its own, once a second', (tester) async {
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_platform, (call) async {
      if (call.method == 'getDebugLogs') {
        calls++;
        return {'ok': true, 'lines': <String>[]};
      }
      return {'ok': true};
    });
    await tester.pumpWidget(_app());
    await tester.pump();
    final before = calls;
    await tester.pump(const Duration(seconds: 2));
    expect(calls, greaterThan(before));
    // Leave the tree so the timer is cancelled.
    await tester.pumpWidget(const SizedBox());
  });

  test('route.js reports proxy errors to the native port with a 50-entry cap', () {
    final src = File('android/app/src/main/assets/oxide_tor_route/route.js').readAsStringSync();
    expect(src, contains('browser.proxy.onError'));
    expect(src, contains('type: "proxyError"'));
    expect(src, contains('proxyErrorsSent > 50'));
  });
}
