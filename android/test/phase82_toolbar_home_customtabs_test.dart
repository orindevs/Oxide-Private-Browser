// Toolbar shortcut setting, Add to Home screen (pinned shortcut) and the
// Custom Tabs provider service.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/platform_service.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/widgets/floating_nav_dock.dart';
import 'package:oxide_browser/widgets/overflow_menu_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _dock({
  ToolbarShortcut shortcut = ToolbarShortcut.none,
  bool shortcutActive = false,
  VoidCallback? onShortcut,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: FloatingNavDock(
          tabCount: 1,
          onSearch: () {},
          onNewTab: () {},
          onNewPrivateTab: () {},
          onNewOnionTab: () {},
          onTabs: () {},
          onBurn: () {},
          onMore: () {},
          shortcut: shortcut,
          shortcutActive: shortcutActive,
          onShortcut: onShortcut,
        ),
      ),
    ),
  );
}

Widget _menu({VoidCallback? onAddToHome}) {
  return MaterialApp(
    home: Scaffold(
      body: OverflowMenuSheet(
        anchorRect: const Rect.fromLTWH(340, 780, 40, 40),
        bottomClearance: 56,
        onOpenSettings: () {},
        onNewTab: () {},
        onNewPrivateTab: () {},
        onNewOnionTab: () {},
        onOpenBookmarks: () {},
        onOpenHistory: () {},
        onOpenDownloads: () {},
        onReload: () {},
        onFindInPage: () {},
        onToggleReader: () {},
        onToggleDesktop: () {},
        onOpenShields: () {},
        onForward: () {},
        onBookmark: () {},
        onSaveOffline: () {},
        onShareClean: () {},
        onAddToHome: onAddToHome,
      ),
    ),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('ToolbarShortcut setting', () {
    test('defaults to none and round-trips every value through JSON', () {
      expect(const SettingsState().toolbarShortcut, ToolbarShortcut.none);
      expect(const SettingsState().toJson()['toolbarShortcut'], 'none');
      for (final v in ToolbarShortcut.values) {
        final s = const SettingsState().copyWith(toolbarShortcut: v);
        expect(s.toJson()['toolbarShortcut'], v.name);
        expect(
          settingsStateFromJson(
            s.toJson(),
            const SettingsState(),
          ).toolbarShortcut,
          v,
        );
      }
    });

    test('an unknown or wrong-typed value falls back to none', () {
      expect(
        settingsStateFromJson({
          'toolbarShortcut': 'history',
        }, const SettingsState()).toolbarShortcut,
        ToolbarShortcut.none,
      );
      expect(
        settingsStateFromJson({
          'toolbarShortcut': 3,
        }, const SettingsState()).toolbarShortcut,
        ToolbarShortcut.none,
      );
      // A payload saved before the setting existed keeps the default.
      expect(
        settingsStateFromJson({}, const SettingsState()).toolbarShortcut,
        ToolbarShortcut.none,
      );
    });

    test('provider setter updates state', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      expect(c.read(settingsProvider).toolbarShortcut, ToolbarShortcut.none);
      c
          .read(settingsProvider.notifier)
          .setToolbarShortcut(ToolbarShortcut.reader);
      expect(c.read(settingsProvider).toolbarShortcut, ToolbarShortcut.reader);
    });

    test('labels cover every value', () {
      expect(toolbarShortcutLabel(ToolbarShortcut.none), 'None');
      expect(toolbarShortcutLabel(ToolbarShortcut.bookmark), 'Bookmark');
      expect(toolbarShortcutLabel(ToolbarShortcut.share), 'Share');
      expect(toolbarShortcutLabel(ToolbarShortcut.downloads), 'Downloads');
      expect(toolbarShortcutLabel(ToolbarShortcut.reader), 'Reader');
    });
  });

  group('dock optional button', () {
    testWidgets('none shows no shortcut button', (tester) async {
      await tester.pumpWidget(_dock(onShortcut: () {}));
      for (final v in ToolbarShortcut.values) {
        expect(find.byKey(ValueKey('dock-shortcut-${v.name}')), findsNothing);
      }
    });

    testWidgets('a chosen shortcut shows one button and tapping fires it', (
      tester,
    ) async {
      for (final v in ToolbarShortcut.values.skip(1)) {
        var taps = 0;
        await tester.pumpWidget(_dock(shortcut: v, onShortcut: () => taps++));
        final button = find.byKey(ValueKey('dock-shortcut-${v.name}'));
        expect(button, findsOneWidget, reason: v.name);
        await tester.tap(button);
        expect(taps, 1, reason: v.name);
      }
    });

    testWidgets('no callback means no button, even when set', (tester) async {
      await tester.pumpWidget(_dock(shortcut: ToolbarShortcut.share));
      expect(find.byKey(const ValueKey('dock-shortcut-share')), findsNothing);
    });

    testWidgets('six buttons fit a 360 dp screen without overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        _dock(shortcut: ToolbarShortcut.bookmark, onShortcut: () {}),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('active bookmark announces Remove bookmark', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _dock(
          shortcut: ToolbarShortcut.bookmark,
          shortcutActive: true,
          onShortcut: () {},
        ),
      );
      expect(find.bySemanticsLabel('Remove bookmark'), findsOneWidget);
      handle.dispose();
    });
  });

  group('Add to Home screen', () {
    test('canPinToHome accepts https only, never onion or bare hosts', () {
      expect(PlatformService.canPinToHome('https://example.com/page'), isTrue);
      expect(PlatformService.canPinToHome('http://example.com/'), isFalse);
      expect(PlatformService.canPinToHome('https://abc.onion/'), isFalse);
      expect(PlatformService.canPinToHome('oxide://newtab'), isFalse);
      expect(PlatformService.canPinToHome('example.com'), isFalse);
      expect(PlatformService.canPinToHome(''), isFalse);
    });

    test('pinToHome sends url/title/icon over the platform channel', () async {
      final calls = <MethodCall>[];
      const channel = MethodChannel('org.oxide.browser/platform');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return {'ok': true};
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final ok = await PlatformService.instance.pinToHome(
        url: 'https://example.com/page',
        title: 'Example',
        iconBytes: Uint8List.fromList([1, 2, 3]),
      );
      expect(ok, isTrue);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'pinToHome');
      final args = calls.single.arguments as Map;
      expect(args['url'], 'https://example.com/page');
      expect(args['title'], 'Example');
      expect(args['iconBytes'], Uint8List.fromList([1, 2, 3]));

      // A blank title falls back to the host.
      await PlatformService.instance.pinToHome(
        url: 'https://example.org/',
        title: '  ',
      );
      expect((calls.last.arguments as Map)['title'], 'example.org');

      // Non-https never reaches native.
      final refused = await PlatformService.instance.pinToHome(
        url: 'http://example.com/',
        title: 'Example',
      );
      expect(refused, isFalse);
      expect(calls, hasLength(2));
    });

    testWidgets('overflow row appears only with a callback and fires it', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(_menu());
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Add to Home screen'), findsNothing);

      var taps = 0;
      await tester.pumpWidget(_menu(onAddToHome: () => taps++));
      await tester.pump(const Duration(milliseconds: 400));
      final row = find.text('Add to Home screen');
      expect(row, findsOneWidget);
      await tester.ensureVisible(row);
      await tester.pump();
      await tester.tap(row);
      expect(taps, 1);
    });
  });

  group('wiring pins', () {
    String read(String path) => File(path).readAsStringSync();

    test('browser screen wires the dock shortcut and gates Add to Home', () {
      final src = read('lib/screens/browser_screen.dart');
      expect(src.contains('shortcut: settings.toolbarShortcut'), isTrue);
      expect(src.contains('_runToolbarShortcut(tab)'), isTrue);
      // Standard tab + https only: private/onion/http get no row.
      expect(src.contains('tab.kind == TabKind.standard'), isTrue);
      expect(src.contains('PlatformService.canPinToHome(tab.url)'), isTrue);
    });

    test('settings UI offers the picker', () {
      final src = read('lib/screens/settings_screen.dart');
      expect(src.contains("'Toolbar Shortcut'"), isTrue);
      expect(src.contains('pickEnumOption<ToolbarShortcut>'), isTrue);
      expect(src.contains('n.setToolbarShortcut'), isTrue);
    });

    test('native pin uses requestPinShortcut with https/onion re-checks', () {
      final src = read(
        'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
      );
      expect(src.contains('"pinToHome" ->'), isTrue);
      expect(src.contains('requestPinShortcut'), isTrue);
      expect(src.contains('isRequestPinShortcutSupported'), isTrue);
      expect(src.contains('endsWith(".onion")'), isTrue);
    });

    test('pinned tap carries its URL in extras and opens via external policy', () {
      // Regression: tapping a Home-screen shortcut only opened the browser.
      // The pinned intent must carry the address in an extra (launchers may
      // drop the VIEW data). The extra is spoofable by any app, so native
      // queues it as a normal external link (2026-12-24 audit) instead of
      // forcing a standard tab, on cold and warm starts (onCreate and
      // onNewIntent both capture).
      final main = read(
        'android/app/src/main/kotlin/org/oxide/browser/MainActivity.kt',
      );
      expect(main.contains('putExtra(EXTRA_PINNED_URL, url)'), isTrue);
      expect(main.contains('getStringExtra(EXTRA_PINNED_URL)'), isTrue);
      expect(main.contains('enqueuePending(pendingExternalUrls, pinned)'), isTrue);
      expect(main.contains('enqueuePending(pendingPinnedUrls, pinned)'), isFalse);
      expect(main.contains('"takePinnedShortcut"'), isTrue);
      expect(main.contains('pending_pinned_urls'), isTrue);
      // Both entry points capture: cold start and warm onNewIntent.
      expect('captureExternalLink(intent)'.allMatches(main).length, 2);

      final shell = read('lib/screens/browser_shell.dart');
      expect(shell.contains('takePinnedShortcut()'), isTrue);
      expect(shell.contains('_openPinnedShortcut(pinnedUrl)'), isTrue);
      final opener = shell.substring(
        shell.indexOf('void _openPinnedShortcut'),
        shell.indexOf('Future<void> _openExternalLink'),
      );
      expect(opener.contains('kind: TabKind.standard'), isTrue);
      expect(opener.contains('url: url'), isTrue);
      expect(opener.contains('popUntil'), isTrue);
    });

    test('takePinnedShortcut reads the pinned address once', () async {
      const channel = MethodChannel('org.oxide.browser/platform');
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls++;
            expect(call.method, 'takePinnedShortcut');
            return calls == 1
                ? {'ok': true, 'url': 'https://example.com/page'}
                : {'ok': false, 'url': null};
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      expect(
        await PlatformService.instance.takePinnedShortcut(),
        'https://example.com/page',
      );
      expect(await PlatformService.instance.takePinnedShortcut(), isNull);
    });

    test('Custom Tabs provider service is declared and inert', () {
      final manifest = read('android/app/src/main/AndroidManifest.xml');
      expect(manifest.contains('.OxideCustomTabsService'), isTrue);
      expect(
        manifest.contains(
          'android.support.customtabs.action.CustomTabsService',
        ),
        isTrue,
      );
      final svc = read(
        'android/app/src/main/kotlin/org/oxide/browser/OxideCustomTabsService.kt',
      );
      expect(svc.contains(': CustomTabsService()'), isTrue);
      for (final fn in [
        'warmup',
        'newSession',
        'mayLaunchUrl',
        'extraCommand',
        'updateVisuals',
        'requestPostMessageChannel',
        'postMessage',
        'validateRelationship',
        'receiveFile',
      ]) {
        expect(svc.contains('override fun $fn'), isTrue, reason: fn);
      }
    });
  });
}
