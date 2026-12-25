// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

// Screenshot proof for the monthly update-reminder dialog (golden files),
// English and Arabic (RTL).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/app_language.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/theme/oxide_typography.dart';
import 'package:oxide_browser/widgets/update_reminder_dialog.dart';

Future<void> _loadFonts() async {
  Future<void> load(String family, String path) async {
    final file = File(path);
    if (!file.existsSync()) return;
    final bytes = file.readAsBytesSync();
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(bytes.buffer)));
    await loader.load();
  }

  await load('GoogleSansFlex', 'assets/fonts/GoogleSansFlex-Regular.ttf');
  await load(
    'Noto Sans Arabic',
    '/usr/share/fonts/truetype/noto/NotoSansArabic-Regular.ttf',
  );
}

void main() {
  tearDown(() => AppStrings.current = AppLanguage.english);

  for (final lang in [AppLanguage.english, AppLanguage.arabic]) {
    testWidgets('update reminder dialog ${lang.code}', (tester) async {
      await _loadFonts();
      AppStrings.current = lang;
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            colorScheme: ColorScheme(
              brightness: Brightness.dark,
              primary: OxideColors.accentPrimary,
              onPrimary: OxideColors.white,
              secondary: OxideColors.accentPrimary,
              onSecondary: OxideColors.white,
              error: OxideColors.statusBurn,
              onError: OxideColors.white,
              surface: OxideColors.surfaceCard,
              onSurface: OxideColors.textPrimary,
              outline: OxideColors.borderSubtle,
            ),
            filledButtonTheme: FilledButtonThemeData(
              style: FilledButton.styleFrom(
                backgroundColor: OxideColors.accentPrimary,
                foregroundColor: OxideColors.white,
                shape: const StadiumBorder(),
                minimumSize: const Size(44, 44),
                textStyle: OxideTypography.button,
              ),
            ),
            outlinedButtonTheme: OutlinedButtonThemeData(
              style: OutlinedButton.styleFrom(
                foregroundColor: OxideColors.textPrimary,
                side: BorderSide(color: OxideColors.borderSubtle),
                shape: const StadiumBorder(),
                minimumSize: const Size(44, 44),
                textStyle: OxideTypography.button,
              ),
            ),
            textButtonTheme: TextButtonThemeData(
              style: TextButton.styleFrom(
                foregroundColor: OxideColors.accentPrimary,
                minimumSize: const Size(44, 44),
                textStyle: OxideTypography.button.copyWith(fontSize: 14),
              ),
            ),
          ),
          home: Directionality(
            textDirection: lang.direction,
            child: Scaffold(
              backgroundColor: OxideColors.bgCanvas,
              body: const Center(child: UpdateReminderDialog()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(UpdateReminderDialog),
        matchesGoldenFile('goldens/update_reminder_${lang.code}.png'),
      );
    });
  }
}
