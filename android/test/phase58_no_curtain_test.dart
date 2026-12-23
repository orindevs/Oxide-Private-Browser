// Phase 58 (18 Dec 2026): black-screen fix round. Parts 1 and 4 were reversed on 20 Dec 2026 (see phase67).
// 1. (20 Dec 2026, restored 20 Dec second round) GeckoView uses the TextureView backend, set before any session.
// 2. No navigation cover, no first-paint curtain, no skeleton over the page. Only the 2 dp top progress bar.
// 3. One persistent GeckoView: one page key for every tab, so a tab change swaps the session in place.
// 4. (20 Dec 2026, restored 20 Dec second round) The page uses initAndroidView (TLHC), not initExpensiveAndroidView.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  final engine = _read(
    'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
  );
  final screen = _read('lib/screens/browser_screen.dart');
  final shell = _read('lib/screens/browser_shell.dart');
  final page = _read('lib/widgets/gecko_page.dart');

  group('GeckoView backend (TextureView, restored 20 Dec 2026)', () {
    test('the view is created with the TextureView backend', () {
      expect(
        engine,
        contains('setViewBackend(GeckoView.BACKEND_TEXTURE_VIEW)'),
      );
    });

    test(
      'the backend is set when the view is created, before any setSession',
      () {
        final backend = engine.indexOf(
          'setViewBackend(GeckoView.BACKEND_TEXTURE_VIEW)',
        );
        final firstSession = engine.indexOf('view.setSession(page.session)');
        expect(backend, greaterThan(0));
        expect(firstSession, greaterThan(backend));
      },
    );
  });

  group('no curtain over the page', () {
    test('the view is covered (transparent) until the first paint, right after setSession (20 Dec 2026 second round)', () {
      final session = engine.indexOf('view.setSession(page.session)');
      final cover = engine.indexOf(
        'view.coverUntilFirstPaint(android.graphics.Color.TRANSPARENT)',
      );
      expect(session, greaterThan(0));
      expect(cover, greaterThan(session));
    });

    test('no first-paint flag or first_paint event is left', () {
      expect(engine, isNot(contains('hasFirstPaint')));
      expect(engine, isNot(contains('first_paint')));
    });

    test('the first-paint cover widget is gone', () {
      expect(File('lib/widgets/first_paint_cover.dart').existsSync(), isFalse);
    });

    test(
      'the browser screen shows the page at once, with no cover or skeleton',
      () {
        expect(screen, isNot(contains('FirstPaintCover')));
        // 21 Dec 2026: the skeleton is allowed only as the Home-transition cover (one use, with its key).
        expect(RegExp(r'PageSkeleton').allMatches(screen).length, 1);
        expect(
          screen.replaceAll(RegExp(r'\s+'), ' '),
          contains("ValueKey( 'home-transition-overlay', )"),
        );
        expect(screen, isNot(contains('awaitingPaint')));
        expect(screen, isNot(contains('_trackFirstPaint')));
        expect(screen, contains('final Widget web = page;'));
        expect(
          screen.replaceAll(RegExp(r'\s+'), ' '),
          contains(
            'if (err == null) { return tab.isSlow ? _withSlowBanner(web, tab, manager) : web; }',
          ),
        );
      },
    );

    test('the address pill keeps its 2 dp progress bar (SmoothProgressBar)', () {
      expect(screen, contains('SmoothProgressBar('));
      final bar = _read('lib/widgets/smooth_progress_bar.dart');
      expect(bar, contains('this.minHeight = 2,'));
      expect(bar, contains('minHeight: widget.minHeight,'));
    });
  });

  group('one persistent GeckoView', () {
    test('every tab uses the same page key, so the platform view is kept', () {
      expect(shell, contains("key: const ValueKey('browser_page'),"));
      expect(shell, isNot(contains(r"ValueKey('browser_${webTab.id}')")));
    });

    test('Home is an opaque layer above the page, not a rebuild of it (20 Dec 2026: Stack, not IndexedStack)', () {
      expect(shell, isNot(contains('IndexedStack(')));
      expect(shell, contains('ignoring: !showHome'));
      expect(shell, contains('parked: showHome,'));
    });
  });

  group('composition (restored 20 Dec 2026: TLHC initAndroidView)', () {
    test('the page uses initAndroidView, not initExpensiveAndroidView', () {
      expect(page, contains('PlatformViewsService.initAndroidView('));
      expect(page, isNot(contains('initExpensiveAndroidView(')));
    });
  });
}
