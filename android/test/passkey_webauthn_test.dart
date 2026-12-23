// Issue 4: Google passkey login showed no prompt. GeckoView 162 runs the
// WebAuthn ceremony itself, but a Play-services-held passkey needs the
// embedder to launch the FIDO PendingIntent via
// GeckoRuntime.ActivityDelegate. Oxide never set one, so the ceremony died
// before any UI. These checks pin the wiring so it cannot silently regress.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String read(String path) => File(path).readAsStringSync();

void main() {
  const kotlin = 'android/app/src/main/kotlin/org/oxide/browser';
  final delegate = read('$kotlin/PasskeyActivityDelegate.kt');
  final engine = read('$kotlin/GeckoEngine.kt');
  final main = read('$kotlin/MainActivity.kt');

  test('runtime has an activity delegate for the FIDO PendingIntent', () {
    expect(engine, contains('it.activityDelegate = PasskeyActivityDelegate'));
    // Set before warmUp so no early ceremony can race a missing delegate.
    expect(
      engine.indexOf('it.activityDelegate'),
      lessThan(engine.indexOf('it.warmUp()')),
    );
    expect(delegate, contains('GeckoRuntime.ActivityDelegate'));
    expect(delegate, contains('onStartActivityForResult'));
    expect(delegate, contains('startIntentSenderForResult'));
    expect(delegate, contains('intent.intentSender'));
  });

  test('activity result is routed back and completes exactly once', () {
    expect(main, contains('PasskeyActivityDelegate.REQUEST_PASSKEY'));
    expect(main, contains('PasskeyActivityDelegate.onActivityResult'));
    expect(main, contains('PasskeyActivityDelegate.cancelPending()'));
    // Success returns the credential Intent; cancel/failure is exceptional,
    // which GeckoView surfaces to the page as a cancelled request.
    expect(delegate, contains('result.complete(data)'));
    expect(delegate, contains('completeExceptionally'));
    // Single-flight: a second prompt cannot steal the first one's result.
    expect(delegate, contains('A passkey prompt is already open'));
    // The credential screen is external: burn-on-exit must not wipe under it.
    expect(delegate, contains('ExternalLaunch.begin()'));
    expect(delegate, contains('ExternalLaunch.cancelOne()'));
  });

  test('request code does not collide with existing activity results', () {
    final code = RegExp(r'REQUEST_PASSKEY = (\d+)').firstMatch(delegate)!;
    for (final other in ['REQ_DEFAULT_BROWSER', 'REQ_PICK_DESTINATION']) {
      final m = RegExp('$other = (\\d+)').firstMatch(main)!;
      expect(code.group(1), isNot(m.group(1)), reason: 'collides with $other');
    }
    final file = read('$kotlin/PagePrompts.kt');
    final fileCode = RegExp(r'REQUEST_FILE = (\d+)').firstMatch(file)!;
    expect(code.group(1), isNot(fileCode.group(1)));
  });

  test('related-origin passkeys ask for consent instead of dismissing', () {
    expect(engine, contains('onWebAuthnRelatedOriginPrompt'));
    expect(delegate, contains('WebAuthnRelatedOriginPrompt'));
    expect(delegate, contains('AllowOrDeny.ALLOW'));
    expect(delegate, contains('AllowOrDeny.DENY'));
  });

  test('no credential material or origin is logged', () {
    for (final line in delegate.split('\n')) {
      if (line.contains('DebugLog.add')) {
        expect(line, isNot(contains('origin')));
        expect(line, isNot(contains('rpId')));
        expect(line, isNot(contains('data')));
      }
    }
  });
}
