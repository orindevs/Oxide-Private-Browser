import 'package:flutter/material.dart';

/// Oxide Tor Home palette: obsidian with a deep violet accent. Restrained by design. There is no
/// bright pink or magenta, no neon outline, and no glow. Used by the Tor Home only.
class TorHomePalette {
  TorHomePalette._();

  static const Color bgBase = Color(0xFF0A0810);
  /// Top radial tint, drawn at 45% opacity and faded into [bgBase].
  static const Color bgTint = Color(0xFF170E24);

  static const Color cardSurface = Color(0xFF13101B);
  static const Color cardBorder = Color(0xFF2A223B);

  /// Small icons, active dots and highlights only. Never a large fill.
  static const Color accent = Color(0xFF9B6DFF);
  static const Color accentSoft = Color(0xFFA78BFA);

  static const Color textPrimary = Color(0xFFF4F4F6);
  static const Color textSecondary = Color(0xFF8E8A9E);

  static const Color greenFill = Color(0xFF11241B);
  static const Color greenBorder = Color(0xFF22543D);
  static const Color greenText = Color(0xFF4ADE80);

  /// Tonal button: dark violet fill, hairline violet border, light lavender label.
  static const Color tonalFill = Color(0xFF1F1733);
  static const Color tonalBorder = Color(0xFF3B2D5E);
  static const Color tonalText = Color(0xFFD8C8FF);

  static const Color nodeFill = Color(0xFF1B1628);
  static const Color nodeBorder = Color(0xFF2F2647);
  static const Color connector = Color(0xFF2D2442);

  static const Color tileFill = Color(0xFF14111D);
  static const Color tileBorder = Color(0xFF251F35);
}
