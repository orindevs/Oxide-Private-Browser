import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String read(String p) => File(p).readAsStringSync();

void main() {
  test('media session is island-ready: flags, activity, metadata, artwork', () {
    final svc = read(
      'android/app/src/main/kotlin/org/oxide/browser/PlaybackService.kt',
    );
    expect(svc, contains('FLAG_HANDLES_MEDIA_BUTTONS'));
    expect(svc, contains('FLAG_HANDLES_TRANSPORT_CONTROLS'));
    expect(svc, contains('setSessionActivity(openAppPendingIntent())'));
    for (final key in [
      'METADATA_KEY_DISPLAY_TITLE',
      'METADATA_KEY_DISPLAY_SUBTITLE',
      'METADATA_KEY_DISPLAY_DESCRIPTION',
      'METADATA_KEY_ALBUM_ARTIST',
      'METADATA_KEY_ALBUM_ART',
      'METADATA_KEY_ART',
      'METADATA_KEY_DISPLAY_ICON',
      'METADATA_KEY_DURATION',
    ]) {
      expect(svc, contains(key), reason: key);
    }
    // Fallback artwork so capsules never show a blank tile.
    expect(svc, contains('fallbackArtwork()'));
    expect(svc, contains('getApplicationIcon(packageName)'));
    // Seek + scrub actions islands/SystemUI derive controls from.
    expect(svc, contains('ACTION_SEEK_TO'));
    expect(svc, contains('ACTION_REWIND'));
    expect(svc, contains('ACTION_FAST_FORWARD'));
    expect(svc, contains('setBufferedPosition'));
    expect(svc, contains('FOREGROUND_SERVICE_IMMEDIATE'));
    expect(svc, contains('Notification.DecoratedMediaCustomViewStyle()'));
    expect(svc, contains('setShowActionsInCompactView'));
  });

  test('no package impersonation for vivo island; research documented', () {
    final gradle = read('android/app/build.gradle');
    expect(gradle, isNot(contains('com.spotify.music')));
    final doc = read('docs/DYNAMIC_ISLAND.md');
    expect(doc, contains('Origin Island'));
    expect(doc, contains('does not copy'));
    expect(doc, contains('Private and Tor'));
  });

  test('vivo SuperX island extras on the media notification, brand-gated', () {
    final svc = read(
      'android/app/src/main/kotlin/org/oxide/browser/PlaybackService.kt',
    );
    // Origin Player allowlists packages; SuperX extras are the own-package
    // island route. Wire format keys must not drift.
    for (final key in [
      'notification.superx.operation',
      'notification.superx.showNotify',
      'notification.superx.template',
      'notification.superx.scene',
      'notification.superx.baseInfos.title',
      'notification.superx.baseInfos.content',
      'notification.superx.capsule.state',
      'notification.superx.capsule.content',
      'notification.superx.infos.progress',
      'notification.superx.shortInfos.coreInfoShort',
      'notification.superx.island',
      'island.superx.leftTemplate',
      'island.superx.rightTemplate',
      'island.superx.rightInfo.progressValue',
      'island.superx.rightInfo.waveState',
      'setSuperXInfosSceneList',
    ]) {
      expect(svc, contains(key), reason: key);
    }
    // Brand gate + graceful unmount + progress re-posts.
    expect(svc, contains('fun isVivoIslandDevice()'));
    expect(svc, contains('if (isVivoIslandDevice()) addVivoIslandExtras'));
    expect(svc, contains('fun unmountIsland()'));
    expect(svc, contains('islandProgressPercent()'));
    // Undocumented extras can never break the standard notification.
    expect(svc, contains('Undocumented OEM extras must never break'));
    // No impersonation anywhere in the service.
    expect(svc, isNot(contains('com.spotify.music')));
    expect(svc, isNot(contains('com.apple.android.music')));
  });

  test('media button receiver declared and wired; artwork normalized', () {
    final svc = read(
      'android/app/src/main/kotlin/org/oxide/browser/PlaybackService.kt',
    );
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    expect(manifest, contains('android:name=".MediaButtonReceiver"'));
    expect(manifest, contains('android.intent.action.MEDIA_BUTTON'));
    expect(svc, contains('setMediaButtonReceiver('));
    expect(svc, contains('class MediaButtonReceiver : BroadcastReceiver()'));
    expect(svc, contains('KEYCODE_MEDIA_PLAY_PAUSE'));
    // Receiver never starts playback from nothing / private / Tor.
    expect(svc, contains('MediaPlayback.controlled == null'));
    // Software, size-capped artwork; blank album omitted; dismissed
    // notification detected and re-posted.
    expect(svc, contains('fun normalizedArtwork('));
    expect(svc, contains('Bitmap.Config.HARDWARE'));
    expect(svc, contains('if (album.isNotBlank())'));
    expect(svc, contains('activeNotifications'));
  });
}
