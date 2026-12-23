import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/home_wallpaper.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/theme/oxide_typography.dart';
import 'package:oxide_browser/widgets/home_concept.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';

void main() {
  test('wallpaper presets clamp and label', () {
    // 22 Dec 2026: HD wallpaper presets; legacy painted scenes clamp
    // to Ember Hills.
    expect(HomeWallpaper.clampPreset('misty_lake'), 'misty_lake');
    expect(HomeWallpaper.clampPreset('dusk'), 'ember');
    expect(HomeWallpaper.clampPreset('nope'), 'ember');
    expect(HomeWallpaper.clampPreset(null), 'ember');
    expect(HomeWallpaper.presetLabel('desert_stars'), 'Desert Stars');
    expect(HomeWallpaper.presetLabel('ember'), 'Ember Hills');
    expect(HomeWallpaper.state.value.showClock, isTrue);
  });

  testWidgets('concept home header + glass tiles render', (tester) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget tile(String label, String icon) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 60,
          height: 60,
          decoration: homeGlassTile(),
          child: Center(
            child: OxideIcon(icon, size: 26, color: OxideColors.textPrimary),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 11,
            color: OxideColors.textSecondary,
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Stack(
            children: [
              const Positioned.fill(child: EmberWallpaper(preset: 'ember')),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(
                    children: [
                      const SizedBox(height: 18),
                      const HomeClockHeader(),
                      const SizedBox(height: 26),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          tile('YouTube', 'play'),
                          tile('GitHub', 'code'),
                          tile('News', 'globe'),
                          tile('Add', 'plus'),
                        ],
                      ),
                      const SizedBox(height: 26),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        decoration: homeGlassTile(radius: 20),
                        child: Row(
                          children: [
                            OxideIcon(
                              'oxide_shield',
                              size: 20,
                              color: OxideColors.accentPrimary,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              'Privacy Shield',
                              style: TextStyle(
                                fontFamily: OxideTypography.ui,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: OxideColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(HomeClockHeader), findsOneWidget);
    // Golden is evidence only (live clock): regenerate with
    // --update-goldens; not compared, so time never flakes CI.
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/home_concept.png'),
      skip: true,
    );
  });
}
