import 'dart:math' as math;
import '../services/app_language.dart';

import 'package:flutter/material.dart';

import '../models/settings_model.dart';
import '../services/filter_list_meta.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';
import '../theme/oxide_typography.dart';
import 'oxide_glass.dart';
import 'oxide_icon.dart';

/// Shields screen widgets: the summary card, the segmented pill, and the number formatting.

/// One-line description under the shield level pill.
String shieldLevelHint(ShieldLevel v) => switch (v) {
  ShieldLevel.aggressive => 'Blocks the most trackers and ads. Default.',
  ShieldLevel.standard =>
    "Blocks trackers and ads. Skips Fanboy's annoyance list.",
  ShieldLevel.disabled =>
    'No blocking. Pages load as the site sends them. Not recommended.',
};

/// Whole-number byte estimate for display: 0 KB, 512 KB, 3 MB.
String formatBytesShort(int bytes) {
  if (bytes <= 0) return '0 KB';
  if (bytes < 1024 * 1024) return '${math.max(1, (bytes / 1024).round())} KB';
  return '${(bytes / (1024 * 1024)).round()} MB';
}

/// Whole-number duration for display: 0 s, 38 s, 4 min, 2 h.
String formatDurationShort(int seconds) {
  if (seconds <= 0) return '0 s';
  if (seconds < 60) return '$seconds s';
  if (seconds < 3600) return '${seconds ~/ 60} min';
  return '${seconds ~/ 3600} h';
}

/// Three-way segmented pill. One row, one selected segment, the selected label in white on the accent.
class OxideSegmentedPill<T> extends StatelessWidget {
  final List<T> values;
  final String Function(T) labelOf;
  final T value;
  final ValueChanged<T> onChanged;
  const OxideSegmentedPill({
    super.key,
    required this.values,
    required this.labelOf,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: OxideGlass.cardDecoration(context, radius: 999),
      child: Row(
        children: [
          for (final v in values)
            Expanded(
              child: Semantics(
                button: true,
                selected: v == value,
                label: labelOf(v),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (v != value) onChanged(v);
                  },
                  child: AnimatedContainer(
                    duration: OxideMotion.d(const Duration(milliseconds: 150)),
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: v == value
                          ? OxideColors.accentPrimary
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      labelOf(v),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: v == value
                            ? Colors.white
                            : OxideColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Top summary card for the Shields screen: three whole-number metrics, a 7-day sparkline, and a tap target
/// that opens the full domain breakdown.
class ShieldSummaryCard extends StatelessWidget {
  /// Seven daily totals, oldest first.
  final List<int> daily;
  final int blocked;
  final int bytesSaved;
  final int secondsSaved;
  final VoidCallback onTap;
  const ShieldSummaryCard({
    super.key,
    required this.daily,
    required this.blocked,
    required this.bytesSaved,
    required this.secondsSaved,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final peak = daily.fold<int>(0, math.max);
    return Container(
      decoration: OxideGlass.cardDecoration(context, radius: 14),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _Metric(
                        value: FilterListMeta.groupDigits(blocked),
                        label: 'Trackers & Ads Blocked'.tr,
                      ),
                      _Metric(
                        value: formatBytesShort(bytesSaved),
                        label: 'Est. Data Saved'.tr,
                      ),
                      _Metric(
                        value: formatDurationShort(secondsSaved),
                        label: 'Time Saved'.tr,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 32,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (int i = 0; i < daily.length; i++) ...[
                          if (i > 0) const SizedBox(width: 4),
                          Expanded(
                            child: Container(
                              height: peak == 0
                                  ? 3
                                  : math.max(3, 32 * daily[i] / peak),
                              decoration: BoxDecoration(
                                color: daily[i] == 0
                                    ? OxideColors.borderSubtle
                                    : OxideColors.accentPrimary,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Data and time saved are estimates. Tap for top domains.'.tr,
                          style: OxideTypography.settingSubtitle,
                        ),
                      ),
                      OxideIcon(
                        'chevron_right',
                        color: OxideColors.textMuted,
                        size: 20,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  final String value;
  final String label;
  const _Metric({required this.value, required this.label});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: OxideColors.textPrimary,
            ),
          ),
          const SizedBox(height: 2),
          Text(label.tr, style: OxideTypography.settingSubtitle),
        ],
      ),
    );
  }
}
