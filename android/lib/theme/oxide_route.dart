import 'package:flutter/material.dart';

import 'oxide_motion.dart';

/// The one page transition for secondary screens (Settings, History,
/// Downloads..). Before this, Settings slid in with a custom route while
/// everything else used the stock transition, so moving between screens
/// spoke two motion languages.
/// The visual transition is Material 3 fade-forwards (the incoming screen
/// fades and slides forward, the outgoing one recedes) with Android
/// predictive-back preview on the back gesture — both come from
/// [PredictiveBackPageTransitionsBuilder], which this delegates to. What
/// Oxide owns is the timing: enter on the [OxideMotion.medium] token, exit
/// on the quicker [OxideMotion.exit] token, so Fast/Reduced animation
/// settings apply to routes too (the stock builder ignored them).
class OxidePageTransitionsBuilder extends PageTransitionsBuilder {
  const OxidePageTransitionsBuilder();

  @override
  Duration get transitionDuration => OxideMotion.medium;

  @override
  Duration get reverseTransitionDuration => OxideMotion.exit;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // Delegating (rather than reimplementing) keeps the predictive-back
    // gesture detector in the tree at all times; it only exists while this
    // builder's widget is mounted, so swapping it in when a gesture starts
    // would be too late.
    return const PredictiveBackPageTransitionsBuilder().buildTransitions<T>(
      route,
      context,
      animation,
      secondaryAnimation,
      child,
    );
  }
}

/// A [MaterialPageRoute] that always uses the shared Oxide transition and
/// token durations, whatever theme the pushing subtree happens to carry.
/// Use this for every secondary screen instead of [MaterialPageRoute] or a
/// hand-rolled [PageRouteBuilder].
class OxidePageRoute<T> extends MaterialPageRoute<T> {
  OxidePageRoute({
    required super.builder,
    super.settings,
    super.maintainState,
    super.fullscreenDialog,
    super.allowSnapshotting,
  });

  @override
  Duration get transitionDuration => OxideMotion.medium;

  @override
  Duration get reverseTransitionDuration => OxideMotion.exit;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return const OxidePageTransitionsBuilder().buildTransitions<T>(
      this,
      context,
      animation,
      secondaryAnimation,
      child,
    );
  }
}
