// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

// Centre-button action, Burn history range, and Shield confirm-before-burn.
// The Burn glyph is always the flame; there is no icon picker.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/burn_settings_screen.dart';
import 'package:oxide_browser/services/app_language.dart';
import 'package:oxide_browser/services/tor_exit.dart';
import 'package:oxide_browser/state/burn_scope.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/state/tor_provider.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';
import 'package:oxide_browser/widgets/floating_nav_dock.dart';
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
  tearDown(() => AppStrings.current = AppLanguage.english);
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

  test('defaults keep the original Burn: everything, centre Burn', () {
    const s = SettingsState();
    expect(s.burnRange, BurnRange.everything);
    expect(s.dockCenterAction, DockCenterAction.burn);
    expect(s.burnRange.since(DateTime(2026)), isNull);
  });

  test('range options are 24h, 7, 14, 21 days, everything', () {
    expect(BurnRange.values.map((r) => r.label).toList(), [
      'Last 24 hours',
      'Last 7 days',
      'Last 14 days',
      'Last 21 days',
      'Everything',
    ]);
    final now = DateTime(2026, 12, 25, 12);
    expect(
      BurnRange.last24Hours.since(now),
      now.subtract(const Duration(hours: 24)),
    );
    expect(BurnRange.last7Days.since(now), DateTime(2026, 12, 18, 12));
    expect(BurnRange.last14Days.since(now), DateTime(2026, 12, 11, 12));
    expect(BurnRange.last21Days.since(now), DateTime(2026, 12, 4, 12));
  });

  test('range and centre action round-trip JSON, bad values fall back', () {
    const s = SettingsState(
      burnRange: BurnRange.last14Days,
      dockCenterAction: DockCenterAction.settings,
    );
    final back = settingsStateFromJson(s.toJson(), const SettingsState());
    expect(s.toJson().containsKey('burnIcon'), isFalse);
    expect(back.burnRange, BurnRange.last14Days);
    expect(back.dockCenterAction, DockCenterAction.settings);
    final bad = settingsStateFromJson({
      'burnIcon': 'rocket',
      'burnRange': 'lastHour',
      'dockCenterAction': 'home',
    }, const SettingsState());
    expect(bad.burnRange, BurnRange.everything);
    expect(bad.dockCenterAction, DockCenterAction.burn);
  });

  test('history count follows the range boundary exactly', () {
    final now = DateTime(2026, 12, 25, 12);
    Map<String, dynamic> row(DateTime at) => {
      'url': 'https://example.com/',
      'title': 'x',
      'at': at.millisecondsSinceEpoch,
    };
    final rows = [
      row(now),
      row(now.subtract(const Duration(hours: 24))), // boundary: inside
      row(now.subtract(const Duration(hours: 24, seconds: 1))),
      row(now.subtract(const Duration(days: 20))),
      {'url': 'https://example.com/', 'title': 'unstamped'},
    ];
    expect(burnHistoryInRangeCount(rows, BurnRange.last24Hours, now), 2);
    expect(burnHistoryInRangeCount(rows, BurnRange.last21Days, now), 4);
    expect(burnHistoryInRangeCount(rows, BurnRange.everything, now), 5);
  });

  test('summary names the range only when it is limited', () {
    expect(
      burnSummaryFor(
        BurnScope.standard,
        const BurnProgress(
          BurnStage.done,
          tabsClosed: 2,
          historyEntries: 5,
          range: BurnRange.last7Days,
        ),
      ),
      'Burned 2 tabs · 5 history entries (Last 7 days), cookies & cache cleared.',
    );
    expect(
      burnSummaryFor(
        BurnScope.standard,
        const BurnProgress(BurnStage.done, tabsClosed: 2, historyEntries: 5),
      ),
      'Burned 2 tabs · 5 history entries, cookies & cache cleared.',
    );
  });

  test('confirm body states scope, range and the whole-cookie wipe', () {
    expect(
      burnConfirmBody(BurnScope.standard, BurnRange.last14Days),
      contains('history from last 14 days'),
    );
    expect(
      burnConfirmBody(BurnScope.standard, BurnRange.last14Days),
      contains('all cookies, cache and site data'),
    );
    expect(
      burnConfirmBody(BurnScope.standard, BurnRange.last14Days),
      contains('Older history stays'),
    );
    expect(
      burnConfirmBody(BurnScope.standard, BurnRange.everything),
      contains('all history'),
    );
    expect(
      burnConfirmBody(BurnScope.private, BurnRange.last24Hours),
      contains('all Private tabs'),
    );
    expect(
      burnConfirmBody(BurnScope.tor, BurnRange.last24Hours),
      contains('new circuit'),
    );
  });

  test('new Burn strings translate in every interface language', () {
    const strings = [
      'History range and wipe on exit',
      'Button action, history range and wipe on exit',
      'Centre button',
      'History to burn',
      'The range limits standard history and recently closed tabs. Cookies, cache, site data, archived tabs and logs are always cleared fully, and Private and Tor Burns always wipe their whole session.',
      'Last 24 hours',
      'Last 7 days',
      'Last 14 days',
      'Last 21 days',
      'Everything',
      'Burned {0} · {1} history entry ({2}), cookies & cache cleared.',
      'Burned {0} · {1} history entries ({2}), cookies & cache cleared.',
      'This closes all Private tabs and wipes their private storage. It cannot be undone.',
      'This closes all Tor tabs, wipes their Tor storage and asks Tor for a new circuit. It cannot be undone.',
      'This closes all standard tabs and wipes all history, cookies, cache and site data. It cannot be undone.',
      'This closes all standard tabs and wipes history from {0}, plus all cookies, cache and site data. Older history stays. It cannot be undone.',
    ];
    for (final lang in AppLanguage.values.skip(1)) {
      AppStrings.current = lang;
      for (final s in strings) {
        expect(s.tr, isNot(s), reason: '${lang.name}: $s');
        expect(s.tr.trim(), isNotEmpty, reason: '${lang.name}: $s');
      }
    }
  });

  testWidgets('Burn settings: centre action and range, no icon picker', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: BurnSettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('CENTRE BUTTON'), findsOneWidget);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(
      container.read(settingsProvider).dockCenterAction,
      DockCenterAction.settings,
    );
    expect(find.text('BURN BUTTON ICON'), findsNothing);
    for (final label in [
      'Flame',
      'Trash',
      'Eraser',
      'Shredder',
      'Ghost',
      'Zap',
    ]) {
      expect(find.text(label), findsNothing, reason: label);
    }
    // The Burn tile keeps the flame glyph.
    expect(
      find.byWidgetPredicate((w) => w is OxideIcon && w.name == 'burn_flame'),
      findsWidgets,
    );
    expect(find.text('HISTORY TO BURN'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Last 14 days'), 120);
    await tester.tap(find.text('Last 14 days'));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).burnRange, BurnRange.last14Days);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Shield Burn asks first; cancel burns nothing', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var burns = 0;
    const tab = TabModel(
      id: 't1',
      title: 'Example',
      url: 'https://example.com/',
      displayHost: 'example.com',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [torProvider.overrideWith((ref) => _FakeTor())],
        child: MaterialApp(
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
              onOpenPrivacySettings: () {},
              onBurn: () => burns++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Burn'), findsOneWidget);
    expect(find.text('Site Settings'), findsOneWidget);

    await tester.tap(find.text('Burn'));
    await tester.pumpAndSettle();
    expect(find.text('Burn this mode?'), findsOneWidget);
    expect(find.textContaining('all history'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(burns, 0);
    expect(find.byType(ShieldPopover), findsOneWidget);

    await tester.tap(find.text('Burn'));
    await tester.pumpAndSettle();
    // Dialog Burn is the last 'Burn' text (footer is behind the dialog).
    await tester.tap(find.text('Burn').last);
    await tester.pumpAndSettle();
    expect(burns, 1);
  });

  testWidgets('dock centre Settings gear opens Settings, never Burn', (
    tester,
  ) async {
    var burns = 0;
    var settings = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FloatingNavDock(
            tabCount: 1,
            onSearch: () {},
            onNewTab: () {},
            onNewPrivateTab: () {},
            onNewOnionTab: () {},
            onTabs: () {},
            onBurn: () => burns++,
            centerAction: DockCenterAction.settings,
            onSettings: () => settings++,
            onMore: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate((w) => w is OxideIcon && w.name == 'settings'),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate((w) => w is OxideIcon && w.name == 'burn_flame'),
      findsNothing,
    );
    await tester.tap(find.bySemanticsLabel('Settings'));
    await tester.pumpAndSettle();
    expect(settings, 1);
    expect(burns, 0);
  });

  testWidgets('golden: Burn settings screen', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: BurnSettingsScreen())),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(BurnSettingsScreen),
      matchesGoldenFile('goldens/burn_settings.png'),
    );
  });

  testWidgets('golden: Shield popover with Burn footer', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const tab = TabModel(
      id: 't1',
      title: 'Example',
      url: 'https://example.com/',
      displayHost: 'example.com',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [torProvider.overrideWith((ref) => _FakeTor())],
        child: MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            switchTheme: OxideColors.switchTheme,
          ),
          home: Scaffold(
            backgroundColor: const Color(0xFF121214),
            body: ShieldPopover(
              tab: tab,
              shieldsEnabledForSite: true,
              onToggleShields: (_) {},
              onNewTorCircuit: () async => true,
              onOpenPrivacySettings: () {},
              onBurn: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShieldPopover),
      matchesGoldenFile('goldens/shield_burn_footer.png'),
    );
  });

  testWidgets('golden: Shield Burn confirmation', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const tab = TabModel(
      id: 't1',
      title: 'Example',
      url: 'https://example.com/',
      displayHost: 'example.com',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [torProvider.overrideWith((ref) => _FakeTor())],
        child: MaterialApp(
          theme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            switchTheme: OxideColors.switchTheme,
          ),
          home: Scaffold(
            backgroundColor: const Color(0xFF121214),
            body: ShieldPopover(
              tab: tab,
              shieldsEnabledForSite: true,
              onToggleShields: (_) {},
              onNewTorCircuit: () async => true,
              onOpenPrivacySettings: () {},
              onBurn: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Burn'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(AlertDialog),
      matchesGoldenFile('goldens/shield_burn_confirm.png'),
    );
  });
}
