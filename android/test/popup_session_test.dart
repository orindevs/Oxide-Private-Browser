// Popup / new-tab crash regression (24 Dec 2026).
//
// Tapping a target=_blank link or a window.open button crashed the whole
// app: GeckoPageView opened its GeckoSession in init, but Gecko asserts
// the session returned from NavigationDelegate.onNewSession is UNOPENED
// ("Must use an unopened GeckoSession instance") and opens it itself.
// Reproduced and re-verified on the Revyl Pixel 7 emulator.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

const _kt = 'android/app/src/main/kotlin/org/oxide/browser';

void main() {
  final tabManager = _read('$_kt/TabManager.kt');
  final engine = _read('$_kt/GeckoEngine.kt');

  test('popup page defers session open to Gecko', () {
    expect(engine, contains('private val deferSessionOpen: Boolean = false'));
    expect(
      engine,
      contains('if (!deferSessionOpen) session.open(GeckoEngine.runtime(context))'),
    );
    expect(tabManager, contains('ensurePage(tab, deferSessionOpen = true)'));
    expect(tabManager, contains('deferSessionOpen = deferSessionOpen'));
  });

  test('Dart adopts the popup only after Gecko can open its session', () {
    expect(tabManager, contains('const val POPUP_ADOPT_DELAY_MS = 350L'));
    expect(tabManager, contains('}, POPUP_ADOPT_DELAY_MS)'));
  });

  test('a popup failure denies the popup instead of crashing', () {
    expect(engine, contains('popup failed'));
    expect(engine, contains('runCatching { session.stop() }'));
  });
}
