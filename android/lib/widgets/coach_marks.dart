// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/app_language.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

/// One-time coach marks for the surfaces: Home, Reader and
/// Downloads. Each surface shows its short card sequence once, ever —
/// finishing or skipping marks it seen in SharedPreferences (local only,
/// never synced). Cards sit above the bottom bar in the app's card style;
/// they never block the surface behind them except their own buttons.
class CoachStep {
  const CoachStep(this.icon, this.title, this.body);
  final String icon;
  final String title;
  final String body;
}

class CoachMarks {
  CoachMarks._();

  static String _key(String surface) => 'coach_seen_${surface}_v1';

  static Future<bool> seen(String surface) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_key(surface)) ?? false;
    } catch (_) {
      return true; // Never nag when storage is unavailable.
    }
  }

  static Future<void> markSeen(String surface) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key(surface), true);
    } catch (_) {}
  }
}

/// Overlay card sequence for one [surface]. Renders nothing until the
/// seen-check resolves unseen, and nothing after Done/Skip.
class CoachMarkOverlay extends StatefulWidget {
  const CoachMarkOverlay({
    super.key,
    required this.surface,
    required this.steps,
    this.bottomInset = 96,
  });

  final String surface;
  final List<CoachStep> steps;

  /// Space kept below the card (dock / action bar height).
  final double bottomInset;

  @override
  State<CoachMarkOverlay> createState() => _CoachMarkOverlayState();
}

class _CoachMarkOverlayState extends State<CoachMarkOverlay> {
  bool _show = false;
  int _index = 0;

  @override
  void initState() {
    super.initState();
    CoachMarks.seen(widget.surface).then((seen) {
      if (mounted && !seen && widget.steps.isNotEmpty) {
        setState(() => _show = true);
      }
    });
  }

  void _finish() {
    CoachMarks.markSeen(widget.surface);
    setState(() => _show = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!_show) return const SizedBox.shrink();
    final step = widget.steps[_index.clamp(0, widget.steps.length - 1)];
    final last = _index >= widget.steps.length - 1;
    return Positioned(
      left: 16,
      right: 16,
      bottom: widget.bottomInset,
      child: Semantics(
        container: true,
        label: 'Tip ${_index + 1} of ${widget.steps.length}: ${step.title}',
        child: Container(
          key: ValueKey('coach-${widget.surface}'),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
          decoration: BoxDecoration(
            color: OxideColors.surfaceElevated,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: OxideColors.accentPrimary, width: 1.2),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: OxideColors.accentTint,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: OxideIcon(
                      step.icon,
                      size: 18,
                      color: OxideColors.accentPrimary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      step.title,
                      style: OxideTypography.settingTitle,
                    ),
                  ),
                  Text(
                    '${_index + 1}/${widget.steps.length}',
                    style: OxideTypography.settingSubtitle,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(step.body, style: OxideTypography.settingSubtitle),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _finish,
                    child: Text(
                      'Skip'.tr,
                      style: TextStyle(color: OxideColors.textSecondary),
                    ),
                  ),
                  const SizedBox(width: 4),
                  FilledButton(
                    onPressed: last ? _finish : () => setState(() => _index++),
                    style: FilledButton.styleFrom(
                      backgroundColor: OxideColors.accentPrimary,
                      foregroundColor: OxideColors.onAccent,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 8,
                      ),
                    ),
                    child: Text(last ? 'Done' : 'Next'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// coach sequences. Copy stays short and factual.
const List<CoachStep> kHomeCoachSteps = [
  CoachStep(
    'oxide_shield',
    'Shield stats',
    'Trackers and ads blocked on this device. Tap the card for the full report — it never leaves your phone.',
  ),
  CoachStep(
    'layout_grid',
    'Speed Dial',
    'Long-press a tile to edit, pin or remove it. Customize (top right) chooses what Home shows.',
  ),
  CoachStep(
    'mask',
    'Normal, Private, Tor',
    'Switch modes above the bottom bar. Private forgets on close; Tor routes through the Tor network.',
  ),
];

const List<CoachStep> kReaderCoachSteps = [
  CoachStep(
    'reader',
    'Reader controls',
    'Text size, theme, width and reading ruler are at the end of the article. Listen reads it aloud with your phone\'s voice service.',
  ),
];

const List<CoachStep> kDownloadsCoachSteps = [
  CoachStep(
    'download',
    'Download queue',
    'Running, queued and paused downloads group at the top, with Pause all / Resume all when more than one is active.',
  ),
];
