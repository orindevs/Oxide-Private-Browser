// Phase 72 (21 Dec 2026): grey-screen fix, Home back, runtime shutdown, and startup error recovery.
// The native parts are source pins: the device behaviour is checked on a phone, not here. The recovery panel is a
// real widget test.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/widgets/error_recovery_panel.dart';

const _kotlin = 'android/app/src/main/kotlin/org/oxide/browser';

String _read(String path) => File(path).readAsStringSync();

void main() {
  group('Activity owner and page bridge (21 Dec 2026, source pins)', () {
    test('each MainActivity instance has its own owner id and hands it to the bridge', () {
      final src = _read('$_kotlin/MainActivity.kt');
      expect(
        src.contains(
          'private val bridgeOwnerId: String = java.util.UUID.randomUUID().toString()',
        ),
        isTrue,
      );
      expect(src.contains('GeckoPageBridge.install(bridgeOwnerId, '), isTrue);
      expect(
        src.contains('GeckoPageBridge.onActivityResume(bridgeOwnerId)'),
        isTrue,
      );
      expect(
        src.contains('GeckoPageBridge.onActivityDestroy(bridgeOwnerId)'),
        isTrue,
      );
    });

    test('a stale destroy is ignored and logged, and a newer owner is never torn down', () {
      final src = _read('$_kotlin/GeckoPageBridge.kt');
      final start = src.indexOf('fun onActivityDestroy(');
      expect(start, greaterThan(0));
      final body = src.substring(start, src.indexOf('\n    }\n', start));
      expect(body.contains('if (ownerId != currentOwnerId)'), isTrue);
      expect(body.contains('[surface] ignored stale destroy'), isTrue);
      expect(
        body.indexOf('ignored stale destroy'),
        lessThan(body.indexOf('surface?.disposeForActivityDestroy()')),
        reason: 'the guard must come before any teardown',
      );
    });

    test('resume only rebinds for the owner, and the rebind guard covers null and disposed surfaces', () {
      final src = _read('$_kotlin/GeckoPageBridge.kt');
      final resume = src.substring(
        src.indexOf('fun onActivityResume('),
        src.indexOf('fun onActivityDestroy('),
      );
      expect(resume.contains('if (ownerId != currentOwnerId)'), isTrue);
      expect(resume.contains('rebindOnResume()'), isTrue);
      final rebind = src.substring(
        src.indexOf('private fun rebindOnResume('),
        src.indexOf('fun setDynamicToolbar('),
      );
      // A live surface with no page bound rebinds the active tab now
      // (resume black screen); only null/disposed surfaces skip.
      expect(rebind.contains('s == null || s.isDisposed'), isTrue);
      expect(rebind.contains('rebind skipped'), isTrue);
    });

    test('setDynamicToolbar drives GeckoView through setDynamicToolbarMaxHeight and setVerticalClipping', () {
      final src = _read('$_kotlin/GeckoPageBridge.kt');
      expect(
        src.contains('view.setDynamicToolbarMaxHeight(dynamicToolbarMaxPx)'),
        isTrue,
      );
      expect(
        src.contains('view.setVerticalClipping(dynamicToolbarClipPx)'),
        isTrue,
      );
      expect(src.contains('"setDynamicToolbar" ->'), isTrue);
      // GeckoView clip sign: 0 shown, negative hidden amount. A
      // >= 0 clamp pins fixed bottom bars above the screen bottom.
      expect(
        src.contains('coerceIn(-dynamicToolbarMaxPx, 0)'),
        isTrue,
        reason: 'negative clip must survive to setVerticalClipping',
      );
      expect(
        src.contains('surface = s\n            applyDynamicToolbar()'),
        isTrue,
        reason: 'a view created later gets the stored heights',
      );
    });

    test('the Dart channel call sends the two pixel values', () {
      final src = _read('lib/services/gecko_engine.dart');
      expect(src.contains("invokeMethod<Object?>('setDynamicToolbar'"), isTrue);
      expect(
        src
            .replaceAll(RegExp(r'\s+'), ' ')
            .contains(
              "'maxHeightPx': maxHeightPx, 'bottomClipPx': bottomClipPx,",
            ),
        isTrue,
      );
    });
  });

  group('Home back moves the app to the background (21 Dec 2026)', () {
    test('MainActivity handles moveToBackground with moveTaskToBack(true)', () {
      final src = _read('$_kotlin/MainActivity.kt');
      final i = src.indexOf('"moveToBackground" ->');
      expect(i, greaterThan(0));
      expect(
        src.substring(i, i + 120).contains('moveTaskToBack(true)'),
        isTrue,
      );
    });

    test(
      'PlatformService exposes moveToBackground on the platform channel',
      () {
        final src = _read('lib/services/platform_service.dart');
        expect(src.contains("_invoke('moveToBackground')"), isTrue);
      },
    );

    test('the Home branch of the PopScope no longer closes the app', () {
      final src = _read('lib/screens/browser_shell.dart');
      expect(src.contains('SystemNavigator.pop()'), isFalse);
      expect(
        src.contains('PlatformService.instance.moveToBackground()'),
        isTrue,
      );
    });
  });

  group('GeckoRuntime shutdown (21 Dec 2026, source pins)', () {
    test(
      'the runtime delegate logs, drops the runtime, and ends the process',
      () {
        final src = _read('$_kotlin/GeckoEngine.kt');
        expect(
          src.contains('it.delegate = object : GeckoRuntime.Delegate {'),
          isTrue,
        );
        final i = src.indexOf('override fun onShutdown()');
        expect(i, greaterThan(0));
        final body = src.substring(i, src.indexOf('}\n            }', i));
        expect(body.contains('[app] GeckoRuntime shutdown'), isTrue);
        expect(body.contains('runtime = null'), isTrue);
        expect(
          body.contains(
            'android.os.Process.killProcess(android.os.Process.myPid())',
          ),
          isTrue,
        );
      },
    );
  });

  group('Startup error visibility (21 Dec 2026)', () {
    test('main() installs the recovery panel as the ErrorWidget builder before runApp', () {
      final src = _read('lib/main.dart');
      final builder = src.indexOf('ErrorWidget.builder =');
      final run = src.indexOf(
        '.whenComplete(startOnce)',
        src.indexOf('void main()'),
      );
      expect(builder, greaterThan(0));
      expect(builder, lessThan(run));
      expect(
        src.contains(
          'ErrorRecoveryPanel(details: details, onReload: _startApp)',
        ),
        isTrue,
      );
    });

    test('the manifest carries no Hcpp flag, and Impeller only as a diagnostic inside <application> (21 Dec)', () {
      final manifest = _read('android/app/src/main/AndroidManifest.xml');
      expect(manifest.contains('EnableHcpp'), isFalse);
      // 21 Dec 2026 (user answer): the Impeller diagnostic is allowed inside <application> only. It is deprecated.
      final app = manifest.substring(
        manifest.indexOf('<application'),
        manifest.indexOf('</application>'),
      );
      final activities = RegExp(r'<activity[\s\S]*?</activity>')
          .allMatches(manifest);
      for (final m in activities) {
        expect(m.group(0)!.contains('EnableImpeller'), isFalse);
      }
      expect(
        app.contains('io.flutter.embedding.android.EnableImpeller'),
        isTrue,
      );
    });

    test('the settings key the recovery screen resets is the one the provider reads', () {
      expect(kSettingsPrefsKey, 'settings_v1');
      // Profile isolation: provider and recovery panel both resolve the
      // same profile-scoped key from the shared base key.
      expect(
        _read('lib/state/settings_provider.dart').contains(
          'Profiles.keyFor(kSettingsPrefsKey, profileId: Profiles.cachedActiveId)',
        ),
        isTrue,
      );
      expect(
        _read('lib/widgets/error_recovery_panel.dart').contains(
          'Profiles.keyFor(kSettingsPrefsKey, profileId: Profiles.cachedActiveId)',
        ),
        isTrue,
      );
    });

    test('the report has the error and at most four stack lines', () {
      final details = FlutterErrorDetails(
        exception: StateError('boom'),
        stack: StackTrace.fromString('#0 a\n#1 b\n#2 c\n#3 d\n#4 e\n#5 f'),
      );
      final lines = ErrorRecoveryPanel.reportFor(details).split('\n');
      expect(lines.first, contains('boom'));
      expect(lines.length, 1 + ErrorRecoveryPanel.stackLines);
      expect(lines.skip(1).first, '#0 a');
    });

    testWidgets(
      'the recovery panel shows its three actions and Reload calls back',
      (tester) async {
        var reloads = 0;
        final details = FlutterErrorDetails(
          exception: StateError('boom'),
          stack: StackTrace.current,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: ErrorRecoveryPanel(
              details: details,
              onReload: () => reloads++,
            ),
          ),
        );
        expect(find.text('Oxide hit a problem'), findsOneWidget);
        expect(find.text('Copy error'), findsOneWidget);
        expect(find.text('Reset settings'), findsOneWidget);
        expect(find.text('Reload'), findsOneWidget);
        await tester.tap(find.text('Reload'));
        await tester.pump();
        expect(reloads, 1);
      },
    );

    testWidgets('Reset settings removes the saved settings key', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({kSettingsPrefsKey: '{"x":1}'});
      final details = FlutterErrorDetails(exception: StateError('boom'));
      await tester.pumpWidget(
        MaterialApp(
          home: ErrorRecoveryPanel(details: details, onReload: () {}),
        ),
      );
      await tester.tap(find.text('Reset settings'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      final prefs = await tester.runAsync(
        () => SharedPreferences.getInstance(),
      );
      expect(prefs!.containsKey(kSettingsPrefsKey), isFalse);
      expect(
        find.text('Settings reset. Reload Oxide to apply.'),
        findsOneWidget,
      );
    });

    testWidgets('Copy error puts the report on the clipboard', (tester) async {
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final details = FlutterErrorDetails(
        exception: StateError('boom'),
        stack: StackTrace.fromString('#0 here'),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ErrorRecoveryPanel(details: details, onReload: () {}),
        ),
      );
      await tester.tap(find.text('Copy error'));
      await tester.pump();
      expect(copied, contains('boom'));
      expect(copied, contains('#0 here'));
    });
  });
}
