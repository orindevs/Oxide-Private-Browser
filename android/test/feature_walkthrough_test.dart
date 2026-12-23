// Feature walkthrough harness: pumps real screens, records exceptions/overflow per screen.
// Soft-fail by design: results printed as WALKTHROUGH|name|PASS/FAIL|detail and asserted only that harness ran.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/auto_shred_screen.dart';
import 'package:oxide_browser/screens/debug_logs_screen.dart';
import 'package:oxide_browser/screens/download_settings_screen.dart';
import 'package:oxide_browser/screens/downloads_screen.dart';
import 'package:oxide_browser/screens/extensions_screen.dart';
import 'package:oxide_browser/screens/history_screen.dart';
import 'package:oxide_browser/screens/never_save_screen.dart';
import 'package:oxide_browser/screens/reader_view.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/screens/tab_grid_screen.dart';
import 'package:oxide_browser/screens/userscripts_screen.dart';
import 'package:oxide_browser/screens/vault_screen.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/widgets/shield_popover.dart';

import 'support/onboarding_addon_mock.dart';

final _results = <String>[];
const _channels = [
  'org.oxide.browser/platform',
  'org.oxide.browser/shield_events',
  'org.oxide.browser/tor_events',
  'org.oxide.browser/permission_events',
  'org.oxide.browser/gecko',
  'org.oxide.browser/gecko_events',
  'org.oxide.browser/addons',
  'org.oxide.browser/boot',
];
void _mock() {
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final n in _channels) {
    m.setMockMethodCallHandler(MethodChannel(n), (call) async {
      if (call.method == 'vaultAvailable')
        return {'ok': true, 'available': false};
      if (call.method == 'list') return <Object?>[];
      if ([
        'privateAllowed',
        'networkOnline',
        'setEnabled',
        'setPrivateAllowed',
        'setExtPrivate',
        'uninstall',
        'firstFrame',
        'log',
      ].contains(call.method))
        return true;
      return <String, Object?>{
        'ok': false,
        'available': false,
        'status': 'off',
      };
    });
  }
  for (final n in ['org.oxide.browser/addon_events']) {
    m.setMockStreamHandler(
      EventChannel(n),
      MockStreamHandler.inline(onListen: (a, e) {}, onCancel: (a) {}),
    );
  }
}

Future<void> _settle(WidgetTester t, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _pumpApp(WidgetTester t, Map<String, Object> prefs) async {
  _mock();
  SharedPreferences.setMockInitialValues(prefs);
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.resetPhysicalSize);
  await t.pumpWidget(const ProviderScope(child: OxideApp()));
  await _settle(t, 10);
}

Future<void> _push(WidgetTester t, Widget page) async {
  t
      .state<NavigatorState>(find.byType(Navigator).first)
      .push(MaterialPageRoute(builder: (_) => page));
  await t.pump();
  await _settle(t, 10);
}

Future<void> _scroll(WidgetTester t) async {
  final s = find.byType(Scrollable);
  if (s.evaluate().isNotEmpty) {
    await t.drag(s.first, const Offset(0, -500));
    await _settle(t, 6);
    await t.drag(s.first, const Offset(0, -500));
    await _settle(t, 6);
  }
}

/// Runs [body], captures takeException + FlutterErrors, records result.
Future<void> _check(
  WidgetTester t,
  String name,
  Future<void> Function() body,
) async {
  final errors = <String>[];
  final prev = FlutterError.onError;
  FlutterError.onError = (d) => errors.add(d.exceptionAsString());
  try {
    await body();
  } catch (e) {
    errors.add('THROWN: $e');
  } finally {
    FlutterError.onError = prev;
  }
  Object? ex;
  while ((ex = t.takeException()) != null) {
    errors.add(ex.toString());
  }
  final uniq = errors.toSet().toList();
  final line = uniq.isEmpty
      ? 'WALKTHROUGH|$name|PASS|'
      : 'WALKTHROUGH|$name|FAIL|${uniq.join(' ;; ').replaceAll('\n', ' ')}';
  _results.add(line);
  // ignore: avoid_print
  print(line);
}

void main() {
  setUpAll(mockNetworkOffline);
  tearDownAll(() {
    File('../FEATURE_WALKTHROUGH_RAW.txt')
        .writeAsStringSync(_results.join('\n'));
  });

  testWidgets('onboarding steps 1-4', (t) async {
    await _check(t, 'onboarding', () async {
      mockAmoLookupOk();
      addTearDown(mockNetworkOffline);
      await _pumpApp(t, {});
      mockAddonInstallsOk();
      await t.tap(find.text('Get Started'));
      await _settle(t, 12);
      await t.tap(find.text('Continue'));
      await _settle(t, 12);
      await t.tap(find.text('Continue'));
      await _settle(t, 12);
      await t.tap(find.text('Continue'));
      await _settle(t, 12);
    });
  });

  testWidgets('home / browser shell', (t) async {
    await _check(t, 'home-shell', () async {
      await _pumpApp(t, {'has_completed_onboarding': true});
      await _scroll(t);
    });
  });

  testWidgets('private tab screen', (t) async {
    await _check(t, 'private-home', () async {
      await _pumpApp(t, {'has_completed_onboarding': true});
      final ctx = t.element(find.byType(MaterialApp));
      ProviderScope.containerOf(ctx)
          .read(browserProvider.notifier)
          .createTab(kind: TabKind.privateTab);
      await _settle(t, 12);
      await _scroll(t);
    });
  });

  testWidgets('onion tab screen', (t) async {
    await _check(t, 'onion-home', () async {
      await _pumpApp(t, {'has_completed_onboarding': true});
      final ctx = t.element(find.byType(MaterialApp));
      ProviderScope.containerOf(ctx)
          .read(browserProvider.notifier)
          .createTab(kind: TabKind.onion);
      await _settle(t, 12);
      await _scroll(t);
    });
  });

  final pages = <String, Widget Function()>{
    'settings': () => const SettingsScreen(),
    'history-bookmarks': () => const HistoryBookmarksScreen(),
    'downloads': () => const DownloadsScreen(),
    'download-settings': () => const DownloadSettingsScreen(),
    'vault': () => const VaultScreen(),
    'extensions': () => const ExtensionsScreen(),
    'userscripts': () => const UserscriptsScreen(),
    'auto-shred': () => const AutoShredScreen(),
    'never-save': () => const NeverSaveScreen(),
    'debug-logs': () => const DebugLogsScreen(),
    'tab-grid': () =>
        TabGridScreen(onClose: () {}, onOpenSettings: () {}, onBurn: () {}),
    'reader': () => Scaffold(
      body: ReaderView(
        article: const ReaderArticle(
          title: 'Test Article',
          byline: 'A. Author',
          host: 'example.com',
          blocks: [ReaderBlock('p', 'Hello reader world. ')],
        ),
        loading: false,
        fallbackTitle: 'Test',
        fallbackHost: 'example.com',
        prefs: const ReaderPrefs(),
        onBackToPage: () {},
        onPrefsChanged: (_) {},
      ),
    ),
  };
  for (final e in pages.entries) {
    testWidgets('screen: ${e.key}', (t) async {
      await _check(t, e.key, () async {
        await _pumpApp(t, {'has_completed_onboarding': true});
        await _push(t, e.value());
        await _scroll(t);
      });
    });
  }

  testWidgets('sync settings via Set up', (t) async {
    await _check(t, 'sync', () async {
      await _pumpApp(t, {'has_completed_onboarding': true});
      await _push(t, const SettingsScreen());
      final f = find.text('Set up');
      for (var i = 0; i < 12 && f.evaluate().isEmpty; i++) {
        await t.drag(find.byType(SettingsScreen), const Offset(0, -600));
        await _settle(t, 4);
      }
      await t.ensureVisible(f.first);
      await _settle(t, 4);
      await t.tap(f.first);
      await _settle(t, 12);
      await _scroll(t);
    });
  });
  testWidgets('shield popover', (t) async {
    await _check(t, 'shield-popover', () async {
      await _pumpApp(t, {'has_completed_onboarding': true});
      await _push(
        t,
        Scaffold(
          body: ShieldPopover(
            tab: TabModel.newTab(id: 't1'),
            shieldsEnabledForSite: true,
            onToggleShields: (_) {},
            onNewTorCircuit: () async => true,
            onOpenPrivacySettings: () {},
          ),
        ),
      );
    });
  });

  // Settings subpages reached by tapping tiles (shield, privacy, sync entry points etc.)
  for (final tile in [
    'Search engine',
    'Passwords & Autofill',
    'Appearance & Themes',
    'Tabs & Navigation',
    'Oxide Shields',
    'Privacy & Security',
    'Anti-Fingerprinting',
    'Site settings',
    'Extensions & Add-ons',
    'Containers',
    'Downloads',
    'Accessibility',
    'About Oxide Browser',
  ]) {
    testWidgets('settings subpage: $tile', (t) async {
      await _check(t, 'settings:$tile', () async {
        await _pumpApp(t, {'has_completed_onboarding': true});
        await _push(t, const SettingsScreen());
        final f = find.text(tile);
        for (var i = 0; i < 12 && f.evaluate().isEmpty; i++) {
          await t.drag(find.byType(SettingsScreen), const Offset(0, -600));
          await _settle(t, 4);
        }
        if (f.evaluate().isEmpty)
          throw StateError('tile not found after scroll: $tile');
        await t.ensureVisible(f.first);
        await _settle(t, 4);
        await t.tap(f.first);
        await _settle(t, 12);
        await _scroll(t);
      });
    });
  }
}
