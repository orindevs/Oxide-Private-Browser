// Phase 57 (18 Dec 2026): GeckoView lifecycle.
// Home does not load about:blank. The visible tab is PRIORITY_HIGH, active and focused. Background tabs are
// PRIORITY_DEFAULT and inactive. The runtime is pre-warmed from MainActivity (not Application, so Gecko child
// processes do not create one).
// Superseded by phase58 (18 Dec 2026): the navigation cover was removed, and cold-start loads queue until attach.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

/// The body of the function that starts at [signature], up to the next [stop] marker.
String _body(String src, String signature, String stop) {
  final start = src.indexOf(signature);
  expect(start, greaterThanOrEqualTo(0), reason: 'missing $signature');
  final end = src.indexOf(stop, start + signature.length);
  expect(end, greaterThan(start), reason: 'missing $stop after $signature');
  return src.substring(start, end);
}

void main() {
  group('Home does not load about:blank', () {
    test('goHomeActive has no about:blank load', () {
      final prov = _read('lib/state/browser_provider.dart');
      final body = _body(prov, 'void goHomeActive()', 'Future<void> burnSession');
      expect(body, isNot(contains("'about:blank'")));
      expect(body, isNot(contains('GeckoPageChannel')));
    });

    test('the browser provider no longer imports GeckoPageChannel', () {
      final prov = _read('lib/state/browser_provider.dart');
      expect(prov, isNot(contains('GeckoPageChannel')));
    });
  });

  group('Cold start: a load waits for the session to attach (18 Dec 2026)', () {
    final engine = _read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt');

    test('load queues the address until the session is attached', () {
      final body = _body(engine, '    fun load(url: String, fromAutoRetry: Boolean = false) {', '    private fun onTorRegistered');
      expect(body, contains('if (!torRegistered || !sessionAttached)'));
      expect(body, contains('pendingUrl = url'));
    });

    test('the queued address loads after setSession, priority, active and focus', () {
      final body = _body(engine, 'view.setSession(page.session)',
          'page.markAttached()');
      expect(body, contains('page.session.setPriorityHint(GeckoSession.PRIORITY_HIGH)'));
      expect(body, contains('page.session.setActive(true)'));
      expect(body, contains('page.session.setFocused(focused)')); // split view: primary focused, secondary not
      expect(engine, contains('fun show(page: GeckoPageView?, focused: Boolean = true, transferred: Boolean = false)'));
      expect(engine, contains('internal fun markAttached()'));
    });

    test('a Tor load also waits for the Tor registration', () {
      final flush = _body(engine, 'private fun flushPendingLoad()', 'fun load(url: String, fromAutoRetry');
      // Round 3 (item 15): a disposed page never flushes; the Tor waiter is keyed to this page.
      expect(flush, contains('if (disposed || !torRegistered || !sessionAttached) return'));
      expect(flush, contains('TorRouteExtension.whenReady(this) { flushPendingLoad() }'));
      final tor = _body(engine, 'private fun onTorRegistered()', 'fun reload()');
      expect(tor, contains('flushPendingLoad()'));
      expect(tor, isNot(contains('loadAddress')));
    });

    test('every page load still goes through the page-script gate', () {
      expect(RegExp(r'PageScripts\.gate \{ if \((!disposed && )?generation == homeGeneration && nav == navGeneration\) loadAddress\(url\) \}')
          .allMatches(engine)
          .length, 2);
      expect(RegExp(r'session\.loadUri\(url\)').allMatches(engine).length, 1);
    });
  });

  group('Priority, focus and activity', () {
    final engine = _read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt');

    test('a shown tab is PRIORITY_HIGH, active and focused', () {
      final body = _body(engine, 'page.session.setPriorityHint(',
          'page.surface = this');
      expect(body, contains('GeckoSession.PRIORITY_HIGH'));
      expect(body, contains('page.session.setActive(true)'));
      expect(body, contains('page.session.setFocused(focused)')); // split view: primary focused, secondary not
      expect(engine, contains('fun show(page: GeckoPageView?, focused: Boolean = true, transferred: Boolean = false)'));
    });

    test('a hidden tab is PRIORITY_DEFAULT, unfocused and inactive', () {
      final body = _body(engine, 'old.session.setFocused(false)',
          'view.releaseSession()');
      expect(body, contains('old.session.setActive(false)'));
      expect(body, contains('old.session.setPriorityHint(GeckoSession.PRIORITY_DEFAULT)'));
    });

    test('a new session starts at PRIORITY_DEFAULT', () {
      expect(engine,
          contains('session.setPriorityHint(GeckoSession.PRIORITY_DEFAULT)'));
    });
  });

  group('Runtime pre-warm', () {
    test('MainActivity does NOT pre-warm the runtime in onCreate (splash fix); inputs still load', () {
      final main = _read(
          'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt');
      final body = _body(main, 'override fun onCreate(savedInstanceState',
          'override fun onRequestPermissionsResult');
      // Runtime creation moved on demand (first navigation): creating it on
      // the startup path could stick the splash on a cold second launch.
      expect(body.indexOf('GeckoEngine.runtime(applicationContext)'), -1);
      expect(body.indexOf('SitePolicy.load('), greaterThanOrEqualTo(0));
      expect(body.indexOf('DebugLog.init('), greaterThanOrEqualTo(0));
    });

    test('the Application class is not used, so Gecko child processes do not pre-warm', () {
      final manifest =
          _read('android/app/src/main/AndroidManifest.xml');
      expect(manifest, contains('\${applicationName}'));
    });
  });
}
