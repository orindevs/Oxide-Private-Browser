import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/home_screen.dart';
import 'package:oxide_browser/services/tor_exit.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/tor_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Customize button visibility (22 Dec 2026): Customize belongs to the
/// normal-tab Home only. Private and Tor Home must not show it (their
/// flat surfaces are not customizable).
///
/// Screenshot evidence, regenerate with:
///   flutter test test/home_customize_visibility_test.dart --update-goldens
/// Writes docs/evidence/home-private-no-customize.png and
/// docs/evidence/home-tor-no-customize.png at 412x915 logical (2x).
/// Pixel comparison only runs under --update-goldens; normal runs still
/// assert visibility for all three tab kinds.

const _platform = MethodChannel('org.oxide.browser/platform');
const _eventChannels = [
  'org.oxide.browser/gecko_events',
  'org.oxide.browser/shield_events',
  'org.oxide.browser/tor_events',
  'org.oxide.browser/permission_events',
  'org.oxide.browser/addon_events',
];

class _NoExitState extends TorExitStateNotifier {
  _NoExitState()
    : super(() async => const TorExit(ok: false, reason: 'tor_not_ready'));
}

class _FakeTor extends TorNotifier {
  _FakeTor() : super(_NoExitState()) {
    state = const TorStatus();
  }

  @override
  Future<void> ensureRunning({String? blockedReason}) async {}
}

Widget _app(ProviderContainer c) => UncontrolledProviderScope(
  container: c,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: ThemeData.dark(),
    home: Scaffold(
      backgroundColor: const Color(0xFF0D0A0A),
      body: HomeScreen(
        onOpenSettings: () {},
        onOpenTabGrid: () {},
        onBurn: () {},
        onOpenUrl: (_) {},
        onSearch: (_) {},
      ),
    ),
  ),
);

Future<ProviderContainer> _pumpHome(
  WidgetTester tester,
  TabKind kind,
) async {
  final c = ProviderContainer(
    overrides: [torProvider.overrideWith((ref) => _FakeTor())],
  );
  addTearDown(c.dispose);
  if (kind != TabKind.standard) {
    c.read(browserProvider.notifier).createTab(kind: kind);
  }
  tester.view.physicalSize = const Size(824, 1830);
  tester.view.devicePixelRatio = 2;
  tester.view.padding = const FakeViewPadding(top: 56);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_app(c));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 350)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'coach_seen_home_v1': true});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_platform, (call) async => {'ok': true});
    for (final name in _eventChannels) {
      m.setMockMethodCallHandler(MethodChannel(name), (call) async => null);
    }
  });

  tearDown(() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_platform, null);
    for (final name in _eventChannels) {
      m.setMockMethodCallHandler(MethodChannel(name), null);
    }
  });

  testWidgets('normal Home shows Customize in the header', (tester) async {
    await _pumpHome(tester, TabKind.standard);
    expect(find.bySemanticsLabel('Customize Home'), findsOneWidget);
    expect(find.text('Customize'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('private Home shows no Customize button', (tester) async {
    await _pumpHome(tester, TabKind.privateTab);
    expect(find.text('Oxide Private'), findsOneWidget);
    expect(find.text('Customize'), findsNothing);
    expect(find.bySemanticsLabel('Customize Home'), findsNothing);
    if (autoUpdateGoldenFiles) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-private-no-customize.png'),
      );
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Tor Home shows no Customize button', (tester) async {
    await _pumpHome(tester, TabKind.onion);
    expect(find.text('Oxide Tor'), findsOneWidget);
    expect(find.text('Customize'), findsNothing);
    expect(find.bySemanticsLabel('Customize Home'), findsNothing);
    if (autoUpdateGoldenFiles) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-tor-no-customize.png'),
      );
    }
    await tester.pumpWidget(const SizedBox());
  });
}
