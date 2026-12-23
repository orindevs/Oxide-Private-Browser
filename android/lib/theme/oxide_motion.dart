import 'package:flutter/widgets.dart';

import '../models/settings_model.dart';

/// Animation speed from Settings > Appearance, plus the shared motion
/// tokens every surface should use instead of ad-hoc durations/curves.
/// Full = 1x, Fast = 0.5x durations, Reduced = no duration-based motion.
/// Every animation duration in the app goes through [d] or a token below.
/// Tokens (Material 3 motion scale, sized to the area that moves):
/// - [short] 150 ms: small, in-place changes (icon swaps, toggles, pops).
/// - [medium] 300 ms: medium surfaces and secondary-screen routes.
/// - [large] 400 ms: large surfaces (menus, sheets, full-screen fades).
/// - [exit] 200 ms: exits are quicker than entrances.
/// Curves:
/// - [emphasizedDecelerate] for elements entering the screen.
/// - [emphasizedAccelerate] for elements leaving it.
/// - [standard] for elements moving within the screen.
class OxideMotion {
  OxideMotion._();

  static double _scale = 1.0;
  static bool _reduced = false;
  // The OS "Remove animations" flag and the Reduce Motion setting both reduce motion.
  static bool _osReduce = false;

  static bool get reduced => _reduced;

  /// Reduced motion for a widget in [context]: the app setting (via [apply])
  /// or the OS "Remove animations" flag read straight from [MediaQuery], so
  /// a surface is still even before/without the root sync in main.dart.
  static bool reducedIn(BuildContext context) =>
      _reduced || (MediaQuery.maybeOf(context)?.disableAnimations ?? false);

  /// [d] for a widget in [context]; zero when [reducedIn] is true.
  static Duration dIn(BuildContext context, Duration base) =>
      reducedIn(context) ? Duration.zero : d(base);

  /// Current duration scale (full, fast). Reduced motion is separate:
  /// [d] returns zero then, whatever the scale.
  static double get scale => _scale;

  /// [reduceMotion] is the Accessibility toggle. [osReduce] is kept until it is passed again.
  static void apply(
    AnimationSpeed speed, {
    bool reduceMotion = false,
    bool? osReduce,
  }) {
    if (osReduce != null) _osReduce = osReduce;
    _reduced = speed == AnimationSpeed.reduced || reduceMotion || _osReduce;
    _scale = speed == AnimationSpeed.fast ? 0.5 : 1.0;
  }

  /// Scales a base duration. Reduced motion returns zero, so transitions finish at once.
  static Duration d(Duration base) => _reduced ? Duration.zero : base * _scale;

  // Duration tokens, already scaled by the animation-speed setting.
  static Duration get short => d(const Duration(milliseconds: 150));
  static Duration get medium => d(const Duration(milliseconds: 300));
  static Duration get large => d(const Duration(milliseconds: 400));
  static Duration get exit => d(const Duration(milliseconds: 200));

  /// Entering elements: fast start, long gentle settle.
  static const Curve emphasizedDecelerate = Cubic(0.05, 0.7, 0.1, 1);

  /// Leaving elements: slow start, quick departure.
  static const Curve emphasizedAccelerate = Cubic(0.3, 0, 0.8, 0.15);

  /// In-place movement (progress values, position changes on screen).
  static const Curve standard = Cubic(0.2, 0, 0, 1);

  /// A spring with the Fast setting applied. Halving the duration of a spring
  /// means quadrupling its stiffness (period scales with 1/sqrt(stiffness));
  /// damping scales with sqrt(stiffness) so the damping ratio — and therefore
  /// the overshoot character — stays the same, just quicker.
  /// Reduced motion is the caller's job: snap to the target instead of
  /// running the spring, as the chrome hide already does.
  static SpringDescription spring({
    double mass = 1,
    required double stiffness,
    required double damping,
  }) {
    if (_scale == 1.0) {
      return SpringDescription(
        mass: mass,
        stiffness: stiffness,
        damping: damping,
      );
    }
    final k = stiffness / (_scale * _scale);
    return SpringDescription(
      mass: mass,
      stiffness: k,
      damping: damping / _scale,
    );
  }
}
