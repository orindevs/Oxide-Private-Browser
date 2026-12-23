// Round 3 item 1 [source pin]: CNAME check defaults, skip rules, cap and bounded pool. Not a device test.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';

void main() {
  final shieldKt = File(
    'android/app/src/main/kotlin/org/oxide/browser/ShieldExtension.kt',
  ).readAsStringSync();
  final flagsKt = File(
    'android/app/src/main/kotlin/org/oxide/browser/NativeFlags.kt',
  ).readAsStringSync();
  final cnameKt = File(
    'android/app/src/main/kotlin/org/oxide/browser/CnameResolver.kt',
  ).readAsStringSync();

  test('[source pin] CNAME check is OFF by default, native and Dart', () {
    expect(flagsKt.contains('var cnameCloaking: Boolean = false'), isTrue);
    expect(const SettingsState().blockCnameCloaking, isFalse);
  });

  test('[source pin] CNAME skips Tor, encrypted-DNS-off and PRIVATE sessions (OX-127/OX-158)', () {
    final body = shieldKt.substring(
      shieldKt.indexOf('private fun cnameCheck('),
      shieldKt.indexOf('CnameResolver.cachedChain(host)'),
    );
    // OX-127: cleartext DNS is gone; the lookup is DoH to the user's
    // encrypted-DNS provider, so it now runs only with encrypted DNS ON
    // (gate flipped) and never while Tor is active. OX-158: the Tor test
    // is the unified TorRouteExtension.isTorActive() (starting/connected/
    // recovering), broader than the old torRunning flag.
    expect(
      body.contains(
        'TorRouteExtension.isTorActive() || !OxideNativeFlags.encryptedDns',
      ),
      isTrue,
    );
    expect(
      body.contains(
        'OxideNativeFlags.torRunning || OxideNativeFlags.encryptedDns',
      ),
      isFalse,
    );
    expect(body.contains('privateSession(sender)'), isTrue);
    expect(
      shieldKt.contains('sender.session?.settings?.usePrivateMode'),
      isTrue,
    );
  });

  test('[source pin] CNAME cap is 300 ms and fails open', () {
    expect(shieldKt.contains('private const val CNAME_WAIT_MS = 300L'), isTrue);
    expect(
      shieldKt.contains('main.postDelayed({ settle(false) }, CNAME_WAIT_MS)'),
      isTrue,
    );
  });

  test('[source pin] CNAME pool is bounded: 4 threads, bounded queue, drop on full', () {
    expect(shieldKt.contains('ThreadPoolExecutor('), isTrue);
    expect(shieldKt.contains('LinkedBlockingQueue<Runnable>(32)'), isTrue);
    expect(shieldKt.contains('ThreadPoolExecutor.DiscardPolicy()'), isTrue);
    expect(shieldKt.contains('newCachedThreadPool'), isFalse);
    expect(
      shieldKt.contains(
        'catch (e: java.util.concurrent.RejectedExecutionException)',
      ),
      isTrue,
    );
  });

  test('[source pin] CNAME cache is bounded', () {
    expect(cnameKt.contains('private const val MAX_ENTRIES = 512'), isTrue);
    expect(
      cnameKt.contains('putBounded(h, Entry(chain ?: emptyList(), now,'),
      isTrue,
    );
  });
}
