// Screenshot proof for the interface languages (golden files).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/app_language.dart';
import 'package:oxide_browser/widgets/settings_kit.dart';

Future<void> _loadFonts() async {
  Future<void> load(String family, String path) async {
    final bytes = File(path).readAsBytesSync();
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(bytes.buffer)));
    await loader.load();
  }

  await load('GoogleSansFlex', 'assets/fonts/GoogleSansFlex-Regular.ttf');
  await load('Noto Sans Arabic',
      '/usr/share/fonts/truetype/noto/NotoSansArabic-Regular.ttf');
  await load('Noto Sans Devanagari',
      '/usr/share/fonts/truetype/noto/NotoSansDevanagari-Regular.ttf');
  await load('Noto Nastaliq Urdu',
      '/usr/share/fonts/truetype/noto/NotoNastaliqUrdu-Regular.ttf');
  await load('Noto Sans Bengali',
      '/usr/share/fonts/truetype/noto/NotoSansBengali-Regular.ttf');
  for (final fam in ['Noto Sans CJK JP', 'Noto Sans CJK KR', 'Noto Sans CJK SC']) {
    await load(fam, '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc');
  }
}

void main() {
  testWidgets('language screenshots', (tester) async {
    await _loadFonts();
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    for (final lang in AppLanguage.values.skip(1)) {
      AppStrings.current = lang;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Directionality(
            textDirection: lang.direction,
            child: SubScreen(
              title: 'Appearance & Themes',
              children: [
                const GroupLabel('Language'),
                CardBlock(children: [
                  ActionRow(
                    iconName: 'globe',
                    title: 'App language',
                    subtitle: lang.nativeName,
                    onTap: () {},
                  ),
                ]),
                const GroupLabel('Theme mode'),
                CardBlock(children: [
                  ActionRow(
                      title: 'Home wallpaper',
                      subtitle: 'Tap to add your city',
                      onTap: () {}),
                  const DividerLine(),
                  ToggleRow(
                      title: 'Show Home Button',
                      subtitle:
                          'Home button beside the address bar. Long-press it to remove.',
                      value: true,
                      onChanged: (_) {}),
                ]),
                const GroupLabel('Privacy & Security'),
                CardBlock(children: [
                  ActionRow(
                      title: 'Identity Shield',
                      subtitle: 'Sites see a chosen phone, not yours',
                      onTap: () {}),
                  const DividerLine(),
                  ActionRow(
                      title: 'Downloads',
                      subtitle: 'Search or enter address',
                      onTap: () {}),
                  const DividerLine(),
                  ActionRow(
                      title: 'Clear browsing data',
                      subtitle: 'Add login',
                      onTap: () {}),
                ]),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(SubScreen),
        matchesGoldenFile('goldens/language_${lang.code}.png'),
      );
    }
    AppStrings.current = AppLanguage.english;
  });
}
