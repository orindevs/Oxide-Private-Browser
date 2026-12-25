// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/home_widgets.dart';

String _read(String p) => File(p).readAsStringSync();
const _kt = 'android/app/src/main/kotlin/org/oxide/browser';

void main() {
  group('Now Playing progress never stuck at 0:00', () {
    test('native position extrapolates from the last site report', () {
      final engine = _read('$_kt/GeckoEngine.kt');
      // YouTube reports position once at 0:00; the live position must
      // advance with elapsed playback, freeze on pause, re-base on seek.
      expect(engine, contains('liveMediaPositionSec'));
      expect(engine, contains('mediaPositionAtMs'));
      expect(engine, contains('noteMediaPlaying'));
      expect(engine, contains('elapsedRealtime() - mediaPositionAtMs'));
      // A reported rate of 0 must not freeze progress.
      expect(engine, contains('state.playbackRate > 0'));
      // Next track resets the previous track position/duration.
      expect(engine, contains('newTitle != mediaTitle'));
    });

    test('central playing reports also drive extrapolation', () {
      final playback = _read('$_kt/MediaPlayback.kt');
      expect(playback, contains('source.noteMediaPlaying(on)'));
    });

    test('Home and Media Queue poll every second with a progress bar', () {
      final home = _read('lib/screens/home_screen.dart');
      expect(home, contains('Duration(seconds: 1)'));
      final queue = _read('lib/screens/p2_screens.dart');
      expect(queue, contains('Duration(seconds: 1)'));
      expect(queue, contains('LinearProgressIndicator'));
      expect(queue, contains('value: m.progress'));
    });

    test('progress fraction from position/duration', () {
      const m = HomeMediaData(
        hasMedia: true,
        title: 't',
        artist: 'a',
        playing: true,
        positionMs: 65000,
        durationMs: 297000,
      );
      expect(m.progress, closeTo(65000 / 297000, 0.0001));
      expect(HomeMediaData.formatTime(m.positionMs), '1:05');
      expect(HomeMediaData.formatTime(m.durationMs), '4:57');
    });
  });

  group('thumbnail tap opens the same playing tab, no reload', () {
    test('Home and queue thumbnails select by tab id', () {
      final home = _read('lib/widgets/home_exact.dart');
      expect(home, contains("label: 'Open playing tab'"));
      expect(home, contains('widget.onMediaOpen?.call(m.tabId)'));
      final queue = _read('lib/screens/p2_screens.dart');
      expect(queue, contains('widget.onOpenMediaTab?.call(m.tabId)'));
      final widgets = _read('lib/services/home_widgets.dart');
      expect(widgets, contains("tabId: r['tabId']"));
    });

    test('shell selects existing standard tab only, never navigates', () {
      final shell = _read('lib/screens/browser_shell.dart');
      expect(shell, contains('Future<void> _openMediaTab(String tabId)'));
      expect(shell, contains('t.kind == TabKind.standard'));
      expect(shell, contains('.selectTab(tabId)'));
      final open = shell.substring(
        shell.indexOf('_openMediaTab(String tabId)'),
        shell.indexOf('void _openPinnedShortcut'),
      );
      expect(open, isNot(contains('navigateTab')));
      expect(open, isNot(contains('createTab')));
      expect(open, isNot(contains('reload')));
      // Parked under Home: restore model URL/title, reveal session.
      expect(open, contains('restoreParkedMediaTab'));
      final provider = _read('lib/state/browser_provider.dart');
      expect(provider, contains('void restoreParkedMediaTab'));
    });

    test('notification intent carries the controlled tab id', () {
      final svc = _read('$_kt/PlaybackService.kt');
      expect(svc, contains('EXTRA_OPEN_MEDIA_TAB'));
      expect(svc, contains('MediaPlayback.controlledTabId()'));
      expect(svc, contains('R.id.media_artwork, openAppPendingIntent()'));
      final main = _read('$_kt/MainActivity.kt');
      expect(main, contains('captureMediaTab'));
      expect(main, contains('"takeOpenMediaTab"'));
      expect(main, contains('"tabId" to MediaPlayback.controlledTabId()'));
    });
  });

  group('queue playing-pages history, auto-remove on stop', () {
    test('native history remembers playing, forgets on stop/close', () {
      final playback = _read('$_kt/MediaPlayback.kt');
      expect(playback, contains('rememberInHistory(source)'));
      expect(playback, contains('forgetFromHistory(page)'));
      expect(playback, contains('forgetFromHistory(source)'));
      expect(playback, contains('fun historyPages()'));
      // Standard tabs only, memory only.
      expect(playback, contains('page.backgroundAudioEligible()'));
      final main = _read('$_kt/MainActivity.kt');
      expect(main, contains('"homeMediaHistory"'));
    });

    test('queue shows history section and polls it live', () {
      final queue = _read('lib/screens/p2_screens.dart');
      expect(queue, contains("GroupLabel('Playing history')"));
      expect(queue, contains('HomeMedia.history()'));
      expect(queue, contains('_historyRow'));
      expect(queue, contains('Stopping playback'));
      final widgets = _read('lib/services/home_widgets.dart');
      expect(widgets, contains("'homeMediaHistory'"));
    });
  });

  group('notification progress bar like the in-app card', () {
    test('decorated media custom view with progress and times', () {
      final svc = _read('$_kt/PlaybackService.kt');
      expect(svc, contains('Notification.DecoratedMediaCustomViewStyle()'));
      expect(svc, contains('setCustomBigContentView'));
      expect(svc, contains('setCustomContentView'));
      expect(svc, contains('R.layout.notification_media_expanded'));
      expect(svc, contains('R.layout.notification_media_compact'));
      expect(svc, contains('setProgressBar(R.id.media_progress'));
      expect(svc, contains('builder.setProgress('));
      // One-second ticker keeps bar/times/session position moving.
      expect(svc, contains('scheduleProgressTicker'));
      expect(svc, contains('postDelayed(progressTicker, 1_000L)'));
    });

    test('layouts carry artwork, title, artist, bar and times', () {
      final expanded = _read(
        'android/app/src/main/res/layout/notification_media_expanded.xml',
      );
      for (final id in [
        'media_artwork',
        'media_title',
        'media_artist',
        'media_progress',
        'media_position',
        'media_duration',
      ]) {
        expect(expanded, contains('@+id/$id'), reason: id);
      }
      expect(expanded, contains('#FF6B2B'));
      final compact = _read(
        'android/app/src/main/res/layout/notification_media_compact.xml',
      );
      expect(compact, contains('@+id/media_progress'));
    });
  });
}
