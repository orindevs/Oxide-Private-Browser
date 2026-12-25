// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:oxide_browser/widgets/app_icon_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.oxide.browser/platform');
  final calls = <MethodCall>[];

  setUp(() {
    // Without this the settings load fails and its retry timer is still
    // pending when the test ends.
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'getAppIcon') {
            return {'ok': true, 'variant': 'white'};
          }
          if (call.method == 'setAppIcon') return {'ok': true};
          return {'ok': false};
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('picker shows Ember, White and Black and switches on tap', (
    tester,
  ) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: Scaffold(body: AppIconPicker()))),
    );
    await tester.pump();
    expect(find.text('Ember'), findsOneWidget);
    expect(find.text('White'), findsOneWidget);
    expect(find.text('Black'), findsOneWidget);

    await tester.tap(find.text('Black'));
    await tester.pump();
    final set = calls.where((c) => c.method == 'setAppIcon').toList();
    expect(set, hasLength(1));
    expect((set.single.arguments as Map)['variant'], 'black');
    await tester.pump(const Duration(seconds: 3)); // let the toast expire
  });

  testWidgets('picker golden', (tester) async {
    tester.view.physicalSize = const Size(390, 220);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
        home: Scaffold(
          backgroundColor: Color(0xFF121214),
          body: Center(child: AppIconPicker()),
        ),
        ),
      ),
    );
    await tester.pump();
    await expectLater(
      find.byType(AppIconPicker),
      matchesGoldenFile('goldens/app_icon_picker.png'),
    );
  });

  test('manifest has three launcher aliases, MainActivity keeps VIEW', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    for (final alias in ['LauncherEmber', 'LauncherWhite', 'LauncherBlack']) {
      expect(manifest, contains('android:name=".$alias"'));
    }
    expect(manifest, contains('@mipmap/ic_launcher_white'));
    expect(manifest, contains('@mipmap/ic_launcher_black'));
    // Exactly the three aliases carry LAUNCHER; MainActivity does not.
    expect('android.intent.category.LAUNCHER'.allMatches(manifest), hasLength(3));
    expect(manifest, contains('android.intent.action.VIEW'));
  });

  test('icon switch defers disabling old alias to background', () {
    final main = File(
      'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
    ).readAsStringSync();
    // Regression: disabling the foreground task's launcher alias closed
    // the app and the pinned Home icon never updated (OriginOS).
    expect(main, contains('pending_variant'));
    expect(main, contains('applyPendingAppIcon()'));
    expect(main, contains('"deferred" to true'));
  });

  test('mono icon resources exist for both variants', () {
    for (final path in [
      'android/app/src/main/res/mipmap-anydpi-v26/ic_launcher_white.xml',
      'android/app/src/main/res/mipmap-anydpi-v26/ic_launcher_black.xml',
      'android/app/src/main/res/drawable/ic_launcher_white_on_black_foreground.xml',
      'android/app/src/main/res/drawable/ic_launcher_black_on_white_foreground.xml',
      'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_white.png',
      'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_black.png',
    ]) {
      expect(File(path).existsSync(), isTrue, reason: path);
    }
  });
}
