// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/home_widgets.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';

void main() {
  test('section order heals unknown/missing/duplicate ids', () {
    expect(HomeSectionOrder.heal(['focus', 'bogus', 'focus', 'weather']),
        ['focus', 'weather', 'shortcuts', 'nowPlaying']);
    expect(HomeSectionOrder.heal([]), HomeSectionOrder.defaults);
  });

  test('burn animation follows accent colour', () {
    final old = OxideColors.accentPrimary;
    addTearDown(() => OxideColors.accentPrimary = old);
    OxideColors.accentPrimary = const Color(0xFFFFFFFF);
    expect(OxideColors.burnGradient.colors.last, const Color(0xFFFFFFFF));
    final sheet = File('lib/widgets/burn_progress_sheet.dart').readAsStringSync();
    expect(sheet, contains('OxideColors.accentPrimary'));
    expect(sheet, isNot(contains('0xFFF05A24')));
  });
}
