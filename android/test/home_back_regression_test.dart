// 21 Dec 2026: Home resets history, so Back goes Home, not to the page before Home.
// Regression: Site A -> Home -> Site B -> Back used to return to Site A, because GeckoView kept A in session history.
// Part 1 is provider logic only (no GeckoView, mocked-free). Part 2 pins the native purge and the uBlock install paths.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:oxide_browser/state/browser_provider.dart';

String _read(String path) => File(path).readAsStringSync();

String _body(String src, String startMarker, String endMarker) {
  final a = src.indexOf(startMarker);
  expect(a, isNot(-1), reason: 'missing $startMarker');
  final b = src.indexOf(endMarker, a + startMarker.length);
  expect(b, isNot(-1), reason: 'missing $endMarker');
  return src.substring(a, b);
}

void main() {
  group('Back after Home (Dart state, native events simulated)', () {
    test('Site A -> Home -> Site B -> Back goes Home, not Site A', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(browserProvider.notifier);

      // 1. Site A loads from a new tab. Native reports no history behind it.
      n.navigateActive('https://site-a.example/');
      final id = c.read(browserProvider).activeTab!.id;
      n.updateTabFromWebView(id, url: 'https://site-a.example/', isLoading: false, progress: 1.0, canGoBack: false);
      expect(c.read(browserProvider).activeTab!.canGoBack, isFalse);

      // 2. Home. Dart clears the tab; native resets its history and reports nothing to go back to.
      n.goHomeActive();
      expect(c.read(browserProvider).activeTab!.url, 'oxide://newtab');
      expect(c.read(browserProvider).activeTab!.canGoBack, isFalse);

      // 3. Site B loads. Native history was purged, so the nav_state after load is canBack false.
      n.navigateActive('https://site-b.example/');
      n.updateTabFromWebView(id, url: 'https://site-b.example/', isLoading: false, progress: 1.0, canGoBack: false);
      final tab = c.read(browserProvider).activeTab!;
      expect(tab.url, 'https://site-b.example/');
      // 4. Back: the shell only asks GeckoView to go back when canGoBack is true. False means Home (browser_shell).
      expect(tab.canGoBack, isFalse, reason: 'Back must not have a step back to Site A');
    });

    test('a stale canBack from before Home is what would send Back to Site A', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(browserProvider.notifier);
      n.navigateActive('https://site-a.example/');
      final id = c.read(browserProvider).activeTab!.id;
      n.updateTabFromWebView(id, url: 'https://site-a.example/', isLoading: false, progress: 1.0, canGoBack: false);
      n.goHomeActive();
      n.navigateActive('https://site-b.example/');
      // Without the native purge, GeckoView would still report canBack true here.
      n.updateTabFromWebView(id, url: 'https://site-b.example/', isLoading: false, progress: 1.0, canGoBack: true);
      expect(c.read(browserProvider).activeTab!.canGoBack, isTrue);
    });
  });

  group('Home resets native history (source pins)', () {
    const dir = 'android/app/src/main/kotlin/org/oxide/browser';

    test('GeckoPageView.resetForHome stops, purges history and sets the replace flag', () {
      final src = _read('$dir/GeckoEngine.kt');
      final body = _body(src, 'fun resetForHome()', 'fun stop() {');
      expect(body, contains('session.stop()'));
      expect(body, contains('session.purgeHistory()'));
      expect(body, contains('replaceNextHistory = true'));
      expect(body, contains('historyUrls = emptyList()'));
      expect(body, contains('historyIndex = -1'));
      expect(body, contains('"canBack" to false'));
      expect(body, contains('"canForward" to false'));
    });

    test('the next address after Home replaces the history entry', () {
      final src = _read('$dir/GeckoEngine.kt');
      final body = _body(src, 'private fun loadAddress(url: String)', 'private fun flushPendingLoad()');
      expect(body, contains('if (replaceNextHistory)'));
      expect(body, contains('replaceNextHistory = false'));
      expect(body, contains('GeckoSession.Loader().uri(url).flags(GeckoSession.LOAD_FLAGS_REPLACE_HISTORY)'));
      expect(body, contains('session.loadUri(url)'));
    });

    test('a load waiting for the page-script gate is dropped if Home came first', () {
      final src = _read('$dir/GeckoEngine.kt');
      expect(src, contains('generation == homeGeneration && nav == navGeneration) loadAddress(url)'));
      expect(src, contains('homeGeneration++'));
    });

    test('TabManager.goHome resets only this tab page and no longer just stops it', () {
      final src = _read('$dir/TabManager.kt');
      final body = _body(src, 'fun goHome(id: String)', 'fun reportViewFailure(');
      expect(body, contains('tab.page?.resetForHome()'));
      expect(body, isNot(contains('tab.page?.stop()')));
    });
  });

  group('uBlock install paths (source pins)', () {
    const dir = 'android/app/src/main/kotlin/org/oxide/browser';

    test('the startup ensureBuiltIn call on the XPI is gone', () {
      final src = _read('$dir/UBlockExtension.kt');
      expect(src, isNot(contains('webExtensionController.ensureBuiltIn(')));
    });

    test('startup checks list() first; a missing opted-out uBlock settles at once (default-on ensure)', () {
      final src = _read('$dir/UBlockExtension.kt');
      final body = _body(src, '    fun install(runtime: GeckoRuntime) {', '    /**\n     * The user turns uBlock on');
      expect(body, contains('webExtensionController.list()'));
      expect(body, isNot(contains('.install(')));
      expect(body, contains('settle("not installed")'));
    });

    test('a manual toggle installs the AMO file only from installFromToggle (21 Dec 2026)', () {
      final src = _read('$dir/UBlockExtension.kt');
      final body = _body(src, 'fun installFromToggle(', '    private fun installFromStore(');
      expect(body, contains('installFromStore('));
      final helper = _body(src, 'private fun installFromStore(', '    private var waitingRuntime');
      expect(helper, contains('webExtensionController.install(STORE_URL, method)'));
    });

    test('AddonManager.setEnabled installs uBlock only when list() shows it missing and it is turned on', () {
      final src = _read('$dir/AddonManager.kt');
      final body = _body(src, 'fun setEnabled(runtime: GeckoRuntime', 'fun uninstall(');
      expect(body.indexOf('webExtensionController.list()'), isNot(-1));
      expect(body, contains('if (on && id == UBlockExtension.ID) UBlockExtension.installFromToggle(runtime, onDone)'));
    });

    test('Extensions shows a turn-on row when uBlock is not installed', () {
      final src = _read('lib/screens/extensions_screen.dart');
      expect(src, contains('if (!_addons.any((a) => a.id == _ublockId)) _missingUblockCard()'));
      // Round 3 (item 29): the switch and the Try again button share one path, and it runs only on a tap.
      expect(src, contains('onChanged: (on) => _turnOnMissingUblock(on)'));
      expect(src, contains('onPressed: () => _turnOnMissingUblock(true)'));
      expect(src, contains('final state = await retryUblockInstall();'));
    });
  });

  group('Back path (browser_shell)', () {
    test('Back asks GeckoView only when canGoBack is set, otherwise goes Home', () {
      final src = _read('lib/screens/browser_shell.dart');
      expect(src, contains('if (tab.canGoBack) {'));
      expect(src, contains('goHomeActiveTab(ref)'));
    });
  });
}
