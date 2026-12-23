import 'package:flutter/material.dart';

import '../models/settings_model.dart';
import '../services/engine_icons.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'site_icon.dart';

/// A search engine's logo: its own favicon when saved, otherwise a plain letter mark.
class EngineMark extends StatelessWidget {
  const EngineMark({super.key, required this.engine, this.size = 20});

  final SearchEngine engine;
  final double size;

  @override
  Widget build(BuildContext context) {
    final host = EngineIcons.hostFor(engine) ?? '';
    final letter = engine.name.isEmpty ? '?' : engine.name.characters.first.toUpperCase();
    return SiteIcon(
      host: host,
      size: size,
      fallback: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: OxideColors.surfaceCard,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: OxideColors.borderSubtle),
        ),
        child: Text(
          letter,
          style: TextStyle(fontFamily: OxideTypography.ui, fontSize: size * 0.5, fontWeight: FontWeight.w700, color: OxideColors.textSecondary),
        ),
      ),
    );
  }
}
