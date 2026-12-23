// Burn Now (notification) -> open app -> stuck splash (20 Dec 2026).
//
// Pins for the three failure paths behind it:
// 1. The restart trampoline shared MainActivity's empty taskAffinity and
//    declared noHistory, and relaunched from a bare onCreate Handler
//    delay — covered/finished by the shade, its process was background
//    when startActivity ran and the relaunch could be silently dropped.
// 2. BurnManager.burnSession had no completion timeout, so a stalled
//    context wipe held the foreground service, the Dart sync and the
//    main thread hostage.
// 3. The notification content intent carried no task flags, so tapping
//    it after a swipe-away recreated MainActivity unreliably; and the
//    burn service died with the task, dropping the notice entirely.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml')
      .readAsStringSync();
  final restart = File(
    'android/app/src/main/kotlin/org/oxide/browser/RestartActivity.kt',
  ).readAsStringSync();
  final main = File(
    'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
  ).readAsStringSync();
  final burnManager = File(
    'android/app/src/main/kotlin/org/oxide/browser/BurnManager.kt',
  ).readAsStringSync();
  final burnService = File(
    'android/app/src/main/kotlin/org/oxide/browser/BurnForegroundService.kt',
  ).readAsStringSync();

  test('trampoline has its own task affinity and no noHistory', () {
    final start = manifest.indexOf('android:name=".RestartActivity"');
    expect(start, greaterThanOrEqualTo(0));
    final block = manifest.substring(start, manifest.indexOf('/>', start));
    expect(block, contains('android:process=":restart"'));
    expect(block, contains('android:taskAffinity=":restart"'));
    expect(block, isNot(contains('android:noHistory')));
  });

  test('trampoline relaunches immediately from the foreground (v41)', () {
    // v41: the delayed onResume/onPause/deadline relaunch could fire
    // from the background, where BAL rules drop startActivity silently
    // (no exception), leaving a dead splash. Relaunch is now immediate
    // in onCreate, ProcessPhoenix-style, with one foreground retry.
    expect(restart, contains('override fun onCreate'));
    expect(restart, contains('relaunch()'));
    expect(restart, contains('RETRY_DELAY_MS'));
    expect(restart, isNot(contains('killBackgroundProcesses(')));
    expect(restart, isNot(contains('deadlineRunnable')));
  });

  test('no automatic trampoline on recreate; kill only on recovery tap', () {
    // v41: MainActivity creates normally on every launch. The only
    // killProcess left is the recovery screen's user-tapped Restart.
    expect(main, isNot(contains('trampolineStarted')));
    expect(main, contains('recovery Restart tapped'));
    expect('android.os.Process.killProcess'.allMatches(main).length, 1);
    final recoveryAt = main.indexOf('recovery Restart tapped');
    final killAt = main.indexOf('android.os.Process.killProcess');
    expect(killAt, greaterThan(recoveryAt));
  });

  test('notification burn always completes, even if a wipe stalls', () {
    final start = burnManager.indexOf('fun burnSession');
    expect(start, greaterThanOrEqualTo(0));
    final body = burnManager.substring(
      start,
      burnManager.indexOf('\n    }', start),
    );
    expect(body, contains('withTimeout'));
    expect(body, contains('BurnForegroundService.stop(context)'));
    expect(body, contains('onFinished?.invoke(result)'));
  });

  test('notification tap and service survive task removal', () {
    expect(burnService, contains('FLAG_ACTIVITY_NEW_TASK'));
    expect(burnService, contains('FLAG_ACTIVITY_CLEAR_TOP'));
    expect(burnService, contains('FLAG_ACTIVITY_SINGLE_TOP'));
    final start = manifest.indexOf('android:name=".BurnForegroundService"');
    expect(start, greaterThanOrEqualTo(0));
    final block = manifest.substring(start, manifest.indexOf('>', start));
    expect(block, contains('android:stopWithTask="false"'));
  });
}
