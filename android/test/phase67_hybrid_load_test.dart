// Phase 67 (20 Dec 2026): hybrid composition, load completion and cold-start fixes.
// Source pins are marked [source pin]. The tracker and settle tests are plain Dart and do not run GeckoView.
// Nothing here is device-verified: GeckoView rendering, HCPP and the first-page uBlock gap need a phone.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/gecko_engine.dart';
import 'package:oxide_browser/widgets/gecko_page.dart';

String _read(String path) => File(path).readAsStringSync();

GeckoPageEvent _ev(String type, {int nav = 1, int? value}) =>
    GeckoPageEvent(tabId: 't', type: type, nav: nav, value: value?.toDouble());

void main() {
  final manifest = _read('android/app/src/main/AndroidManifest.xml');
  final engine = _read(
    'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
  );
  final tabs = _read(
    'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
  );
  final ublock = _read(
    'android/app/src/main/kotlin/org/oxide/browser/UBlockExtension.kt',
  );
  final pse = _read(
    'android/app/src/main/kotlin/org/oxide/browser/PageScriptExtension.kt',
  );
  final page = _read('lib/widgets/gecko_page.dart');

  group('[source pin] composition (reverted 20 Dec 2026, second round)', () {
    test('HCPP is not enabled in the manifest (reverted)', () {
      expect(
        manifest,
        isNot(contains('io.flutter.embedding.android.EnableHcpp')),
      );
    });

    test('the GeckoView backend is TextureView again', () {
      expect(
        engine,
        contains(
          'GeckoView(context).apply { setViewBackend(GeckoView.BACKEND_TEXTURE_VIEW) }',
        ),
      );
    });

    test('the page platform view is created with initAndroidView (TLHC)', () {
      expect(page, contains('initAndroidView('));
      expect(page, isNot(contains('initExpensiveAndroidView(')));
    });
  });

  group(
    '[source pin] second round (20 Dec 2026): loading bar, goHome, shield, DNS',
    () {
      final browser = _read('lib/screens/browser_screen.dart');
      final shield = _read(
        'android/app/src/main/kotlin/org/oxide/browser/ShieldExtension.kt',
      );
      final cname = _read(
        'android/app/src/main/kotlin/org/oxide/browser/CnameResolver.kt',
      );
      final tabs = _read(
        'android/app/src/main/kotlin/org/oxide/browser/TabManager.kt',
      );
      final shieldJs = _read(
        'android/app/src/main/assets/oxide_shield/shield.js',
      );

      test('the start event sets progress to 0.05, and the bar is indeterminate below 0.08', () {
        final gecko = _read('lib/services/gecko_engine.dart');
        expect(gecko, contains('_progress = 0.05;'));
        // The bar logic moved out of BrowserScreen into SmoothProgressBar
        // (smoothed, monotonic rendering); BrowserScreen now only delegates
        // the tab's raw progress to it. Pin the behaviour where it lives.
        expect(
          browser.replaceAll(RegExp(r'\s+'), ' '),
          contains(
            'SmoothProgressBar( isLoading: tab.isLoading, '
            'progress: tab.progress,',
          ),
        );
        final bar = _read('lib/widgets/smooth_progress_bar.dart')
            .replaceAll(RegExp(r'\s+'), ' ');
        expect(bar, contains('static const double indeterminateBelow = 0.08;'));
        // Indeterminate below the threshold, determinate at/above it...
        expect(
          bar,
          contains('widget.progress >= SmoothProgressBar.indeterminateBelow'),
        );
        expect(bar, contains('value: null'));
        // ...and the determinate value is clamped up to the threshold, so
        // the indeterminate -> determinate switch does not jump backwards.
        expect(
          bar,
          contains(
            'widget.progress.clamp(SmoothProgressBar.indeterminateBelow, 1.0)',
          ),
        );
      });

      test(
        'goHome keeps the session attached: no showOnSurface(null), no dispose',
        () {
          final start = tabs.indexOf('fun goHome(id: String)');
          final end = tabs.indexOf('fun reportViewFailure', start);
          final body = tabs.substring(start, end);
          expect(
            body,
            contains('tab.page?.resetForHome()'),
          ); // 21 Dec 2026: stop + purge history, page stays attached
          expect(body, isNot(contains('showOnSurface(null)')));
          expect(body, isNot(contains('dispose()')));
        },
      );

      test(
        'the CNAME wait is capped at 300 ms and fails open (Round 3 item 1)',
        () {
          expect(shield, contains('private const val CNAME_WAIT_MS = 300L'));
          expect(
            shield,
            contains('main.postDelayed({ settle(false) }, CNAME_WAIT_MS)'),
          );
          expect(shield, contains('CnameResolver.cachedChain(host)'));
        },
      );

      test('the shield log holds only the time, never an address', () {
        expect(shield, contains('[shield] slow_req ms=\$ms'));
        expect(shield, contains('persist = false'));
      });

      test('the webRequest reply is capped on the JS side too (500 ms deadline, fail open)', () {
        expect(shieldJs, contains('var SHIELD_WAIT_MS = 500;'));
        expect(shieldJs, contains('withDeadline('));
      });

      test('a CNAME lookup is not started twice for one host', () {
        expect(shield, contains('cnameInFlight.add(host)'));
        expect(cname, contains('fun cachedChain(host: String)'));
      });

      test('the DNS mode and URI are logged, and the stop trace is logged', () {
        expect(engine, contains('[dns] trrMode='));
        expect(
          engine,
          contains(
            'navStage(traceTab, "7_onPageStop", persist = !isolated(), detail = "ok=\$success")',
          ),
        );
      });

      test('the view is repainted on first paint, progress and stop', () {
        // 20 Dec 2026 (fourth request): the repaint goes through GeckoSurface.repaint, which covers both views.
        expect(engine, contains('fun repaint(reason: String)'));
        expect(engine, contains('view.invalidate()'));
        expect(engine, contains('refresher.invalidate()'));
        expect(engine, contains('surface?.repaint("fcp")'));
        expect(engine, contains('surface?.repaint("stop")'));
        expect(engine, contains('surface?.repaint("progress")'));
      });
    },
  );

  group('[source pin] blank loads and first paint', () {
    test('a blank load marks itself open only when no real load is open', () {
      expect(engine, contains('if (!realLoadOpen) blankLoadOpen = true'));
      expect(
        engine,
        isNot(
          contains(
            'if (isBlankLoad(url)) {\n                    blankLoadOpen = true',
          ),
        ),
      );
    });

    test(
      'the content delegate emits an fcp event on first contentful paint',
      () {
        expect(
          engine,
          contains(
            'override fun onFirstContentfulPaint(session: GeckoSession)',
          ),
        );
        expect(engine, contains('onEvent(mapOf("type" to "fcp"))'));
      },
    );
  });

  group('[source pin] uBlock and the gate', () {
    test('the gate waits for no uBlock step', () {
      expect(pse, isNot(contains('UBlockExtension.whenReady')));
    });

    test('the install is deferred to the first page stop, not called at runtime setup', () {
      final gecko = engine;
      expect(gecko, isNot(contains('            UBlockExtension.install(it)')));
      expect(gecko, contains('UBlockExtension.installAfterFirstPage(it)'));
      expect(gecko, contains('UBlockExtension.firstPageStopped()'));
      expect(ublock, contains('fun firstPageStopped()'));
      expect(
        ublock,
        contains('fun installAfterFirstPage(runtime: GeckoRuntime)'),
      );
    });

    test(
      'uBlock is not made opt-in: nothing disables it or gates it on a toggle',
      () {
        expect(ublock, isNot(contains('optIn')));
        expect(ublock, isNot(contains('enabledByDefault = false')));
      },
    );
  });

  group('[source pin] duplicate loads', () {
    test(
      'TabManager.load drops a repeat of an in-flight or queued address',
      () {
        // 19 Dec 2026: the drop is unchanged, and it is now traced (2_kt_loadUri_queued / _dup) instead of silent.
        expect(
          tabs,
          contains('val queued = tab.page?.hasQueuedLoad(url) == true'),
        );
        expect(
          tabs,
          contains('if ((tab.loading && tab.url == url) || queued) {'),
        );
        expect(
          engine,
          contains(
            'internal fun hasQueuedLoad(url: String): Boolean = pendingUrl == url',
          ),
        );
      },
    );
  });

  group('GeckoLoadTracker start (20 Dec 2026 second round)', () {
    test(
      'a start event reports 0.05, so the bar shows from the first frame',
      () {
        final t = GeckoLoadTracker();
        final u = t.apply(_ev('start'));
        expect(u.isLoading, isTrue);
        expect(u.progress, 0.05);
        expect(t.progress, 0.05);
      },
    );
  });

  group('GeckoLoadTracker completion (20 Dec 2026)', () {
    test('progress 100 finishes the load', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start'));
      final u = t.apply(_ev('progress', value: 100));
      expect(u.isLoading, isFalse);
      expect(u.progress, 1.0);
      expect(t.loading, isFalse);
    });

    test('progress after a finish is ignored, and a later stop is a no-op', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start'));
      t.apply(_ev('progress', value: 100));
      expect(t.apply(_ev('progress', value: 40)).isLoading, isNull);
      expect(t.apply(_ev('stop')).isLoading, isFalse);
    });

    test('progress below 100 keeps the load open and moves the bar', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start'));
      final u = t.apply(_ev('progress', value: 80));
      expect(u.isLoading, isTrue);
      expect(u.progress, closeTo(0.8, 1e-9));
      expect(t.loading, isTrue);
    });

    test('settle completes an open load with no stop event, and does nothing when already closed', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start'));
      t.apply(_ev('progress', value: 85));
      final done = t.settle();
      expect(done.isLoading, isFalse);
      expect(done.progress, 1.0);
      expect(t.settle().isLoading, isNull);
    });

    test('an fcp event does not change the loading state by itself', () {
      final t = GeckoLoadTracker();
      t.apply(_ev('start'));
      final u = t.apply(_ev('fcp'));
      expect(u.isLoading, isNull);
      expect(t.loading, isTrue);
    });
  });

  group('post-first-paint settle (20 Dec 2026)', () {
    test('the delay is 2000 ms and the progress bar must reach 0.80', () {
      expect(kPostFcpSettleDelay, const Duration(milliseconds: 2000));
      expect(kPostFcpSettleProgress, 0.80);
    });

    testWidgets('fires once after the delay, and not before', (tester) async {
      var fired = 0;
      final settle = PostFcpSettle(() => fired++);
      settle.arm();
      expect(settle.armed, isTrue);
      await tester.pump(const Duration(milliseconds: 1999));
      expect(fired, 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(fired, 1);
      expect(settle.armed, isFalse);
    });

    testWidgets('a cancel (new start, stop, error or progress) prevents it', (
      tester,
    ) async {
      var fired = 0;
      final settle = PostFcpSettle(() => fired++);
      settle.arm();
      await tester.pump(const Duration(milliseconds: 1000));
      settle.cancel();
      await tester.pump(const Duration(seconds: 5));
      expect(fired, 0);
    });

    testWidgets(
      'a second arm restarts the delay, so only one timer is pending',
      (tester) async {
        var fired = 0;
        final settle = PostFcpSettle(() => fired++);
        settle.arm();
        await tester.pump(const Duration(milliseconds: 1500));
        settle.arm();
        await tester.pump(const Duration(milliseconds: 1500));
        expect(fired, 0);
        await tester.pump(const Duration(milliseconds: 500));
        expect(fired, 1);
      },
    );

    test('[source pin] GeckoPage arms the settle on fcp, restarts it on progress, cancels on start/stop/error', () {
      expect(
        page,
        contains(
          "case 'fcp':\n          _fcpSeen = true;\n          _settle.arm();",
        ),
      );
      // OX-099: progress after first paint restarts the quiet period.
      expect(page, contains('if (_fcpSeen && tracker.loading) {'));
      expect(page, contains('_settle.cancel();\n    _events?.cancel();'));
    });
  });
}
