import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/media_foreground.dart';

String read(String p) => File(p).readAsStringSync();

void main() {
  test('Background Play setting: on by default, persists, reaches native', () {
    const s = SettingsState();
    expect(s.backgroundPlay, isTrue);
    final off = settingsStateFromJson(const {
      'backgroundPlay': false,
    }, const SettingsState());
    expect(off.backgroundPlay, isFalse);
    expect(off.toJson()['backgroundPlay'], isFalse);
    // Missing key (old saved settings) keeps the default.
    expect(
      settingsStateFromJson(const {}, const SettingsState()).backgroundPlay,
      isTrue,
    );
    final shell = read('lib/screens/browser_shell.dart');
    expect(shell, contains("'backgroundPlay': next.backgroundPlay"));
    final settings = read('lib/screens/settings_screen.dart');
    expect(settings, contains("title: 'Background Play'"));
    expect(settings, contains('Private and Tor tabs never play'));
  });

  test('standard tabs only: Gecko does not suspend, private/Tor always do', () {
    final engine = read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    );
    // Session creation + live setting application both opt standard tabs out
    // of Gecko's suspend-media-when-inactive; private/Tor keep suspending.
    expect(engine, contains('setSuspendMediaWhenInactive('));
    expect(
      engine,
      contains(
        'ownContextId == null && !isTor && OxideNativeFlags.backgroundPlay',
      ),
    );
    expect(engine, contains('fun applyBackgroundPlay(enabled: Boolean)'));
    expect(engine, contains('fun backgroundAudioEligible()'));
    // Eligibility is re-checked natively before tracking/controls.
    final pip = read(
      'android/app/src/main/kotlin/org/oxide/browser/MediaPlayback.kt',
    );
    expect(pip, contains('fun canBackgroundPlay()'));
    expect(pip, contains('source.backgroundAudioEligible()'));
    expect(pip, contains('page.backgroundAudioEligible()'));
    // Memory trim never releases the tab whose audio is playing.
    final tabs = read(
      'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
    );
    expect(tabs, contains('MediaPlayback.isBackgroundPlaying(p)'));
    expect(tabs, contains('fun applyBackgroundPlay(enabled: Boolean)'));
  });

  test('Home/lock/switch handover to the media service, no PiP', () {
    final main = read(
      'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
    );
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    // No picture-in-picture anywhere: manifest opts out, no entry points.
    expect(manifest, contains('android:supportsPictureInPicture="false"'));
    expect(main, isNot(contains('enterPictureInPictureMode')));
    expect(main, isNot(contains('setAutoEnterEnabled')));
    expect(main, isNot(contains('onPictureInPictureModeChanged')));
    // Home (onUserLeaveHint) goes straight to background audio.
    final leave = main
        .split('override fun onUserLeaveHint()')[1]
        .split('override fun onStop()')[0];
    expect(leave, contains('MediaPlayback.canBackgroundPlay()'));
    expect(leave, contains('PlaybackService.start(applicationContext)'));
    // Screen lock / app switch (onStop) starts the service too.
    expect(
      main,
      contains(
        '!isChangingConfigurations && MediaPlayback.canBackgroundPlay()',
      ),
    );
    // Returning to the app stops the service; turning the setting off too.
    expect(main, contains('PlaybackService.stop(applicationContext)'));
    expect(main, contains('TabManager.applyBackgroundPlay(on)'));
  });

  test('media service: notification, lock screen, focus, wake lock', () {
    final svc = read(
      'android/app/src/main/kotlin/org/oxide/browser/PlaybackService.kt',
    );
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    expect(manifest, contains('FOREGROUND_SERVICE_MEDIA_PLAYBACK'));
    expect(manifest, contains('android.permission.WAKE_LOCK'));
    expect(manifest, contains('android:foregroundServiceType="mediaPlayback"'));
    // Android MediaSession = lock-screen + headset/Bluetooth controls.
    expect(svc, contains('MediaSession(this, "OxidePlayback")'));
    expect(svc, contains('Notification.DecoratedMediaCustomViewStyle()'));
    expect(svc, contains('Notification.VISIBILITY_PUBLIC'));
    expect(svc, contains('override fun onPlay()'));
    expect(svc, contains('override fun onPause()'));
    expect(svc, contains('override fun onStop()'));
    expect(svc, contains('override fun onSeekTo(pos: Long)'));
    expect(svc, contains('override fun onSkipToNext()'));
    // Metadata/artwork/position from the page's Web Media Session.
    expect(svc, contains('METADATA_KEY_ALBUM_ART'));
    expect(svc, contains('METADATA_KEY_DURATION'));
    // Audio focus + becoming-noisy + screen-off wake lock.
    expect(
      svc,
      contains('AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)'),
    );
    expect(svc, contains('ACTION_AUDIO_BECOMING_NOISY'));
    expect(svc, contains('PARTIAL_WAKE_LOCK'));
    // Service refuses to start when not eligible (setting off/private/Tor).
    expect(svc, contains('if (!MediaPlayback.canBackgroundPlay()) return'));
  });

  test('page-visibility shim keeps YouTube playing, standard tabs only', () {
    final js = read('android/app/src/main/assets/oxide_logins/logins.js');
    final manifest = read(
      'android/app/src/main/assets/oxide_logins/manifest.json',
    );
    // The extension itself never runs in private browsing.
    expect(manifest, contains('"incognito": "not_allowed"'));
    expect(js, contains('armBgShim()'));
    expect(js, contains('wrappedJSObject'));
    expect(js, contains('define(doc, "hidden"'));
    expect(js, contains('define(doc, "visibilityState"'));
    expect(js, contains('visibilitychange'));
    // Disarmed when the setting turns off; after a video ends it stays
    // armed through the autoplay gap (see the transition test below).
    expect(js, contains('msg.type === "backgroundPlay"'));
    expect(js, contains('disarmBgShim()'));
  });

  test('switching to a private tab does not pause standard-tab audio', () {
    final engine = read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    );
    final playback = read(
      'android/app/src/main/kotlin/org/oxide/browser/MediaPlayback.kt',
    );
    // Leaving the playing tab for another tab/Home keeps its session
    // active and starts the media service, like leaving the app.
    expect(engine, contains('MediaPlayback.noteTabBackgrounded(old)'));
    expect(engine, contains('if (!keepPlaying)'));
    expect(engine, contains('PlaybackService.start(view.context)'));
    // Only a standard eligible page already tracked as playing qualifies;
    // private/Tor are never tracked, so they can never be kept/resumed.
    expect(playback, contains('fun noteTabBackgrounded(page: GeckoPageView)'));
    expect(playback, contains('page.backgroundAudioEligible()'));
    expect(playback, contains('playing.any { it.get() === page }'));
    // A pause report caused by the switch itself is resumed (bounded),
    // but a deliberate pause clears the guard first and always wins.
    expect(playback, contains('guardResumes < 3'));
    expect(playback, contains('source.mediaPlayback(true)'));
    expect(playback, contains('if (!play) guardRef = null'));
    // Returning to the playing tab stops the background service;
    // notification pause/resume releases/re-takes the keep-active hold.
    expect(engine, contains('MediaPlayback.noteTabForegrounded(page)'));
    expect(engine, contains('PlaybackService.stop(view.context)'));
    expect(playback, contains('page.activateForBackground()'));
    expect(playback, contains('page.deactivateIfBackground()'));
  });

  test('leaving the page in-app shows controls at once: Home/grid/route', () {
    // Home (new-tab tab), the tab grid, a full-screen route (Settings, …)
    // and the private lock cover the page without swapping its Gecko
    // surface, so Dart reports the cover and native starts the service
    // immediately instead of waiting for the app to be left.
    final shell = read('lib/screens/browser_shell.dart');
    expect(shell, contains('_mediaShellCovered ='));
    expect(shell, contains('showHome ||'));
    expect(shell, contains('_showTabGrid ||'));
    expect(shell, contains('ref.watch(privateLockedProvider)'));
    expect(shell, contains('mediaPageRouteCovered.addListener'));
    expect(shell, contains('setMediaPageCovered(covered)'));
    // Only full-screen page routes cover; menu/sheets/dialogs do not, so
    // the notification never flickers for a transient partial layer.
    final foreground = read('lib/services/media_foreground.dart');
    expect(foreground, contains('route is PageRoute<dynamic>'));
    expect(foreground, contains('_pageRoutes.length > 1'));
    final mainDart = read('lib/main.dart');
    expect(mainDart, contains('navigatorObservers: [mediaForegroundObserver]'));
    final platform = read('lib/services/platform_service.dart');
    expect(platform, contains("_invoke('setMediaPageCovered'"));

    final main = read(
      'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
    );
    expect(main, contains('"setMediaPageCovered" ->'));
    expect(main, contains('MediaPlayback.notePageCovered(covered)'));
    // Uncovering stops the service only back onto the playing page;
    // uncovering onto another tab keeps the background controls.
    expect(
      main,
      contains('!covered && MediaPlayback.controlledForegroundVisible()'),
    );
    // Returning to the app likewise stops it only when the playing page
    // is foreground visible again, not merely because the app resumed.
    expect(main, contains('if (MediaPlayback.controlledForegroundVisible())'));
    // A play report landing after the cover/tab switch still starts it.
    expect(main, contains('MediaPlayback.onServiceStartNeeded ='));

    final playback = read(
      'android/app/src/main/kotlin/org/oxide/browser/MediaPlayback.kt',
    );
    expect(
      playback,
      contains('fun notePageCovered(covered: Boolean): Boolean'),
    );
    expect(playback, contains('fun isForegroundVisible(page: GeckoPageView)'));
    expect(playback, contains('page.isShownTab() && !pageCovered'));
    expect(playback, contains('onServiceStartNeeded?.invoke()'));
    // Setting off: covering the page pauses it, no notification.
    final covered = playback
        .split('fun notePageCovered')[1]
        .split('fun noteHome')[0];
    expect(covered, contains('if (!OxideNativeFlags.backgroundPlay)'));
    expect(covered, contains('setPlayback(false)'));
    expect(covered, contains('page.backgroundAudioEligible()'));
    // Returning to the tab while still covered (Home tab) keeps controls.
    final engine = read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    );
    expect(
      engine,
      contains(
        'MediaPlayback.controlled === page && '
        'MediaPlayback.isForegroundVisible(page)',
      ),
    );
  });

  test('in-app Home keeps playing with controls; navigate-away ends it', () {
    final engine = read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    );
    final home = engine.split('fun resetForHome()')[1].split('fun stop()')[0];
    // Eligible playing standard tab: tracking kept, service starts now.
    expect(home, contains('MediaPlayback.noteHome(this)'));
    expect(home, contains('PlaybackService.start(hostContext)'));
    // Otherwise tracking drops and playback pauses: no audio leaking on
    // under Home with no controls (setting off / private / Tor).
    expect(home, contains('MediaPlayback.pageStarted(this)'));
    expect(home, contains('mediaPlayback(false)'));
    // History reset semantics are unchanged.
    expect(home, contains('session.purgeHistory()'));

    final playback = read(
      'android/app/src/main/kotlin/org/oxide/browser/MediaPlayback.kt',
    );
    expect(playback, contains('fun noteHome(page: GeckoPageView): Boolean'));
    // Navigating away while foreground visible is the user leaving the
    // video: never retained as a transition, never a notification.
    // Autoplay-next navigates covered/backgrounded and still retains.
    final started = playback
        .split('fun pageStarted(source: GeckoPageView)')[1]
        .split('fun pageClosed')[0];
    expect(started, contains('if (isForegroundVisible(source))'));
    expect(started, contains('backgroundWanted = false'));
    expect(started, contains('beginTransition(source)'));
    // Turning the setting off pauses covered/background playback too,
    // not just the service: no audio with no controls.
    expect(playback, contains('fun noteBackgroundPlayTurnedOff()'));
    final main = read(
      'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
    );
    expect(main, contains('MediaPlayback.noteBackgroundPlayTurnedOff()'));
    // Deliberate Stop wins over a trailing background play report.
    expect(playback, contains('stoppedUntilMs'));
    final stop = playback.split('fun stopPlayback()')[1];
    expect(stop, contains('stoppedRef = WeakReference(page)'));
  });

  test('route cover: full-screen page above shell only, not sheets', () {
    final observer = mediaForegroundObserver;
    MaterialPageRoute<void> page() =>
        MaterialPageRoute<void>(builder: (_) => const SizedBox());
    final shell = page();
    final settings = page();
    final sheet = ModalBottomSheetRoute<void>(
      builder: (_) => const SizedBox(),
      isScrollControlled: false,
    );
    observer.didPush(shell, null);
    expect(mediaPageRouteCovered.value, isFalse);
    // Overflow menu / sheet over the video page: still foreground page.
    observer.didPush(sheet, shell);
    expect(mediaPageRouteCovered.value, isFalse);
    observer.didPop(sheet, shell);
    // Settings over the video page: covered, controls belong on screen.
    observer.didPush(settings, shell);
    expect(mediaPageRouteCovered.value, isTrue);
    observer.didPop(settings, shell);
    expect(mediaPageRouteCovered.value, isFalse);
    observer.didPop(shell, null);
    expect(mediaPageRouteCovered.value, isFalse);
  });

  test('PiP removed from menu, customise, platform bridge and page script', () {
    final menu = read('lib/widgets/overflow_menu_sheet.dart');
    expect(menu, isNot(contains('Picture-in-Picture')));
    expect(menu, isNot(contains('onEnterPip')));
    final layout = read('lib/services/customise_layout.dart');
    expect(layout, isNot(contains("'pip'")));
    final platform = read('lib/services/platform_service.dart');
    expect(platform, isNot(contains('enterPip')));
    expect(platform, isNot(contains('pipActive')));
    final js = read('android/app/src/main/assets/oxide_logins/logins.js');
    expect(js, isNot(contains('data-oxide-pip')));
    expect(js, isNot(contains('msg.type === "pip"')));
    // Background-audio reporting/shim survive the PiP removal.
    expect(js, contains('reportVideo(true)'));
    expect(js, contains('armBgShim()'));
    expect(
      File('android/app/src/main/kotlin/org/oxide/browser/VideoPip.kt')
          .existsSync(),
      isFalse,
    );
  });

  test('media notification survives autoplay-next track transition', () {
    final playback = read(
      'android/app/src/main/kotlin/org/oxide/browser/MediaPlayback.kt',
    );
    final svc = read(
      'android/app/src/main/kotlin/org/oxide/browser/PlaybackService.kt',
    );
    final js = read('android/app/src/main/assets/oxide_logins/logins.js');

    // Root cause: ended/pause/deactivated + the same-tab navigation to the
    // next video used to drop the controlled tab, so the service stopped
    // itself; the next play report then had no service to refresh.
    // Now a wanted background session retains the tab through a bounded
    // transition instead of treating those signals as "playback over".
    expect(playback, contains('var backgroundWanted: Boolean = false'));
    expect(playback, contains('fun isTransitioning()'));
    expect(playback, contains('canRetainThroughTransition(source)'));
    expect(playback, contains('beginTransition(source)'));
    expect(playback, contains('TRANSITION_TIMEOUT_MS = 90_000L'));
    expect(playback, contains('TRANSITION_MAX_MS = 300_000L'));
    // pageStarted (autoplay navigation) retains; pageClosed is a hard end.
    final pageStarted = playback
        .split('fun pageStarted(source: GeckoPageView)')[1]
        .split('fun pageClosed')[0];
    expect(pageStarted, contains('beginTransition(source)'));
    final pageClosed = playback
        .split('fun pageClosed(source: GeckoPageView)')[1]
        .split('fun setPlayback')[0];
    expect(pageClosed, isNot(contains('beginTransition')));
    expect(pageClosed, contains('backgroundWanted = false'));
    // Next-track metadata updates/extends the retained notification, and a
    // play report after the service died mid-transition restarts it.
    expect(playback, contains('extendTransition(source)'));
    expect(playback, contains('fun shouldRestartService()'));
    expect(playback, contains('maybeRestartService()'));
    expect(playback, contains('onServiceRestartNeeded'));
    // A stale service instance cannot detach its replacement.
    expect(playback, contains('fun attachService(token: Any'));
    expect(playback, contains('fun detachService(token: Any)'));
    expect(playback, contains('if (serviceToken !== token) return@post'));
    // Deliberate pause retains indefinitely; deliberate Stop is final and
    // clears the wanted flag so trailing reports cannot revive it.
    expect(
      playback,
      contains('Deliberate pause: kept as current indefinitely'),
    );
    final stop = playback.split('fun stopPlayback()')[1];
    expect(stop, contains('backgroundWanted = false'));
    expect(stop, contains('clearTransition()'));
    expect(stop, contains('page?.mediaPlayback(false)'));
    // Next/previous arm the transition up front.
    expect(playback, contains('fun nextTrack()'));
    expect(playback, contains('beginTransition(page)'));

    // The service re-asserts the foreground notification on refresh
    // (not a plain notify into the void), keeps it ongoing while
    // paused/buffering, and shows BUFFERING between tracks with the
    // wake lock/audio focus held through the gap.
    expect(svc, contains('private fun showForeground(playing: Boolean'));
    expect(svc, contains('showForeground(playing)'));
    expect(svc, contains('.setOngoing(true)'));
    expect(svc, isNot(contains('.setOngoing(playing)')));
    expect(svc, contains('PlaybackState.STATE_BUFFERING'));
    expect(svc, contains('MediaPlayback.isTransitioning()'));
    expect(svc, contains('private fun applyPowerState(playing: Boolean)'));
    // Restart path is gated on the wanted session, not on already-playing
    // (the next track may still be loading); Stop/delete still stop.
    expect(svc, contains('if (!MediaPlayback.shouldRestartService()) return'));
    expect(svc, contains('MediaPlayback.endBackgroundSession()'));
    expect(svc, contains('ACTION_STOP ->'));
    expect(svc, contains('stopPlaybackAndSelf()'));
    expect(
      svc,
      contains('.setDeleteIntent(servicePendingIntent(4, ACTION_STOP))'),
    );

    // Content script: the visibility shim stays armed through the
    // ended→autoplay gap (bounded), and "playing" re-reports after
    // buffering so a stale pause is never the last word.
    expect(js, contains('scheduleBgShimDisarm()'));
    expect(js, contains('cancelBgShimDisarm()'));
    expect(js, contains('addEventListener("playing", videoPlaying, true)'));
    final ended = js.split('addEventListener("ended"')[1].split('}, true);')[0];
    expect(ended, contains('scheduleBgShimDisarm()'));
    expect(ended, isNot(contains('disarmBgShim()')));
  });

  test('notification Burn keeps standard-tab background video alive', () {
    // Qasim 22 Dec: video playing in a normal tab (media notification up),
    // private tabs open, Burn Now from the notification killed the video
    // and reopening reloaded the page. The burn sync rebuilt the shell
    // onto the standard tab while backgrounded, which looked like
    // returning to the playing tab and stopped its media service.
    final playback = read(
      'android/app/src/main/kotlin/org/oxide/browser/MediaPlayback.kt',
    );
    // Foreground-visible requires the app itself in the foreground.
    expect(playback, contains('appInForeground'));
    expect(
      playback,
      contains('page.isShownTab() && !pageCovered && appInForeground'),
    );
    // Closing an untracked private/Tor page never publishes/refreshes media.
    // History-only pages leave the queue; still no publish/refresh.
    expect(playback, contains('forgetFromHistory(source)'));
    final main = read(
      'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
    );
    expect(main, contains('MediaPlayback.noteAppForeground(false)'));
    expect(main, contains('MediaPlayback.noteAppForeground(true)'));
    // Surface swap stops the service only when truly foreground visible.
    final engine = read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    );
    expect(
      engine,
      contains(
        'MediaPlayback.controlled === page && '
        'MediaPlayback.isForegroundVisible(page)',
      ),
    );
    // Burn re-asserts the media service instead of leaving no FGS behind.
    final burn = read(
      'android/app/src/main/kotlin/org/oxide/browser/BurnManager.kt',
    );
    expect(burn, contains('MediaPlayback.canBackgroundPlay()'));
    expect(burn, contains('PlaybackService.start(context)'));
    // Burned shown tab detaches from the surface at once.
    final tabs = read(
      'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
    );
    expect(tabs, contains('showOnSurface(null)'));
    // Dart defers showing a tab while backgrounded; resume rebinds the
    // live session (openTab idempotent) instead of reloading the page.
    final page = read('lib/widgets/gecko_page.dart');
    expect(page, contains('if (!_appResumed) {\n      _showDeferred = true;'));
    expect(page, contains('_appResumed = false;'));
    expect(page, contains('_appResumed = true;'));
    // Shell never reports uncovered while backgrounded.
    final shell = read('lib/screens/browser_shell.dart');
    expect(shell, contains('_appBackgrounded || _mediaShellCovered'));
  });
}
