// Phase 68 (20 Dec 2026): in-app diagnostic console. Source pins for the native logger, the call sites, the snapshot,
// the Flutter error hook and the screen. These check wiring. Device behaviour is listed as not verified in AUDIT.md.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  const kt = 'android/app/src/main/kotlin/org/oxide/browser/';

  group('native logger (DebugLog.kt)', () {
    final log = _read('${kt}DebugLog.kt');

    test('tails this process logcat, warnings and errors only, from the named tags', () {
      expect(
        log,
        contains(
          // OX-148: -T 1 stops a restarted reader replaying the whole buffer.
          '"logcat", "-v", "time", "-T", "1", "--pid=\$pid"',
        ),
      );
      for (final tag in [
        'Gecko:W',
        'GeckoView:W',
        'GeckoSession:W',
        'GeckoConsole:W',
        'WebRender:W',
        'Surface:W',
        'EGL:W',
        'PlatformViews:W',
        'flutter:W',
        '"*:S"',
      ]) {
        expect(log, contains(tag), reason: tag);
      }
      expect(log, contains('thread.isDaemon = true'));
      expect(log, contains('LOGCAT_RESTARTS_MAX'));
    });

    test(
      'Gecko lines are tagged gecko, capped, redacted and kept in memory only',
      () {
        expect(log, contains('private const val GECKO_MAX = 200'));
        expect(log, contains('private const val GECKO_PER_SECOND = 200'));
        expect(
          log,
          contains(
            'geckoRing.addLast("\${timeStamp()} [gecko] \${redact(raw.take(GECKO_LINE_MAX))}")',
          ),
        );
        // The Gecko path never reaches the file writer.
        final start = log.indexOf('internal fun addGeckoLine');
        final end = log.indexOf('/** Android 11+', start);
        final body = log.substring(start, end);
        expect(body, isNot(contains('queueFileLine')));
        expect(body, isNot(contains('persisted')));
      },
    );

    test('URLs and host names are stripped before any line is stored', () {
      expect(log, contains('s = URL_PATTERN.replace(s, "<url>")'));
      expect(
        log,
        contains('s = HOST_PATTERN.replace(s) { redactHostMatch(it.value) }'),
      );
      expect(log, contains('"[A-Za-z][A-Za-z0-9+.\\\\-]*://\\\\S+"'));
    });

    test('nav-trace stages carry +ms since 1_dart_submit through navStage', () {
      expect(
        log,
        contains(
          'fun navStage(tabId: String, stage: String, persist: Boolean, detail: String = "")',
        ),
      );
      expect(log, contains('if (key == "1_dart_submit")'));
      expect(
        log,
        contains('if (key == "7_onPageStop") navStarts.remove(tabId)'),
      );
      expect(log, contains('"+\${it}ms"'));
    });

    test('surface invalidate lines are throttled, and the buffers are cleared together', () {
      expect(log, contains('private const val INVALIDATE_GAP_MS = 250L'));
      expect(log, contains('skipped=\$skipped'));
      expect(log, contains('geckoRing.clear()'));
    });

    test(
      'snapshot merges both buffers in time order, and tail() serves the HUD',
      () {
        expect(log, contains('(entries + geckoRing).sortedBy { it.take(12) }'));
        expect(log, contains('fun tail(limit: Int)'));
      },
    );
  });

  group('call sites', () {
    final engine = _read('${kt}GeckoEngine.kt');
    final bridge = _read('${kt}GeckoPageBridge.kt');
    final tabs = _read('${kt}TabManager.kt');
    final shield = _read('${kt}ShieldExtension.kt');
    final main = _read('${kt}MainActivity.kt');

    test('the dns line names the active TRR mode and its code', () {
      expect(engine, contains('GeckoRuntimeSettings.TRR_MODE_ONLY -> "only"'));
      expect(
        engine,
        contains('GeckoRuntimeSettings.TRR_MODE_FIRST -> "first"'),
      );
      expect(
        engine,
        contains(
          '"[dns] trrMode=\$label code=\$mode uri=\${OxideNativeFlags.dnsProviderUri}"',
        ),
      );
    });

    test('the ext lines list every installed extension at startup and after the first page', () {
      expect(
        engine,
        contains('internal fun logExtensions(rt: GeckoRuntime, phase: String)'),
      );
      expect(engine, contains('rt.webExtensionController.list()'));
      expect(
        engine,
        contains('"[ext] id=\${ext.id} enabled=\${meta?.enabled ?: false}'),
      );
      expect(engine, contains('logExtensions(it, "startup")'));
      expect(engine, contains('GeckoEngine.noteFirstPageStopped()'));
    });

    test('the exact WebRequestError code is logged on load error, with the elapsed time', () {
      expect(engine, contains('"load_error",'));
      expect(
        engine,
        contains(
          'detail = "code=\${error.code} category=\${geckoErrorCategory(error.code)}"',
        ),
      );
    });

    test('stop and submit lines use navStage with the outcome as detail', () {
      expect(
        engine,
        contains(
          'DebugLog.navStage(traceTab, "7_onPageStop", persist = !isolated(), detail = "ok=\$success")',
        ),
      );
      expect(
        engine,
        contains(
          'DebugLog.navStage(traceTab, "4_onLoadRequest", persist = !isolated())',
        ),
      );
      expect(
        engine,
        contains(
          'DebugLog.navStage(page.traceTab, "3_session_attached", persist = !page.isolated())',
        ),
      );
      expect(
        bridge,
        contains(
          'DebugLog.navStage(tabId, stage, persist = call.argument<Boolean>("persist") != false)',
        ),
      );
      expect(
        tabs,
        contains(
          'DebugLog.navStage(tab.id, stage, persist = tab.kind == Kind.NORMAL, detail = "seq=\${tab.navSeq}")',
        ),
      );
    });

    test('surface events: creation, layout size, setSession, releaseSession, fcp and invalidate', () {
      expect(engine, contains('DebugLog.add("surface", "[surface] created")'));
      expect(
        engine,
        contains(
          'DebugLog.add("surface", "[surface] layout \$size", persist = true)',
        ),
      );
      expect(
        engine,
        contains(
          'DebugLog.add("surface", "[surface] setSession tab=\${page.traceTab}", persist = !page.isolated())',
        ),
      );
      expect(
        engine,
        contains(
          'DebugLog.add("surface", "[surface] releaseSession tab=\${old.traceTab}", persist = !old.isolated())',
        ),
      );
      expect(
        engine,
        contains(
          'DebugLog.add("surface", "[surface] fcp tab=\$traceTab", persist = !isolated())',
        ),
      );
      expect(engine, contains('fun repaint(reason: String)'));
      expect(
        engine,
        contains(
          'DebugLog.invalidateEvent(reason, persist = !(current?.isolated() ?: false))',
        ),
      );
      expect(engine, contains('surface?.repaint("fcp")'));
      expect(engine, contains('surface?.repaint("stop")'));
      expect(engine, contains('surface?.repaint("progress")'));
    });

    test('shield logs any filter or CNAME check over 150 ms, time only and memory only', () {
      expect(
        shield,
        contains(
          'if (ms > 150) DebugLog.add("shield", "[shield] slow_req ms=\$ms", persist = false)',
        ),
      );
      expect(
        shield,
        contains(
          'Logs a shield request (filter or CNAME check) that took more than 150 ms',
        ),
      );
    });

    test('getDiagnosticSnapshot, logFlutter and the limited getDebugLogs are served by MainActivity', () {
      expect(
        main,
        contains(
          '"getDiagnosticSnapshot" -> DiagnosticSnapshot.build(applicationContext)',
        ),
      );
      expect(main, contains('"logFlutter" ->'));
      expect(
        main,
        contains(
          'DebugLog.add("flutter", (call.argument<String>("message") ?: "").take(600))',
        ),
      );
      expect(
        main,
        contains('DebugLog.tail(call.argument<Int>("limit") ?: Int.MAX_VALUE)'),
      );
    });

    test(
      'the snapshot reads the live fields it promises and holds no address',
      () {
        final snap = _read('${kt}DiagnosticSnapshot.kt');
        for (final key in [
          'sdkInt',
          'geckoView',
          'activeTabId',
          'surfaceAttached',
          'surfaceSize',
          'liveTabCount',
          'trrMode',
          'enabledExtensions',
          'availMemMb',
        ]) {
          expect(snap, contains('base["$key"]'), reason: key);
        }
        expect(snap, isNot(contains('currentUrl')));
        expect(snap, isNot(contains('.url')));
      },
    );
  });

  group('Flutter side', () {
    final main = _read('lib/main.dart');
    final platform = _read('lib/services/platform_service.dart');

    test('FlutterError and PlatformDispatcher errors are forwarded under tag flutter, and default handling stays', () {
      expect(main, contains('FlutterError.onError = (details) {'));
      expect(main, contains('previous?.call(details);'));
      expect(
        main,
        contains('PlatformDispatcher.instance.onError = (error, stack) {'),
      );
      expect(main, contains('return false; // not handled here'));
      expect(
        main,
        contains(
          'PlatformService.instance\n          .logFlutter(formatFlutterError(',
        ),
      );
      expect(main, contains('_installFlutterErrorHooks();'));
    });

    test('the HUD is mounted above the Navigator, once', () {
      expect(main, contains('const DebugHudOverlay(),'));
      expect(
        main,
        contains(
          'builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(',
        ),
      );
      expect(main, contains('return Stack('));
    });

    test(
      'the platform service exposes the snapshot, the limit, and logFlutter',
      () {
        expect(platform, contains("_invoke('getDiagnosticSnapshot')"));
        expect(platform, contains("getDebugLogs({int? limit})"));
        expect(
          platform,
          contains("_invoke('logFlutter', {'message': message})"),
        );
      },
    );
  });

  group('screen (debug_logs_screen.dart)', () {
    final screen = _read('lib/screens/debug_logs_screen.dart');

    test('pinned snapshot card, filter chips, search, auto-scroll and the HUD switch', () {
      expect(screen, contains("Text('Live snapshot'"));
      expect(screen, contains('for (final f in LogFilter.values)'));
      expect(screen, contains("hintText: 'Search logs'"));
      expect(screen, contains("'Auto-scroll',"));
      expect(screen, contains("'Live Overlay HUD',"));
      expect(screen, contains('debugHudEnabled.value = v'));
    });

    test('Copy Full Report, Share .txt and Clear', () {
      expect(screen, contains("'Copy Full Report',"));
      expect(screen, contains("'Share .txt',"));
      expect(screen, contains("'Clear',"));
      expect(screen, contains('Share.shareXFiles('));
      expect(
        screen,
        contains("fileNameOverrides: const ['oxide-debug-logs.txt']"),
      );
    });

    test('rows are coloured: red for errors, amber for slow warnings', () {
      expect(screen, contains('LineSeverity.error => OxideColors.statusBurn'));
      expect(screen, contains('LineSeverity.slow => OxideColors.statusSlow'));
      expect(
        _read('lib/theme/oxide_colors.dart'),
        contains('static const Color statusSlow = Color(0xFFF5B942);'),
      );
    });

    test('the screen refreshes once a second and reads the active tab', () {
      expect(
        screen,
        contains('Timer.periodic(\n      const Duration(seconds: 1),'),
      );
      expect(screen, contains('ref.watch(browserProvider).activeTab'));
    });
  });
}
