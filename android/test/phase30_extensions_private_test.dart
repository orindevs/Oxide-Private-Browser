// Extensions in private tabs (14 Dec 2026). uBlock and user add-ons follow one switch, on by default.
// Onion tabs use Gecko private mode, so the same switch covers them. There is no separate Tor switch
// (owner decision), and uBlock keeps its Tor-running schedule (D13).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const kotlin = 'android/app/src/main/kotlin/org/oxide/browser';

  test(
    'the switch is saved natively and loaded before any extension is installed',
    () {
      final kt = File('$kotlin/AddonManager.kt').readAsStringSync();
      expect(kt, contains('private const val KEY_PRIVATE = "private_allowed"'));
      expect(kt, contains('var privateAllowed: Boolean = true'));
      expect(kt, contains('fun loadPrefs(context: Context)'));
      final engine = File('$kotlin/GeckoEngine.kt').readAsStringSync();
      final load = engine.indexOf(
        'AddonManager.loadPrefs(context.applicationContext)',
      );
      // 20 Dec 2026: uBlock's install is deferred to the first page stop (installAfterFirstPage); it still follows the load.
      final install = engine.indexOf(
        'UBlockExtension.installAfterFirstPage(it)',
      );
      expect(load, greaterThan(0));
      expect(load, lessThan(engine.indexOf('EngineMigration.runOnce')));
      expect(install, greaterThan(load));
    },
  );

  test('a new add-on follows the switch, not a fixed false', () {
    final kt = File('$kotlin/AddonManager.kt').readAsStringSync();
    expect(kt, contains('applyPrivate(runtime, extension)'));
    expect(
      kt,
      contains('privateAllowed && privateChoice(id)'),
    ); // 21 Dec 2026: per-extension default is on for uBlock only
    expect(
      kt,
      isNot(contains('setAllowedInPrivateBrowsing(extension, false)')),
    );
  });

  test('the switch applies to every user extension, uBlock included, and skips built-ins', () {
    final kt = File('$kotlin/AddonManager.kt').readAsStringSync();
    final body = kt.substring(
      kt.indexOf('fun applyPrivateToAll'),
      kt.indexOf('fun applyPrivate('),
    );
    // OX-129: only genuine built-ins are skipped; a spoofed oxide-* user
    // extension is governed by the switch like any other user extension.
    expect(body, contains('filter { !it.isBuiltIn }'));
    expect(body, isNot(contains('isOxideInternal')));
    expect(body, contains('applyPrivate(runtime, ext)'));
  });

  test('uBlock on Tor is unchanged: the Tor-running schedule only, no switch for Tor', () {
    final ub = File('$kotlin/UBlockExtension.kt').readAsStringSync();
    expect(
      ub,
      isNot(contains('if (torActive) {')),
    ); // 21 Dec 2026: uBlock is not paused for Tor
    expect(ub, contains('controller.enable(ext, SOURCE_APP)'));
    expect(ub, isNot(contains('torTabsOpen')));
    expect(ub, isNot(contains('ExtensionAccess')));
  });

  test('the bridge exposes the switch', () {
    final bridge = File('$kotlin/AddonBridge.kt').readAsStringSync();
    expect(bridge, contains('"privateAllowed" ->'));
    expect(bridge, contains('"setPrivateAllowed" ->'));
    expect(bridge, contains('AddonManager.setPrivateAllowed(\n'));
  });

  test(
    'the Extensions screen has one private-tabs switch and no old wording',
    () {
      final src = File('lib/screens/extensions_screen.dart').readAsStringSync();
      expect(src, contains('Extensions in private tabs'));
      expect(src, contains('AddonService.setPrivateAllowed(on)'));
      expect(src, isNot(contains('never run in private')));
      expect(src, isNot(contains('off in private and onion tabs')));
      final svc = File('lib/services/addon_service.dart').readAsStringSync();
      expect(svc, contains("invokeMethod<bool>('setPrivateAllowed'"));
      expect(svc, contains("invokeMethod<bool>('privateAllowed')"));
    },
  );
}
