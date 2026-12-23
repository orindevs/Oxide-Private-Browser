import 'package:flutter/widgets.dart';

/// Font-scaling policy for dense Oxide surfaces (tab grid, settings kit,
/// toasts).
/// Android's largest font-size step is about 2x, and the key surfaces are
/// laid out to stay usable there (wrapping rows, growing bars, taller tab
/// cards). Scales beyond that — some OEMs and accessibility tools go
/// further — are clamped to [maxScale] on those surfaces so fixed chrome
/// (docks, pills, card headers) cannot overflow, instead of clamping to a
/// small factor that would defeat the user's setting. Small scales are
/// honoured down to [minScale].
abstract final class OxideTextScaling {
  static const double minScale = 0.85;
  static const double maxScale = 2.0;

  /// The effective linear text scale in [context] (= default size).
  static double scaleOf(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(10) / 10;

  /// Wraps [child] with the text scaler clamped to the supported range.
  static Widget clamped(BuildContext context, Widget child) {
    return MediaQuery.withClampedTextScaling(
      minScaleFactor: minScale,
      maxScaleFactor: maxScale,
      child: child,
    );
  }
}
