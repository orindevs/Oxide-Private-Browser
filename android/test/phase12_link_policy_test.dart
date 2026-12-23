import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/request_policy.dart';

// Link taps on GeckoView (12.26). A page's own navigation is handed to Dart only when the RequestPolicy
// would change it. These checks keep the Kotlin side in step with the Dart policy.

Set<String> _kotlinTrackingParams(String src) {
  final m = RegExp(r'val trackingParams: Set<String> = setOf\(([\s\S]*?)\)')
      .firstMatch(src);
  expect(m, isNotNull, reason: 'NavigationPolicy.trackingParams not found');
  return RegExp(r'"([^"]+)"')
      .allMatches(m!.group(1)!)
      .map((x) => x.group(1)!)
      .toSet();
}

void main() {
  final nav = File(
    'android/app/src/main/kotlin/org/oxide/browser/NavigationPolicy.kt',
  ).readAsStringSync();
  final engine = File(
    'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
  ).readAsStringSync();
  final main = File(
    'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
  ).readAsStringSync();
  final browser = File('lib/screens/browser_screen.dart').readAsStringSync();

  test('the native tracking list matches the Dart list exactly', () {
    expect(_kotlinTrackingParams(nav), RequestPolicy.trackingParams);
  });

  test('Dart policy outcomes match the native hand-over rule', () {
    // Balanced: plain http asks first (native hands it over).
    expect(
      const RequestPolicy().prepare('http://example.com/').httpWarning,
      isTrue,
    );
    // Strict: plain http is upgraded (native hands it over).
    final strict = const RequestPolicy(httpsMode: HttpsMode.strict)
        .prepare('http://example.com/');
    expect(strict.upgraded, isTrue);
    expect(strict.uri.scheme, 'https');
    // Off: plain http is left alone (native does not hand it over).
    final off = const RequestPolicy(httpsMode: HttpsMode.off)
        .prepare('http://example.com/');
    expect(off.httpWarning, isFalse);
    expect(off.upgraded, isFalse);
    // Clean https link: nothing changes (native passes it without a hand-over).
    expect(
      const RequestPolicy().prepare('https://example.com/?q=1').changed,
      isFalse,
    );
    // Tracking parameter: stripped (native hands it over).
    final stripped = const RequestPolicy().prepare(
      'https://example.com/?utm_source=a&q=1',
    );
    expect(stripped.strippedParams, 1);
    expect(stripped.uri.queryParameters, {'q': '1'});
    // Onion host and Tor tabs are exempt from the http rules (native exempts them too).
    expect(
      const RequestPolicy().prepare('http://abc.onion/').httpWarning,
      isFalse,
    );
    expect(
      const RequestPolicy()
          .prepare('http://example.com/', onion: true)
          .httpWarning,
      isFalse,
    );
  });

  test('the engine hands page navigations to Dart, with loop guards', () {
    expect(
      engine.contains(
        'return GeckoResult.fromValue(if (handOverToPolicy(request, target)) AllowOrDeny.DENY else AllowOrDeny.ALLOW)',
      ),
      isTrue,
    );
    expect(
      engine.contains('if (request.triggerUri.isNullOrEmpty()) return false'),
      isTrue,
    );
    expect(engine.contains('appLoads.removeAt(appLoadIndex)'), isTrue);
    // Loop guard exhausted: the unprocessed navigation is denied (return true),
    // never let through without the HTTPS/tracking policy.
    expect(
      engine.contains('if (handOvers.count { it.first == key } >= 2) {'),
      isTrue,
    );
    expect(engine.contains('"category" to "policy_loop"'), isTrue);
    expect(
      engine.contains(
        'onEvent(mapOf("type" to "navigation", "url" to target))',
      ),
      isTrue,
    );
    // Every app load is noted, so Dart's own load is never handed back.
    expect(engine.contains('fun load(url: String, fromAutoRetry: Boolean = false) {'), isTrue);
    expect(engine.contains('noteAppLoad(url)'), isTrue);
  });

  test('native flags for the hand-over come from Dart settings', () {
    expect(main.contains('OxideNativeFlags.httpsMode = it'), isTrue);
    expect(
      main.contains(
        'call.argument<Boolean>("stripTrackingParams")?.let { OxideNativeFlags.stripTracking = it }',
      ),
      isTrue,
    );
    final shell = File('lib/screens/browser_shell.dart').readAsStringSync();
    expect(shell.contains("'httpsMode': next.httpsMode.name"), isTrue);
    expect(
      shell.contains("'stripTrackingParams': next.stripTrackingParams"),
      isTrue,
    );
  });

  test('Balanced and Strict refuse plain-http redirects; only mode off allows them (12.26, 12.28)', () {
    expect(
      engine.contains(
        'if (request.isRedirect) return refuseHttpRedirect(target)',
      ),
      isTrue,
    );
    expect(
      engine.contains(
        'if (OxideNativeFlags.httpsMode == "off" || isTor) return false',
      ),
      isTrue,
    );
    expect(engine.contains('httpsMode != "strict"'), isFalse);
    expect(
      engine.contains(
        'onEvent(mapOf("type" to "https_only", "url" to target))',
      ),
      isTrue,
    );
    expect(browser.contains("case 'https_only':"), isTrue);
  });

  test('CNAME-cloaked trackers are checked for third-party subresources (5.14, 12.27)', () {
    final shieldKt = File(
      'android/app/src/main/kotlin/org/oxide/browser/ShieldExtension.kt',
    ).readAsStringSync();
    expect(
      shieldKt.contains('val cname = cnameCheck(message, started, sender)'),
      isTrue,
    ); // Round 3 item 1: the sender is passed for the PRIVATE check
    expect(
      shieldKt.contains('CnameResolver.cachedChain(host)'),
      isTrue,
    ); // Round 3 (item 1): capped, no wait past 300 ms
    expect(
      shieldKt.contains(
        'if (json.optString("requestType") == "main_frame") return null',
      ),
      isTrue,
    );
    expect(
      shieldKt.contains('NavigationPolicy.sameSite(host, pageHost)'),
      isTrue,
    );
    expect(shieldKt.contains('CnameResolver.chainFor(host)'), isTrue);
    expect(shieldKt.contains('cnameWorkers.execute'), isTrue);
    expect(shieldKt.contains('main.post'), isTrue);
  });

  test('the Stored site data list is removed (owner decision 1, 12.27)', () {
    final settings = File('lib/screens/settings_screen.dart')
        .readAsStringSync();
    expect(settings.contains('Stored site data'), isFalse);
    expect(settings.contains('_mbLabel'), isFalse);
    expect(
      File('lib/services/platform_service.dart')
          .readAsStringSync()
          .contains('siteStorage'),
      isFalse,
    );
    final activity = File(
      'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
    ).readAsStringSync();
    expect(activity.contains('"siteStorage"'), isFalse);
    expect(activity.contains('"clearSiteStorage"'), isFalse);
    // Bounce tracking still clears one tracker's storage natively.
    expect(
      File('android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt')
          .readAsStringSync()
          .contains('fun clearSiteStorage(baseDomain: String)'),
      isTrue,
    );
  });

  test('no leftover engine switches or unused WebView flags (12.27)', () {
    expect(
      File('lib/services/gecko_engine.dart')
          .readAsStringSync()
          .contains('kGeckoEngineEnabled'),
      isFalse,
    );
    expect(engine.contains('const val ENABLED'), isFalse);
    expect(main.contains('httpsOnly'), isFalse);
    final flags = File(
      'android/app/src/main/kotlin/org/oxide/browser/NativeFlags.kt',
    ).readAsStringSync();
    expect(flags.contains('httpsOnly'), isFalse);
    expect(flags.contains('httpsMode'), isTrue);
    final deps = File('tools/fetch_android_compile_deps.py').readAsStringSync();
    expect(deps.contains('androidx.webkit'), isFalse);
  });

  test('Dart loads a handed-over navigation through the policy', () {
    expect(browser.contains("case 'navigation':"), isTrue);
    expect(
      browser.contains('unawaited(manager.load(tab.id, e.url!));'),
      isTrue,
    );
  });
}
