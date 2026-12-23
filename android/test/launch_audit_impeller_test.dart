// 21 Dec 2026: Request A, Impeller diagnosis (Part 1.3) and the Bug B biometric guard.
// The Impeller flag is DEPRECATED in Flutter and is kept for diagnosis only. These are source pins (mocked, no device).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

String _between(String src, String start, String end) {
  final a = src.indexOf(start);
  expect(a, isNot(-1), reason: 'missing $start');
  final b = src.indexOf(end, a + start.length);
  expect(b, isNot(-1), reason: 'missing $end');
  return src.substring(a, b);
}

void main() {
  final manifest = _read('android/app/src/main/AndroidManifest.xml');
  final gradle = _read('android/app/build.gradle');
  final vault = _read('android/app/src/main/kotlin/org/oxide/browser/VaultBridge.kt');

  test('Impeller meta-data sits inside <application>, never inside <activity>', () {
    final app = _between(manifest, '<application', '</application>');
    expect(app, contains('io.flutter.embedding.android.EnableImpeller'));
    expect(app, contains('android:value="\${oxideImpeller}"'));
    // No activity element may carry the flag.
    final activities = RegExp(r'<activity[\s\S]*?</activity>').allMatches(manifest);
    for (final m in activities) {
      expect(m.group(0), isNot(contains('EnableImpeller')));
    }
  });

  test('Impeller value is set at build time, defaulting to on', () {
    expect(gradle, contains('manifestPlaceholders'));
    expect(gradle, contains('oxideImpeller'));
    expect(gradle, contains('project.findProperty("oxideImpeller") ?: "true"'));
  });

  test('biometric prompt in VaultBridge.prompt is guarded and fails closed', () {
    final body = _between(vault, 'private fun prompt(', '\n    /** Returns the decrypted');
    expect(body, contains('try {'));
    expect(body, contains('onFail("prompt_error")'));
    expect(body, contains('catch (t: Throwable)'));
  });
}
