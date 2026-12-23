import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Gesture suite (16 Dec 2026), part 1: URL bar gestures and pull-to-refresh. Runs from the project root.
void main() {
  final browser = File('lib/screens/browser_screen.dart').readAsStringSync();
  final gecko = File(
    'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
  ).readAsStringSync();

  test('URL bar: tab swipe commits past 28% width or on a same-direction '
      'flick above 350 px/s (19 Dec 2026 animation P0; was 60 dp / any '
      'velocity sign)', () {
    expect(browser, contains('tabSwipeShouldCommit('));
    expect(browser, isNot(contains('dx.abs() > 60')));
  });

  test('URL bar: vertical drag opens the tab grid (down on a top bar, up on a bottom bar)', () {
    final start = browser.indexOf('onVerticalDragEnd: (details) {');
    expect(start, greaterThan(0));
    final body = browser.substring(start, browser.indexOf('},', start));
    expect(body, contains('AddressBarPosition.bottom'));
    expect(body, contains('v < -300'));
    expect(body, contains('v > 300'));
    expect(body, contains('widget.onOpenTabGrid();'));
  });

  test(
    'URL bar: double-tap selects all text, also while the field is editing',
    () {
      // A Listener sees pointer events without entering the gesture arena, so it works inside the TextField.
      expect(browser, contains('onPointerDown: _onPillPointerDown,'));
      expect(browser, contains('onPointerUp: _onPillPointerUp,'));
      expect(browser, contains('void _selectAllOmnibox()'));
      // Whitespace is collapsed, so the check does not depend on how dart format wraps the call.
      expect(
        browser.replaceAll(RegExp(r'\s+'), ' '),
        contains(
          'TextSelection( baseOffset: 0, extentOffset: _urlController.text.length, )',
        ),
      );
    },
  );

  test('pull-to-refresh only at the top of the page (scrollY == 0 from the scroll events)', () {
    // Scrolled page, non-web page, or no page: the child is reported as
    // able to scroll up, so SwipeRefreshLayout never intercepts the
    // scroll-back-up gesture.
    expect(gecko, contains('page == null || !page.pullToRefreshActive() || page.lastScrollY > 0'));
    expect(gecko, contains('setOnRefreshListener'));
    // The refresh listener re-checks the same gate instead of reloading
    // whatever happens to be shown.
    expect(
      gecko,
      contains('page != null && page.pullToRefreshActive() && page.lastScrollY <= 0'),
    );
  });

  test('pull-to-refresh is disabled on moz-extension:/about: pages', () {
    // Extension settings (uBlock Origin) scroll inside their own
    // container, so the main-frame scroll position stayed 0 and every
    // scroll back up triggered a refresh. Only http/https may pull.
    expect(gecko, contains('fun isPullToRefreshUrl(url: String): Boolean'));
    expect(gecko, contains('return scheme == "http" || scheme == "https"'));
    expect(
      gecko,
      contains('pullToRefreshEnabled && isPullToRefreshUrl(ptrPageUrl)'),
    );
    // The gate is applied when a page is shown, when the setting changes,
    // and on every location change (including about:blank, which the
    // address bar ignores but the gate must not).
    expect(gecko, contains('refresher.isEnabled = page.pullToRefreshActive()'));
    expect(gecko, contains('notePtrLocation(url)'));
    expect(gecko, isNot(contains('refresher.isEnabled = page.pullToRefreshEnabled')));
    expect(gecko, isNot(contains('surface?.refresher?.isEnabled = enabled')));
  });

  test('a new document resets the scroll position for the gate', () {
    // Otherwise the previous page's scroll position either blocks
    // pull-to-refresh at the new page's top or lets it fire mid-page.
    // Hash/pushState changes keep the position.
    expect(
      gecko,
      contains("previous.substringBefore('#') != currentUrl.substringBefore('#')"),
    );
    final pageStart = gecko.indexOf('override fun onPageStart');
    expect(pageStart, greaterThan(0));
    expect(gecko.substring(pageStart, pageStart + 1600), contains('lastScrollY = 0'));
  });
}
