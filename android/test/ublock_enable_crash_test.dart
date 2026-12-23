import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// v38 (Vivo, Android 17): turning uBlock Origin on in Extensions installed
// it, then the app suddenly crashed. Stand-down was a flag only, so the
// full Shield (adblock-rust) engine stayed resident while uBlock compiled
// its own lists on top; the combined footprint got the process killed.
// These checks pin the memory fix and its neighbours.
void main() {
  final dir = 'android/app/src/main/kotlin/org/oxide/browser';
  late String shield;
  late String ublock;
  late String manager;
  late String bridge;
  late String mainActivity;

  setUpAll(() {
    shield = File('$dir/ShieldFilterEngine.kt').readAsStringSync();
    ublock = File('$dir/UBlockExtension.kt').readAsStringSync();
    manager = File('$dir/AddonManager.kt').readAsStringSync();
    bridge = File('$dir/AddonBridge.kt').readAsStringSync();
    mainActivity = File('$dir/MainActivity.kt').readAsStringSync();
  });

  test('standing down frees the Shield engine, keeping phishing', () {
    expect(shield, contains('fun onStandDownChanged()'));
    expect(shield, contains('publish(phishingOnly(snapshot))'));
    expect(shield, contains('AdblockRust.clear()'));
    expect(shield, contains('stoodDownFreed = true'));
    // Ending the stand-down reloads the full lists.
    expect(shield, contains('prefsContext?.let { reloadAsync(it) { } }'));
  });

  test('a stood-down load never builds the full engine, even on relaunch', () {
    // Persisted stand-down covers the window before the startup add-on
    // list reports uBlock, so both engines are never rebuilt together.
    expect(shield, contains('KEY_STAND_DOWN'));
    expect(shield, contains('standDownActive() || standDownPersisted'));
    expect(shield, contains('stand-down: shield lists not built'));
  });

  test('every uBlock state report reconciles Shield memory', () {
    expect(
      ublock,
      contains('runCatching { ShieldExtension.engine?.onStandDownChanged() }'),
    );
    // The stand-down setting toggle reconciles too.
    expect(mainActivity, contains('shieldEngine.onStandDownChanged()'));
  });

  test('an already-enabled uBlock is not enabled again', () {
    expect(ublock, contains('settle("already enabled")'));
    final already = ublock.indexOf('settle("already enabled")');
    final apply = ublock.indexOf('apply(runtime)', already);
    expect(apply, greaterThan(already));
  });

  test('enabling uBlock stands Shield down first, restores on failure', () {
    final preNote = manager.indexOf(
      'if (on && id == UBlockExtension.ID) UBlockExtension.noteEnabledState(true)',
    );
    final enable = manager.indexOf('controller.enable(ext, 1)');
    expect(preNote, greaterThanOrEqualTo(0));
    expect(enable, greaterThan(preNote));
    expect(
      manager,
      contains(
        'if (on && id == UBlockExtension.ID) UBlockExtension.noteEnabledState(false)',
      ),
    );
  });

  test('add-on replies are answered on the main thread, crash-guarded', () {
    expect(bridge, contains('main.post { runCatching { result.success(value) } }'));
    expect(bridge, contains('{ r -> reply(result, r) }'));
    expect(bridge, contains('{ ok -> reply(result, ok) }'));
    // No async callback answers the Flutter result directly any more.
    expect(bridge, isNot(contains('{ r -> result.success(r) }')));
    expect(bridge, isNot(contains('{ ok -> result.success(ok) }')));
  });
}
