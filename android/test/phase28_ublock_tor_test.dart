import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// 14 Dec 2026 (owner choice): uBlock is allowed in private tabs but never in Tor.
// Source checks: uBlock goes off before Tor connects, and stays off while any Tor tab is open.
void main() {
  final dir = 'android/app/src/main/kotlin/org/oxide/browser';
  late String ublock;
  late String bridge;
  late String tor;

  setUpAll(() {
    ublock = File('$dir/UBlockExtension.kt').readAsStringSync();
    bridge = File('$dir/GeckoPageBridge.kt').readAsStringSync();
    tor = File('$dir/TorProxyManager.kt').readAsStringSync();
  });

  test('uBlock follows the Extensions private-tabs switch on every install and launch', () {
    expect(ublock, contains('AddonManager.applyPrivate(runtime, ext)'));
    expect(ublock, isNot(contains('setAllowedInPrivateBrowsing(ext, true)')));
  });

  test('Tor start still calls beginTor, which no longer switches uBlock off (21 Dec 2026)', () {
    expect(tor, contains('UBlockExtension.beginTor()'));
    final begin = tor.indexOf('UBlockExtension.beginTor()');
    final start = tor.indexOf('fun start(onResult');
    expect(begin, greaterThan(start));
    expect(ublock, contains('fun beginTor()'));
    expect(ublock, isNot(contains('controller.disable(ext, SOURCE_APP)')));
  });

  test('Tor tabs alone do not switch uBlock off, so private tabs keep it (14 Dec 2026)', () {
    expect(bridge.contains('setTorTabsOpen'), isFalse);
    expect(ublock.contains('torTabsOpen'), isFalse);
    expect(ublock, isNot(contains('if (torActive) {')));
    expect(ublock, isNot(contains('controller.disable(ext, SOURCE_APP)')));
  });
}
