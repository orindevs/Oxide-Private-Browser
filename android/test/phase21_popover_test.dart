import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/tor_exit.dart';
import 'package:oxide_browser/state/tor_provider.dart';
import 'package:oxide_browser/widgets/shield_popover.dart';

/// A Tor state that never touches the native side. Only the phase is set.

/// The shared exit state for tests. It never reads the native side (21 Dec 2026).
class _NoExitState extends TorExitStateNotifier {
  _NoExitState() : super(() async => const TorExit(ok: false, reason: 'tor_not_ready'));
}

class _FakeTor extends TorNotifier {
  _FakeTor(TorPhase phase) : super(_NoExitState()) {
    state = TorStatus(phase: phase, bootstrap: phase == TorPhase.connected ? 100 : 0);
  }
}

Widget _host({required TabModel tab, required TorPhase phase, required Future<bool> Function() onNew}) {
  return ProviderScope(
    overrides: [torProvider.overrideWith((ref) => _FakeTor(phase))],
    child: MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => ShieldPopover(
                tab: tab,
                shieldsEnabledForSite: true,
                onToggleShields: (_) {},
                onNewTorCircuit: onNew,
                onOpenPrivacySettings: () {},
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  // 21 Dec 2026: the app reads saved settings at start-up. An empty in-memory store lets that read finish inside the test.
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
  group('Tor section of the shield popover (21.3, 21.4)', () {
    // Owner, 23 Dec 2026: the Tor connected bar must not show in a normal
    // tab's shield while Tor is connected for a Tor tab. The only Tor item a
    // normal tab keeps is the Open Current Page in Tor Tab button.
    testWidgets('a standard tab with Tor connected shows no Tor bar, exit or circuit, only the open-in-Tor button', (tester) async {
      final tab = TabModel.newTab(id: 'a', kind: TabKind.standard);
      await tester.pumpWidget(_host(tab: tab, phase: TorPhase.connected, onNew: () async => true));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Tor connected'), findsNothing);
      expect(find.text('Tor exit'), findsNothing);
      expect(find.text('New Tor Circuit'), findsNothing);
      // This tab is not routed through Tor, so its route reads Direct.
      expect(find.text('Direct'), findsOneWidget);
      expect(find.text('Tor'), findsNothing);
      await tester.tap(find.text('Route'));
      await tester.pumpAndSettle();
      expect(find.text('Open Current Page in Tor Tab'), findsOneWidget);
    });

    testWidgets('a private tab with Tor connected also shows no Tor bar', (tester) async {
      final tab = TabModel.newTab(id: 'p', kind: TabKind.privateTab);
      await tester.pumpWidget(_host(tab: tab, phase: TorPhase.connected, onNew: () async => true));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Tor connected'), findsNothing);
      expect(find.text('Tor exit'), findsNothing);
      expect(find.text('New Tor Circuit'), findsNothing);
      expect(find.text('Direct'), findsOneWidget);
    });

    testWidgets('a Tor tab with Tor connected shows the connected bar, exit row and New Tor Circuit', (tester) async {
      final tab = TabModel.newTab(id: 't', kind: TabKind.onion);
      await tester.pumpWidget(_host(tab: tab, phase: TorPhase.connected, onNew: () async => true));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Tor connected'), findsOneWidget);
      expect(find.text('Tor exit'), findsOneWidget);
      expect(find.text('New Tor Circuit'), findsOneWidget);
      expect(find.text('Tor'), findsOneWidget, reason: 'route tile');
      expect(find.text('Open Current Page in Tor Tab'), findsNothing);
    });

    testWidgets('a standard tab with Tor off shows neither', (tester) async {
      final tab = TabModel.newTab(id: 'b', kind: TabKind.standard);
      await tester.pumpWidget(_host(tab: tab, phase: TorPhase.off, onNew: () async => true));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Tor connected'), findsNothing);
      expect(find.text('Tor exit'), findsNothing);
      expect(find.text('New Tor Circuit'), findsNothing);
    });

    testWidgets('New Tor Circuit shows a busy state and then the result, and stays on screen', (tester) async {
      final tab = TabModel.newTab(id: 'c', kind: TabKind.onion);
      final gate = Completer<bool>();
      await tester.pumpWidget(_host(tab: tab, phase: TorPhase.connected, onNew: () => gate.future));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('New Tor Circuit'));
      await tester.pump();
      expect(find.text('Requesting…'), findsOneWidget, reason: 'busy label while waiting');

      gate.complete(true);
      await tester.pumpAndSettle();
      expect(find.text('New Tor Circuit'), findsOneWidget, reason: 'back to normal after the result');
      expect(find.textContaining('New circuit requested'), findsOneWidget);
      expect(find.byType(ShieldPopover), findsOneWidget, reason: 'the popover stays open');
    });

    testWidgets('a failed New Tor Circuit says so inline', (tester) async {
      final tab = TabModel.newTab(id: 'd', kind: TabKind.onion);
      await tester.pumpWidget(_host(tab: tab, phase: TorPhase.connected, onNew: () async => false));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New Tor Circuit'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not renew the Tor circuit'), findsOneWidget);
    });
  });
}
