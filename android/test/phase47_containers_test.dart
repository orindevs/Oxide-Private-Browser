// 15 Dec 2026: containers. Auto-assign rules, slot operations, the setup and management sheets, and the
// regression for the _dependents.isEmpty crash when a container's edit sheet is opened and closed.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/services/container_rules.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';

const _channels = [
  'org.oxide.browser/platform',
  'org.oxide.browser/shield_events',
  'org.oxide.browser/tor_events',
  'org.oxide.browser/permission_events',
  'org.oxide.browser/gecko',
  'org.oxide.browser/gecko_events',
];

void _mockChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in _channels) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
      if (call.method == 'vaultAvailable') {
        return {'ok': true, 'available': false};
      }
      return <String, Object?>{'ok': true, 'available': false, 'status': 'off'};
    });
  }
  messenger.setMockStreamHandler(
    const EventChannel('org.oxide.browser/addon_events'),
    MockStreamHandler.inline(onListen: (args, events) {}, onCancel: (args) {}),
  );
}

Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _pumpApp(WidgetTester tester, Map<String, Object> prefs) async {
  _mockChannels();
  SharedPreferences.setMockInitialValues(prefs);
  tester.view.physicalSize = const Size(390, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(const ProviderScope(child: OxideApp()));
  await _settle(tester);
}

Future<void> _push(WidgetTester tester, Widget page) async {
  final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
  nav.push(MaterialPageRoute(builder: (_) => page));
  await tester.pump();
  await _settle(tester, 10);
}

void main() {
  group('Host rules', () {
    test('normalizeHost keeps a bare host and rejects anything else', () {
      expect(
        ContainerRules.normalizeHost('Work.Example.com'),
        'work.example.com',
      );
      expect(
        ContainerRules.normalizeHost('https://work.example.com/inbox?x=1'),
        'work.example.com',
      );
      expect(
        ContainerRules.normalizeHost('work.example.com:8443'),
        'work.example.com',
      );
      expect(
        ContainerRules.normalizeHost('work.example.com.'),
        'work.example.com',
      );
      expect(ContainerRules.normalizeHost('localhost'), isNull);
      expect(ContainerRules.normalizeHost('bad host.com'), isNull);
      expect(ContainerRules.normalizeHost('a..b.com'), isNull);
      expect(ContainerRules.normalizeHost(''), isNull);
    });

    test('parse drops bad entries and encode round-trips', () {
      final raw = jsonEncode({
        '1': ['work.example.com', 'WORK.example.com', 'not a host'],
        '9': ['out.of.range.com'],
        '2': 'not a list',
        '0': ['shop.example.org'],
      });
      final parsed = ContainerRules.parse(raw);
      expect(parsed, {
        0: ['shop.example.org'],
        1: ['work.example.com'],
      });
      expect(ContainerRules.parse(ContainerRules.encode(parsed)), parsed);
      expect(ContainerRules.parse('not json'), isEmpty);
    });

    test('a rule covers its subdomains, the longest rule wins, and a look-alike does not match', () {
      final routes = ContainerRules.routeMap(
        jsonEncode({
          '1': ['work.example.com'],
          '2': ['example.com'],
        }),
      );
      expect(
        ContainerRules.slotForUrl('https://work.example.com/a', routes),
        1,
      );
      expect(
        ContainerRules.slotForUrl('https://mail.work.example.com/', routes),
        1,
      );
      expect(ContainerRules.slotForUrl('https://shop.example.com/', routes), 2);
      expect(
        ContainerRules.slotForUrl('https://notwork.example.com/', routes),
        2,
      );
      expect(
        ContainerRules.slotForUrl('https://evilexample.com/', routes),
        isNull,
      );
      expect(
        ContainerRules.slotForUrl('ftp://work.example.com/', routes),
        isNull,
      );
      expect(ContainerRules.slotForUrl('oxide://newtab', routes), isNull);
    });

    test('a host listed in two containers keeps the lower slot', () {
      final routes = ContainerRules.routeMap(
        jsonEncode({
          '3': ['shared.example.net'],
          '1': ['shared.example.net'],
        }),
      );
      expect(routes['shared.example.net'], 1);
    });
  });

  group('Typed addresses route to the container that owns the domain', () {
    late BrowserNotifier notifier;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      notifier = BrowserNotifier();
      notifier.containerSlotForUrl = (url) => ContainerRules.slotForUrl(
        url,
        ContainerRules.routeMap(
          jsonEncode({
            '1': ['work.example.com'],
          }),
        ),
      );
    });
    tearDown(() => notifier.dispose());

    test('a standard tab sends a matching address to its container and closes the blank tab', () {
      final blankId = notifier.createTab(kind: TabKind.standard);
      notifier.navigateTab(blankId, 'https://work.example.com/inbox');
      final tabs = notifier.state.tabs;
      expect(
        tabs.any((t) => t.id == blankId),
        isFalse,
        reason: 'blank tab closes',
      );
      final routed = tabs.singleWhere(
        (t) => t.url.contains('work.example.com'),
      );
      expect(routed.containerSlot, 1);
      expect(routed.kind, TabKind.standard);
    });

    test('an address that is not owned by a container stays in the tab', () {
      final id = notifier.createTab(kind: TabKind.standard);
      notifier.navigateTab(id, 'https://example.org/');
      expect(notifier.state.tabs.where((t) => t.containerSlot == 1), isEmpty);
      expect(notifier.state.tabs.any((t) => t.id == id), isTrue);
    });

    test('a private tab never routes, so it does not leave private mode', () {
      final id = notifier.createTab(kind: TabKind.privateTab);
      notifier.navigateTab(id, 'https://work.example.com/');
      expect(notifier.state.tabs.where((t) => t.containerSlot == 1), isEmpty);
      expect(notifier.state.tabs.any((t) => t.id == id), isTrue);
    });
  });

  group('Slot operations', () {
    test('saveContainer, setContainerDomains and clearContainerSlot touch only their slot', () async {
      SharedPreferences.setMockInitialValues({});
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(settingsProvider.notifier);

      n.saveContainer(
        0,
        name: 'Work',
        colorKey: 'emerald',
        iconKey: 'briefcase',
      );
      n.saveContainer(1, name: 'Social', colorKey: 'rose', iconKey: 'users');
      n.setContainerDomains(0, ['work.example.com']);
      n.setContainerDomains(1, ['social.example.org']);

      var s = c.read(settingsProvider);
      expect(s.containerNames.sublist(0, 2), ['Work', 'Social']);
      expect(s.containerColors[0], 'emerald');
      expect(s.containerIcons[1], 'users');
      expect(ContainerRules.parse(s.containerDomainsJson), {
        0: ['work.example.com'],
        1: ['social.example.org'],
      });

      n.clearContainerSlot(0);
      s = c.read(settingsProvider);
      expect(s.containerNames[0], '');
      expect(s.containerColors[0], kDefaultContainerColors[0]);
      expect(s.containerIcons[0], kDefaultContainerIcons[0]);
      expect(ContainerRules.parse(s.containerDomainsJson), {
        1: ['social.example.org'],
      });
      expect(s.containerNames[1], 'Social');
    });
  });

  testWidgets(
    'Containers: a preset creates the container, the management sheet opens, and edit can be opened and closed repeatedly',
    (tester) async {
      await _pumpApp(tester, {
        'has_completed_onboarding': true,
        'settings_v1': jsonEncode(const SettingsState().toJson()),
      });
      await _push(tester, const SettingsScreen());
      await tester.tap(find.text('Containers'));
      await _settle(tester, 10);
      expect(tester.takeException(), isNull);

      // An unset slot opens the setup sheet with presets.
      await tester.tap(find.text('Container 1: not set'));
      await _settle(tester, 10);
      expect(find.text('Set up container 1'), findsOneWidget);
      expect(find.text('QUICK PRESETS'), findsOneWidget);

      // One tap on a preset creates it.
      await tester.tap(find.text('Work'));
      await _settle(tester, 10);
      expect(find.text('Set up container 1'), findsNothing);
      expect(find.text('Work'), findsOneWidget);
      expect(
        find.text('0 open tabs · storage size not measured'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // A configured container opens the management sheet.
      await tester.tap(find.text('Work'));
      await _settle(tester, 10);
      expect(find.text('Open New Tab in Work'), findsOneWidget);
      expect(find.text('Always Open These Sites in Work'), findsOneWidget);
      expect(find.text('Clear Container Cookies & Storage'), findsOneWidget);
      expect(find.text('Reset / Delete Container'), findsOneWidget);

      // Regression for the _dependents.isEmpty crash: open the edit sheet, close it with Cancel, and repeat.
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('Edit name, colour & icon'));
        await _settle(tester, 10);
        expect(find.text('Edit container'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await _settle(tester, 10);
        expect(tester.takeException(), isNull, reason: 'cancel round $i');
        await tester.tap(find.text('Work').last);
        await _settle(tester, 10);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Edit sheet saves a new name and rejects an empty one', (
    tester,
  ) async {
    final s = const SettingsState().copyWith(
      containerNames: const ['Work', '', '', '', ''],
    );
    await _pumpApp(tester, {
      'has_completed_onboarding': true,
      'settings_v1': jsonEncode(s.toJson()),
    });
    await _push(tester, const SettingsScreen());
    await tester.tap(find.text('Containers'));
    await _settle(tester, 10);

    await tester.tap(find.text('Work'));
    await _settle(tester, 10);
    await tester.tap(find.text('Edit name, colour & icon'));
    await _settle(tester, 10);

    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await _settle(tester, 6);
    expect(find.text('Enter a name.'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Office');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await _settle(tester, 10);
    expect(tester.takeException(), isNull);
    expect(find.text('Office'), findsOneWidget);
  });

  testWidgets(
    'Always Open These Sites: add a domain, reject a bad one, remove a domain',
    (tester) async {
      final s = const SettingsState().copyWith(
        containerNames: const ['Work', '', '', '', ''],
      );
      await _pumpApp(tester, {
        'has_completed_onboarding': true,
        'settings_v1': jsonEncode(s.toJson()),
      });
      await _push(tester, const SettingsScreen());
      await tester.tap(find.text('Containers'));
      await _settle(tester, 10);
      await tester.tap(find.text('Work'));
      await _settle(tester, 10);
      await tester.tap(find.text('Always Open These Sites in Work'));
      await _settle(tester, 10);

      await tester.enterText(find.byType(TextField), 'not a host');
      await tester.tap(find.text('Add'));
      await _settle(tester, 6);
      expect(find.textContaining('Enter a domain such as'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'work.example.com');
      await tester.tap(find.text('Add'));
      await _settle(tester, 10);
      // The input's hint is the same text, so the list row is checked through its remove button.
      expect(find.byTooltip('Remove work.example.com'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('Remove work.example.com'));
      await _settle(tester, 10);
      expect(find.byTooltip('Remove work.example.com'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
