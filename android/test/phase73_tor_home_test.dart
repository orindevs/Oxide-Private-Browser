// 21 Dec 2026: Oxide Tor Home. Covers the three required tests:
//  1. Standard and Private tabs render the original Home.
//  2. Opening a TabKind.onion tab calls ensureRunning in the same frame and renders the purple Home.
//  3. All three Tor Circuit Status card states render without overflow. The connected state shows the
//     3-hop route, the masked IP, and a Rotate Circuit tap that re-fetches.
// Tor is a fake (no native side). The circuit read is a fake loader. Nothing here uses GeckoView.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/browser_shell.dart';
import 'package:oxide_browser/screens/home_screen.dart';
import 'package:oxide_browser/services/onion_circuit.dart';
import 'package:oxide_browser/services/tor_exit.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/tor_provider.dart';
import 'package:oxide_browser/widgets/tor_home_parts.dart';

/// Tor state with no native side. It records ensureRunning and newCircuit calls.

/// The shared exit state for tests. It never reads the native side (21 Dec 2026).
class _NoExitState extends TorExitStateNotifier {
  _NoExitState() : super(() async => const TorExit(ok: false, reason: 'tor_not_ready'));
}

class _FakeTor extends TorNotifier {
  _FakeTor(TorStatus status, [TorExitStateNotifier? exit])
      : _shared = exit ?? _NoExitState(),
        super(exit ?? _NoExitState()) {
    state = status;
  }

  final TorExitStateNotifier _shared;

  int ensureCalls = 0;
  int newCircuitCalls = 0;

  @override
  Future<void> ensureRunning({String? blockedReason}) async {
    ensureCalls++;
  }

  @override
  Future<bool> newCircuit() async {
    newCircuitCalls++;
    // The real TorNotifier.newCircuit refreshes the shared exit after NEWNYM. This fake does the same.
    await _shared.refresh();
    return true;
  }
}

const TorExit _threeHopExit = TorExit(
  ok: true,
  nick: 'exitNode',
  ip: '185.220.101.4',
  country: 'de',
  hops: [
    CircuitRelay(position: 1, nick: 'guardA', ip: '51.15.20.9', country: 'nl'),
    CircuitRelay(position: 2, nick: 'middleB', ip: '198.51.100.7', country: 'fr'),
    CircuitRelay(position: 3, nick: 'exitNode', ip: '185.220.101.4', country: 'de'),
  ],
);

/// A card that cannot yet read the circuit: the loader never completes.
Future<TorExit> Function() _pendingLoader() => () => Completer<TorExit>().future;

Future<TorExit> Function() _loaderReturning(TorExit e, List<int> calls) => () async {
      calls.add(1);
      return e;
    };

ProviderContainer _container({
  required _FakeTor tor,
  required Future<TorExit> Function() loader,
  TorExitStateNotifier? shared,
}) {
  shared ??= TorExitStateNotifier(loader);
  return ProviderContainer(overrides: [
    torProvider.overrideWith((ref) => tor),
    torExitLoaderProvider.overrideWithValue(loader),
    // 21 Dec 2026: the card reads the shared exit state, which reads the same loader.
    torExitStateProvider.overrideWith((ref) => shared!),
  ]);
}

Widget _app(ProviderContainer c, Widget child) {
  return UncontrolledProviderScope(
    container: c,
    child: MaterialApp(home: Scaffold(body: child)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Home per tab kind', () {
    testWidgets('Standard tab renders the original Home, not the Tor Home', (tester) async {
      final tor = _FakeTor(const TorStatus());
      final c = _container(tor: tor, loader: _pendingLoader());
      addTearDown(c.dispose);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_app(c, HomeScreen(
        onOpenSettings: () {},
        onOpenTabGrid: () {},
        onBurn: () {},
        onOpenUrl: (_) {},
        onSearch: (_) {},
      )));
      await tester.pump();

      expect(c.read(browserProvider).activeTab?.kind, TabKind.standard);
      expect(find.text('Oxide'), findsOneWidget);
      expect(find.text('Oxide Tor'), findsNothing);
      expect(find.text('Tor Circuit Status'), findsNothing);
      expect(find.text('Onion Protections'), findsNothing);
      expect(tor.ensureCalls, 0, reason: 'a standard Home never starts Tor');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Private tab renders the Oxide Private Home (21 Dec 2026), not the Tor Home', (tester) async {
      final tor = _FakeTor(const TorStatus());
      final c = _container(tor: tor, loader: _pendingLoader());
      addTearDown(c.dispose);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      c.read(browserProvider.notifier).createTab(kind: TabKind.privateTab);
      expect(c.read(browserProvider).activeTab?.kind, TabKind.privateTab);

      await tester.pumpWidget(_app(c, HomeScreen(
        onOpenSettings: () {},
        onOpenTabGrid: () {},
        onBurn: () {},
        onOpenUrl: (_) {},
        onSearch: (_) {},
      )));
      await tester.pump();

      expect(find.text('Oxide Private'), findsOneWidget);
      expect(find.text('Oxide Browser'), findsNothing);
      expect(find.text('Oxide Tor'), findsNothing);
      expect(find.text('Tor Circuit Status'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('onion tab start and Tor Home', () {
    testWidgets('opening an onion tab calls ensureRunning in the same frame and shows the purple Home',
        (tester) async {
      final tor = _FakeTor(const TorStatus());
      final c = _container(tor: tor, loader: _pendingLoader());
      addTearDown(c.dispose);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: BrowserShell()),
      ));
      await tester.pump();
      expect(tor.ensureCalls, 0, reason: 'Home on a standard tab does not start Tor');

      // Opening the tab: the shell listener runs synchronously inside createTab, before any frame.
      c.read(browserProvider.notifier).createTab(kind: TabKind.onion);
      expect(c.read(browserProvider).activeTab?.kind, TabKind.onion);
      expect(c.read(browserProvider).activeTab?.url, 'oxide://newtab', reason: 'the Home case, no page loaded');
      expect(tor.ensureCalls, greaterThanOrEqualTo(1), reason: 'ensureRunning must run in the same frame');

      await tester.pump();
      expect(find.text('Oxide Tor'), findsOneWidget);
      expect(find.text('Tor Circuit'), findsOneWidget);
      expect(find.text('Onion Protections'), findsOneWidget);
      expect(find.text('Oxide Browser'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('switching to an existing onion tab also starts Tor', (tester) async {
      final tor = _FakeTor(const TorStatus());
      final c = _container(tor: tor, loader: _pendingLoader());
      addTearDown(c.dispose);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final notifier = c.read(browserProvider.notifier);
      final onionId = notifier.createTab(kind: TabKind.onion);
      final stdId = notifier.createTab(kind: TabKind.standard);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: BrowserShell()),
      ));
      await tester.pump();
      final before = tor.ensureCalls;

      notifier.selectTab(onionId);
      expect(c.read(browserProvider).activeTab?.id, onionId);
      expect(tor.ensureCalls, greaterThan(before), reason: 'switching onto an onion tab starts Tor');
      expect(stdId, isNot(onionId));
      await tester.pump();
      expect(find.text('Oxide Tor'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('Tor Circuit Status card', () {
    Future<void> pumpCard(WidgetTester tester, ProviderContainer c) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      await tester.pumpWidget(_app(c, const SingleChildScrollView(child: TorCircuitCard())));
      await tester.pump();
    }

    testWidgets('starting state: percentage, progress, stage text and Configure Bridges, no overflow',
        (tester) async {
      final tor = _FakeTor(const TorStatus(phase: TorPhase.starting, bootstrap: 42, summary: 'Loading relay descriptors'));
      final c = _container(tor: tor, loader: _pendingLoader());
      addTearDown(c.dispose);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpCard(tester, c);

      expect(tester.takeException(), isNull);
      expect(find.text('42%'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.text('Loading relay descriptors'), findsOneWidget);
      expect(find.text('Configure Bridges'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('error state: reason, Retry and Configure Bridges, no overflow', (tester) async {
      final tor = _FakeTor(const TorStatus(
        phase: TorPhase.error,
        error: 'bridge_config_failed',
      ));
      final c = _container(tor: tor, loader: _pendingLoader());
      addTearDown(c.dispose);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpCard(tester, c);

      expect(tester.takeException(), isNull);
      expect(find.text('Custom bridges could not be applied, so Tor did not start.'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Configure Bridges'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('connected state: masked IP, three-hop route, no placeholder text, no overflow', (tester) async {
      final loads = <int>[];
      final tor = _FakeTor(const TorStatus(phase: TorPhase.connected, bootstrap: 100));
      final c = _container(tor: tor, loader: _loaderReturning(_threeHopExit, loads));
      addTearDown(c.dispose);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpCard(tester, c);

      expect(tester.takeException(), isNull);
      expect(loads, isNotEmpty, reason: 'the circuit is read as soon as the card shows connected');
      // The exit address is the validated IP, with its country name underneath.
      expect(find.text('185.220.101.4'), findsOneWidget);
      expect(find.text('Germany'), findsOneWidget);
      expect(find.text('New Circuit'), findsOneWidget);
      // The one-line route: device, three relays with their country codes, then the web.
      expect(find.text('Device'), findsOneWidget);
      expect(find.text('Guard'), findsOneWidget);
      expect(find.text('Middle'), findsOneWidget);
      expect(find.text('Exit'), findsOneWidget);
      expect(find.text('Web'), findsOneWidget);
      expect(find.text('NL'), findsOneWidget);
      expect(find.text('FR'), findsOneWidget);
      expect(find.text('DE'), findsOneWidget);
      expect(find.text('Tap for details'), findsOneWidget);
      // Missing data never shows a placeholder, a question mark pair, the word null, or the old zero time.
      expect(find.textContaining('null'), findsNothing);
      expect(find.textContaining('??'), findsNothing);
      expect(find.textContaining('00:00:00'), findsNothing);
      expect(find.text('—'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('connected state: Rotate Circuit calls newCircuit, shows the spinner and re-fetches', (tester) async {
      final loads = <int>[];
      final shared = TorExitStateNotifier(_loaderReturning(_threeHopExit, loads));
      final tor = _FakeTor(const TorStatus(phase: TorPhase.connected, bootstrap: 100), shared);
      final c = _container(tor: tor, loader: _loaderReturning(_threeHopExit, loads), shared: shared);
      addTearDown(c.dispose);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpCard(tester, c);
      final loadsBefore = loads.length;

      await tester.tap(find.text('New Circuit'));
      await tester.pump();
      expect(tor.newCircuitCalls, 1);
      await tester.pump();
      expect(loads.length, greaterThan(loadsBefore), reason: 'rotating re-reads the circuit');
      // Success is confirmed to the user (19 Dec 2026), not silent.
      expect(find.textContaining('New circuit ready'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('connected state: no route data falls back to plain Guard / Middle / Exit labels', (tester) async {
      final tor = _FakeTor(const TorStatus(phase: TorPhase.connected, bootstrap: 100));
      final c = _container(tor: tor, loader: () async => const TorExit(ok: false, reason: 'no_circuit'));
      addTearDown(c.dispose);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpCard(tester, c);

      expect(tester.takeException(), isNull);
      // No address is shown as a value. The honest line says the circuit is ready and waiting for a request.
      expect(find.text('Masked via Tor'), findsOneWidget);
      expect(find.text('Circuit ready · Awaiting first request'), findsOneWidget);
      expect(find.text('Guard'), findsOneWidget);
      expect(find.text('Middle'), findsOneWidget);
      expect(find.text('Exit'), findsOneWidget);
      expect(find.textContaining('00:00:00'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('Tor Home pieces', () {
    testWidgets('the onion speed dial has four bundled entries and no favicon widget', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: TorSpeedDial(onOpen: (_) {})))));
      await tester.pump();
      for (final name in ['DuckDuckGo', 'Tor Project', 'Proton', 'Wikipedia']) {
        expect(find.text(name), findsOneWidget);
      }
      expect(find.text('SecureDrop'), findsNothing);
      expect(find.byWidgetPredicate((w) => w.runtimeType.toString() == 'SiteIcon'), findsNothing);
      expect(kTorSpeedDial.map((d) => d.url), [
        'https://duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion/',
        'https://www.torproject.org/',
        'https://protonmailrmez3lotccipshtkleegetolb73fuirgj7r4o4vfu7ozyd.onion/',
        'https://en.wikipedia.org/',
      ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('status capsule wording for each phase', (tester) async {
      Future<void> capsule(TorStatus s) async {
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: TorStatusCapsule(status: s))));
        await tester.pump();
      }

      await capsule(const TorStatus(phase: TorPhase.starting, bootstrap: 7));
      expect(find.text('Connecting to Tor… 7%'), findsOneWidget);
      await capsule(const TorStatus(phase: TorPhase.connected, bootstrap: 100));
      expect(find.text('Tor Network Connected'), findsOneWidget);
      await capsule(const TorStatus(phase: TorPhase.error, error: 'x'));
      expect(find.text('Tor Connection Paused'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
