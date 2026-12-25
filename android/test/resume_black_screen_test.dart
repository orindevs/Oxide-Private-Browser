// Resume black screen: open a site, minimize with Home, reopen -> black
// page even though tabs/sessions stayed alive. Backgrounding destroys
// the TextureView surface; the old resume path called show(samePage)
// (early-return) + invalidate(), neither of which recreates Gecko's
// compositor surface. Native behaviour is pinned here; the live check
// is emulator/device Home -> reopen with a page open.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _kotlin = 'android/app/src/main/kotlin/org/oxide/browser';

String _read(String path) => File(path).readAsStringSync();

void main() {
  test('GeckoSurface.resume re-activates and requests a new surface', () {
    final src = _read('$_kotlin/GeckoEngine.kt');
    final start = src.indexOf('fun resume(focused: Boolean, force: Boolean = false)');
    expect(start, greaterThan(0));
    final body = src.substring(start, src.indexOf('fun repaint', start));
    expect(body, contains('page.session.setActive(true)'));
    expect(body, contains('page.session.setFocused(this.focused)'));
    expect(body, contains('view.requestNewSurface()'));
    // No reload: the existing page/scroll/history must survive resume.
    expect(body, isNot(contains('.reload()')));
    expect(body, isNot(contains('loadUri')));
  });

  test('re-attaching the view with a bound page resumes it', () {
    final src = _read('$_kotlin/GeckoEngine.kt');
    expect(src, contains('addOnAttachStateChangeListener'));
    expect(src, contains('if (current != null) resume(focused)'));
  });

  test('same-page show keeps the session active', () {
    final src = _read('$_kotlin/GeckoEngine.kt');
    final i = src.indexOf('if (old === page)');
    expect(i, greaterThan(0));
    final body = src.substring(i, src.indexOf('return', i));
    expect(body, contains('page?.session?.setActive(true)'));
  });

  test('bridge resume and re-activate go through resume(), not show()', () {
    final src = _read('$_kotlin/GeckoPageBridge.kt');
    expect(src, contains('if (s.current === page) s.resume(focused = true)'));
    expect(
      src,
      contains('s.resume(focused = !secondary, force = true)'),
    );
    expect(src, contains('secondary.resume(focused = false)'));
    // A live surface with nothing bound still rebinds the active tab.
    expect(src, isNot(contains('s.current == null')));
  });

  test('Dart re-shows the tab on resume and clears back preview', () {
    final page = _read('lib/widgets/gecko_page.dart');
    expect(page, contains('didChangeAppLifecycleState'));
    expect(page, contains('state == AppLifecycleState.resumed'));
    final shell = _read('lib/screens/browser_shell.dart');
    final i = shell.indexOf('void didChangeAppLifecycleState');
    final body = shell.substring(i, i + 1600);
    expect(body, contains('rootBackPreview.value = null'));
    expect(body, contains('_backGestureAction = null'));
  });

  test('resume recovery is staged and focus-gain rebinds', () {
    final src = _read('$_kotlin/GeckoEngine.kt');
    final start = src.indexOf('fun resume(focused: Boolean, force: Boolean = false)');
    final body = src.substring(start, src.indexOf('fun repaint', start));
    // Early requestNewSurface can be dropped before the surface exists;
    // stages span the surface-return window, superseded by generation.
    expect(body, contains('longArrayOf(0L, 120L, 350L, 800L)'));
    expect(body, contains('generation != resumeGeneration'));
    expect(body, contains('!force && now - lastResumeAtMs < 900L'));
    expect(body, contains('force: Boolean = false'));
    expect(body, isNot(contains('.reload()')));
    final main = _read('$_kotlin/MainActivity.kt');
    expect(main, contains('onWindowFocusChanged'));
    expect(main, contains('if (hasFocus) GeckoPageBridge.onActivityResume'));
  });

  test('snapshot cover armed on background, faded after resume', () {
    final page = _read('lib/widgets/gecko_page.dart');
    expect(page, contains('AppLifecycleState.paused'));
    expect(page, contains('ThumbnailStore.bytesFor(widget.tabId)'));
    // Private/Tor never show a snapshot cover.
    expect(page, contains('(widget.isPrivate || widget.isTor)'));
    expect(page, contains('const PageSkeleton()'));
    expect(page, isNot(contains('Duration(milliseconds: 3000)')));
    expect(page, contains('Duration(milliseconds: 1200)'));
    expect(page, contains("case 'painted':"));
    expect(page, contains('_resumeCoverAwaitingPaint'));
    expect(page, contains('ThumbnailStore.revision.addListener'));
    expect(page, contains('_seenPage'));
    final shell = _read('lib/screens/browser_shell.dart');
    expect(shell, contains('Fresh snapshot for the resume cover'));
  });

  test('native painted probe ends recovery, standard tabs only', () {
    final src = _read('$_kotlin/GeckoEngine.kt');
    expect(src, contains('fun probePainted'));
    expect(src, contains('view.capturePixels()'));
    expect(src, contains('page.notePainted()'));
    final i = src.indexOf('fun probePainted');
    final body = src.substring(i, src.indexOf('fun repaint', i));
    expect(body, contains('if (page.isolated()) return'));
    expect(body, contains('bmp.recycle()'));
  });

  test('return from phone Home does not re-activate a shown tab', () {
    final page = _read('lib/widgets/gecko_page.dart');
    // Dart only re-shows when a show was deferred while backgrounded
    // or the tab was never confirmed shown; a plain Home return
    // touches no session (native rebind repaints it).
    expect(page, contains('_showDeferred'));
    expect(page, contains('if (!force && !_showDeferred && _shownTabId == tabId) return;'));
    expect(page, contains('activation == GeckoActivation.shown'));
    // A recreated platform view still forces a rebind.
    expect(page, contains('_showTab(force: true)'));
  });

  test('native resume probes before tearing the surface down', () {
    final src = _read('$_kotlin/GeckoEngine.kt');
    final start = src.indexOf('fun resume(focused: Boolean, force: Boolean = false)');
    final body = src.substring(start, src.indexOf('fun repaint', start));
    // Stage 0 re-activates + probes only (standard tabs); a fresh
    // surface is requested later only if no frame came back.
    expect(body, contains('(page.isolated() || delayMs > 0L)'));
    expect(body, contains('probePainted(page, generation, delayMs)'));
  });

  test('platform-view disposal detaches without deactivating', () {
    final src = _read('$_kotlin/GeckoEngine.kt');
    final i = src.indexOf('override fun dispose()');
    final body = src.substring(i, src.indexOf('fun disposeForActivityDestroy', i));
    expect(body, contains('detachCurrent()'));
    expect(body, isNot(contains('show(null)')));
    final detach = src.substring(src.indexOf('private fun detachCurrent()'));
    expect(detach, contains('view.releaseSession()'));
    expect(detach.substring(0, 600), isNot(contains('setActive(false)')));
    // Activity teardown still deactivates; factory transfers the page.
    final bridge = _read('$_kotlin/GeckoPageBridge.kt');
    expect(bridge, contains('disposeForActivityDestroy()'));
    expect(bridge, contains('transferred = transferred'));
    expect(src, contains('if (!transferred) view.coverUntilFirstPaint'));
  });

  test('snapshot captured on inactive, kept within 5s', () {
    final shell = _read('lib/screens/browser_shell.dart');
    expect(shell, contains('AppLifecycleState.inactive'));
    expect(shell, contains('maxAge: const Duration(seconds: 5)'));
  });

  test('share chooser return recovers surface (inactive + explicit)', () {
    final page = _read('lib/widgets/gecko_page.dart');
    // Translucent chooser may only send inactive, never paused.
    expect(page, contains('state == AppLifecycleState.inactive'));
    final screen = _read('lib/screens/browser_screen.dart');
    expect(screen, contains('_shareUrlAndRecoverSurface'));
    expect(screen, contains('GeckoPageChannel.activate(tab.id)'));
    final bridge = _read('$_kotlin/GeckoPageBridge.kt');
    expect(bridge, contains('force = true'));
  });
}
