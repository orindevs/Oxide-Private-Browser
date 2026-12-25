// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'package:flutter/material.dart';
import '../services/app_language.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';

/// Honest progress: determinate only when the caller really
/// knows a fraction — then the bar and a whole-percent label agree.
/// When the total is unknown ([fraction] null) the bar is indeterminate
/// and NO percent is invented; [detail] says what is happening instead
/// ("List 2 of 5", " MB so far"). [onCancel] shows a 44dp Cancel
/// only where cancelling truly stops the work.
class OxideProgress extends StatelessWidget {
  const OxideProgress({
    super.key,
    required this.label,
    this.fraction,
    this.detail,
    this.onCancel,
    this.cancelling = false,
  });

  final String label;

  /// 0.1 when known, null when the total is unknown.
  final double? fraction;
  final String? detail;
  final VoidCallback? onCancel;
  final bool cancelling;

  /// Whole percent for a known fraction, clamped; null when unknown.
  static int? percentOf(double? fraction) =>
      fraction == null ? null : (fraction.clamp(0.0, 1.0) * 100).floor();

  @override
  Widget build(BuildContext context) {
    final pct = percentOf(fraction);
    final semantics = [
      label,
      if (pct != null) '$pct percent',
      if (detail != null) detail!,
      if (cancelling) 'Cancelling',
    ].join(', ');
    return Semantics(
      liveRegion: true,
      label: semantics,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        cancelling ? 'Cancelling…' : label,
                        style: OxideTypography.settingTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (pct != null)
                      Text(
                        '$pct%',
                        style: OxideTypography.settingTitle.copyWith(
                          color: OxideColors.accentPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
                if (detail != null) ...[
                  const SizedBox(height: 2),
                  Text(detail!, style: OxideTypography.settingSubtitle),
                ],
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: fraction?.clamp(0.0, 1.0),
                    minHeight: 6,
                    color: OxideColors.accentPrimary,
                    backgroundColor: OxideColors.surfaceElevated,
                  ),
                ),
              ],
            ),
          ),
          if (onCancel != null) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: cancelling ? null : onCancel,
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 44),
                tapTargetSize: MaterialTapTargetSize.padded,
                foregroundColor: OxideColors.statusBurn,
              ),
              child: Text('Cancel'.tr),
            ),
          ],
        ],
      ),
    );
  }
}
