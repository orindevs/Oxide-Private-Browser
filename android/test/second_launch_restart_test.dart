// Second launch (v41 radical simplification): a recreated MainActivity in
// a live process creates normally with a fresh FlutterEngine through the
// standard FlutterFragmentActivity lifecycle. The v32-v40 automatic
// trampoline+killProcess path (start RestartActivity from onCreate before
// super.onCreate, finish+kill immediately, delayed/background relaunch in
// the trampoline) still stuck on splash/black on the owner's
// Vivo/Android 17 and is removed. The trampoline remains only for the
// startup recovery screen's user-tapped Restart button, relaunched
// immediately from the foreground (ProcessPhoenix pattern). The watchdog
// shows recovery UI only; it never auto-restarts.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final main = File(
    'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
  ).readAsStringSync();
  final restart = File(
    'android/app/src/main/kotlin/org/oxide/browser/RestartActivity.kt',
  ).readAsStringSync();
  final manifest = File('android/app/src/main/AndroidManifest.xml')
      .readAsStringSync();

  test('recreated MainActivity creates normally, no automatic trampoline', () {
    expect(main, contains('mainActivityEverCreatedInProcess'));
    expect(
      main,
      contains(
        'val recreatedInProcess = mainActivityEverCreatedInProcess && !configRecreate',
      ),
    );
    // Standard lifecycle on every launch; non-config recreate discards
    // saved fragment state so no stale FlutterFragment is restored.
    expect(
      main,
      contains('super.onCreate(if (recreatedInProcess) null else savedInstanceState)'),
    );
    // The automatic cold-restart machinery is gone.
    expect(main, isNot(contains('mainActivityDestroyedInProcess')));
    expect(main, isNot(contains('last_trampoline_ms')));
    expect(main, isNot(contains('trampolineStarted')));
    expect(main, isNot(contains('AlarmManager.RTC')));
    // killProcess survives only in the recovery button handler.
    expect('android.os.Process.killProcess'.allMatches(main).length, 1);
    final recoveryAt = main.indexOf('recovery Restart tapped');
    final killAt = main.indexOf('android.os.Process.killProcess');
    expect(killAt, greaterThan(recoveryAt));
    // Splash window background set before Flutter paints.
    expect(main, contains('R.drawable.launch_background'));
  });

  test('fresh engine per activity, never a cached engine', () {
    expect(main, contains('override fun shouldDestroyEngineWithHost(): Boolean = true'));
    expect(main, contains('override fun getCachedEngineId(): String? = null'));
    expect(main, isNot(contains('FlutterEngineCache.')));
  });

  test('no Gecko pre-warm on the startup path', () {
    expect(main, isNot(contains('scheduleGeckoPrewarm')));
    expect(main, contains('created on demand by the first navigation'));
  });

  test('watchdog shows recovery UI only, never auto-restarts', () {
    expect(main, contains('BOOT_WATCHDOG_MS = 8000L'));
    expect(main, contains('showStartupRecoveryScreen'));
    expect(main, contains('Restart Oxide'));
    expect(main, isNot(contains('STARTUP_RECOVERY_GUARD_MS')));
    // First frame is per-process and re-armed on recreate, so a dead
    // surface trips the watchdog instead of sticking on splash.
    expect(main, contains('dartFirstFrameInProcess = false'));
    final firedAt = main.indexOf('private fun bootWatchdogFired()');
    final firedBody = main.substring(
      firedAt,
      main.indexOf('Native last-resort screen', firedAt),
    );
    expect(firedBody, contains('showStartupRecoveryScreen()'));
    expect(firedBody, isNot(contains('RestartActivity')));
    expect(firedBody, isNot(contains('killProcess')));
  });

  test('trampoline is immediate foreground relaunch only', () {
    // Relaunched from onCreate, ProcessPhoenix-style: no delay, no
    // onPause cancellation, no background deadline, no
    // killBackgroundProcesses, no forwarded extras bundle.
    expect(restart, contains('override fun onCreate'));
    expect(restart, contains('MainActivity::class.java'));
    expect(restart, contains('FLAG_ACTIVITY_CLEAR_TASK'));
    expect(restart, contains('R.drawable.splash_logo'));
    expect(restart, isNot(contains('killBackgroundProcesses(')));
    expect(restart, isNot(contains('deadlineRunnable')));
    expect(restart, isNot(contains('EXTRA_EXTRAS')));
    expect(restart, isNot(contains('override fun onResume')));
    expect(restart, isNot(contains('override fun onPause')));
    // Still its own process so it survives the recovery kill; the
    // kill-background-processes permission is gone with the old path.
    expect(manifest, contains('android:process=":restart"'));
    expect(manifest, isNot(contains('android.permission.KILL_BACKGROUND_PROCESSES')));
    // MainActivity: singleTask, default taskAffinity (no empty affinity).
    final mainAt = manifest.indexOf('android:name=".MainActivity"');
    final mainBlock = manifest.substring(mainAt, manifest.indexOf('>', mainAt));
    expect(mainBlock, contains('android:launchMode="singleTask"'));
    expect(mainBlock, isNot(contains('taskAffinity')));
  });

  test('shield load scheduled once per process, not per instance', () {
    expect(main, contains('shieldLoadScheduledInProcess'));
    expect(main, contains('scheduleShieldLoad()'));
  });

  test('normal theme and Dart placeholder are branded, never plain black', () {
    for (final path in [
      'android/app/src/main/res/values/styles.xml',
      'android/app/src/main/res/values-night/styles.xml',
      'android/app/src/main/res/values-v31/styles.xml',
    ]) {
      final styles = File(path).readAsStringSync();
      final normal = styles.substring(styles.indexOf('name="NormalTheme"'));
      expect(normal, contains('@drawable/launch_background'), reason: path);
    }
    final dartMain = File('lib/main.dart').readAsStringSync();
    expect(dartMain, contains('_StartupPlaceholder'));
    expect(dartMain, contains('OxideMark(size: 72)'));
    // First-frame signal registered after runApp, not before it.
    final runAppAt = dartMain.indexOf('runApp(ProviderScope');
    final signalAt = dartMain.indexOf('bootFirstFrame()', runAppAt);
    expect(signalAt, greaterThan(runAppAt));
  });
  heapRegressionPins();
}
// Dec 2026 emulator logcat: cold launch saturated the 192 MB Java heap
// ~30 s in (shield legacy+rust build), GC thrash, OOM FATAL in the
// DebugLog logcat reader killed the process; relaunch = splash/black.
void heapRegressionPins() {
  test('shield load is rust-first, legacy only as fallback', () {
    final shield = File(
      'android/app/src/main/kotlin/org/oxide/browser/ShieldFilterEngine.kt',
    ).readAsStringSync();
    expect(shield, contains('Rust-first'));
    expect(shield, contains('if (rustInstalled && !phishingFile) continue'));
    // No eager full-text build on every launch.
    expect(shield, isNot(contains('fun feedRust')));
  });

  test('debug logcat reader can never kill the process', () {
    final debug = File(
      'android/app/src/main/kotlin/org/oxide/browser/DebugLog.kt',
    ).readAsStringSync();
    expect(debug, contains('catch (_: Throwable)'));
    expect(debug, contains('Native manifests are not supported'));
    expect(debug, contains('redact(raw.take(GECKO_LINE_MAX))'));
  });

  test('extension reconnect backoff is not reset by the attempt itself', () {
    for (final path in [
      'android/app/src/main/assets/oxide_logins/background.js',
      'android/app/src/main/assets/oxide_amo_brand/background.js',
    ]) {
      final js = File(path).readAsStringSync();
      final connectAt = js.indexOf('nativePort = p;');
      final resetAt = js.indexOf('reconnectDelayMs = 250;', connectAt);
      final messageAt = js.indexOf('p.onMessage.addListener', connectAt);
      expect(resetAt, greaterThan(messageAt), reason: path);
    }
  });

  test('trampoline traces are synchronous and watchdog re-arms', () {
    final main = File(
      'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
    ).readAsStringSync();
    expect(main, contains('BootLogger.logSync('));
    expect(main, contains('dartFirstFrameInProcess = false'));
    expect(main, contains('scheduleShieldLoad()'));
    final restart = File(
      'android/app/src/main/kotlin/org/oxide/browser/RestartActivity.kt',
    ).readAsStringSync();
    // v41: async log only; file I/O must never delay the relaunch.
    expect(restart, contains('trampoline relaunch started'));
    expect(restart, isNot(contains('BootLogger.logSync')));
  });
}
