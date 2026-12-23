import 'package:flutter/material.dart';

import 'oxide_colors.dart';

/// Oxide typography — one font (Google Sans Flex, SIL OFL) for all text. Owner.
/// Styles are getters, not cached fields: colours are read from the current
/// [OxideColors] palette on every access, so a theme switch recolours text
/// immediately instead of keeping the palette from first access.
class OxideTypography {
  OxideTypography._();

  static const String ui = 'GoogleSansFlex';

  /// Type scale. Text sizes in the app use only these steps: 9 (tiny badges), 10, 11, 12,
  /// 13, 14, 15, 16, 18, 20 (body and headings), and 24, 26, 28 (display titles only).

  static TextStyle get brandTitle => TextStyle(
    fontFamily: ui,
    fontSize: 26,
    fontWeight: FontWeight.w700,
    height: 32 / 26,
    letterSpacing: -0.5,
    color: OxideColors.textPrimary,
  );

  static TextStyle get screenHeader => TextStyle(
    fontFamily: ui,
    fontSize: 20,
    fontWeight: FontWeight.w600,
    height: 26 / 20,
    letterSpacing: -0.3,
    color: OxideColors.textPrimary,
  );

  static TextStyle get onboardingHeadline => TextStyle(
    fontFamily: ui,
    fontSize: 24,
    fontWeight: FontWeight.w700,
    height: 30 / 24,
    letterSpacing: -0.4,
    color: OxideColors.textPrimary,
  );

  static TextStyle get shieldStat => TextStyle(
    fontFamily: ui,
    fontSize: 20,
    fontWeight: FontWeight.w700,
    height: 24 / 20,
    letterSpacing: -0.5,
    color: OxideColors.textPrimary,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  static TextStyle get settingTitle => TextStyle(
    fontFamily: ui,
    fontSize: 15,
    fontWeight: FontWeight.w500,
    height: 20 / 15,
    letterSpacing: 0,
    color: OxideColors.textPrimary,
  );

  static TextStyle get urlBar => TextStyle(
    fontFamily: ui,
    fontSize: 14,
    fontWeight: FontWeight.w400,
    height: 20 / 14,
    letterSpacing: 0,
    color: OxideColors.textPrimary,
  );

  static TextStyle get urlBarMono => TextStyle(
    fontFamily: ui,
    fontSize: 14,
    fontWeight: FontWeight.w400,
    height: 20 / 14,
    letterSpacing: 0,
    color: OxideColors.textPrimary,
    fontFeatures: [FontFeature.tabularFigures()],
  );

  static TextStyle get settingSubtitle => TextStyle(
    fontFamily: ui,
    fontSize: 12,
    fontWeight: FontWeight.w400,
    height: 16 / 12,
    letterSpacing: 0.1,
    color: OxideColors.textSecondary,
  );

  static TextStyle get sectionHeader => TextStyle(
    fontFamily: ui,
    fontSize: 11,
    fontWeight: FontWeight.w600,
    height: 14 / 11,
    letterSpacing: 1.1,
    color: OxideColors.textMuted,
  );

  // Helpers
  static TextStyle get body => TextStyle(
    fontFamily: ui,
    fontSize: 14,
    fontWeight: FontWeight.w400,
    height: 20 / 14,
    color: OxideColors.textSecondary,
  );

  static TextStyle get button => TextStyle(
    fontFamily: ui,
    fontSize: 15,
    fontWeight: FontWeight.w600,
    height: 20 / 15,
    letterSpacing: 0.1,
    color: OxideColors.textPrimary,
  );

  static TextStyle get caption => TextStyle(
    fontFamily: ui,
    fontSize: 11,
    fontWeight: FontWeight.w500,
    height: 14 / 11,
    color: OxideColors.textSecondary,
  );

  static TextStyle get monoSmall => TextStyle(
    fontFamily: ui,
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 16 / 12,
    color: OxideColors.textPrimary,
    fontFeatures: [FontFeature.tabularFigures()],
  );
}
