import 'package:flutter/material.dart';

/// Oxide Browser design tokens (matte obsidian, zero-neon).
/// Surface, text and accent tokens are mutable so the palette can follow Settings > Appearance
/// (theme modes, accent colours). The defaults equal the original OLED Matte values, so
/// the default look is unchanged. Status colours (Onion purple, Burn red, Success green) are fixed.
class OxideColors {
  OxideColors._();

  // Surfaces
  static Color bgCanvas = const Color(0xFF121214);
  static Color surfaceCard = const Color(0xFF1C1C1F);
  static Color surfaceElevated = const Color(0xFF242428);
  static Color surfaceGlass = const Color(0xE01C1C1F); // rgba
  static Color surfaceDock = const Color(0xE0242428); // floating dock base
  /// Menu, popover and sheet surface: one value so the menus match. Same base as surfaceElevated.
  /// Mutable like the other surfaces: a fixed dark value left the
  /// find bar unreadable with light-palette text. Updated by [apply].
  static Color surfaceMenu = const Color(0xEB242428);

  // Borders
  static Color borderSubtle = const Color(0xFF2C2C32);
  static Color borderActive = const Color(0xFFFF6B2B);
  static Color borderDashed = const Color(0xFF3A3A42);
  static Color borderMenu = const Color(0xFF34343B);

  // Accent
  static Color accentPrimary = const Color(0xFFFF6B2B);
  static Color accentHover = const Color(0xFFE55A1F);
  static Color accentTint = const Color(0x24FF6B2B); // ~14% alpha
  static Color accentSoft = const Color(0x33FF6B2B);

  /// Foreground that stays readable ON the accent (button text, switch
  /// thumb, check marks). White on ember/violet/blue, dark ink on the
  /// white and monochrome accents — white-on-white made the White icon's
  /// accent invisible on every filled control.
  static Color get onAccent =>
      accentPrimary.computeLuminance() > 0.45 ? const Color(0xFF17171A) : white;

  // Status (fixed)
  static const Color statusSuccess = Color(0xFF22C55E);
  static const Color statusSuccessBg = Color(0x1F22C55E); // ~12%
  static const Color statusOnion = Color(0xFFA855F7);
  static const Color statusOnionBg = Color(0x24A855F7);

  /// Oxide Tor Home ambient gradient: top and bottom of the purple canvas.
  static const Color onionHomeTop = Color(0xFF140A1E);
  static const Color onionHomeBottom = Color(0xFF0A0810);
  // Private Home: flat, matte, pitch-black monochrome for regular Private tabs.
  // No glows, no gradients, no blue tints. Neutral greys only.
  static const Color privateBlack = Color(0xFF000000);
  static const Color privateGraphite = Color(0xFF0D0D0F);
  static const Color privateHairline = Color(0xFF242429);
  static const Color privateChip = Color(0xFF151519);
  static const Color privateChipBorder = Color(0xFF2C2C33);
  static const Color privateInk = Color(0xFFF4F4F6);
  static const Color privateMuted = Color(0xFF9A9AA6);
  static const Color privateFaint = Color(0xFF6E6E78);
  static const Color privateEmblemFill = Color(0xFF121215);
  static const Color privateEmblemBorder = Color(0xFF2A2A32);
  static const Color privateBurnFill = Color(0xFF1B1B20);
  static const Color privateBurnBorder = Color(0xFF32323A);
  static const Color privateTile = Color(0xFF111114);
  static const Color privateSearchBorder = Color(0xFF2E2E36);
  static const Color privateSwitchTrack = Color(0xFF3A3A42);

  /// Static status dot: a neutral silver-emerald. No glow.
  static const Color privateStatusDot = Color(0xFFA8D5BE);
  static const Color statusBurn = Color(0xFFFF4D2A);

  /// Slow and warning rows in the debug console. Errors use statusBurn.
  static const Color statusSlow = Color(0xFFF5B942);

  // Text
  static Color textPrimary = const Color(0xFFF4F4F6);
  static Color textSecondary = const Color(0xFF9E9EA8);
  static Color textMuted = const Color(0xFF686873);

  // Misc
  static const Color white = Color(0xFFFFFFFF);
  static const Color black = Color(0xFF000000);
  static Color divider = const Color(0xFF2C2C32);

  static Color accentGradientStart = const Color(0xFFFF8533);
  static Color accentGradientEnd = const Color(0xFFE04F16);

  static LinearGradient get accentGradient => LinearGradient(
    colors: [accentGradientStart, accentGradientEnd],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  /// Every toggle in the app follows the chosen accent (ember by
  /// default, white accent = white track). Single source for the app
  /// theme and screenshot/golden harnesses: a harness that pumps a bare
  /// MaterialApp otherwise shows Flutter's default purple M3 switch,
  /// which is not a colour Oxide ever ships.
  static SwitchThemeData get switchTheme => SwitchThemeData(
    thumbColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.selected)) return onAccent;
      return textSecondary;
    }),
    trackColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.selected)) return accentPrimary;
      return borderDashed;
    }),
    trackOutlineColor: WidgetStateProperty.resolveWith((states) {
      if (states.contains(WidgetState.selected)) return accentPrimary;
      return borderSubtle;
    }),
  );

  /// Burn animation follows the chosen accent (white accent = white
  /// flame/particles), not a fixed ember red.
  static LinearGradient get burnGradient => LinearGradient(
    colors: [accentGradientStart, accentPrimary],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  /// Applies a surface palette and accent. Call before building the tree that uses these tokens.
  static void apply(
    OxidePalette palette, {
    required Color accent,
    required Color accentDark,
    required Color gradientStart,
    required Color gradientEnd,
  }) {
    final p = _paletteValues[palette]!;
    bgCanvas = p.bgCanvas;
    surfaceCard = p.surfaceCard;
    surfaceElevated = p.surfaceElevated;
    surfaceGlass = p.surfaceGlass;
    surfaceDock = p.surfaceDock;
    surfaceMenu = p.surfaceMenu;
    borderSubtle = p.borderSubtle;
    borderDashed = p.borderDashed;
    borderMenu = p.borderMenu;
    divider = p.borderSubtle;
    textPrimary = p.textPrimary;
    textSecondary = p.textSecondary;
    textMuted = p.textMuted;
    accentPrimary = accent;
    accentHover = accentDark;
    accentGradientStart = gradientStart;
    accentGradientEnd = gradientEnd;
    accentTint = accent.withValues(alpha: 0x24 / 255);
    accentSoft = accent.withValues(alpha: 0x33 / 255);
    borderActive = accent;
  }
}

/// Surface palettes. OLED Matte is the default and must stay identical to the original tokens.
enum OxidePalette { oledMatte, pitchBlack, light }

class _PaletteValues {
  const _PaletteValues({
    required this.bgCanvas,
    required this.surfaceCard,
    required this.surfaceElevated,
    required this.surfaceGlass,
    required this.surfaceDock,
    required this.surfaceMenu,
    required this.borderSubtle,
    required this.borderDashed,
    required this.borderMenu,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
  });

  final Color bgCanvas,
      surfaceCard,
      surfaceElevated,
      surfaceGlass,
      surfaceDock,
      surfaceMenu;
  final Color borderSubtle,
      borderDashed,
      borderMenu,
      textPrimary,
      textSecondary,
      textMuted;
}

final Map<OxidePalette, _PaletteValues> _paletteValues = {
  OxidePalette.oledMatte: const _PaletteValues(
    bgCanvas: Color(0xFF121214),
    surfaceCard: Color(0xFF1C1C1F),
    surfaceElevated: Color(0xFF242428),
    surfaceGlass: Color(0xE01C1C1F),
    surfaceDock: Color(0xE0242428),
    surfaceMenu: Color(0xEB242428),
    borderSubtle: Color(0xFF2C2C32),
    borderDashed: Color(0xFF3A3A42),
    borderMenu: Color(0xFF34343B),
    textPrimary: Color(0xFFF4F4F6),
    textSecondary: Color(0xFF9E9EA8),
    textMuted: Color(0xFF686873),
  ),
  OxidePalette.pitchBlack: const _PaletteValues(
    bgCanvas: Color(0xFF000000),
    surfaceCard: Color(0xFF0F0F11),
    surfaceElevated: Color(0xFF1A1A1D),
    surfaceGlass: Color(0xE00F0F11),
    surfaceDock: Color(0xE01A1A1D),
    surfaceMenu: Color(0xEB1A1A1D),
    borderSubtle: Color(0xFF26262B),
    borderDashed: Color(0xFF3A3A42),
    borderMenu: Color(0xFF34343B),
    textPrimary: Color(0xFFF4F4F6),
    textSecondary: Color(0xFF9E9EA8),
    textMuted: Color(0xFF686873),
  ),
  OxidePalette.light: const _PaletteValues(
    bgCanvas: Color(0xFFF5F5F7),
    surfaceCard: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFFFFFFF),
    surfaceGlass: Color(0xE0FFFFFF),
    surfaceDock: Color(0xE0FFFFFF),
    surfaceMenu: Color(0xEBFFFFFF),
    borderSubtle: Color(0xFFDCDCE2),
    borderDashed: Color(0xFFB8B8C2),
    borderMenu: Color(0xFFD0D0D8),
    textPrimary: Color(0xFF111114),
    textSecondary: Color(0xFF5B5B66),
    textMuted: Color(0xFF8A8A94),
  ),
};
