import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/home_screen.dart';
import 'package:oxide_browser/services/home_customization.dart';
import 'package:oxide_browser/services/home_wallpaper.dart';
import 'package:oxide_browser/services/home_widgets.dart';
import 'package:oxide_browser/widgets/home_exact.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 22 Dec 2026: profile icon removed from Home, HD wallpaper picker,
/// Customize Home widget toggles, Now Playing from the real media
/// session shape (artwork/title/seek). Evidence goldens (real clock,
/// honest empty Now Playing, Misty Lake preset seeded via prefs):
///   TZ=Asia/Dubai flutter test test/home_wallpaper_customize_test.dart --update-goldens
/// writes docs/evidence/home-wallpaper-misty-lake.png and
/// docs/evidence/home-customize-wallpaper.png. Pixel comparison only
/// runs under --update-goldens (the clock is real).

const _platform = MethodChannel('org.oxide.browser/platform');

Widget _homeApp(ProviderContainer c) => UncontrolledProviderScope(
  container: c,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    // Mirror the real app theme (main.dart): GoogleSansFlex + ember.
    theme: ThemeData(
      brightness: Brightness.dark,
      fontFamily: 'GoogleSansFlex',
      colorScheme: const ColorScheme.dark(
        primary: Color(0xFFFF6B2B),
        secondary: Color(0xFFFF6B2B),
      ),
    ),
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
  tester.view.padding = const FakeViewPadding(top: 56);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_homeApp(c));
  // Decode bundled wallpapers in real async so goldens show the scene,
  // not a transparent placeholder.
  final ctx = tester.element(find.byType(MaterialApp));
  await tester.runAsync(() async {
    for (final preset in HomeWallpaper.presets) {
      await precacheImage(AssetImage(HomeWallpaper.presetAsset(preset)), ctx);
    }
    await Future<void>.delayed(const Duration(milliseconds: 400));
  });
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HomeWallpaper.resetForTest();
    HomeCustomization.resetForTest();
    SharedPreferences.setMockInitialValues({'coach_seen_home_v1': true});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_platform, (call) async => {'ok': true});
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_platform, null);
  });

  test('built-in HD wallpapers: ids, labels, bundled assets', () async {
    expect(HomeWallpaper.presets, [
      'ember',
      'misty_lake',
      'ocean_twilight',
      'lavender_valley',
      'desert_stars',
      'forest_dawn',
      'aurora_lake',
      'bamboo_rain',
      'rose_clouds',
    ]);
    expect(
      [for (final p in HomeWallpaper.presets) HomeWallpaper.presetLabel(p)],
      [
        'Ember Hills',
        'Misty Lake',
        'Ocean Twilight',
        'Lavender Valley',
        'Desert Stars',
        'Forest Dawn',
        'Aurora Lake',
        'Bamboo Rain',
        'Rose Clouds',
      ],
    );
    for (final p in HomeWallpaper.presets) {
      final data = await rootBundle.load(HomeWallpaper.presetAsset(p));
      expect(data.lengthInBytes, greaterThan(50000), reason: p);
      expect(data.lengthInBytes, lessThan(400000), reason: '$p APK size');
    }
    // Legacy painted-scene ids fall back to Ember Hills, never break.
    expect(HomeWallpaper.clampPreset('dusk'), 'ember');
    expect(HomeWallpaper.clampPreset('midnight'), 'ember');
    expect(HomeWallpaper.clampPreset('misty_lake'), 'misty_lake');
  });

  test('preset + customization toggles persist', () async {
    await HomeWallpaper.setPreset('ocean_twilight');
    await HomeCustomization.setShowWeather(false);
    await HomeCustomization.setShowNowPlaying(false);
    await HomeCustomization.setShowGreeting(false);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('home_wallpaper_preset_v1'), 'ocean_twilight');
    expect(prefs.getBool('home_show_weather_v1'), isFalse);
    expect(prefs.getBool('home_show_now_playing_v1'), isFalse);
    expect(prefs.getBool('home_show_greeting_v1'), isFalse);
    expect(HomeCustomization.state.value.showFocus, isTrue);
    await HomeWallpaper.resetToDefault();
    expect(HomeWallpaper.state.value.preset, 'ember');
    expect(HomeWallpaper.state.value.path, isNull);
  });

  test('media data: progress, seekability, time format', () {
    const m = HomeMediaData(
      hasMedia: true,
      title: 'A video',
      artist: 'A channel',
      host: 'youtube.com',
      playing: true,
      positionMs: 65000,
      durationMs: 260000,
    );
    expect(m.progress, 0.25);
    expect(m.canSeek, isTrue);
    expect(HomeMediaData.formatTime(65000), '1:05');
    expect(HomeMediaData.formatTime(3723000), '1:02:03');
    expect(HomeMediaData.formatTime(-1), '--:--');
    expect(HomeMediaData.empty.canSeek, isFalse);
    expect(HomeMediaData.empty.progress, isNull);
  });

  testWidgets('home: no profile icon, Misty Lake wallpaper, bottom menu', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'coach_seen_home_v1': true,
      'home_wallpaper_preset_v1': 'misty_lake',
    });
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await _pumpHome(tester, c);

    expect(HomeWallpaper.state.value.preset, 'misty_lake');
    expect(find.bySemanticsLabel('Profile'), findsNothing);
    expect(find.bySemanticsLabel('Customize Home'), findsOneWidget);
    // Only the bottom-bar Menu; no duplicate header 3-dot.
    expect(find.bySemanticsLabel('Menu'), findsOneWidget);
    // Honest empty Now Playing (mock session reports no media).
    expect(find.text('Nothing playing'), findsOneWidget);
    expect(find.text('Media from your tabs appears here'), findsOneWidget);
    // Bottom menu exactly as before.
    for (final t in ['Normal', 'Private', 'Tor']) {
      expect(find.text(t), findsWidgets, reason: t);
    }
    expect(find.bySemanticsLabel('Burn'), findsOneWidget);
    expect(find.bySemanticsLabel('Tabs, 1 open'), findsOneWidget);

    if (autoUpdateGoldenFiles) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-wallpaper-misty-lake.png'),
      );
    }

    // Customize sheet: widget toggles + wallpaper thumbnail picker.
    await tester.tap(find.bySemanticsLabel('Customize Home'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(find.text('Customize Home'), findsWidgets);
    for (final t in [
      'Clock',
      'Greeting & date',
      'Weather widget',
      'Now Playing widget',
      'Focus widget',
      'Shortcuts',
    ]) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    // Scroll the sheet so the wallpaper grid is in frame for evidence.
    await tester.drag(
      find.byType(SingleChildScrollView).last,
      const Offset(0, -520),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    for (final t in [
      'Ember Hills',
      'Misty Lake',
      'Ocean Twilight',
      'Lavender Valley',
      'Desert Stars',
      'Your photo',
    ]) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    expect(
      find.bySemanticsLabel(RegExp(r'Wallpaper Misty Lake, selected')),
      findsOneWidget,
    );

    if (autoUpdateGoldenFiles) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-customize-wallpaper.png'),
      );
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('widget toggles hide weather/now-playing/focus/shortcuts', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'coach_seen_home_v1': true,
      'home_show_weather_v1': false,
      'home_show_now_playing_v1': false,
      'home_show_focus_v1': false,
      'home_show_greeting_v1': false,
    });
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await _pumpHome(tester, c);
    expect(find.text('Weather is off'), findsNothing);
    expect(find.text('Nothing playing'), findsNothing);
    expect(find.text('Start a focus session'), findsNothing);
    // Shortcuts still on (separate Settings toggle).
    expect(find.text('YouTube'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('now playing: artwork, title, seek slider, controls', (
    tester,
  ) async {
    final art = (await rootBundle.load(
      'assets/home/wallpaper_ocean_twilight.jpg',
    )).buffer.asUint8List();
    int? seekedTo;
    var playPause = 0, next = 0, prev = 0;
    tester.view.physicalSize = const Size(824, 1830);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: HomeExactView(
              shortcuts: const [],
              profileName: null,
              weather: null,
              media: HomeMediaData(
                hasMedia: true,
                title: 'Session title',
                artist: 'Session artist',
                host: 'youtube.com',
                playing: true,
                positionMs: 65000,
                durationMs: 260000,
                artwork: art,
              ),
              focus: const HomeFocusData(
                running: false,
                todaySeconds: 0,
                goalMinutes: 180,
              ),
              showWeather: false,
              showFocus: false,
              showShortcuts: false,
              onCustomize: () {},
              onSearchTap: () {},
              onShortcutTap: (_) {},
              onShortcutLongPress: (_) {},
              onAddShortcut: () {},
              onWeatherTap: () {},
              onWeatherLongPress: () {},
              onMediaPlayPause: () => playPause++,
              onMediaNext: () => next++,
              onMediaPrevious: () => prev++,
              onMediaSeek: (ms) => seekedTo = ms,
              onMediaQueue: () {},
              onFocusTap: () {},
              onFocusLongPress: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Session title'), findsOneWidget);
    expect(find.textContaining('youtube.com'), findsOneWidget);
    expect(find.text('1:05'), findsOneWidget);
    expect(find.text('4:20'), findsOneWidget);
    expect(find.byType(Image), findsWidgets); // session artwork thumbnail
    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.value, 0.25);
    slider.onChangeEnd!(0.5);
    expect(seekedTo, 130000);
    await tester.tap(find.bySemanticsLabel('Pause'));
    await tester.tap(find.bySemanticsLabel('Next track'));
    await tester.tap(find.bySemanticsLabel('Previous track'));
    expect(playPause, 1);
    expect(next, 1);
    expect(prev, 1);
    await tester.pumpWidget(const SizedBox());
  });
}
