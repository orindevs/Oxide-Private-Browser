// uBlock Origin DEFAULT ON (owner choice, superseding suggestion-only):
// fresh installs and existing users who never chose get uBlock
// installed+enabled in the background; an explicit OFF always wins;
// offline/Tor defers with Shield blocking and a later retry; Shield stands
// down before uBlock compiles its lists.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/services/ublock_state.dart';

void main() {
  group('default-on decision table (mirrors native reconcileDefault)', () {
    UblockDefaultAction act({
      bool present = false,
      bool enabled = false,
      UblockChoice choice = UblockChoice.neverChosen,
      bool seen = false,
    }) => ublockDefaultAction(
      present: present,
      enabled: enabled,
      choice: choice,
      seenInstalled: seen,
    );

    test('fresh install / existing never-chosen, missing: install', () {
      expect(act(), UblockDefaultAction.install);
      expect(act(choice: UblockChoice.on), UblockDefaultAction.install);
    });

    test('missing but explicitly opted out: never install', () {
      expect(act(choice: UblockChoice.off), UblockDefaultAction.leaveOff);
      expect(
        act(choice: UblockChoice.off, seen: true),
        UblockDefaultAction.leaveOff,
      );
    });

    test('present and enabled: leave on, unless opted out', () {
      expect(act(present: true, enabled: true), UblockDefaultAction.leaveOn);
      expect(
        act(present: true, enabled: true, choice: UblockChoice.on),
        UblockDefaultAction.leaveOn,
      );
      expect(
        act(present: true, enabled: true, choice: UblockChoice.off),
        UblockDefaultAction.disable,
      );
    });

    test(
      'pre-default installed-but-disabled is the old opt-out: leave off',
      () {
        expect(act(present: true), UblockDefaultAction.leaveOff);
        expect(
          act(present: true, choice: UblockChoice.off, seen: true),
          UblockDefaultAction.leaveOff,
        );
      },
    );

    test('default install that landed disabled, or explicit ON: enable', () {
      expect(act(present: true, seen: true), UblockDefaultAction.enable);
      expect(
        act(present: true, choice: UblockChoice.on),
        UblockDefaultAction.enable,
      );
    });
  });

  group('opt-out mirror (Extensions missing-card switch only)', () {
    test('defaults to not opted out, round-trips', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await ublockOptedOutMirror(), isFalse);
      await setUblockOptedOutMirror(true);
      expect(await ublockOptedOutMirror(), isTrue);
      await setUblockOptedOutMirror(false);
      expect(await ublockOptedOutMirror(), isFalse);
    });
  });

  test('state lines say default-on, Shield meanwhile, retry later', () {
    expect(ublockStateLine(UblockState.missing), contains('On by default'));
    expect(
      ublockStateLine(UblockState.missing),
      contains('Oxide Shield blocks ads until it is ready'),
    );
    expect(ublockStateLine(UblockState.offline), contains('offline'));
    expect(
      ublockStateLine(UblockState.offline),
      contains('install it when you are back online'),
    );
    expect(ublockStateLine(UblockState.failed), contains('try again'));
    expect(ublockStateLine(UblockState.disabled), contains('turned off'));
    for (final s in UblockState.values) {
      expect(ublockStateLine(s), isNot(contains('optional')), reason: s.name);
      expect(ublockStateLine(s), isNot(contains('Suggested')), reason: s.name);
    }
  });

  group('source pins (native default-on)', () {
    const dir = 'android/app/src/main/kotlin/org/oxide/browser';
    final ublock = File('$dir/UBlockExtension.kt').readAsStringSync();
    final manager = File('$dir/AddonManager.kt').readAsStringSync();
    final onboarding = File('lib/screens/onboarding_screen.dart')
        .readAsStringSync();
    final extensions = File('lib/screens/extensions_screen.dart')
        .readAsStringSync();

    test('choice persistence distinguishes never-chosen from opted out', () {
      expect(manager, contains('KEY_UBLOCK_CHOICE = "ublock_user_choice"'));
      expect(manager, contains('KEY_UBLOCK_SEEN = "ublock_seen_installed"'));
      expect(
        manager,
        contains('enum class UBlockChoice { NEVER_CHOSEN, ON, OFF }'),
      );
      expect(manager, contains('fun recordUblockChoice(on: Boolean)'));
      // A toggle records the choice before Gecko acts, and OFF cancels the
      // pending background install/retry.
      final setEnabled = manager.substring(manager.indexOf('fun setEnabled('));
      expect(
        setEnabled.indexOf('recordUblockChoice(on)'),
        lessThan(setEnabled.indexOf('webExtensionController.list()')),
      );
      expect(setEnabled, contains('UBlockExtension.cancelDefaultInstall()'));
      // Missing + off is a successful opt-out, not a failure.
      expect(setEnabled, contains('else if (!on && id == UBlockExtension.ID)'));
    });

    test(
      'startup ensure installs when missing, respects OFF, defers on Tor',
      () {
        expect(ublock, contains('private fun reconcileDefault('));
        expect(ublock, contains('AddonManager.UBlockChoice.OFF'));
        expect(ublock, contains('installing by default in the background'));
        expect(ublock, contains('settle("not installed")'));
        expect(ublock, contains('default install deferred: Tor is on'));
        // Pre-default disabled copy is recorded as the opt-out it was.
        expect(ublock, contains('AddonManager.recordUblockChoice(false)'));
        expect(ublock, contains('respecting that choice'));
        // Explicit ask records ON.
        final explicit = ublock.substring(
          ublock.indexOf('fun installIfMissing('),
          ublock.indexOf('fun installFromToggle('),
        );
        expect(explicit, contains('AddonManager.recordUblockChoice(true)'));
      },
    );

    test('Shield stands down before install/enable, restored on failure', () {
      final install = ublock.substring(
        ublock.indexOf('private fun installFromStore('),
        ublock.indexOf('private var waitingRuntime'),
      );
      expect(
        install.indexOf('noteEnabledState(true)'),
        lessThan(
          install.indexOf('webExtensionController.install(STORE_URL, method)'),
        ),
      );
      expect(install, contains('noteEnabledState(wasEnabled)'));
      // Opting out mid-install disables the copy that just landed.
      expect(install, contains('"opted_out"'));
      final apply = ublock.substring(ublock.indexOf('private fun apply('));
      expect(
        apply.indexOf('noteEnabledState(true)'),
        lessThan(apply.indexOf('controller.enable(ext, SOURCE_APP)')),
      );
      // Generic store/local uBlock installs stand Shield down first too.
      expect(manager, contains('url.contains("/ublock-origin/")'));
      expect(manager, contains('xpiDeclaresId(dest, UBlockExtension.ID)'));
    });

    test('offline/failure retries later; Tor-off retries at once', () {
      expect(ublock, contains('RETRY_DELAYS_MS'));
      expect(ublock, contains('fun cancelDefaultInstall()'));
      expect(ublock, contains('scheduleDefaultRetry(runtime)'));
      final tor = ublock.substring(ublock.indexOf('fun setTorActive('));
      expect(tor, contains('if (!on && retryRunnable != null)'));
      // Home-idle fallback: no page opened still ensures, never blocks.
      expect(ublock, contains('IDLE_ENSURE_DELAY_MS = 30_000L'));
      expect(ublock, contains('Home idle fallback'));
    });

    test('onboarding and Extensions say default-on, not optional', () {
      expect(onboarding, contains('uBlock Origin is on by default'));
      expect(onboarding, isNot(contains('optional suggestion')));
      expect(onboarding, isNot(contains('installUblockFromStore')));
      expect(extensions, contains("'uBlock Origin',"));
      expect(extensions, isNot(contains('uBlock Origin (optional)')));
      expect(extensions, isNot(contains('Suggestion only')));
      expect(extensions, contains('value: !_ublockOptedOut'));
      expect(extensions, contains('AddonService.setEnabled(_ublockId, false)'));
    });
  });
}
