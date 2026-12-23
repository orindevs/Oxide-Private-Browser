import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/filter_lists.dart';
import 'package:oxide_browser/services/ublock_state.dart';

String read(String p) => File(p).readAsStringSync();

void main() {
  test('notification permission asked once: onboarding + first start', () {
    const s = SettingsState();
    expect(s.notificationPermissionAsked, isFalse);
    final asked = settingsStateFromJson(const {
      'notificationPermissionAsked': true,
    }, const SettingsState());
    expect(asked.notificationPermissionAsked, isTrue);
    expect(asked.toJson()['notificationPermissionAsked'], isTrue);

    final onboarding = read('lib/screens/onboarding_screen.dart');
    expect(onboarding, contains('requestNotificationPermission()'));
    expect(onboarding, contains('markNotificationPermissionAsked()'));
    expect(onboarding, contains('Background audio controls'));

    final shell = read('lib/screens/browser_shell.dart');
    expect(shell, contains('_requestNotificationsOnceAtStart()'));
    expect(shell, contains('settings.notificationPermissionAsked'));

    // Native resolves only after the user answers the system dialog.
    final main = read(
      'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
    );
    final handler = main.split('"requestNotificationPermission"')[1];
    expect(handler, contains('RuntimePermissions.ensure('));
    expect(handler, contains('Manifest.permission.POST_NOTIFICATIONS'));
  });

  test('media panel always offers next and previous video', () {
    final svc = read(
      'android/app/src/main/kotlin/org/oxide/browser/PlaybackService.kt',
    );
    expect(svc, contains('PlaybackState.ACTION_SKIP_TO_NEXT'));
    expect(svc, contains('PlaybackState.ACTION_SKIP_TO_PREVIOUS'));
    expect(svc, contains('override fun onSkipToNext()'));
    expect(svc, contains('override fun onSkipToPrevious()'));
    expect(svc, contains('"Next"'));
    expect(svc, contains('"Previous"'));
    // Buttons are no longer feature-gated (YouTube often reports none).
    expect(svc, isNot(contains('Feature.NEXT_TRACK != 0L')));
    expect(svc, isNot(contains('Feature.PREVIOUS_TRACK != 0L')));

    final engine = read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    );
    expect(engine, contains('private fun mediaTrack(next: Boolean)'));
    expect(engine, contains('.put("cmd", if (next) "next" else "previous")'));
    expect(engine, contains('backgroundAudioEligible()'));

    final js = read('android/app/src/main/assets/oxide_logins/logins.js');
    expect(js, contains('function nextVideo()'));
    expect(js, contains('function previousVideo()'));
    expect(js, contains('.ytp-next-button'));
    expect(js, contains('.ytp-prev-button'));
    expect(js, contains('msg.cmd === "next"'));
    expect(js, contains('msg.cmd === "previous"'));
    expect(js, contains('msg.origin !== window.location.origin'));
  });

  test('filter lists show Oxide branding, not Brave', () {
    final names = kCoreFilterListIds
        .map((id) => coreFilterListById(id).name)
        .toList();
    expect(names.where((n) => n.contains('Brave')), isEmpty);
    expect(names.where((n) => n.startsWith('Oxide –')), hasLength(5));
    final subtitles = kCoreFilterListIds
        .map((id) => coreFilterListById(id).subtitle)
        .join(' ');
    expect(subtitles, isNot(contains('Brave')));
  });

  test('uBlock is default-on, installed in the background', () {
    final onboarding = read('lib/screens/onboarding_screen.dart');
    expect(onboarding, isNot(contains('installUblockFromStore')));
    expect(onboarding, contains('Oxide Shield built in'));
    expect(onboarding, contains('uBlock Origin is on by default'));

    final extensions = read('lib/screens/extensions_screen.dart');
    expect(extensions, contains("'uBlock Origin',"));
    expect(extensions, isNot(contains('Suggestion only')));
    expect(
      ublockStateLine(UblockState.missing),
      contains('On by default'),
    );
    expect(
      ublockStateLine(UblockState.missing),
      contains('Oxide Shield blocks ads until it is ready'),
    );
  });
}
