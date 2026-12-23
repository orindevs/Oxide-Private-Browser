import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/state/private_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('org.oxide.browser/platform');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'tab lock availability uses tabLockAvailable, not the vault check',
    () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return {'ok': true, 'available': true};
      });
      expect(await biometricTabLockAvailable(), isTrue);
      expect(calls, ['tabLockAvailable']);
    },
  );

  test('unavailable / failed check counts as unavailable', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {'ok': true, 'available': false},
    );
    expect(await biometricTabLockAvailable(), isFalse);
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'x'),
    );
    expect(await biometricTabLockAvailable(), isFalse);
  });

  test('native: tab lock accepts weak biometric + device credential, '
      'vault stays strong', () {
    final kt = File(
      'android/app/src/main/kotlin/org/oxide/browser/VaultBridge.kt',
    ).readAsStringSync();
    expect(kt, contains('BIOMETRIC_WEAK'));
    expect(kt, contains('DEVICE_CREDENTIAL'));
    expect(kt, contains('fun tabLockAvailable'));
    // Combined-mask check alone is refused by some OEM builds even with
    // a PIN/face lock set: probe separately + device-secure fallback,
    // exception-guarded, and prompt with the resolved mask.
    expect(kt, contains('fun tabLockAuthenticators'));
    expect(kt, contains('isDeviceSecure'));
    expect(kt, contains('KeyguardManager'));
    expect(kt, contains('val mask = tabLockAuthenticators(activity)'));
    // Vault key remains strong-only.
    expect(kt, contains('AUTH_BIOMETRIC_STRONG'));
    expect(
      kt,
      contains(
        'private const val AUTH = BiometricManager.Authenticators.BIOMETRIC_STRONG',
      ),
    );
  });

  test('manifest declares biometric + legacy fingerprint permissions', () {
    final xml = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(xml, contains('android.permission.USE_BIOMETRIC'));
    expect(xml, contains('android.permission.USE_FINGERPRINT'));
  });

  test('lock engages on hidden as well as paused', () {
    final dart = File('lib/screens/browser_shell.dart').readAsStringSync();
    expect(
      dart,
      contains(
        'appState == AppLifecycleState.paused ||\n'
        '        appState == AppLifecycleState.hidden) {\n'
        '      if (ref.read(settingsProvider).lockPrivateTabs',
      ),
    );
  });

  group('in-app entry lock (standard -> private switch)', () {
    final now = DateTime(2026, 12, 20, 9);
    bool decide({
      bool enabled = true,
      bool hadPrivate = true,
      PrivateUnlockSession session = const PrivateUnlockSession(),
      DateTime? at,
    }) => shouldLockOnPrivateEntry(
      lockEnabled: enabled,
      hadPrivateTabs: hadPrivate,
      session: session,
      now: at ?? now,
    );

    test('locks when entering existing private tabs with no session', () {
      expect(decide(), isTrue);
    });

    test('never locks when the setting is off', () {
      expect(decide(enabled: false), isFalse);
    });

    test('creating the first private tab does not lock', () {
      expect(decide(hadPrivate: false), isFalse);
    });

    test('grace window after unlock / leaving private: no re-prompt', () {
      final unlocked = PrivateUnlockSession(
        unlockedAt: now.subtract(const Duration(seconds: 30)),
      );
      expect(decide(session: unlocked), isFalse);
      final justLeft = PrivateUnlockSession(
        unlockedAt: now.subtract(const Duration(hours: 1)),
        leftPrivateAt: now.subtract(const Duration(minutes: 1)),
      );
      expect(decide(session: justLeft), isFalse);
    });

    test('locks again once the grace window expires', () {
      final stale = PrivateUnlockSession(
        unlockedAt: now.subtract(kPrivateUnlockGrace),
        leftPrivateAt: now.subtract(
          kPrivateUnlockGrace + const Duration(seconds: 1),
        ),
      );
      expect(decide(session: stale), isTrue);
    });

    test('shell wires mode changes into the entry lock', () {
      final dart = File('lib/screens/browser_shell.dart').readAsStringSync();
      expect(dart, contains('_onTabModeChangedForLock(prev, next)'));
      expect(dart, contains('shouldLockOnPrivateEntry('));
      expect(dart, contains('_lastPrivateCount = next'));
      // Leaving private starts the grace clock.
      expect(dart, contains('leftPrivateAt: DateTime.now()'));
    });
  });

  test('overlay auto-prompts once', () {
    final dart = File('lib/widgets/private_lock_overlay.dart')
        .readAsStringSync();
    expect(dart, contains('_autoPrompted'));
    expect(dart, contains('addPostFrameCallback'));
  });
}
