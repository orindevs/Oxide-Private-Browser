import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/home_widgets.dart';
import 'package:oxide_browser/widgets/home_exact.dart';

/// Weather widget evidence. The weather-on fixture below is
/// TEST DATA ONLY (a parsed Open-Meteo-shaped value) so the on-state can
/// be screenshotted; the app itself ships weather off with no fake data.
/// Regenerate: TZ=Asia/Dubai flutter test
///   test/weather_home_golden_test.dart --update-goldens
/// (clock is real, so pixel comparison only runs under --update-goldens).

Widget _home({
  required HomeWeatherData? weather,
  required VoidCallback onWeather,
}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: ThemeData.dark(),
  home: Scaffold(
    backgroundColor: const Color(0xFF160F0C),
    body: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: HomeExactView(
          shortcuts: const [],
          profileName: null,
          weather: weather,
          media: HomeMediaData.empty,
          focus: const HomeFocusData(
            running: false,
            todaySeconds: 0,
            goalMinutes: 180,
          ),
          onCustomize: () {},
          onSearchTap: () {},
          onShortcutTap: (_) {},
          onShortcutLongPress: (_) {},
          onAddShortcut: () {},
          onWeatherTap: onWeather,
          onWeatherLongPress: onWeather,
          onMediaPlayPause: () {},
          onMediaNext: () {},
          onMediaPrevious: () {},
          onMediaSeek: (_) {},
          onMediaQueue: () {},
          onFocusTap: () {},
          onFocusLongPress: () {},
        ),
      ),
    ),
  ),
);

Future<void> _pump(WidgetTester tester, Widget app) async {
  tester.view.physicalSize = const Size(824, 1830);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 250)),
  );
  await tester.pump();
}

void main() {
  testWidgets('weather off is honest; weather tap fires', (
    tester,
  ) async {
    var weatherTaps = 0;
    await _pump(
      tester,
      _home(
        weather: null,
        onWeather: () => weatherTaps++,
      ),
    );
    expect(find.text('Weather is off'), findsOneWidget);
    expect(find.text('Tap to add your city'), findsOneWidget);
    expect(find.text('--°'), findsWidgets);
    expect(find.bySemanticsLabel('Search or enter address'), findsWidgets);

    await tester.tap(find.text('Weather is off'));
    await tester.pump();
    expect(weatherTaps, 1);

    if (autoUpdateGoldenFiles) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-weather-off.png'),
      );
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('weather on shows city, condition, chart (test fixture)', (
    tester,
  ) async {
    const fixture = HomeWeatherData(
      tempC: 31.4,
      condition: 'Rain',
      conditionCode: 61,
      highC: 33,
      lowC: 24,
      isNight: false,
      hourly: [
        ('Now', 31.0),
        ('15:00', 32.0),
        ('16:00', 31.5),
        ('17:00', 30.5),
        ('18:00', 29.5),
      ],
      city: 'Dubai',
    );
    await _pump(
      tester,
      _home(weather: fixture, onWeather: () {}),
    );
    expect(find.text('31°'), findsWidgets);
    expect(find.text('Rain · Dubai'), findsOneWidget);
    expect(find.text('H:33°  L:24°'), findsOneWidget);
    expect(find.text('Weather is off'), findsNothing);

    if (autoUpdateGoldenFiles) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-weather-on-fixture.png'),
      );
    }
    await tester.pumpWidget(const SizedBox());
  });
}
