import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Home evidence (21 Dec 2026 fix): the REAL HomeScreen with a fresh
/// profile — real device clock/date, weather off, nothing playing, focus
/// at 0, the default shortcuts, and the app's previous bottom menu
/// (Normal/Private/Tor mode pill + search/tabs/Burn/menu bar). No demo
/// values are seeded anywhere in this screenshot.
///
/// Regenerate with (TZ so the real clock reads in the owner's timezone):
///   TZ=Asia/Dubai flutter test test/home_exact_golden_test.dart --update-goldens
/// It writes docs/evidence/home-fixed-mobile.png and
/// docs/evidence/home-no-3dot.png at 412x915 logical (2x).
/// The golden is time-sensitive by design (it shows the real clock), so
/// the pixel comparison only runs under --update-goldens; normal runs
/// still assert every text/state/size below.

const _platform = MethodChannel('org.oxide.browser/platform');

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

Future<void> _pumpHome(WidgetTester tester, ProviderContainer c) async {
  tester.view.physicalSize = const Size(824, 1830);
  tester.view.devicePixelRatio = 2;
  tester.view.padding = const FakeViewPadding(top: 56); // 28 logical inset
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_app(c));
  // Let bundled images (wallpaper, logos) decode and the empty-state
  // loads (weather/media/focus from fresh prefs) settle.
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 350)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // Returning user: coach marks already seen, everything else fresh.
    SharedPreferences.setMockInitialValues({'coach_seen_home_v1': true});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_platform, (call) async => {'ok': true});
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_platform, null);
  });

  testWidgets('home shows real clock, empty states, previous bottom menu', (
    tester,
  ) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final before = DateTime.now();
    await _pumpHome(tester, c);
    final after = DateTime.now();

    String hhmm(DateTime t) =>
        '${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}';
    // Real clock (allow the minute to roll during the pump), no name.
    expect(
      find.text(hhmm(before)).evaluate().isNotEmpty ||
          find.text(hhmm(after)).evaluate().isNotEmpty,
      isTrue,
      reason: 'real clock ${hhmm(before)}',
    );
    final greeting = before.hour < 12
        ? 'Good morning'
        : before.hour < 18
        ? 'Good afternoon'
        : 'Good evening';
    expect(find.text(greeting), findsOneWidget);

    // Honest empty states: no invented weather, music or focus progress.
    for (final text in [
      'Oxide',
      'Search or enter address',
      'YouTube',
      'GitHub',
      'X',
      'Figma',
      'Reddit',
      'Twitch',
      'Notion',
      'Linear',
      '--°',
      'Weather is off',
      'Tap to add your city',
      'Nothing playing',
      'Media from your tabs appears here',
      'Focus',
      '0%',
      'Start a focus session',
      '0m today',
      // Previous bottom menu, unchanged.
      'Normal',
      'Private',
      'Tor',
    ]) {
      expect(find.text(text), findsWidgets, reason: text);
    }
    expect(find.textContaining('Search with'), findsWidgets);
    expect(find.bySemanticsLabel('Search or enter address'), findsWidgets);
    expect(find.bySemanticsLabel('Tabs, 1 open'), findsOneWidget);
    expect(find.bySemanticsLabel('Burn'), findsOneWidget);
    // Exactly one Menu: the bottom bar's. The duplicate top-right 3-dot
    // was removed (22 Dec 2026); Customize stays in the header.
    expect(find.bySemanticsLabel('Menu'), findsOneWidget);
    expect(find.bySemanticsLabel('Customize Home'), findsOneWidget);
    final customizeCenter = tester.getCenter(
      find.bySemanticsLabel('Customize Home'),
    );
    final menuCenter = tester.getCenter(find.bySemanticsLabel('Menu'));
    expect(customizeCenter.dy, lessThan(100), reason: 'Customize in header');
    expect(customizeCenter.dx, greaterThan(300), reason: 'Customize right');
    expect(menuCenter.dy, greaterThan(800), reason: 'Menu only at bottom');
    // The concept bottom nav is gone.
    expect(find.bySemanticsLabel('Home'), findsNothing);
    expect(
      find.bySemanticsLabel('Browsing modes: Normal, Private, Tor'),
      findsNothing,
    );
    // No demo data anywhere.
    for (final fake in [
      'Alex',
      'Midnight in the Hills',
      'Carbon Leaf',
      '68%',
    ]) {
      expect(find.textContaining(fake), findsNothing, reason: fake);
    }

    // Slim search pill: 48dp tall, not the old tall orange bar.
    final pill = find.ancestor(
      of: find.text('Search or enter address'),
      matching: find.byType(InkWell),
    );
    expect(tester.getSize(pill.first).height, 48);

    // Smaller shortcut tiles: 68dp tall, vector logos (not raster glyphs).
    final tile = find.ancestor(
      of: find.text('YouTube'),
      matching: find.byType(GestureDetector),
    );
    expect(tester.getSize(tile.first).height, 68);
    expect(find.byType(SvgPicture), findsAtLeastNWidgets(9)); // 8 logos + mark

    if (autoUpdateGoldenFiles) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-fixed-mobile.png'),
      );
      // Header proof: Customize top-right, no duplicate 3-dot menu.
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-no-3dot.png'),
      );
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tapping the search pill opens search', (tester) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await _pumpHome(tester, c);

    await tester.tap(find.text('Search or enter address'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(TextField), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
