import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Static checks on the bundled uBlock Origin (18.4, D13, D16, D17). Runs from the project root.
/// 14 Dec 2026: uBlock was a packaged signed XPI. 21 Dec 2026: it is no longer in the APK. The copy is kept for reference
/// at tools/reference/ and installed from AMO only.
void main() {
  const xpi = 'tools/reference/ublock-origin-1.77.4.xpi';
  const apkCopy = 'android/app/src/main/assets/ublock.xpi';
  const kotlin = 'android/app/src/main/kotlin/org/oxide/browser';

  test(
    'the bundle is the official signed uBlock Origin 1.77.4 XPI (about 6.4 MB)',
    () {
      final f = File(xpi);
      expect(f.existsSync(), isTrue);
      expect(f.lengthSync(), 6414243);
      final bytes = f.readAsBytesSync();
      // A zip file starts with "PK".
      expect(bytes.sublist(0, 2), [0x50, 0x4b]);
      final text = String.fromCharCodes(
        bytes,
      ); // file names in the zip directory are stored as plain text
      expect(text, contains('manifest.json'));
      // Signed build: Mozilla's signature files are inside the XPI.
      expect(text, contains('META-INF/mozilla.rsa'));
    },
  );

  test('the XPI is not packaged in the APK assets (21 Dec 2026)', () {
    expect(File(apkCopy).existsSync(), isFalse);
  });

  test('the old unpacked folder is gone', () {
    expect(
      Directory('android/app/src/main/assets/ublock').existsSync(),
      isFalse,
    );
    expect(
      Directory('android/app/src/main/assets/ublock_origin').existsSync(),
      isFalse,
    );
  });

  test('the Gradle build keeps XPI files uncompressed', () {
    final g = File('android/app/build.gradle').readAsStringSync();
    expect(g, contains("noCompress 'xpi'"));
  });

  test('uBlock is checked with list(), installed from the XPI only if missing, and allowed in private tabs', () {
    final kt = File('$kotlin/UBlockExtension.kt').readAsStringSync();
    // 21 Dec 2026 (extensions round): the bundled XPI is no longer installed. uBlock comes from its AMO file.
    expect(kt, isNot(contains('resource://android/assets/ublock.xpi')));
    expect(
      kt,
      contains(
        'https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi',
      ),
    );
    expect(kt, contains('uBlock0@raymondhill.net'));
    // 21 Dec 2026: the ensureBuiltIn call on the XPI is removed (it only accepts folder URIs). Startup checks list()
    // and reuses an installed copy; a missing copy is installed only by the Extensions toggle.
    expect(kt, isNot(contains('webExtensionController.ensureBuiltIn(')));
    expect(kt, contains('webExtensionController.list()'));
    expect(kt, contains('webExtensionController.install(STORE_URL, method)'));
    expect(kt, contains('INSTALLATION_METHOD_ONBOARDING'));
    expect(kt, contains('AddonManager.applyPrivate(runtime, ext)'));
    expect(kt, isNot(contains('installBuiltIn')));
  });

  test('enable and disable never get source 0 (GeckoView 162 rejects it and the app crashes, 15 Dec 2026)', () {
    final bad = RegExp(r'\.(enable|disable)\([^()]*,\s*0\)');
    for (final f in Directory(
      kotlin,
    ).listSync().whereType<File>().where((f) => f.path.endsWith('.kt'))) {
      expect(
        bad.hasMatch(f.readAsStringSync()),
        isFalse,
        reason: '${f.path} passes 0 as the source',
      );
    }
    final ub = File('$kotlin/UBlockExtension.kt').readAsStringSync();
    expect(ub, contains('private const val SOURCE_APP = 2'));
    expect(ub, contains('controller.enable(ext, SOURCE_APP).accept'));
    // uBlock is never switched off for Tor; the only disable is the
    // explicit opt-out reconcile (default-on), with a valid source.
    expect(ub, contains('webExtensionController.disable(ext, SOURCE_APP)'));
    expect(ub, isNot(contains('beginTor() {\n        torActive = true\n        disable')));
  });

  test('private tabs are allowed on a fresh install and on every later launch (15 Dec 2026)', () {
    final kt = File('$kotlin/UBlockExtension.kt').readAsStringSync();
    // 21 Dec 2026: an installed copy found by list() and a toggle-installed copy both go through useExtension.
    expect(
      kt,
      contains('useExtension(runtime, ext, "found", enableIfDisabled = false)'),
    );
    expect(
      kt,
      contains(
        'useExtension(runtime, ext, "installed", enableIfDisabled = true)',
      ),
    );
    final body = kt.substring(
      kt.indexOf('private fun useExtension'),
      kt.indexOf('/** Called by the app when Tor'),
    );
    expect(body, contains('AddonManager.applyPrivate(runtime, ext)'));
  });

  test('uBlock settles through apply, and page loads no longer wait for it (19 Dec 2026)', () {
    final kt = File('$kotlin/UBlockExtension.kt').readAsStringSync();
    expect(kt, contains('fun whenReady(action: () -> Unit)'));
    expect(
      kt,
      contains('READY_TIMEOUT_MS = 2000L'),
    ); // 19 Dec 2026 (round 2): 5000 -> 2000
    expect(kt, contains('settle("applied")'));
    final pse = File('$kotlin/PageScriptExtension.kt').readAsStringSync();
    // Page loads wait for both page-script extensions to register (restored
    // gating), each bounded by its own READY_TIMEOUT_MS, but never for uBlock.
    expect(pse, contains('rules.whenReady(step)'));
    expect(pse, contains('tweaks.whenReady(step)'));
    expect(pse, isNot(contains('UBlockExtension.whenReady')));
    expect(pse, isNot(contains('gateHandler')));
    expect(pse, contains('fun gate(action: () -> Unit) {'));
    // Every load goes through the gate.
    final ge = File('$kotlin/GeckoEngine.kt').readAsStringSync();
    // 18 Dec 2026: one loadUri, inside loadAddress; both callers gate it.
    expect(RegExp(r'session\.loadUri\(').allMatches(ge).length, 1);
    expect(
      RegExp(
        r'PageScripts\.gate \{ if \((!disposed && )?generation == homeGeneration && nav == navGeneration\) loadAddress',
      ).allMatches(ge).length,
      2,
    );
  });

  test('the install prompt is auto-approved only through a single-use token for that exact ID', () {
    final am = File('$kotlin/AddonManager.kt').readAsStringSync();
    expect(am, contains('consumeAutoApprove(extension.id)?.let { token ->'));
    expect(
      am,
      contains('PermissionPromptResponse(true, token.privateAccess, true)'),
    );
    // Scoped to the install-prompt handler: auto-approval there is token-only.
    // (Elsewhere the ID check only records uBlock's installed/choice state.)
    final promptAt = am.indexOf('onInstallPromptRequest');
    final promptEnd = am.indexOf('override fun onUpdatePromptRequest', promptAt);
    final prompt = am.substring(promptAt, promptEnd > promptAt ? promptEnd : promptAt + 3000);
    expect(prompt, isNot(contains('UBlockExtension.ID')));
  });

  test('the runtime calls warmUp after it is created (14 Dec 2026)', () {
    final ge = File('$kotlin/GeckoEngine.kt').readAsStringSync();
    final create = ge.indexOf('GeckoRuntime.create(');
    final warm = ge.indexOf('it.warmUp()');
    expect(create, greaterThan(0));
    expect(warm, greaterThan(create));
  });

  test('Peter Lowe\'s list is off by default in Oxide\'s own filter list (owner decision)', () {
    final s = File('lib/models/settings_model.dart').readAsStringSync();
    expect(s, contains('this.filterPeterLowe = false'));
  });

  test('About names uBlock Origin, its lists and the EasyList licence', () {
    final s = File('lib/screens/settings_screen.dart').readAsStringSync();
    expect(s, contains("'uBlock Origin 1.77.4'"));
    expect(s, contains('Raymond Hill'));
    expect(s, contains('easylist.to'));
    expect(s, contains('GNU GPL-3.0'));
  });
}
