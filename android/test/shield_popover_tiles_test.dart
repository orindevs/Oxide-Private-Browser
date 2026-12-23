// Every Site controls + Boosts tile in the compact Shield sheet, tapped
// one by one: each must change its saved per-site choice and make its
// native call. Darken is the exception that must NOT reload: it
// force-darks the live page through the darkenOn/darkenOff page actions.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/site_boosts.dart';
import 'package:oxide_browser/services/site_policy.dart';
import 'package:oxide_browser/services/tor_exit.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/state/tor_provider.dart';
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
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('org.oxide.browser/gecko'),
      (call) async {
        calls.add(call);
        if (call.method == 'runPageAction') {
          final action = (call.arguments as Map)['action'];
          return <String, dynamic>{
            'ok': true,
            'value': action == 'zapPoll'
                ? jsonEncode({'state': 'done', 'selector': '.ad-banner'})
                : 'ok',
          };
        }
        return null;
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('org.oxide.browser/platform'),
      (call) async {
        calls.add(call);
        return <String, dynamic>{'ok': true};
      },
    );
    for (final channel in [
      'org.oxide.browser/tor_events',
      'org.oxide.browser/gecko_events',
    ]) {
      messenger.setMockStreamHandler(
        EventChannel(channel),
        MockStreamHandler.inline(onListen: (_, _) {}),
      );
    }
  });

  int count(String method, [String? action]) => calls
      .where(
        (c) =>
            c.method == method &&
            (action == null || (c.arguments as Map?)?['action'] == action),
      )
      .length;

  testWidgets('all 16 tiles work; Darken live with no reload', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [torProvider.overrideWith((ref) => _FakeTor())],
    );
    addTearDown(container.dispose);
    const tab = TabModel(
      id: 'yt',
      title: 'YouTube',
      url: 'https://m.youtube.com/',
      displayHost: 'm.youtube.com',
    );

    Future<void> pumpSheet() async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              // The sheet is a dialog route in the app, so the zapper's
              // Navigator.pop closes only the sheet.
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => ShieldPopover(
                      tab: tab,
                      shieldsEnabledForSite: true,
                      onToggleShields: (_) {},
                      onNewTorCircuit: () async => true,
                      onOpenPrivacySettings: () {},
                    ),
                  ),
                  child: const Text('open sheet'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('open sheet'));
      await tester.pumpAndSettle();
    }

    Future<void> tapTile(String title) async {
      final tile = find.text(title);
      expect(tile, findsOneWidget, reason: '$title tile visible');
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }

    String? override(String key) => siteOverrideValue(
      container.read(settingsProvider).siteOverridesJson,
      'm.youtube.com',
      key,
    );
    SiteBoost boost() =>
        siteBoostFor(container.read(settingsProvider), 'm.youtube.com');

    await pumpSheet();
    // Compact sheet: one grid at a time, Boosts behind its segment.
    expect(find.text('Site controls'), findsOneWidget);
    expect(find.text('Boosts'), findsOneWidget);
    expect(find.text('Darken page'), findsNothing);
    calls.clear();

    // --- Site controls (8 tiles) ---
    await tapTile('JavaScript');
    expect(override('javascript'), 'block');
    expect(count('setJavaScript'), 1);
    expect(find.text('Blocked'), findsWidgets);

    await tapTile('Cookies');
    expect(count('clearSiteCookies'), 1);
    expect(
      calls.firstWhere((c) => c.method == 'clearSiteCookies').arguments['host'],
      'm.youtube.com',
    );

    await tapTile('Location');
    expect(override('location'), 'spoof');
    expect(find.text('Mock'), findsOneWidget);

    await tapTile('Autoplay');
    expect(override('autoplay'), 'allow');

    await tapTile('Pop-ups');
    expect(override('popups'), 'allow');

    await tapTile('Desktop site');
    expect(override('desktop'), 'allow');
    expect(count('setDesktop'), 1);

    await tapTile('Shred on close');
    expect(
      container.read(settingsProvider).autoShredDomains,
      contains('m.youtube.com'),
    );

    await tapTile('Text zoom');
    expect(override('zoom'), '115');
    expect(count('setTextZoom'), greaterThanOrEqualTo(1));
    expect(find.text('115%'), findsOneWidget);

    // --- Boosts (8 tiles) ---
    await tapTile('Boosts');
    expect(find.text('JavaScript'), findsNothing);
    expect(find.text('Darken page'), findsOneWidget);

    // Darken: live force-dark, saved, and NO reload either way.
    calls.clear();
    await tapTile('Darken page');
    expect(boost().darken, isTrue);
    expect(count('runPageAction', 'darkenOn'), 1);
    expect(count('reload'), 0, reason: 'Darken must not reload');
    await tapTile('Darken page');
    expect(boost().darken, isFalse);
    expect(count('runPageAction', 'darkenOff'), 1);
    expect(count('reload'), 0, reason: 'Darken off must not reload');
    await tapTile('Darken page');
    expect(boost().darken, isTrue);

    var reloads = count('reload');
    await tapTile('Widen layout');
    expect(boost().widen, isTrue);
    expect(count('reload'), reloads + 1);

    reloads = count('reload');
    await tapTile('Sticky bars');
    expect(boost().hideSticky, isTrue);
    expect(find.text('Hidden'), findsWidgets);
    expect(count('reload'), reloads + 1);

    await tapTile('Images');
    expect(boost().hideImages, isTrue);

    await tapTile('Font size');
    expect(boost().fontPct, 110);
    expect(find.text('110%'), findsOneWidget);

    // Hide element closes the sheet, picks on the page, saves selector.
    await tapTile('Hide element');
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(count('runPageAction', 'zapStart'), 1);
    expect(boost().hidden, ['.ad-banner']);
    expect(find.byType(ShieldPopover), findsNothing);

    // Reopen for the last two tiles.
    await pumpSheet();
    await tapTile('Boosts');
    expect(find.text('1'), findsWidgets); // hidden count tile value
    await tapTile('Hidden elements');
    expect(find.text('.ad-banner'), findsOneWidget);
    await tester.tap(find.byTooltip('Show again'));
    await tester.pumpAndSettle();
    expect(boost().hidden, isEmpty);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(find.text('Auto-reject'), findsOneWidget);
    await tapTile('Cookie banners');
    expect(override('cookieConsent'), 'allow');
    expect(find.text('Leave'), findsOneWidget);
    await tapTile('Cookie banners');
    expect(override('cookieConsent'), 'block');
    expect(find.text('Auto-reject'), findsOneWidget);

    // Segment back to Site controls; choices kept.
    await tapTile('Site controls');
    expect(find.text('JavaScript'), findsOneWidget);
    expect(override('javascript'), 'block');
    expect(tester.takeException(), isNull);
  });
}
