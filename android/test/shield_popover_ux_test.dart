import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/tor_exit.dart';
import 'package:oxide_browser/state/tor_provider.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/widgets/shield_popover.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoExitState extends TorExitStateNotifier {
  _NoExitState()
    : super(() async => const TorExit(ok: false, reason: 'tor_not_ready'));
}

class _FakeTor extends TorNotifier {
  _FakeTor() : super(_NoExitState()) {
    state = const TorStatus(phase: TorPhase.off);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('org.oxide.browser/gecko'),
          (_) async => null,
        );
    for (final channel in [
      'org.oxide.browser/tor_events',
      'org.oxide.browser/gecko_events',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            EventChannel(channel),
            MockStreamHandler.inline(onListen: (_, _) {}),
          );
    }
  });

  Future<void> pumpPopover(
    WidgetTester tester, {
    VoidCallback? onSettings,
  }) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const tab = TabModel(
      id: 'amo',
      title: 'ClearURLs',
      url: 'https://addons.mozilla.org/en-US/firefox/addon/clearurls/',
      displayHost: 'addons.mozilla.org',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [torProvider.overrideWith((ref) => _FakeTor())],
        child: MaterialApp(
          // Real app switch theme: a bare MaterialApp shows Flutter's
          // default purple M3 toggle, which Oxide never ships.
          theme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            switchTheme: OxideColors.switchTheme,
          ),
          home: Scaffold(
            body: ShieldPopover(
              tab: tab,
              shieldsEnabledForSite: true,
              onToggleShields: (_) {},
              onNewTorCircuit: () async => true,
              onOpenPrivacySettings: onSettings ?? () {},
              recentBlockedHosts: const [
                'googleads.g.doubleclick.net',
                'm.youtube.com',
                'static.doubleclick.net',
                'play.google.com',
                'extra-one.example',
                'extra-two.example',
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('compact segmented sheet, sticky footer', (tester) async {
    var settingsOpened = false;
    await pumpPopover(tester, onSettings: () => settingsOpened = true);

    // Compact: Site controls / Boosts segment, one tile grid at a time.
    expect(find.text('Site controls'), findsOneWidget);
    expect(find.text('Boosts'), findsOneWidget);
    expect(find.text('JavaScript'), findsOneWidget);
    expect(find.text('Allowed'), findsWidgets);
    expect(find.text('Darken page'), findsNothing);
    // The whole sheet ends well above the 700 px test screen bottom now
    // (it used to fill nearly the full height with both grids stacked).
    expect(tester.getRect(find.text('Site Settings')).bottom, lessThan(640));
    expect(tester.takeException(), isNull);

    // Footer is sticky: fully on screen and tappable without scrolling,
    // even though the controls overflow the popover height.
    final footer = find.text('Site Settings');
    expect(footer, findsOneWidget);
    expect(tester.getRect(footer).bottom, lessThanOrEqualTo(700));
    await tester.tap(footer);
    await tester.pumpAndSettle();
    expect(settingsOpened, isTrue);
  });

  testWidgets('boosts segment and blocked list caps at three', (tester) async {
    await pumpPopover(tester);
    await tester.tap(find.text('Boosts'));
    await tester.pumpAndSettle();
    expect(find.text('Darken page'), findsOneWidget);
    expect(find.text('Cookie banners'), findsOneWidget);
    expect(find.text('Auto-reject'), findsOneWidget);
    expect(find.text('JavaScript'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('RECENTLY BLOCKED'),
      160,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('googleads.g.doubleclick.net'), findsOneWidget);
    expect(find.text('extra-one.example'), findsNothing);
    expect(find.text('+3 more in Site Settings'), findsOneWidget);
    // Footer still visible after scrolling to the end.
    expect(
      tester.getRect(find.text('Site Settings')).bottom,
      lessThanOrEqualTo(700),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('shield toggle follows accent, never default purple', (
    tester,
  ) async {
    await pumpPopover(tester);
    final toggle = tester.widget<Switch>(find.byType(Switch).first);
    expect(toggle.activeTrackColor, OxideColors.accentPrimary);
    expect(toggle.activeThumbColor, OxideColors.white);
    // Shared theme token every other toggle in the app inherits.
    final track = OxideColors.switchTheme.trackColor!;
    expect(track.resolve({WidgetState.selected}), OxideColors.accentPrimary);
  });

  testWidgets('golden', (tester) async {
    await pumpPopover(tester);
    await expectLater(
      find.byType(ShieldPopover),
      matchesGoldenFile('goldens/shield_popover.png'),
    );
  });

  testWidgets('golden boosts', (tester) async {
    await pumpPopover(tester);
    await tester.tap(find.text('Boosts'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShieldPopover),
      matchesGoldenFile('goldens/shield_popover_boosts.png'),
    );
  });
}
