// 21 Dec 2026: Oxide Private Home (regular Private tabs only) and Biometric Tab Lock.
// Covers the four required tests:
//  1. A TabKind.privateTab renders the pitch-black Private Home: #000000 canvas, no glow, no gradient,
//     no blue tint.
//  2. TabKind.standard and TabKind.onion Homes keep their own look (structural checks).
//  3. The Biometric Tab Lock toggle writes settingsProvider.lockPrivateTabs, and Burn Private closes
//     every private tab and releases its native page (the last close clears the PRIVATE context).
//  4. Every card fits and scrolls above the bottom bar on compact viewports, with no overflow.
// The platform channels are mocked here. Nothing here runs GeckoView or the biometric prompt.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/browser_shell.dart';
import 'package:oxide_browser/screens/home_screen.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/private_session.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';
import 'package:oxide_browser/widgets/private_lock_overlay.dart';

const _platform = MethodChannel('org.oxide.browser/platform');
const _gecko = MethodChannel('org.oxide.browser/gecko');
const _eventChannels = [
  'org.oxide.browser/gecko_events',
  'org.oxide.browser/shield_events',
  'org.oxide.browser/tor_events',
  'org.oxide.browser/permission_events',
  'org.oxide.browser/addon_events',
];

/// Records native calls and answers the ones the Private Home and the lock use.
class _Native {
  bool biometricsAvailable = true;
  String unlockReason = 'ok';
  final List<String> platformCalls = [];
  final List<String> closedTabIds = [];

  void install() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_platform, (call) async {
      platformCalls.add(call.method);
      switch (call.method) {
        case 'tabLockAvailable':
          return {'ok': true, 'available': biometricsAvailable};
        case 'privateUnlock':
          return {'ok': unlockReason == 'ok', 'reason': unlockReason};
      }
      // OX-173: a null reply is now a failure (bad_reply), not a success.
      return {'ok': true};
    });
    m.setMockMethodCallHandler(_gecko, (call) async {
      if (call.method == 'close') {
        closedTabIds.add('${(call.arguments as Map)['tabId']}');
      }
      return null;
    });
    // Event channels are subscribed to by BrowserShell. Their listen and cancel calls are no-ops here.
    for (final name in _eventChannels) {
      m.setMockMethodCallHandler(MethodChannel(name), (call) async => null);
    }
  }

  void uninstall() {
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(_platform, null);
    m.setMockMethodCallHandler(_gecko, null);
    for (final name in _eventChannels) {
      m.setMockMethodCallHandler(MethodChannel(name), null);
    }
  }
}

ProviderContainer _container() => ProviderContainer();

Widget _app(ProviderContainer c, Widget child) => UncontrolledProviderScope(
  container: c,
  child: MaterialApp(home: Scaffold(body: child)),
);

HomeScreen _home() => HomeScreen(
  onOpenSettings: () {},
  onOpenTabGrid: () {},
  onBurn: () {},
  onOpenUrl: (_) {},
  onSearch: (_) {},
);

/// Every colour a widget under HomeScreen paints or draws with.
Iterable<Color> _homeColors(WidgetTester tester) sync* {
  final finder = find.descendant(
    of: find.byType(HomeScreen),
    matching: find.byWidgetPredicate((_) => true),
  );
  for (final w in tester.widgetList(finder)) {
    if (w is ColoredBox) yield w.color;
    if (w is Text && w.style?.color != null) yield w.style!.color!;
    if (w is OxideIcon && w.color != null) yield w.color!;
    if (w is Container) {
      if (w.color != null) yield w.color!;
      final d = w.decoration;
      if (d is BoxDecoration) yield* _decorationColors(d);
    }
    if (w is DecoratedBox && w.decoration is BoxDecoration) {
      yield* _decorationColors(w.decoration as BoxDecoration);
    }
    if (w is Material) {
      if (w.color != null) yield w.color!;
      final s = w.shape;
      if (s is OutlinedBorder) yield s.side.color;
    }
    if (w is Switch) {
      for (final c in [
        w.activeThumbColor,
        w.activeTrackColor,
        w.inactiveThumbColor,
        w.inactiveTrackColor,
      ]) {
        if (c != null) yield c;
      }
    }
  }
}

Iterable<Color> _decorationColors(BoxDecoration d) sync* {
  if (d.color != null) yield d.color!;
  final b = d.border;
  if (b is Border) {
    for (final side in [b.top, b.right, b.bottom, b.left]) {
      yield side.color;
    }
  }
}

/// True for a clearly blue tint. Neutral cool greys such as #9A9AA6 are not blue for this check.
bool _isBlueTint(Color c) {
  if (c.a == 0) return false;
  final blueLead = (c.b - math.max(c.r, c.g)) * 255;
  return blueLead > 16;
}

/// Every widget under HomeScreen that could draw a glow, blur or gradient.
List<String> _glowProblems(WidgetTester tester) {
  final problems = <String>[];
  final finder = find.descendant(
    of: find.byType(HomeScreen),
    matching: find.byWidgetPredicate((_) => true),
  );
  for (final w in tester.widgetList(finder)) {
    final decorations = <Decoration>[];
    if (w is Container && w.decoration != null) decorations.add(w.decoration!);
    if (w is DecoratedBox) decorations.add(w.decoration);
    for (final d in decorations) {
      if (d is BoxDecoration) {
        if (d.boxShadow != null && d.boxShadow!.isNotEmpty) {
          problems.add('boxShadow on ${w.runtimeType}');
        }
        if (d.gradient != null) problems.add('gradient on ${w.runtimeType}');
        if (d.image != null) problems.add('image on ${w.runtimeType}');
      }
    }
    if (w is BackdropFilter) problems.add('BackdropFilter');
    if (w is ImageFiltered) problems.add('ImageFiltered');
  }
  return problems;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final native = _Native();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    native.biometricsAvailable = true;
    native.unlockReason = 'ok';
    native.platformCalls.clear();
    native.closedTabIds.clear();
    native.install();
  });

  tearDown(() => native.uninstall());

  group('Private Home (regular Private tabs)', () {
    testWidgets(
      '1. a privateTab renders the pitch-black Private Home with no glow, gradient or blue tint',
      (tester) async {
        final c = _container();
        addTearDown(c.dispose);
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        c.read(browserProvider.notifier).createTab(kind: TabKind.privateTab);
        expect(
          c.read(browserProvider).activeTab?.kind == TabKind.privateTab,
          isTrue,
        );

        await tester.pumpWidget(_app(c, _home()));
        await tester.pump();

        // Canvas: the first ColoredBox under HomeScreen is pure black.
        final canvas = tester.widget<ColoredBox>(
          find
              .descendant(
                of: find.byType(HomeScreen),
                matching: find.byType(ColoredBox),
              )
              .first,
        );
        expect(canvas.color, const Color(0xFF000000));
        expect(OxideColors.privateBlack, const Color(0xFF000000));

        // Header, cards and bottom bar are present.
        expect(find.text('Oxide Private'), findsOneWidget);
        expect(find.text('Private Browsing · Nothing saved'), findsOneWidget);
        expect(find.text('Private browsing'), findsOneWidget);
        expect(
          find.text(
            'Sites and your network can still see your IP. Use a Tor tab to hide it.',
          ),
          findsOneWidget,
        );
        expect(find.text('Search privately…'), findsOneWidget);
        expect(find.text('SPEED DIAL (PRIVATE)'), findsOneWidget);

        // No glow, no blur, no gradient, no image anywhere in the Private Home.
        expect(_glowProblems(tester), isEmpty);

        // No blue tint in any colour the Home paints or draws with.
        final blue = _homeColors(tester).where(_isBlueTint).toList();
        expect(blue, isEmpty, reason: 'blue colours found: $blue');

        // Every colour is one of the matte palette tokens or a neutral grey.
        final palette = <Color>{
          OxideColors.privateBlack,
          OxideColors.privateGraphite,
          OxideColors.privateHairline,
          OxideColors.privateChip,
          OxideColors.privateChipBorder,
          OxideColors.privateInk,
          OxideColors.privateMuted,
          OxideColors.privateFaint,
          OxideColors.privateEmblemFill,
          OxideColors.privateEmblemBorder,
          OxideColors.privateBurnFill,
          OxideColors.privateBurnBorder,
          OxideColors.privateTile,
          OxideColors.privateSearchBorder,
          OxideColors.privateSwitchTrack,
          OxideColors.privateStatusDot,
          const Color(0x00000000),
          // Translucent black shadow/scrim over the pitch-black canvas.
          Colors.black.withValues(alpha: 0.18),
        };
        final unknown = _homeColors(tester)
            .where((c) => !palette.contains(c))
            .toSet();
        expect(
          unknown,
          isEmpty,
          reason: 'colours outside the Private palette: $unknown',
        );
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('2. standard and onion Homes keep their own look', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // Standard: the original Home, with its wallpaper and no private palette.
      final std = _container();
      addTearDown(std.dispose);
      await tester.pumpWidget(_app(std, _home()));
      await tester.pump();
      expect(std.read(browserProvider).activeTab?.kind, TabKind.standard);
      expect(find.text('Oxide'), findsOneWidget);
      expect(find.text('Oxide Private'), findsNothing);
      expect(find.text('Burn Private'), findsNothing);
      // Standard Home sits on a wallpaper image (Private/Tor stay flat).
      expect(
        find.descendant(
          of: find.byType(HomeScreen),
          matching: find.byType(Image),
        ),
        findsWidgets,
      );
      await tester.pumpWidget(const SizedBox());

      // Onion: the purple Tor Home keeps its ambient gradient.
      final onion = _container();
      addTearDown(onion.dispose);
      onion.read(browserProvider.notifier).createTab(kind: TabKind.onion);
      expect(onion.read(browserProvider).activeTab?.kind, TabKind.onion);
      await tester.pumpWidget(_app(onion, _home()));
      await tester.pump();
      expect(find.text('Oxide Tor'), findsOneWidget);
      expect(find.text('Oxide Private'), findsNothing);
      final gradientDecorations = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(HomeScreen),
              matching: find.byType(DecoratedBox),
            ),
          )
          .where(
            (d) =>
                d.decoration is BoxDecoration &&
                (d.decoration as BoxDecoration).gradient != null,
          );
      expect(
        gradientDecorations,
        isNotEmpty,
        reason: 'the onion Home keeps its purple gradient',
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      '3a. the Biometric Tab Lock toggle writes settingsProvider.lockPrivateTabs',
      (tester) async {
        final c = _container();
        addTearDown(c.dispose);
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        c.read(browserProvider.notifier).createTab(kind: TabKind.privateTab);
        await tester.pumpWidget(_app(c, _home()));
        await tester.pump();

        expect(c.read(settingsProvider).lockPrivateTabs, isFalse);
        final toggle = find.byType(Switch);
        expect(toggle, findsOneWidget);

        // On: the availability check passes, so the setting turns on.
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(native.platformCalls, contains('tabLockAvailable'));
        expect(c.read(settingsProvider).lockPrivateTabs, isTrue);

        // Off: authentication is required (mock approves), same as Settings.
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(native.platformCalls, contains('privateUnlock'));
        expect(c.read(settingsProvider).lockPrivateTabs, isFalse);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('3a2. tapping the lock row (not just the switch) toggles', (
      tester,
    ) async {
      final c = _container();
      addTearDown(c.dispose);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      c.read(browserProvider.notifier).createTab(kind: TabKind.privateTab);
      await tester.pumpWidget(_app(c, _home()));
      await tester.pump();

      await tester.ensureVisible(find.text('Biometric Tab Lock'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Biometric Tab Lock'));
      await tester.pumpAndSettle();
      expect(c.read(settingsProvider).lockPrivateTabs, isTrue);
      // Switch reflects the refreshed state.
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('3a3. turning the lock off without auth is refused', (
      tester,
    ) async {
      native.unlockReason = 'auth_error:13';
      final c = _container();
      addTearDown(c.dispose);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      c.read(settingsProvider.notifier).setLockPrivateTabs(true);
      c.read(browserProvider.notifier).createTab(kind: TabKind.privateTab);
      await tester.pumpWidget(_app(c, _home()));
      await tester.pump();

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();
      expect(c.read(settingsProvider).lockPrivateTabs, isTrue);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      '3b. turning the lock on without a fingerprint or face lock is refused',
      (tester) async {
        native.biometricsAvailable = false;
        final c = _container();
        addTearDown(c.dispose);
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        c.read(browserProvider.notifier).createTab(kind: TabKind.privateTab);
        await tester.pumpWidget(_app(c, _home()));
        await tester.pump();

        await tester.tap(find.byType(Switch));
        await tester.pumpAndSettle();
        expect(c.read(settingsProvider).lockPrivateTabs, isFalse);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      '3c. Burn Private closes every private tab and releases each native page',
      (tester) async {
        final c = _container();
        addTearDown(c.dispose);
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final notifier = c.read(browserProvider.notifier);
        final std = notifier.createTab(kind: TabKind.standard);
        final p1 = notifier.createTab(kind: TabKind.privateTab);
        final p2 = notifier.createTab(kind: TabKind.privateTab);
        await tester.pumpWidget(_app(c, _home()));
        await tester.pump();
        expect(c.read(browserProvider).privateTabs.length, 2);

        await tester.tap(find.text('Burn Private'));
        await tester.pumpAndSettle();
        expect(find.text('Burn private tabs?'), findsOneWidget);
        await tester.tap(find.text('Burn'));
        await tester.pumpAndSettle();
        // The native close runs on the channel; let it complete.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();

        final tabs = c.read(browserProvider);
        expect(tabs.privateTabs, isEmpty);
        expect(
          tabs.tabs.any((t) => t.id == std),
          isTrue,
          reason: 'standard tabs are not touched',
        );
        expect(native.closedTabIds, containsAll([p1, p2]));
        expect(native.closedTabIds, isNot(contains(std)));
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('3d. Cancel on Burn Private keeps the private tabs', (
      tester,
    ) async {
      final c = _container();
      addTearDown(c.dispose);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      c.read(browserProvider.notifier).createTab(kind: TabKind.privateTab);
      await tester.pumpWidget(_app(c, _home()));
      await tester.pump();

      await tester.tap(find.text('Burn Private'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(c.read(browserProvider).privateTabs.length, 1);
      expect(native.closedTabIds, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      '3e. leaving the app locks private tabs; the overlay unlocks with a fingerprint or face',
      (tester) async {
        final c = _container();
        addTearDown(c.dispose);
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        c.read(browserProvider.notifier).createTab(kind: TabKind.privateTab);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              // OX-010: the lock overlay lives in main.dart's builder, above
              // the root Navigator, not inside BrowserShell. Mirror that here
              // so the overlay is present exactly as in the real app.
              builder: (context, child) => Stack(
                fit: StackFit.expand,
                children: [
                  if (child != null) child,
                  const Positioned.fill(child: PrivateLockOverlay()),
                ],
              ),
              home: const BrowserShell(),
            ),
          ),
        );
        await tester.pump();
        // SettingsNotifier loads its saved document asynchronously. Let that finish, then switch the lock on.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        c.read(settingsProvider.notifier).setLockPrivateTabs(true);
        await tester.pump();
        expect(find.text('Private tabs are locked'), findsNothing);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(c.read(privateLockedProvider), isTrue);
        expect(find.text('Private tabs are locked'), findsOneWidget);

        // The user comes back to the app before tapping Unlock. Frames are disabled while paused,
        // so the shell must see the resumed state first.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(
          c.read(privateLockedProvider),
          isTrue,
          reason: 'returning does not unlock by itself',
        );
        expect(find.text('Private tabs are locked'), findsOneWidget);

        await tester.tap(find.text('Unlock'));
        // The channel reply arrives on the real event loop, so wait for it outside the fake clock.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(native.platformCalls, contains('privateUnlock'));
        expect(c.read(privateLockedProvider), isFalse);
        expect(find.text('Private tabs are locked'), findsNothing);
        expect(
          c.read(browserProvider).privateTabs.length,
          1,
          reason: 'unlock does not close the tab',
        );
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('3f. a cancelled unlock keeps the overlay and says so', (
      tester,
    ) async {
      native.unlockReason = 'auth_error:10';
      final c = _container();
      addTearDown(c.dispose);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      c.read(browserProvider.notifier).createTab(kind: TabKind.privateTab);
      c.read(settingsProvider.notifier).setLockPrivateTabs(true);
      c.read(privateLockedProvider.notifier).state = true;

      await tester.pumpWidget(_app(c, const PrivateLockOverlay()));
      await tester.pump();
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(c.read(privateLockedProvider), isTrue);
      expect(find.text('Not unlocked. Try again.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      '3g. without a fingerprint or face lock the overlay offers Close Private Tabs',
      (tester) async {
        native.unlockReason = 'biometrics_unavailable';
        final c = _container();
        addTearDown(c.dispose);
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final id = c
            .read(browserProvider.notifier)
            .createTab(kind: TabKind.privateTab);
        c.read(settingsProvider.notifier).setLockPrivateTabs(true);
        c.read(privateLockedProvider.notifier).state = true;

        await tester.pumpWidget(_app(c, const PrivateLockOverlay()));
        await tester.pump();
        await tester.tap(find.text('Unlock'));
        await tester.pumpAndSettle();
        expect(find.textContaining('is set up on this device'), findsOneWidget);

        await tester.tap(find.text('Close Private Tabs'));
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        expect(c.read(browserProvider).privateTabs, isEmpty);
        expect(native.closedTabIds, contains(id));
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      '4. all cards fit and scroll above the bottom bar on compact viewports',
      (tester) async {
        final sizes = [
          const Size(320, 568),
          const Size(360, 640),
          const Size(360, 720),
        ];
        for (final size in sizes) {
          final c = _container();
          await tester.binding.setSurfaceSize(size);
          c.read(browserProvider.notifier).createTab(kind: TabKind.privateTab);
          await tester.pumpWidget(_app(c, _home()));
          await tester.pump();
          expect(tester.takeException(), isNull, reason: 'overflow at $size');

          // The last speed dial tile can be reached and sits above the bottom bar.
          final scrollable = find
              .descendant(
                of: find.byType(HomeScreen),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.scrollUntilVisible(
            find.text('Qwant'),
            240,
            scrollable: scrollable,
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'overflow after scroll at $size',
          );
          final barTop = tester.getTopLeft(find.text('Search privately…')).dy;
          final qwantBottom = tester.getBottomLeft(find.text('Qwant')).dy;
          expect(
            qwantBottom,
            lessThan(barTop),
            reason: 'speed dial clears the bottom bar at $size',
          );

          // Scroll back to the top: the header and the Burn Private button fit within the viewport.
          await tester.drag(scrollable, const Offset(0, 2000));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            tester.getRect(find.text('Burn Private')).right,
            lessThanOrEqualTo(size.width),
          );
          expect(
            tester.getRect(find.text('Oxide Private')).top,
            greaterThanOrEqualTo(0),
          );

          await tester.pumpWidget(const SizedBox());
          c.dispose();
        }
        await tester.binding.setSurfaceSize(null);
      },
    );
  });
}
