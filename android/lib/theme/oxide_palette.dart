import 'package:flutter/material.dart';

import '../models/settings_model.dart';
import 'oxide_colors.dart';

/// Maps Settings > Appearance choices to the OxideColors palette.
/// [systemDark] is the platform brightness, used only by ThemeModeSetting.system.
/// [systemAccent] is the Android 12+ wallpaper primary, used only by
/// AccentColorSetting.materialYou. Without it, Material You falls back to Oxide Ember.
/// Ember uses the original gradient endpoints, so the default look is unchanged.
void applyAppearance(
  ThemeModeSetting mode,
  AccentColorSetting accent, {
  required bool systemDark,
  Color? systemAccent,
  String customAccentHex = kDefaultCustomAccentHex,
}) {
  final palette = switch (mode) {
    ThemeModeSetting.oledDark => OxidePalette.oledMatte,
    ThemeModeSetting.pitchBlack => OxidePalette.pitchBlack,
    ThemeModeSetting.system =>
      systemDark ? OxidePalette.oledMatte : OxidePalette.light,
  };
  final a = _accentFor(accent, systemAccent, customAccentHex: customAccentHex);
  OxideColors.apply(
    palette,
    accent: a.primary,
    accentDark: a.hover,
    gradientStart: a.gradientStart,
    gradientEnd: a.gradientEnd,
  );
}

/// The primary colour shown for an accent choice, for swatches and previews.
Color accentSwatchColor(
  AccentColorSetting accent, {
  Color? systemAccent,
  String customAccentHex = kDefaultCustomAccentHex,
}) =>
    _accentFor(accent, systemAccent, customAccentHex: customAccentHex).primary;

/// Parses '#RRGGBB' to a colour; invalid input falls back to Oxide Ember.
Color customAccentColor(String hex) {
  final n = normalizeAccentHex(hex);
  if (n == null) return const Color(0xFFFF6B2B);
  return Color(0xFF000000 | int.parse(n.substring(1), radix: 16));
}

/// Contrast-normalises a user-picked accent: hue is kept, but
/// lightness is clamped into the band that stays legible as text/icons on
/// both the dark and light palettes, and near-grey picks gain enough
/// saturation to read as a colour (a true grey stays grey).
Color normalizeCustomAccent(Color seed) {
  final hsl = HSLColor.fromColor(seed);
  final sat = hsl.saturation < 0.08
      ? hsl.saturation
      : hsl.saturation.clamp(0.35, 0.95).toDouble();
  final light = hsl.lightness.clamp(0.38, 0.62).toDouble();
  return hsl.withSaturation(sat).withLightness(light).toColor();
}

/// True when this choice can be shown on this phone. Only Material You depends on the device.
bool accentAvailable(AccentColorSetting accent, {Color? systemAccent}) =>
    accent != AccentColorSetting.materialYou || systemAccent != null;

_Accent _accentFor(
  AccentColorSetting accent,
  Color? systemAccent, {
  String customAccentHex = kDefaultCustomAccentHex,
}) {
  if (accent == AccentColorSetting.custom) {
    return _accentFromSeed(
      normalizeCustomAccent(customAccentColor(customAccentHex)),
    );
  }
  if (accent == AccentColorSetting.materialYou) {
    return systemAccent == null
        ? _accents[AccentColorSetting.oxideEmber]!
        : _accentFromSeed(systemAccent);
  }
  return _accents[accent]!;
}

/// Material You: the hover and gradient tones are lighter or darker shades of the
/// wallpaper colour, so the derived family stays in one hue.
_Accent _accentFromSeed(Color seed) {
  final hsl = HSLColor.fromColor(seed);
  Color shade(double delta) =>
      hsl.withLightness((hsl.lightness + delta).clamp(0.0, 1.0)).toColor();
  return _Accent(seed, shade(-0.08), shade(0.08), shade(-0.12));
}

class _Accent {
  const _Accent(this.primary, this.hover, this.gradientStart, this.gradientEnd);
  final Color primary, hover, gradientStart, gradientEnd;
}

const Map<AccentColorSetting, _Accent> _accents = {
  AccentColorSetting.oxideEmber: _Accent(
    Color(0xFFFF6B2B),
    Color(0xFFE55A1F),
    Color(0xFFFF8533),
    Color(0xFFE04F16),
  ),
  AccentColorSetting.torViolet: _Accent(
    Color(0xFFA855F7),
    Color(0xFF9333EA),
    Color(0xFFB873F8),
    Color(0xFF7E22CE),
  ),
  AccentColorSetting.cobaltBlue: _Accent(
    Color(0xFF3B82F6),
    Color(0xFF2563EB),
    Color(0xFF60A5FA),
    Color(0xFF1D4ED8),
  ),
  AccentColorSetting.emerald: _Accent(
    Color(0xFF22C55E),
    Color(0xFF16A34A),
    Color(0xFF4ADE80),
    Color(0xFF15803D),
  ),
  AccentColorSetting.monochrome: _Accent(
    Color(0xFFD4D4D8),
    Color(0xFFB4B4BA),
    Color(0xFFE4E4E7),
    Color(0xFFA1A1AA),
  ),
  // Pure white: accentPrimary/borderActive/accentTint all derive from
  // this, so every control, outline and accent icon goes white.
  AccentColorSetting.white: _Accent(
    Color(0xFFFFFFFF),
    Color(0xFFE4E4E7),
    Color(0xFFFFFFFF),
    Color(0xFFD4D4D8),
  ),
};
