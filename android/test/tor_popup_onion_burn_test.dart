import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/widgets/load_error_card.dart';

String read(String p) => File(p).readAsStringSync();

void main() {
  group('Tor popup / onion first load / burn splash (20 Dec 2026)', () {
    test('identity opens fresh onion tab before closing old ones', () {
      final burn = read('lib/state/burn_scope.dart');
      final helper = burn.substring(burn.indexOf('runNewTorIdentity'));
      expect(
        helper.indexOf('createTab(kind: TabKind.onion)'),
        lessThan(helper.indexOf('closeTab(id, remember: false)')),
      );
      expect(helper, contains('disposeTabNow(id)'));
      expect(helper, contains('torProvider.notifier).newCircuit()'));
      // Popup buttons pinned outside the scroll area.
      final sheet = read('lib/widgets/onion_circuit_sheet.dart');
      expect(sheet, contains('Flexible('));
      expect(
        sheet.indexOf('SingleChildScrollView'),
        lessThan(sheet.indexOf("ValueKey('tor-new-circuit')")),
      );
    });

    test('native rotation honest + bootstrap-100 readiness', () {
      final tor = read(
        'android/app/src/main/kotlin/org/oxide/browser/TorProxyManager.kt',
      );
      expect(tor, isNot(contains('NEWNYM accepted; rotation is under way')));
      expect(tor, contains('pct >= 100 && (service?.socksPort ?: 0) > 0'));
      expect(tor, contains('[tor] new circuit ok='));
    });

    test('onion first load auto-retries with backoff, suppresses error', () {
      final gecko = read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      );
      expect(gecko, contains('longArrayOf(2000L, 5000L, 10000L, 20000L)'));
      expect(gecko, contains('"tor_retrying"'));
      expect(gecko, contains('category == "network" || category == "host"'));
      expect(gecko, contains('fromAutoRetry'));
      final screen = read('lib/screens/browser_screen.dart');
      expect(screen, contains("case 'tor_retrying':"));
      expect(screen, contains('retrying: true'));
    });

    test('site microphone permission plumbing stays', () {
      // Websites still get mic access: manifest permission, Gecko
      // permission mapping and the site-settings Microphone row.
      final manifest = read('android/app/src/main/AndroidManifest.xml');
      expect(manifest, contains('android.permission.RECORD_AUDIO'));
      expect(manifest, contains('android.hardware.microphone'));
      final gecko = read(
        'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
      );
      expect(gecko, contains('android.Manifest.permission.RECORD_AUDIO -> "mic"'));
      final settings = read('lib/screens/settings_screen.dart');
      expect(settings, contains("title: 'Microphone'"));
    });

    test('burn lands on standard tab; startup splash bounded', () {
      final shell = read('lib/screens/browser_shell.dart');
      expect(shell, contains('closeTab(id, remember: false)'));
      expect(shell, contains('createTab(kind: TabKind.standard)'));
      final main = read('lib/main.dart');
      expect(main, contains('Duration(seconds: 3)'));
      expect(main, contains('startOnce'));
    });

    testWidgets('retrying card shows connecting, no Try again', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: LoadErrorCard(
            message: 'Retrying automatically…',
            url: 'https://example.onion/',
            retrying: true,
            onRetry: () {},
          ),
        ),
      );
      expect(find.text('Connecting through Tor…'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });
  });
}
