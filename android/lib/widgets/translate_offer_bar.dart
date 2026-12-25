import 'package:flutter/material.dart';
import '../services/app_language.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_glass.dart';
import 'oxide_icon.dart';

/// Chrome/Brave-style translation bar.
/// Before translation it offers one tap into the preferred language; after
/// translation the same bar becomes the way back with "Show original".
/// Dismissing it never sends page text anywhere.
class TranslateOfferBar extends StatelessWidget {
  TranslateOfferBar({
    super.key,
    required this.sourceLanguageName,
    required this.targetLanguageName,
    required this.translated,
    required this.onTranslate,
    required this.onShowOriginal,
    required this.onDismiss,
    this.busy = false,
  });

  final String sourceLanguageName;
  final String targetLanguageName;
  final bool translated;
  final bool busy;
  final VoidCallback onTranslate;
  final VoidCallback onShowOriginal;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final title = translated
        ? 'Translated from $sourceLanguageName'
        : 'Translate this page?';
    final subtitle = translated
        ? 'Google Translate · $sourceLanguageName → $targetLanguageName'
        : '$sourceLanguageName → $targetLanguageName · Google Translate';
    return Semantics(
      container: true,
      label: '$title. $subtitle',
      child: OxideGlassBox(
        radius: 18,
        overWeb: true,
        active: true,
        padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 6, 8),
        child: Row(
          children: [
            OxideIcon('languages', size: 22, color: OxideGlass.onGlassAccent),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title.tr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OxideTypography.settingTitle.copyWith(
                      color: OxideGlass.onGlassPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle.tr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OxideTypography.settingSubtitle.copyWith(
                      color: OxideGlass.onGlassSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (busy)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              FilledButton(
                onPressed: translated ? onShowOriginal : onTranslate,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  backgroundColor: OxideColors.accentPrimary,
                  foregroundColor: OxideColors.onAccent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(translated ? 'Show original' : 'Translate'),
              ),
            IconButton(
              tooltip: translated ? 'Hide translation bar' : 'Not now',
              onPressed: busy ? null : onDismiss,
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              icon: OxideIcon(
                'close',
                size: 20,
                color: OxideGlass.onGlassSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
