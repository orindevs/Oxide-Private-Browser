import 'package:flutter/material.dart';

import '../theme/oxide_motion.dart';

/// Page-load progress bar with smoothed value changes.
/// Raw Gecko progress arrives in jumps (and can briefly go backwards on a
/// redirect); rendering it directly makes the bar lurch. This widget:
/// - tweens the determinate value over 200 ms on the standard curve,
/// - never moves backwards within one load,
/// - starts determinate rendering at [indeterminateBelow] so the
/// indeterminate -> determinate switch does not jump,
/// - completes to full before fading out when the load ends, instead of
/// fading from wherever it happened to be.
class SmoothProgressBar extends StatefulWidget {
  final bool isLoading;

  /// Raw load progress, 0.1.
  final double progress;
  final Color color;
  final double minHeight;

  /// Below this progress the bar is indeterminate, so a load is visible
  /// from its first frame (existing behaviour).
  static const double indeterminateBelow = 0.08;

  const SmoothProgressBar({
    super.key,
    required this.isLoading,
    required this.progress,
    required this.color,
    this.minHeight = 2,
  });

  @override
  State<SmoothProgressBar> createState() => _SmoothProgressBarState();
}

class _SmoothProgressBarState extends State<SmoothProgressBar> {
  /// Highest determinate value shown in the current load.
  double _floor = SmoothProgressBar.indeterminateBelow;

  @override
  void didUpdateWidget(SmoothProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isLoading && !oldWidget.isLoading) {
      _floor = SmoothProgressBar.indeterminateBelow;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Reduced motion: never the indeterminate sweep; show the floor value.
    final determinate =
        !widget.isLoading ||
        OxideMotion.reducedIn(context) ||
        widget.progress >= SmoothProgressBar.indeterminateBelow;
    var target = widget.isLoading
        ? widget.progress.clamp(SmoothProgressBar.indeterminateBelow, 1.0)
        : 1.0;
    if (widget.isLoading && target < _floor) target = _floor;
    if (widget.isLoading && target > _floor) _floor = target;

    final bar = !determinate
        ? LinearProgressIndicator(
            value: null,
            minHeight: widget.minHeight,
            backgroundColor: Colors.transparent,
            valueColor: AlwaysStoppedAnimation<Color>(widget.color),
          )
        : TweenAnimationBuilder<double>(
            // Begin at the indeterminate threshold: the first determinate
            // frame continues from there instead of jumping. Later updates
            // retween from the currently displayed value automatically.
            tween: Tween<double>(
              begin: SmoothProgressBar.indeterminateBelow,
              end: target.toDouble(),
            ),
            duration: OxideMotion.dIn(
              context,
              const Duration(milliseconds: 200),
            ),
            curve: OxideMotion.standard,
            builder: (context, value, _) => LinearProgressIndicator(
              value: value.clamp(0.0, 1.0).toDouble(),
              minHeight: widget.minHeight,
              backgroundColor: Colors.transparent,
              valueColor: AlwaysStoppedAnimation<Color>(widget.color),
            ),
          );

    return AnimatedOpacity(
      // Fade in promptly; on completion, hold opaque while the bar tweens
      // to full (first 40% of the fade), then fade out.
      duration: widget.isLoading ? OxideMotion.short : OxideMotion.medium,
      curve: widget.isLoading
          ? OxideMotion.standard
          : const Interval(0.4, 1, curve: OxideMotion.emphasizedAccelerate),
      opacity: widget.isLoading ? 1.0 : 0.0,
      child: ClipRRect(borderRadius: BorderRadius.circular(2), child: bar),
    );
  }
}
