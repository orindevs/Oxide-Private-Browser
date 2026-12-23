import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Tor New Circuit actually rotates (19 Dec 2026)', () {
    final kotlin = File(
      'android/app/src/main/kotlin/org/oxide/browser/TorProxyManager.kt',
    ).readAsStringSync();
    final provider = File('lib/state/tor_provider.dart').readAsStringSync();
    final home = File('lib/widgets/tor_home_parts.dart').readAsStringSync();
    final sheet = File('lib/widgets/onion_circuit_sheet.dart')
        .readAsStringSync();

    test('native sends NEWNYM, builds a fresh circuit and closes the old', () {
      expect(kotlin, contains('conn.signal("NEWNYM")'));
      expect(kotlin, contains('conn.extendCircuit("0", "")'));
      expect(kotlin, contains('conn.closeCircuit(id, false)'));
      expect(kotlin, contains('builtGeneralCircuitIds'));
      // Waits for the new circuit to be BUILT before reporting, bounded.
      expect(kotlin, contains('NEW_CIRCUIT_TIMEOUT_MS'));
      expect(kotlin, contains('parts[1] == "BUILT"'));
    });

    test('Dart never fakes success while Tor is still connected', () {
      expect(
        provider,
        contains('if (!wanted && state.phase == TorPhase.off) return true;'),
      );
      expect(provider, contains('PlatformService.instance.newTorCircuit()'));
    });

    test('circuit popup: busy state, feedback, exit change, gated button', () {
      expect(sheet, contains("ValueKey('tor-new-circuit')"));
      expect(sheet, contains('_circuitBusy'));
      expect(sheet, contains("'Rotating…'"));
      expect(
        sheet,
        contains('onPressed: (_busy || !torUsable) ? null : _newCircuit'),
      );
      expect(
        sheet,
        contains('Could not rotate the circuit. Is Tor connected?'),
      );
      expect(sheet, contains('New circuit ready. New exit:'));
      expect(sheet, contains('ref.read(torProvider.notifier).newCircuit()'));
    });

    test('circuit popup New identity burns, rotates and opens a fresh tab', () {
      expect(sheet, contains("ValueKey('tor-new-identity')"));
      expect(sheet, contains('_identityBusy'));
      expect(sheet, contains('runNewTorIdentity(ref)'));
      expect(sheet, isNot(contains('createTab(kind: TabKind.onion)')));
      expect(sheet, contains('New Tor identity ready.'));
      expect(sheet, contains('New identity did not finish.'));
      // Old path kept Dart tabs/URLs and bypassed queue/exit refresh.
      expect(sheet, isNot(contains('PlatformService.instance.newIdentity()')));
    });

    test('Home card confirms success, not only failure', () {
      expect(
        home,
        contains('New circuit ready. New connections use the new exit.'),
      );
      expect(home, contains('Could not rotate the circuit. Try again.'));
    });
  });
}
