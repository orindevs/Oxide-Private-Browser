import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 22 Dec 2026: "Add to Oxide" on addons.mozilla.org. Pins the built-in's scope and registration.
/// Installed state: an installed add-on reads "Remove from Oxide" (or
/// "Installed in Oxide" when not removable) and Remove actually uninstalls,
/// via background.js -> AmoBrandExtension -> AddonManager.uninstall.
/// The behaviour on a real AMO page is not tested here (no device or live page in this sandbox);
/// tools/amo_brand_check.js covers the content-script state logic in node.
void main() {
  const dir = 'android/app/src/main/assets/oxide_amo_brand';

  test(
    'manifest: MV2, AMO permission, native messaging, AMO host access only',
    () {
      final m = jsonDecode(
        File('$dir/manifest.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(m['manifest_version'], 2);
      expect(
        m['browser_specific_settings']['gecko']['id'],
        'oxide-amo-brand@oxide.browser',
      );
      // geckoViewAddons is load-bearing: without it Gecko routes the
      // background's connectNative to the desktop native-manifest path,
      // which throws on Android, and installed state never arrives (v41).
      expect(m['permissions'], [
        'mozillaAddons',
        'geckoViewAddons',
        'nativeMessaging',
        'https://addons.mozilla.org/*',
      ]);
      expect(
        m['background'],
        {
          'scripts': ['background.js'],
        },
        reason:
            'background owns the native port (content scripts cannot on GeckoView)',
      );
      expect(m['incognito'], 'not_allowed');
      expect(m.containsKey('host_permissions'), isFalse);
      final cs = m['content_scripts'] as List;
      expect(cs, hasLength(1));
      final script = cs.single as Map<String, dynamic>;
      expect(script['matches'], ['https://addons.mozilla.org/*']);
      expect(script['run_at'], 'document_idle');
      expect(script['all_frames'], isFalse);
      expect(script['js'], ['amo_brand.js']);
    },
  );

  test(
    'content script: brands text, shows installed state, never HTML',
    () {
      final src = File('$dir/amo_brand.js').readAsStringSync();
      final code = src
          .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
          .replaceAll(RegExp(r'//.*'), '');
      expect(code.contains('innerHTML'), isFalse);
      expect(code.contains('outerHTML'), isFalse);
      expect(code.contains('removeAttribute'), isFalse);
      expect(code.contains('"Add to Firefox", "Add to Oxide"'), isTrue);
      expect(
        code.contains('"Remove from Firefox", "Remove from Oxide"'),
        isTrue,
      );
      expect(code.contains('"Only with Firefox", "Works in Oxide"'), isTrue);
      expect(code.contains('"aria-label", "title"'), isTrue);
      expect(code.contains('MutationObserver'), isTrue);
      expect(
        code.contains('characterData: true'),
        isTrue,
        reason: 'React text updates must be re-branded',
      );
      // Installed state: slug (firefox AND android storefront paths) ->
      // background resolves the guid -> app check for that one ID. The
      // content script itself never fetches: its fetch is subject to the
      // page CSP and Shield/uBlock page rules (v41b).
      expect(code.contains('slugFromPath'), isTrue);
      expect(code.contains('(?:firefox|android)'), isTrue);
      expect(code.contains('/api/v5/addons/addon/'), isFalse);
      expect(code.contains('fetch('), isFalse);
      expect(code.contains('"amoState"'), isTrue);
      expect(code.contains('"amoRemove"'), isTrue);
      expect(code.contains('Remove from Oxide'), isTrue);
      expect(code.contains('Installed in Oxide'), isTrue);
      expect(
        code.contains('browser.runtime.connect({ name: "oxide-amo-brand-tab" })'),
        isTrue,
        reason: 'content script talks to its background, never native directly',
      );
      expect(
        code.contains('connectNative'),
        isFalse,
        reason: 'a content-script native port never connects on GeckoView',
      );
    },
  );

  test('background: relays only whitelisted requests from AMO standard tabs', () {
    final src = File('$dir/background.js').readAsStringSync();
    expect(src.contains('connectNative("oxide_amo_brand")'), isTrue);
    expect(src.contains('oxide-amo-brand-tab'), isTrue);
    expect(src.contains('amoState: true, amoRemove: true'), isTrue);
    expect(src.contains('tab.incognito === true'), isTrue);
    expect(src.contains('addons.mozilla.org'), isTrue);
    expect(src.contains('validAddonId'), isTrue);
    expect(src.contains('amoDiag'), isTrue);
    // Guid resolution lives in the background (extension fetch with the
    // AMO host permission, outside page CSP).
    expect(src.contains('/api/v5/addons/addon/'), isTrue);
    expect(src.contains('guidFromApi'), isTrue);
    expect(src.contains('validSlug'), isTrue);
    expect(
      src.contains('browser.runtime.onConnect.addListener(onContentConnect)'),
      isTrue,
      reason: 'relay registers even if connectNative is unavailable',
    );
  });

  test('registration: AmoBrandExtension uses installBuiltIn and GeckoEngine starts it', () {
    final kt = File(
      'android/app/src/main/kotlin/org/oxide/browser/AmoBrandExtension.kt',
    ).readAsStringSync();
    expect(kt.contains('installBuiltIn(INSTALL_URI)'), isTrue);
    expect(kt.contains('resource://android/assets/oxide_amo_brand/'), isTrue);
    expect(kt.contains('ensureBuiltIn'), isFalse);
    expect(
      kt.contains(
        'AddonManager.restrictBuiltInFromPrivate(runtime, extension, "oxide_amo_brand")',
      ),
      isTrue,
    );
    // Installed-state bridge: one ID checked against the engine list,
    // removal through AddonManager (refuses built-ins and bundled uBlock).
    expect(kt.contains('extension.setMessageDelegate'), isTrue);
    expect(kt.contains('"amoState"'), isTrue);
    expect(kt.contains('"amoRemove"'), isTrue);
    expect(kt.contains('firstOrNull { it.id == id }'), isTrue);
    expect(kt.contains('AddonManager.uninstall(rt, id)'), isTrue);
    expect(kt.contains('AddonManager.isBundled(id)'), isTrue);
    expect(kt.contains('validAddonId'), isTrue);
    // Stage diagnostics must reach logcat: DebugLog never does (v41b).
    expect(kt.contains('Log.i(TAG'), isTrue);
    expect(kt.contains('"OxideAmo"'), isTrue);
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    expect(engine.contains('AmoBrandExtension.install(it)'), isTrue);
    // Registered in the runtime-creation block, next to the other built-ins, not on a page-load path.
    expect(
      engine.indexOf('AmoBrandExtension.install(it)'),
      greaterThan(engine.indexOf('PageScripts.tweaks.install(it)')),
    );
  });

  test('restrictedDomains is never written by the app (no global change to extension blocking)', () {
    final hits = <String>[];
    for (final root in ['android', 'lib']) {
      for (final f in Directory(
        root,
      ).listSync(recursive: true).whereType<File>()) {
        final p = f.path;
        if (p.contains('/build/') || p.endsWith('.png') || p.endsWith('.xpi')) {
          continue;
        }
        if (!(p.endsWith('.kt') ||
            p.endsWith('.dart') ||
            p.endsWith('.js') ||
            p.endsWith('.json') ||
            p.endsWith('.xml'))) {
          continue;
        }
        if (f.readAsStringSync().contains('restrictedDomains')) hits.add(p);
      }
    }
    expect(
      hits,
      isEmpty,
      reason: 'restrictedDomains must not be modified: $hits',
    );
  });

  test(
    'node check of the content script passes (skipped where node is absent)',
    () {
      final node = Process.runSync('which', ['node']);
      if (node.exitCode != 0) {
        markTestSkipped('node not installed');
        return;
      }
      final r = Process.runSync('node', ['tools/amo_brand_check.js']);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      expect(r.stdout.toString().contains('0 failed'), isTrue);
    },
  );
}
