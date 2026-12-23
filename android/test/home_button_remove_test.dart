import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/backup_service.dart';
import 'package:oxide_browser/services/sync_engine.dart';

void main() {
  test('home button shown by default and persists', () {
    const s = SettingsState();
    expect(s.showHomeButton, isTrue);
    final off = s.copyWith(showHomeButton: false);
    final restored = settingsStateFromJson(off.toJson(), const SettingsState());
    expect(restored.showHomeButton, isFalse);
    // Legacy settings without the field default to shown.
    final legacy = Map<String, dynamic>.from(off.toJson())
      ..remove('showHomeButton');
    expect(
      settingsStateFromJson(legacy, const SettingsState()).showHomeButton,
      isTrue,
    );
  });

  test('long-press remove wiring and Settings re-enable', () {
    final browser = File('lib/screens/browser_screen.dart').readAsStringSync();
    expect(browser, contains('showHomeButton'));
    expect(browser, contains('onLongPress: _confirmRemoveHomeButton'));
    expect(browser, contains('Remove Home button?'));
    expect(browser, contains('Settings > Appearance & Themes'));
    expect(browser, contains("actionLabel: 'Undo'"));

    final settings = File('lib/screens/settings_screen.dart')
        .readAsStringSync();
    expect(settings, contains("title: 'Show Home Button'"));
    expect(settings, contains('onChanged: n.setShowHomeButton'));
    // Search index entry regenerated.
    expect(
      settings,
      contains("'Show Home Button',\n    () => const _AppearanceSettings()"),
    );
  });

  test('preference travels in backup and sync allowlists', () {
    expect(BackupService.settingsAllowed, contains('showHomeButton'));
    expect(SyncTypes.settingsAllowed, contains('showHomeButton'));
  });
}
