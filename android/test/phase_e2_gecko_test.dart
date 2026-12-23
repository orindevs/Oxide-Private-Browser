// Engine plan E2: Dart side of the GeckoView page. The switch is off, so these tests check the
// channel contract only; no platform view is created.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/gecko_engine.dart';
import 'package:oxide_browser/services/addon_service.dart';
import 'package:oxide_browser/services/youtube_ad_script.dart';

void main() {
  _torRouteChecks();
  _e4PrintChecks();
  _e8AddonChecks();
  _e5ReaderChecks();
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(
      const MethodChannel('org.oxide.browser/gecko'),
      null,
    );
    messenger.setMockStreamHandler(
      const EventChannel('org.oxide.browser/gecko_events'),
      null,
    );
  });

  test(
    'the Dart generator is the only YouTube pruning script; oxide_core is gone',
    () {
      // The bundled oxide_core extension was deleted: the script is generated
      // in Dart and pushed through the page-rules extension, so there is no
      // shipped copy left to drift from the generator.
      expect(
        Directory('android/app/src/main/assets/oxide_core').existsSync(),
        isFalse,
      );
      final script = youtubeAdScriptFor(
        level: ShieldLevel.standard,
        shieldOffHosts: <String>{},
      );
      expect(script, contains('youtube'));
      expect(script, contains('adPlacements'));
      expect(
        youtubeAdScriptFor(
          level: ShieldLevel.disabled,
          shieldOffHosts: <String>{},
        ),
        isEmpty,
        reason: 'Shields off means no pruning script',
      );
      final off = youtubeAdScriptFor(
        level: ShieldLevel.standard,
        shieldOffHosts: {'www.youtube.com'},
      );
      expect(
        off,
        contains('www.youtube.com'),
        reason: 'Shields-off hosts are baked into the script',
      );
    },
  );

  test('there is no engine switch left: GeckoView is the only engine (12.25, 12.27)', () {
    final gecko = File('lib/services/gecko_engine.dart').readAsStringSync();
    expect(gecko.contains('kGeckoEngineEnabled'), isFalse);
    final kt = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    expect(kt.contains('const val ENABLED'), isFalse);
  });

  test('load sends the tab id and the address', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(
      const MethodChannel('org.oxide.browser/gecko'),
      (call) async {
        calls.add(call);
        return null;
      },
    );

    await GeckoPageChannel.load('tab-1', 'https://example.com/');

    expect(calls.single.method, 'load');
    expect(calls.single.arguments, {
      'tabId': 'tab-1',
      'url': 'https://example.com/',
    });
  });

  test('reload, back, forward and close each send only the tab id', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(
      const MethodChannel('org.oxide.browser/gecko'),
      (call) async {
        calls.add(call);
        return null;
      },
    );

    await GeckoPageChannel.reload('tab-2');
    await GeckoPageChannel.back('tab-2');
    await GeckoPageChannel.forward('tab-2');
    await GeckoPageChannel.close('tab-2');

    expect(calls.map((c) => c.method).toList(), [
      'reload',
      'back',
      'forward',
      'close',
    ]);
    for (final call in calls) {
      expect(call.arguments, {'tabId': 'tab-2'});
    }
  });

  test('events are delivered only for the tab they belong to', () async {
    messenger.setMockStreamHandler(
      const EventChannel('org.oxide.browser/gecko_events'),
      MockStreamHandler.inline(
        onListen: (arguments, sink) {
          sink.success({
            'tabId': 'tab-a',
            'type': 'url',
            'url': 'https://a.example/',
          });
          sink.success({
            'tabId': 'tab-b',
            'type': 'url',
            'url': 'https://b.example/',
          });
          sink.success({'tabId': 'tab-a', 'type': 'stop', 'ok': true});
          sink.endOfStream();
        },
      ),
    );

    final events = await GeckoPageChannel.eventsFor('tab-a').toList();

    expect(events.length, 2);
    expect(events[0].type, 'url');
    expect(events[0].url, 'https://a.example/');
    expect(events[1].type, 'stop');
    expect(events[1].ok, isTrue);
    expect(events.every((e) => e.tabId == 'tab-a'), isTrue);
  });

  test('page events become tab updates in the WebView shape', () async {
    messenger.setMockStreamHandler(
      const EventChannel('org.oxide.browser/gecko_events'),
      MockStreamHandler.inline(
        onListen: (arguments, sink) {
          sink.success({
            'tabId': 'tab-c',
            'type': 'start',
            'url': 'https://c.example/',
          });
          sink.success({
            'tabId': 'tab-d',
            'type': 'url',
            'url': 'https://other.example/',
          });
          sink.success({
            'tabId': 'tab-c',
            'type': 'url',
            'url': 'https://c.example/page',
          });
          sink.success({'tabId': 'tab-c', 'type': 'stop', 'ok': true});
          sink.endOfStream();
        },
      ),
    );

    final updates = await GeckoPageChannel.updatesFor('tab-c').toList();

    expect(updates.length, 3);
    expect(updates[0].isLoading, isTrue);
    expect(
      updates[0].progress,
      0.05,
    ); // 20 Dec 2026: a start reports 0.05, not 0
    expect(updates[1].url, 'https://c.example/page');
    expect(updates[1].isLoading, isNull);
    expect(updates[2].isLoading, isFalse);
    expect(updates[2].progress, 1.0);
  });

  test('stop, find, clear find and desktop send the right arguments', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(
      const MethodChannel('org.oxide.browser/gecko'),
      (call) async {
        calls.add(call);
        return null;
      },
    );

    await GeckoPageChannel.stop('tab-5');
    await GeckoPageChannel.find('tab-5', 'needle');
    await GeckoPageChannel.clearFind('tab-5');
    await GeckoPageChannel.setDesktop('tab-5', true);

    expect(calls.map((c) => c.method).toList(), [
      'stop',
      'find',
      'clearFind',
      'setDesktop',
    ]);
    // OX-182: find now also sends the backwards flag (default false).
    expect(calls[1].arguments, {
      'tabId': 'tab-5',
      'query': 'needle',
      'backwards': false,
    });
    expect(calls[3].arguments, {'tabId': 'tab-5', 'on': true, 'reload': true});
  });

  test('download file names come from the link, with a safe default', () {
    expect(
      geckoFileNameFor('https://files.example/a/report%20final.pdf'),
      'report final.pdf',
    );
    expect(geckoFileNameFor('https://files.example/'), 'download');
    expect(geckoFileNameFor('not a url'), 'download');
    expect(geckoFileNameFor('https://files.example/bad%ZZ.zip'), 'bad%ZZ.zip');
  });

  test('error categories give the same wording as the WebView error card', () {
    expect(
      geckoErrorMessage('host'),
      "The site's address could not be found. Check the spelling or your connection.",
    );
    expect(
      geckoErrorMessage('network'),
      'The site did not respond. Check your connection and try again.',
    );
    expect(
      geckoErrorMessage('certificate'),
      "The site's security certificate could not be verified.",
    );
    expect(
      geckoErrorMessage('scheme'),
      "This kind of link can't be opened in the browser.",
    );
    expect(geckoErrorMessage('other'), 'The page could not be loaded.');
    expect(geckoErrorMessage(null), 'The page could not be loaded.');
    expect(
      geckoErrorMessage('host', onion: true),
      contains('Tor could not reach this onion site'),
    );
  });

  test('error events carry their category', () async {
    messenger.setMockStreamHandler(
      const EventChannel('org.oxide.browser/gecko_events'),
      MockStreamHandler.inline(
        onListen: (arguments, sink) {
          sink.success({
            'tabId': 'tab-e',
            'type': 'error',
            'url': 'https://gone.example/',
            'category': 'host',
          });
          sink.endOfStream();
        },
      ),
    );
    final events = await GeckoPageChannel.eventsFor('tab-e').toList();
    expect(events.single.category, 'host');
    expect(events.single.url, 'https://gone.example/');
  });

  test('app-wide text size is sent as a percent', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(
      const MethodChannel('org.oxide.browser/gecko'),
      (call) async {
        calls.add(call);
        return null;
      },
    );
    await GeckoPageChannel.setTextZoom(125);
    expect(calls.single.method, 'setTextZoom');
    expect(calls.single.arguments, {'percent': 125});
  });
}

// Tor route (engine plan 12.12): the built-in extension files exist and the Tor flag reaches the page.
void _torRouteChecks() {
  test('Tor route extension has its manifest and routing script', () {
    final dir = Directory('android/app/src/main/assets/oxide_tor_route');
    expect(File('${dir.path}/manifest.json').existsSync(), isTrue);
    expect(File('${dir.path}/route.js').existsSync(), isTrue);
    expect(File('${dir.path}/tor_session.js').existsSync(), isTrue);
  });
}

// E4 print and page-view options (engine plan E4): the Dart call, the bridge command and the Kotlin helper agree.
void _e4PrintChecks() {
  test(
    'GeckoView print is wired from Dart to the bridge and the print helper',
    () {
      final dart = File('lib/services/gecko_engine.dart').readAsStringSync();
      final bridge = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
      ).readAsStringSync();
      final engine = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      ).readAsStringSync();
      expect(dart.contains("invokeMethod<void>('print'"), isTrue);
      expect(
        bridge.contains('page.printPage { outcome -> complete(outcome) }'),
        isTrue,
      );
      expect(
        engine.contains(
          'fun printPage(onResult: (Map<String, Any?>) -> Unit = {})',
        ),
        isTrue,
      );
      expect(
        File('android/app/src/main/kotlin/org/oxide/browser/GeckoPrint.kt')
            .existsSync(),
        isTrue,
      );
    },
  );
  test('GeckoView desktop mode also sets the desktop viewport', () {
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    expect(engine.contains('VIEWPORT_MODE_DESKTOP'), isTrue);
    // GPC is no longer switched on for the whole runtime; the shield extension follows the Settings switch (12.24).
    expect(engine.contains('globalPrivacyControlEnabled(false)'), isTrue);
  });
}

// E8 add-ons: only addons.mozilla.org over https, and the Kotlin and Dart rules match.
void _e8AddonChecks() {
  test('add-on links must be https on addons.mozilla.org', () {
    expect(
      AddonService.urlRefusal(
        'https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/',
      ),
      isNull,
    );
    expect(AddonService.urlRefusal('http://addons.mozilla.org/x'), isNotNull);
    expect(AddonService.urlRefusal('https://example.com/x.xpi'), isNotNull);
    expect(AddonService.urlRefusal('not a url'), isNotNull);
  });
  test('add-on rules in Kotlin match Dart', () {
    final kt = File(
      'android/app/src/main/kotlin/org/oxide/browser/AddonManager.kt',
    ).readAsStringSync();
    expect(kt.contains('STORE_HOST = "addons.mozilla.org"'), isTrue);
    expect(kt.contains('applyPrivate(runtime, extension)'), isTrue);
    expect(kt.contains('"not_https"'), isTrue);
  });
}

// E5 migration and E4 reader Mode on GeckoView: the pieces exist and agree.
void _e5ReaderChecks() {
  test('engine migration runs once and shows one notice', () {
    final kt = File(
      'android/app/src/main/kotlin/org/oxide/browser/EngineMigration.kt',
    ).readAsStringSync();
    expect(kt.contains('if (!GeckoEngine.ENABLED) return false'), isFalse);
    expect(
      kt.contains(
        'BurnManager.clearLegacyWebData(app, cookies = true, cache = true, siteData = true)',
      ),
      isTrue,
    );
    expect(kt.contains('gecko_migrated_v1'), isTrue);
    final bridge = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
    ).readAsStringSync();
    expect(bridge.contains('"takeMigrationNotice"'), isTrue);
    final page = File('lib/widgets/gecko_page.dart').readAsStringSync();
    expect(page.contains('Sites will ask you to sign in again.'), isTrue);
  });
  test(
    'reader extraction on GeckoView returns the same shape as the WebView path',
    () {
      final dart = File('lib/services/gecko_engine.dart').readAsStringSync();
      expect(
        dart.contains(
          "invokeMapMethod<String, dynamic>(\n      'extractReader',",
        ),
        isTrue,
      );
      final browser = File('lib/screens/browser_screen.dart')
          .readAsStringSync();
      expect(browser.contains("r?['json']"), isTrue);
      expect(
        File('android/app/src/main/assets/oxide_reader/reader.js').existsSync(),
        isTrue,
      );
      final manifest = File(
        'android/app/src/main/assets/oxide_reader/manifest.json',
      ).readAsStringSync();
      expect(manifest.contains('"oxide-reader@oxide.browser"'), isTrue);
    },
  );
  test(
    'burn, clear browsing data and burn-on-exit also clear GeckoView storage',
    () {
      final burn = File(
        'android/app/src/main/kotlin/org/oxide/browser/BurnManager.kt',
      ).readAsStringSync();
      // Round 3 (item 5): clears report through a callback, so a failed clear is an error, not a silent success.
      expect(
        burn.contains(
          'collector.add { found -> GeckoEngine.clearData(context, cookies, cache, siteData, found) }',
        ),
        isTrue,
      );
      expect(
        burn.contains(
          'fun wipeWebData(context: Context, done: (List<String>) -> Unit = {}) =',
        ),
        isTrue,
      );
      final engine = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      ).readAsStringSync();
      expect(
        engine.contains('rt.storageController.clearData(flags).accept('),
        isTrue,
      );
      expect(engine.contains('SITE_DATA_FLAGS = 471L'), isTrue);
      // The migration must use the WebView-only wipe, or it would start GeckoView and recurse.
      final mig = File(
        'android/app/src/main/kotlin/org/oxide/browser/EngineMigration.kt',
      ).readAsStringSync();
      expect(mig.contains('BurnManager.clearLegacyWebData('), isTrue);
      expect(mig.contains('clearSelected('), isFalse);
    },
  );
  test('WebRTC is off for the whole app (owner decision)', () {
    final shield = File('android/app/src/main/assets/oxide_shield/shield.js')
        .readAsStringSync();
    expect(
      shield.contains(
        'browser.privacy.network.peerConnectionEnabled.set({ value: false })',
      ),
      isTrue,
    );
    final manifest = File(
      'android/app/src/main/assets/oxide_shield/manifest.json',
    ).readAsStringSync();
    expect(manifest.contains('"privacy"'), isTrue);
  });
  test(
    'userscripts run in the sandbox extension and never in private browsing',
    () {
      final kt = File(
        'android/app/src/main/kotlin/org/oxide/browser/UserscriptExtension.kt',
      ).readAsStringSync();
      expect(
        kt.contains(
          'AddonManager.restrictBuiltInFromPrivate(runtime, extension, "oxide_userscripts")',
        ),
        isTrue,
      );
      expect(kt.contains('"oxide_userscripts"'), isTrue);
      final js = File(
        'android/app/src/main/assets/oxide_userscripts/userscripts.js',
      ).readAsStringSync();
      expect(js.contains('browser.contentScripts.register'), isTrue);
      expect(js.contains('"document_start"'), isTrue);
      final bridge = File(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
      ).readAsStringSync();
      expect(bridge.contains('"setUserscripts"'), isTrue);
      final dart = File('lib/services/gecko_engine.dart').readAsStringSync();
      expect(dart.contains("invokeMethod<void>('setUserscripts'"), isTrue);
      expect(
        dart.contains('UserscriptBundle.build(UserscriptStore.current)'),
        isTrue,
      );
    },
  );
  test('Save Offline on GeckoView saves a PDF through the picked file', () {
    final bridge = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
    ).readAsStringSync();
    expect(bridge.contains('"savePdf"'), isTrue);
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    expect(engine.contains('session.saveAsPdf()'), isTrue);
    final browser = File('lib/screens/browser_screen.dart').readAsStringSync();
    expect(browser.contains("'application/pdf'"), isTrue);
    expect(browser.contains('GeckoPageChannel.savePdf(tab.id'), isTrue);
  });
  test('thumbnails, certificate details and scroll are on GeckoView with the WebView shapes', () {
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    expect(engine.contains('.capturePixels()'), isTrue);
    expect(engine.contains('onSecurityChange(session: GeckoSession'), isTrue);
    expect(engine.contains('"type" to "scroll"'), isTrue);
    final bridge = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
    ).readAsStringSync();
    expect(bridge.contains('"snapshot" ->'), isTrue);
    expect(bridge.contains('"certificate" ->'), isTrue);
    final dart = File('lib/services/gecko_engine.dart').readAsStringSync();
    expect(
      dart.contains("invokeMapMethod<String, dynamic>('snapshot'"),
      isTrue,
    );
    expect(
      dart.contains("'cert'") ||
          dart.contains('"cert"') ||
          bridge.contains('"cert" to'),
      isTrue,
    );
    final wv = File('lib/services/webview_manager.dart').readAsStringSync();
    expect(wv.contains('GeckoPageChannel.snapshot(tabId);'), isTrue);
    expect(wv.contains('GeckoPageChannel.certificate(tabId);'), isTrue);
    final browser = File('lib/screens/browser_screen.dart').readAsStringSync();
    expect(browser.contains("case 'scroll':"), isTrue);
  });
  test('logins: GeckoView login store off, capture and fill through the vault only', () {
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    expect(engine.contains('.loginAutofillEnabled(false)'), isTrue);
    // Reader pattern: the extension background script owns the native port
    // (a content script's connectNative never connects on GeckoView);
    // standard/container pages register with the shared-port router and
    // private/Tor pages never do.
    expect(engine.contains('LoginExtension.register(this)'), isTrue);
    expect(engine.contains('if (!isTor && !privateSession()) {'), isTrue);
    final lk = File(
      'android/app/src/main/kotlin/org/oxide/browser/LoginExtension.kt',
    ).readAsStringSync();
    expect(
      lk.contains(
        'AddonManager.restrictBuiltInFromPrivate(runtime, extension, "oxide_logins")',
      ),
      isTrue,
    );
    final js = File('android/app/src/main/assets/oxide_logins/logins.js')
        .readAsStringSync();
    expect(
      js.contains('browser.runtime.connect({ name: "oxide-logins-tab" })'),
      isTrue,
    );
    expect(js.contains('connectNative("oxide_logins")'), isFalse);
    expect(js.contains('"submit"'), isTrue);
    final bg = File('android/app/src/main/assets/oxide_logins/background.js')
        .readAsStringSync();
    expect(bg.contains('connectNative("oxide_logins")'), isTrue);
    expect(bg.contains('browser.tabs.query({})'), isTrue);
    expect(bg.contains('browser.tabs.executeScript'), isTrue);
    expect(lk.contains('extension.setMessageDelegate'), isTrue);
    final loginManifest = File(
      'android/app/src/main/assets/oxide_logins/manifest.json',
    ).readAsStringSync();
    expect(loginManifest.contains('"background"'), isTrue);
    expect(loginManifest.contains('"nativeMessaging"'), isTrue);
    expect(loginManifest.contains('nativeMessagingFromContent'), isFalse);
    final bridge = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
    ).readAsStringSync();
    expect(bridge.contains('"fillLogin" ->'), isTrue);
    final browser = File('lib/screens/browser_screen.dart').readAsStringSync();
    expect(browser.contains("case 'loginSubmit':"), isTrue);
    expect(browser.contains("case 'stop':"), isTrue);
    final wv = File('lib/services/webview_manager.dart').readAsStringSync();
    expect(
      wv.contains(
        'GeckoPageChannel.fillLogin(\n    tabId,\n    user,\n    pass,',
      ),
      isTrue,
    );
  });
  test('page actions, pull-to-refresh and cookie mode are on GeckoView with the WebView names', () {
    final bridge = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
    ).readAsStringSync();
    // Batch B widened the fixed-name allowlist (screenshot metrics/scroll,
    // page archive, fingerprint probe); still no script text from Dart.
    expect(bridge.contains('"readText", "scrollTop", "scrollBottom"'), isTrue);
    expect(bridge.contains('"pageMetrics", "scrollToY"'), isTrue);
    expect(bridge.contains('"pageArchive", "fingerprintProbe"'), isTrue);
    expect(bridge.contains('"setPullToRefresh" ->'), isTrue);
    expect(bridge.contains('"setCookieMode" ->'), isTrue);
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    expect(engine.contains('SwipeRefreshLayout(context)'), isTrue);
    expect(engine.contains('lastScrollY'), isTrue);
    final shield = File(
      'android/app/src/main/kotlin/org/oxide/browser/ShieldExtension.kt',
    ).readAsStringSync();
    expect(
      shield.contains('"reject_all" else "reject_third_party"') ||
          shield.contains('"reject_all"'),
      isTrue,
    );
    final js = File('android/app/src/main/assets/oxide_shield/shield.js')
        .readAsStringSync();
    expect(js.contains('browser.privacy.websites.cookieConfig.set'), isTrue);
    final logins = File('android/app/src/main/assets/oxide_logins/logins.js')
        .readAsStringSync();
    expect(logins.contains('"actionResult"'), isTrue);
    final wv = File('lib/services/webview_manager.dart').readAsStringSync();
    expect(
      wv.contains('GeckoPageChannel.runPageAction(tabId, action, arg: arg)'),
      isTrue,
    );
    expect(wv.contains('GeckoPageChannel.setCookieMode(cookieMode)'), isTrue);
  });
  test('Onion-Location is asked on GeckoView, only for standard tabs, and never auto-opened', () {
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    // Round 3 (item 2): the request carries the origin only, and the check is skipped for PRIVATE and whenever Tor runs.
    expect(engine.contains('OnionLocation.check(origin, checkedHost)'), isTrue);
    expect(
      // OX-158: unified Tor-active check, and Tor tabs themselves are excluded.
      engine.contains(
        '!isTor && !privateSession() && !TorRouteExtension.isTorActive()',
      ),
      isTrue,
    );
    expect(engine.contains('"type" to "onion_location"'), isTrue);
    // Whitespace is collapsed, so the check does not depend on how dart format wraps the lines.
    final browser = File('lib/screens/browser_screen.dart')
        .readAsStringSync()
        .replaceAll(RegExp(r'\s+'), ' ');
    expect(browser.contains("case 'onion_location':"), isTrue);
    expect(
      browser.contains(
        'if (!tab.isPrivate && !tab.isOnion && e.url != null) { manager.onOnionLocation?.call(tab.id, e.url!); }',
      ),
      isTrue,
    );
  });
  test('page rules and tweaks on GeckoView: rules in private tabs, tweaks never in private or onion tabs', () {
    final rulesManifest = File(
      'android/app/src/main/assets/oxide_pagerules/manifest.json',
    ).readAsStringSync();
    expect(rulesManifest.contains('"oxide-pagerules@oxide.browser"'), isTrue);
    final tweaksManifest = File(
      'android/app/src/main/assets/oxide_tweaks/manifest.json',
    ).readAsStringSync();
    expect(tweaksManifest.contains('"oxide-tweaks@oxide.browser"'), isTrue);
    for (final dir in ['oxide_pagerules', 'oxide_tweaks']) {
      final js = File('android/app/src/main/assets/$dir/pagescripts.js')
          .readAsStringSync();
      expect(
        js.contains('world: "MAIN"'),
        isTrue,
        reason: '$dir runs in the page world',
      );
      expect(
        js.contains('runAt: "document_start"'),
        isTrue,
        reason: '$dir runs before page scripts',
      );
      expect(js.contains('contentScripts.register'), isTrue);
    }
    final kt = File(
      'android/app/src/main/kotlin/org/oxide/browser/PageScriptExtension.kt',
    ).readAsStringSync();
    expect(
      kt.contains(
        'PageScriptExtension("oxide_pagerules", "oxide_pagerules", privateAllowed = true)',
      ),
      isTrue,
    );
    expect(
      kt.contains(
        'PageScriptExtension("oxide_tweaks", "oxide_tweaks", privateAllowed = false)',
      ),
      isTrue,
    );
    final bridge = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
    ).readAsStringSync();
    expect(
      bridge.contains('"setPageRules"') && bridge.contains('"setPageTweaks"'),
      isTrue,
    );
    expect(
      bridge.contains('"currentUrl"') && bridge.contains('"status"'),
      isTrue,
    );
    final manager = File('lib/services/webview_manager.dart')
        .readAsStringSync();
    expect(manager.contains('GeckoPageChannel.setPageRules(rules)'), isTrue);
    expect(manager.contains('_pushPageScripts();'), isTrue);
    expect(manager.contains('oxide-tweaks'), isFalse);
    expect(
      manager.contains('GeckoPageChannel.setPageTweaks(_builtIn)'),
      isTrue,
    );
  });

  test('blocked counter and tab status on GeckoView: blocks reported, only Tor tabs isolated', () {
    final shield = File(
      'android/app/src/main/kotlin/org/oxide/browser/ShieldExtension.kt',
    ).readAsStringSync();
    expect(shield.contains('GeckoPageBridge.emitGlobal('), isTrue);
    expect(shield.contains('"blockedHost" to blockedHost'), isTrue);
    expect(shield.contains('"privateMode" to privateMode'), isTrue);
    expect(
      shield.contains('if (isNetwork && reply is JSONObject && reply.optBoolean("blocked")'),
      isTrue,
    );
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    expect(
      engine.contains('fun isolated(): Boolean = ownContextId != null'),
      isTrue,
    );
    final bridge = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
    ).readAsStringSync();
    expect(bridge.contains('main.post { sink?.success(payload) }'), isTrue);
    final provider = File('lib/state/webview_provider.dart').readAsStringSync();
    expect(provider.contains('GeckoPageChannel.blockedEvents'), isTrue);
    expect(
      provider.contains('manager.onBlocked?.call(matches.first.id, blocked)'),
      isTrue,
    );
  });

  test('scroll and title events on GeckoView parse the same fields the WebView path uses', () {
    final scroll = GeckoPageEvent.fromRaw({
      'tabId': 't1',
      'type': 'scroll',
      'y': 12,
      'dy': -3,
    });
    expect(scroll.y, 12.0);
    expect(scroll.dy, -3.0);
    final title = GeckoPageEvent.fromRaw({
      'tabId': 't1',
      'type': 'title',
      'title': 'Example page',
    });
    expect(GeckoPageUpdate.fromEvent(title).title, 'Example page');
    final gecko = File('lib/widgets/gecko_page.dart').readAsStringSync();
    expect(
      gecko.contains('GeckoPageUpdate.fromEvent') ||
          File('lib/services/gecko_engine.dart')
              .readAsStringSync()
              .contains("case 'title':"),
      isTrue,
    );
    final screen = File('lib/screens/browser_screen.dart').readAsStringSync();
    expect(screen.contains('title: u.title,'), isTrue);
  });

  test('background audio, bounce tracking and video on GeckoView: standard tabs, no PiP', () {
    final logins = File('android/app/src/main/assets/oxide_logins/logins.js')
        .readAsStringSync();
    expect(logins.contains('reportVideo(true)'), isTrue);
    // No PiP video-only layout in the page script.
    expect(logins.contains('msg.type === "pip"'), isFalse);
    expect(logins.contains('data-oxide-pip'), isFalse);
    final manifest = File(
      'android/app/src/main/assets/oxide_logins/manifest.json',
    ).readAsStringSync();
    expect(manifest.contains('"all_frames": false'), isTrue);
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    expect(
      engine.contains(
        '"video" -> MediaPlayback.setPlaying(this, json.optBoolean("playing"))',
      ),
      isTrue,
    );
    expect(engine.contains('BounceTracking.trackerLeaving(previous'), isTrue);
    expect(engine.contains('DOM_STORAGE_FLAG = 16L'), isTrue);
    final vp = File(
      'android/app/src/main/kotlin/org/oxide/browser/MediaPlayback.kt',
    ).readAsStringSync();
    expect(vp.contains('page.mediaPlayback(play)'), isTrue);
    final main = File(
      'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
    ).readAsStringSync();
    expect(main.contains('enterPictureInPictureMode'), isFalse);
    expect(main.contains('PlaybackService.start(applicationContext)'), isTrue);
    final bounce = File(
      'android/app/src/main/kotlin/org/oxide/browser/BounceTracking.kt',
    ).readAsStringSync();
    expect(bounce.contains('fun trackerLeaving('), isTrue);
  });

  test('decisions on GeckoView: no developer switch, no engine version row in About, UTC while Tor is connected', () {
    final settings = File('lib/screens/settings_screen.dart')
        .readAsStringSync();
    expect(settings.contains("GroupLabel('Developer')"), isFalse);
    expect(settings.contains("_infoRow('GeckoView Engine'"), isFalse);
    expect(settings.contains("'Mozilla GeckoView'"), isTrue);
    final shell = File('lib/screens/browser_shell.dart').readAsStringSync();
    expect(shell.contains('devConsole'), isFalse);
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    final gradle = File('android/app/build.gradle').readAsStringSync();
    final version = RegExp(r'const val GECKO_VIEW_VERSION = "([^"]+)"')
        .firstMatch(engine)
        ?.group(1);
    expect(version, isNotNull);
    expect(
      gradle.contains('org.mozilla.geckoview:geckoview:$version"'),
      isTrue,
      reason: 'Kotlin and Gradle GeckoView versions must match',
    );
    final manager = File('lib/services/webview_manager.dart')
        .readAsStringSync();
    expect(
      manager.contains(
        'if (torConnected) AntiFingerprintConfig.torTimezoneScript()',
      ),
      isTrue,
    );
    expect(
      manager.contains('manager.setTorConnected') ||
          File('lib/state/webview_provider.dart').readAsStringSync().contains(
            'manager.setTorConnected(next.phase == TorPhase.connected)',
          ),
      isTrue,
    );
    final af = File('lib/services/anti_fingerprint.dart').readAsStringSync();
    expect(af.contains("window.__oxideTZ"), isTrue);
  });

  test('YouTube ads, GPC and find counts on GeckoView: same rules as the WebView path', () {
    final manager = File('lib/services/webview_manager.dart')
        .readAsStringSync();
    final engine = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    ).readAsStringSync();
    final bridge = File(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoPageBridge.kt',
    ).readAsStringSync();
    final shieldKt = File(
      'android/app/src/main/kotlin/org/oxide/browser/ShieldExtension.kt',
    ).readAsStringSync();
    final shieldJs = File('android/app/src/main/assets/oxide_shield/shield.js')
        .readAsStringSync();
    // YouTube: the page rules carry the WebView script (Shields level and off list); the separate helper is not installed.
    expect(
      manager.contains(
        'youtubeAdScriptFor(level: shieldLevel, shieldOffHosts: shieldOffHosts),',
      ),
      isTrue,
    );
    expect(engine.contains('resource://android/assets/oxide_core/'), isFalse);
    // GPC: runtime setting off, header from the shield extension on page loads, navigator value from the rules.
    expect(engine.contains('.globalPrivacyControlEnabled(false)'), isTrue);
    expect(shieldKt.contains('fun setGpc(on: Boolean)'), isTrue);
    expect(bridge.contains('"setGpc"'), isTrue);
    expect(
      shieldJs.contains('onBeforeSendHeaders') &&
          shieldJs.contains('types: ["main_frame"]'),
      isTrue,
    );
    expect(
      manager.contains('GeckoPageChannel.setGpc(policy.globalPrivacyControl)'),
      isTrue,
    );
    expect(
      manager.contains('if (policy.globalPrivacyControl) _gpcNavigatorScript,'),
      isTrue,
    );
    // Find: the match counts come back to Dart (no more 0 of 0).
    expect(engine.contains('finish(r?.total ?: 0, r?.current ?: 0)'), isTrue);
    expect(
      bridge.contains('mapOf("count" to count, "index" to index)'),
      isTrue,
    );
    expect(
      manager.contains(
        // OX-182: backwards flag plumbed through.
        'GeckoPageChannel.find(\n      tabId,\n      query,\n      backwards: backwards,\n    )',
      ),
      isTrue,
    );
  });

  test('site icons on GeckoView: fetched only while Tor is off, private and onion tabs never', () {
    final manifest = File(
      'android/app/src/main/assets/oxide_icons/manifest.json',
    ).readAsStringSync();
    expect(manifest.contains('"oxide-icons@oxide.browser"'), isTrue);
    final bg = File('android/app/src/main/assets/oxide_icons/icons.js')
        .readAsStringSync();
    expect(bg.contains('var allowed = false;'), isTrue); // fail closed
    expect(bg.contains('if (!msg || !allowed || !port) return;'), isTrue);
    expect(
      bg.contains('if (msg.type !== "icon") return;'),
      isTrue,
    ); // opensearch is handled above it (15 Dec 2026)
    expect(bg.contains('credentials: "omit"'), isTrue);
    final kt = File(
      'android/app/src/main/kotlin/org/oxide/browser/IconsExtension.kt',
    ).readAsStringSync();
    expect(
      kt.contains(
        'AddonManager.restrictBuiltInFromPrivate(runtime, extension, "oxide_icons")',
      ),
      isTrue,
    );
    expect(kt.contains('@Volatile\n    private var allowed = false'), isTrue);
    final dart = File('lib/services/gecko_engine.dart').readAsStringSync();
    expect(dart.contains("invokeMethod<void>('setIconsAllowed'"), isTrue);
    final prov = File('lib/state/webview_provider.dart').readAsStringSync();
    expect(prov.contains('TorPhase.off'), isTrue);
    expect(prov.contains('!t.isPrivate &&\n              !t.isOnion,'), isTrue);
  });
  test(
    'Tor and reader attachments wait for the install (no lost first page)',
    () {
      final tor = File(
        'android/app/src/main/kotlin/org/oxide/browser/TorRouteExtension.kt',
      ).readAsStringSync();
      final reader = File(
        'android/app/src/main/kotlin/org/oxide/browser/ReaderExtension.kt',
      ).readAsStringSync();
      expect(tor.contains('pendingAttach[token] = listener'), isTrue);
      expect(reader.contains('pendingAttach.add(listener)'), isTrue);
    },
  );
}
