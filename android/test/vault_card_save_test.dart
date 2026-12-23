import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/vault_screen.dart';
import 'package:oxide_browser/services/vault_store.dart';

void main() {
  group('VaultCard.validationError', () {
    test('emulator input 4242 / 12 / 2030 / 123 names the real problem', () {
      final err = VaultCard.validationError(
        number: '4242',
        expiryMonth: '12',
        expiryYear: '2030',
        cvv: '123',
      );
      expect(err, contains('full card number'));
      expect(err, contains('Nothing was saved'));
    });

    test('full test card passes; bad expiry and code are specific', () {
      expect(
        VaultCard.validationError(
          number: '4242 4242 4242 4242',
          expiryMonth: '12',
          expiryYear: '2030',
          cvv: '123',
        ),
        isNull,
      );
      expect(
        VaultCard.validationError(
          number: '4242 4242 4242 4242',
          expiryMonth: '13',
          expiryYear: '2030',
          cvv: '123',
        ),
        contains('expiry'),
      );
      expect(
        VaultCard.validationError(
          number: '4242 4242 4242 4242',
          expiryMonth: '12',
          expiryYear: '2030',
          cvv: '12',
        ),
        contains('security code'),
      );
    });

    test('biometric failures explain nothing was saved', () {
      expect(vaultErrorText('auth_error:11'), contains('No fingerprint'));
      expect(vaultErrorText('auth_error:11'), contains('Nothing was saved'));
      expect(vaultErrorText('prompt_error'), contains('Nothing was saved'));
      expect(vaultErrorText('auth_error:10'), contains('Nothing was saved'));
    });
  });

  testWidgets('card dialog stays open on invalid input and biometric failure, '
      'closes only after the write persists', (tester) async {
    const channel = MethodChannel('org.oxide.browser/platform');
    var writeFails = true;
    String? writtenJson;
    var writeCalls = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      switch (call.method) {
        case 'vaultRead':
          return {'ok': true, 'json': '[]'};
        case 'vaultWrite':
          writeCalls++;
          if (writeFails) {
            return {'ok': false, 'reason': 'auth_error:11'};
          }
          writtenJson = (call.arguments as Map)['json'] as String;
          return {'ok': true};
        default:
          return {'ok': true};
      }
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
      VaultStore.instance.lock();
      VaultStore.instance.idleLockDurationForTest =
          VaultStore.defaultIdleLockDuration;
    });
    VaultStore.instance.idleLockDurationForTest = Duration.zero;
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(home: VaultScreen()));
    await tester.tap(find.text('Unlock vault'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Add card'));
    await tester.tap(find.text('Add card'));
    await tester.pumpAndSettle();

    // Search field is 0; dialog: Label, Card number, Name, Month, Year, Code.
    Future<void> fill(int index, String value) async {
      await tester.enterText(find.byType(TextField).at(index), value);
    }

    // Exact emulator repro: short number, valid expiry/code.
    await fill(2, '4242');
    await fill(4, '12');
    await fill(5, '2030');
    await fill(6, '123');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.textContaining('full card number'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget); // dialog kept open
    expect(writeCalls, 0); // never reached persistence

    // Valid card, but the biometric write fails (no fingerprint
    // enrolled, as on an emulator): error stays inline, input kept.
    await fill(2, '4242 4242 4242 4242');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(writeCalls, 1);
    expect(find.textContaining('No fingerprint'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget); // dialog kept open
    expect(VaultStore.instance.cards, isEmpty);

    // Retry succeeds: dialog closes, card listed, envelope persisted.
    writeFails = false;
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('Save'), findsNothing); // dialog closed
    expect(find.textContaining('•••• 4242'), findsOneWidget);
    expect(find.text('No cards saved'), findsNothing);
    final envelope = jsonDecode(writtenJson!) as Map<String, dynamic>;
    final cards = envelope['cards'] as List;
    expect(cards, hasLength(1));
    expect((cards.single as Map)['number'], '4242 4242 4242 4242');

    // Let the success toast expire and dispose (locks the vault).
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpWidget(const SizedBox());
  });
}
