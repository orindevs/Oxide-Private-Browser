import 'dart:async';

import 'package:flutter/services.dart';

/// The haptic vocabulary (UX smoothness batch B). One meaning per feel, so
/// the hand learns the app the way the eye learns the ember accent:
/// - [tick]: a detent was crossed (toggle, tab-swipe commit threshold,
/// drag-reorder placement, edge-swipe commit point). Lightest.
/// - [commit]: an action was committed (tap that navigates/opens).
/// - [heavy]: destructive or irreversible (Burn, close-all confirm).
/// - [success]: a long job finished (download/translate/backup done):
/// a double tick, distinct from a single commit.
/// [HapticFeedback] already honours the system touch-feedback setting on
/// Android, so these never buzz a phone whose owner turned haptics off.
/// Call sites must not invent their own impact levels; add a word here
/// instead.
abstract final class OxideHaptics {
  /// Detent crossed / toggle flipped.
  static void tick() => HapticFeedback.selectionClick();

  /// Action committed.
  static void commit() => HapticFeedback.lightImpact();

  /// Destructive / irreversible action.
  static void heavy() => HapticFeedback.heavyImpact();

  /// Long job finished: two ticks ~90 ms apart.
  static void success() {
    HapticFeedback.selectionClick();
    Timer(const Duration(milliseconds: 90), HapticFeedback.selectionClick);
  }
}

/// Fires once each time a continuous value crosses into a new bucket of
/// [step] size — the detent feel for drags that pass discrete positions
/// (tab-swipe threshold, reorder slots). Pure logic so it is unit-testable
/// without a platform channel; the caller plays [OxideHaptics.tick] when
/// [update] returns true.
/// The first [update] after construction/[reset] only arms the tracker:
/// starting a drag must not tick for the position it starts in.
class DetentTracker {
  DetentTracker({this.step = 1});

  /// Bucket size in the caller's units (dp, fraction, index..).
  final double step;

  int? _bucket;

  /// Returns true exactly when [value] enters a different bucket than the
  /// previous call. Re-entering a bucket after leaving it ticks again, so
  /// scrubbing back and forth over a threshold is felt each crossing.
  bool update(double value) {
    if (step <= 0) return false;
    final bucket = (value / step).floor();
    final previous = _bucket;
    _bucket = bucket;
    return previous != null && bucket != previous;
  }

  void reset() => _bucket = null;
}

/// One-shot threshold detent: ticks when [value] crosses [threshold] in
/// either direction, re-arms on the other side. For commit points (the
/// pull distance at which releasing will navigate/switch), where the user
/// should feel "past the point of no return" before letting go.
class ThresholdDetent {
  ThresholdDetent(this.threshold);

  final double threshold;
  bool? _past;

  /// True only on the call where the crossing happens.
  bool update(double value) {
    final past = value >= threshold;
    final previous = _past;
    _past = past;
    return previous != null && past != previous;
  }

  void reset() => _past = null;
}
