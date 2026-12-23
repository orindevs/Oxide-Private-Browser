import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// E12: Firefox and GeckoView accept a native application name only as \w+(\.\w+)*.
// Hyphens made every connectNative call throw, so the page rules and the other built-in
// extensions never reached the app. These tests keep the names valid and matched on both sides.
final _engineName = RegExp(r'^\w+(\.\w+)*$');

void main() {
  test('every connectNative name matches the engine pattern (E12)', () {
    final names = _jsNativeNames();
    expect(names.length, greaterThanOrEqualTo(9));
    for (final n in names) {
      expect(
        _engineName.hasMatch(n),
        isTrue,
        reason: '"$n" is not a valid native app name',
      );
    }
  });

  test('the Kotlin app names match the JavaScript names (E12)', () {
    final js = _jsNativeNames().where((n) => n != 'oxide').toSet();
    final kotlin = _kotlinAppNames();
    expect(kotlin.containsAll(js), isTrue, reason: 'JS: $js, Kotlin: $kotlin');
    expect(js.containsAll(kotlin), isTrue, reason: 'JS: $js, Kotlin: $kotlin');
  });

  test(
    'page loads wait for the page-script extensions to register (E11/E12)',
    () {
      final engine = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      ).readAsStringSync();
      // 18 Dec 2026: both loads go through loadAddress, which runs inside the gate and is the only loadUri caller.
      // 21 Dec 2026: the gate closure drops a load if Home came first (homeGeneration).
      expect(
        engine.contains(
          'PageScripts.gate { if (generation == homeGeneration && nav == navGeneration) loadAddress(url) }',
        ),
        isTrue,
      );
      expect(engine.contains('PageScripts.gate { if (nav == navGeneration) session.reload() }'), isTrue);
      expect(
        RegExp(r'session\.loadUri\(url\)').allMatches(engine).length,
        1,
        reason: 'only loadAddress calls loadUri',
      );
      final ext = File(
        'android/app/src/main/kotlin/org/oxide/browser/PageScriptExtension.kt',
      ).readAsStringSync();
      expect(ext.contains('connected.setDelegate('), isTrue);
      expect(ext.contains('message.optString("type") == "registered"'), isTrue);
      expect(
        ext.contains('READY_TIMEOUT_MS = 2000L'),
        isTrue,
      ); // 19 Dec 2026 (round 2): 5000 -> 2000
      for (final pkg in ['oxide_pagerules', 'oxide_tweaks']) {
        final js = File('android/app/src/main/assets/$pkg/pagescripts.js')
            .readAsStringSync();
        expect(js.contains('type: "registered"'), isTrue, reason: pkg);
        // OX-156: ack carries ok, and the empty-code path returns null.
        expect(
          js.contains('if (!code) { ack(true); return null; }'),
          isTrue,
          reason: pkg,
        );
      }
    },
  );
}

Set<String> _jsNativeNames() {
  final names = <String>{};
  final dir = Directory('android/app/src/main/assets');
  for (final f
      in dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.js'))) {
    final src = f.readAsStringSync();
    for (final m in RegExp(r'connectNative\("([^"]+)"\)').allMatches(src)) {
      names.add(m.group(1)!);
    }
    final app = RegExp(r'var APP = "([^"]+)";').firstMatch(src);
    if (app != null) names.add(app.group(1)!);
  }
  return names;
}

Set<String> _kotlinAppNames() {
  final names = <String>{};
  final dir = Directory('android/app/src/main/kotlin/org/oxide/browser');
  for (final f in dir.listSync().whereType<File>().where(
    (f) => f.path.endsWith('.kt'),
  )) {
    final src = f.readAsStringSync();
    for (final m in RegExp(
      r'(?:APP|SESSION_APP|CONFIG_APP) = "(oxide_[a-z_]+)"',
    ).allMatches(src)) {
      names.add(m.group(1)!);
    }
    for (final m in RegExp(
      r'PageScriptExtension\("oxide_[a-z]+", "(oxide_[a-z]+)"',
    ).allMatches(src)) {
      names.add(m.group(1)!);
    }
  }
  return names;
}
