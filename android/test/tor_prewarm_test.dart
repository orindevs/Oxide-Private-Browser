// Tor prewarm (20 Dec 2026): opt-in background daemon start on launch.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/backup_service.dart';
import 'package:oxide_browser/services/sync_engine.dart';

void main() {
  group('torWantedFor', () {
    test('default off: only an onion tab wants Tor', () {
      for (final kinds in [
        const <TabKind>[],
        const [TabKind.standard],
        const [TabKind.privateTab],
        const [TabKind.standard, TabKind.privateTab],
      ]) {
        expect(
          torWantedFor(kinds, prewarmOnLaunch: false, onboardingComplete: true),
          isFalse,
        );
      }
      expect(
        torWantedFor(
          const [TabKind.onion],
          prewarmOnLaunch: false,
          onboardingComplete: true,
        ),
        isTrue,
      );
    });

    test('prewarm on + onboarding done: Tor wanted with no onion tab', () {
      expect(
        torWantedFor(
          const [TabKind.standard],
          prewarmOnLaunch: true,
          onboardingComplete: true,
        ),
        isTrue,
      );
      expect(
        torWantedFor(
          const <TabKind>[],
          prewarmOnLaunch: true,
          onboardingComplete: true,
        ),
        isTrue,
      );
    });

    test('prewarm never connects before onboarding is complete', () {
      expect(
        torWantedFor(
          const [TabKind.standard],
          prewarmOnLaunch: true,
          onboardingComplete: false,
        ),
        isFalse,
      );
      // An actual onion tab still works during/after onboarding.
      expect(
        torWantedFor(
          const [TabKind.onion],
          prewarmOnLaunch: true,
          onboardingComplete: false,
        ),
        isTrue,
      );
    });
  });

  group('setting', () {
    test('defaults off and round-trips through settings JSON', () {
      const s = SettingsState();
      expect(s.torPrewarmOnLaunch, isFalse);
      final on = s.copyWith(torPrewarmOnLaunch: true);
      expect(on.toJson()['torPrewarmOnLaunch'], isTrue);
      final back = settingsStateFromJson(on.toJson(), const SettingsState());
      expect(back.torPrewarmOnLaunch, isTrue);
      // Older stored settings without the key keep the default.
      final legacy = Map<String, dynamic>.from(on.toJson())
        ..remove('torPrewarmOnLaunch');
      expect(
        settingsStateFromJson(legacy, const SettingsState()).torPrewarmOnLaunch,
        isFalse,
      );
    });

    test('stays on this device: denied in sync and backup', () {
      expect(SyncTypes.settingsDenied, contains('torPrewarmOnLaunch'));
      expect(BackupService.settingsExcluded, contains('torPrewarmOnLaunch'));
      expect(
        BackupService.settingsAllowed,
        isNot(contains('torPrewarmOnLaunch')),
      );
    });
  });

  group('wiring pins', () {
    test('shell gates on torWantedFor and reacts to the toggle', () {
      final shell = File('lib/screens/browser_shell.dart').readAsStringSync();
      expect(shell, contains('torWantedFor('));
      expect(shell, contains('prewarmOnLaunch: settings.torPrewarmOnLaunch'));
      expect(
        shell,
        contains('onboardingComplete: settings.hasCompletedOnboarding'),
      );
      expect(shell, contains('prev?.torPrewarmOnLaunch'));
    });

    test('settings toggle states the privacy/battery trade-off', () {
      final settings = File('lib/screens/settings_screen.dart')
          .readAsStringSync();
      expect(settings, contains('Start Tor in Background on Launch'));
      expect(settings, contains('your network can see Tor is being'));
      expect(settings, contains('battery and data'));
      expect(settings, contains('n.setTorPrewarmOnLaunch'));
    });
  });
}
