// Oxide Shield shows its uBlock Origin group (status + "Let uBlock Origin
// handle blocking") only while uBlock is activated: installed AND enabled in
// the native add-on list. Missing or turned off, the group and its settings
// search rows are hidden; the default-on pending card in Extensions stays, and
// Oxide's own 'uBlock Origin – Filters & Badware' filter list stays visible.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/services/addon_service.dart';
import 'package:oxide_browser/services/ublock_state.dart';

const _channels = [
  'org.oxide.browser/platform',
  'org.oxide.browser/shield_events',
  'org.oxide.browser/tor_events',
  'org.oxide.browser/permission_events',
  'org.oxide.browser/gecko',
  'org.oxide.browser/gecko_events',
];

/// The native add-on list the mocked channel reports. Null = uBlock missing.
Map<String, Object?>? _ublockRow;

void _mockChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in _channels) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
      if (call.method == 'vaultAvailable') {
        return {'ok': true, 'available': false};
      }
      return <String, Object?>{
        'ok': false,
        'available': false,
        'status': 'off',
      };
    });
  }
  messenger.setMockMethodCallHandler(
    const MethodChannel('org.oxide.browser/addons'),
    (call) async {
      switch (call.method) {
        case 'list':
          return <Object?>[?_ublockRow];
        case 'privateAllowed':
          return true;
        default:
          return <String, Object?>{'ok': false};
      }
    },
  );
  messenger.setMockStreamHandler(
    const EventChannel('org.oxide.browser/addon_events'),
    MockStreamHandler.inline(onListen: (args, events) {}, onCancel: (args) {}),
  );
}

Map<String, Object?> _row({required bool enabled}) => {
  'id': kUblockId,
  'name': 'uBlock Origin',
  'version': '1.77.4',
  'description': '',
  'enabled': enabled,
  'allowedInPrivateBrowsing': true,
  'privateChoice': true,
  'bundled': false,
};

Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _pumpSettings(WidgetTester tester, {String? initialQuery}) async {
  _mockChannels();
  SharedPreferences.setMockInitialValues({'has_completed_onboarding': true});
  // Tall surface: the whole settings/shield list builds at once.
  tester.view.physicalSize = const Size(390, 3200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(const ProviderScope(child: OxideApp()));
  await _settle(tester);
  final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
  nav.push(
    MaterialPageRoute(
      builder: (_) => SettingsScreen(initialQuery: initialQuery),
    ),
  );
  await tester.pump();
  await _settle(tester, 10);
  expect(tester.takeException(), isNull);
}

Future<void> _openShields(WidgetTester tester) async {
  await tester.tap(find.text('Oxide Shields'));
  await _settle(tester, 10);
  expect(tester.takeException(), isNull);
}

void main() {
  group('ublockStateFromAddons', () {
    AddonInfo info(String id, bool enabled) =>
        AddonInfo(id: id, name: id, version: '1', enabled: enabled);

    test('missing when uBlock is not in the list', () {
      expect(ublockStateFromAddons(const []), UblockState.missing);
      expect(
        ublockStateFromAddons([info('other@example.org', true)]),
        UblockState.missing,
      );
    });

    test('installed but disabled is not activated', () {
      final state = ublockStateFromAddons([info(kUblockId, false)]);
      expect(state, UblockState.disabled);
      expect(state.isActivated, isFalse);
      expect(ublockStateLine(state), contains('turned off'));
    });

    test('installed and enabled is activated', () {
      final state = ublockStateFromAddons([
        info('other@example.org', false),
        info(kUblockId, true),
      ]);
      expect(state, UblockState.installed);
      expect(state.isActivated, isTrue);
    });

    test('no other state counts as activated', () {
      for (final s in UblockState.values) {
        expect(s.isActivated, s == UblockState.installed, reason: s.name);
      }
    });
  });

  testWidgets('missing: Shield hides the uBlock group, search hides its '
      'rows, Extensions default-on card stays', (tester) async {
    _ublockRow = null;
    await _pumpSettings(tester, initialQuery: 'ublock');
    // Search: no Shield uBlock rows, but Extensions (default-on card) and
    // Oxide's own uBlock-named filter list are still findable.
    expect(find.text('uBlock Origin'), findsNothing);
    expect(find.text('Let uBlock Origin handle blocking'), findsNothing);
    expect(find.text('Extensions & Add-ons'), findsOneWidget);
    expect(find.text('uBlock Origin – Filters & Badware'), findsOneWidget);

    await tester.tap(find.text('Extensions & Add-ons'));
    await _settle(tester, 10);
    expect(tester.takeException(), isNull);
    expect(find.text('uBlock Origin'), findsOneWidget);
    expect(find.textContaining('On by default'), findsOneWidget);
  });

  testWidgets('missing: Shields screen has no uBlock group', (tester) async {
    _ublockRow = null;
    await _pumpSettings(tester);
    await _openShields(tester);
    expect(find.text('UBLOCK ORIGIN'), findsNothing);
    expect(find.text('Let uBlock Origin handle blocking'), findsNothing);
    // Oxide Shield's own lists are untouched.
    expect(find.text('FILTER LISTS'), findsOneWidget);
    expect(find.text('uBlock Origin – Filters & Badware'), findsOneWidget);
  });

  testWidgets('disabled: Shield group and search rows stay hidden', (
    tester,
  ) async {
    _ublockRow = _row(enabled: false);
    await _pumpSettings(tester, initialQuery: 'ublock');
    expect(find.text('uBlock Origin'), findsNothing);
    expect(find.text('Let uBlock Origin handle blocking'), findsNothing);
    expect(find.text('Extensions & Add-ons'), findsOneWidget);
  });

  testWidgets('disabled: Shields screen has no uBlock group', (tester) async {
    _ublockRow = _row(enabled: false);
    await _pumpSettings(tester);
    await _openShields(tester);
    expect(find.text('UBLOCK ORIGIN'), findsNothing);
    expect(find.text('Let uBlock Origin handle blocking'), findsNothing);
    expect(find.text('uBlock Origin – Filters & Badware'), findsOneWidget);
  });

  testWidgets('activated: search shows the Shield uBlock rows', (tester) async {
    _ublockRow = _row(enabled: true);
    await _pumpSettings(tester, initialQuery: 'ublock');
    expect(find.text('uBlock Origin'), findsOneWidget);
    expect(find.text('Let uBlock Origin handle blocking'), findsOneWidget);
    expect(find.text('Extensions & Add-ons'), findsOneWidget);
  });

  testWidgets('activated: Shields screen shows the uBlock group', (
    tester,
  ) async {
    _ublockRow = _row(enabled: true);
    await _pumpSettings(tester);
    await _openShields(tester);
    expect(find.text('UBLOCK ORIGIN'), findsOneWidget);
    expect(find.text('uBlock Origin'), findsOneWidget);
    expect(find.text('uBlock Origin is installed and on.'), findsOneWidget);
    expect(find.text('Let uBlock Origin handle blocking'), findsOneWidget);
    expect(find.text('uBlock Origin – Filters & Badware'), findsOneWidget);
  });
}
