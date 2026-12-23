import 'package:flutter/material.dart';

import '../theme/oxide_motion.dart';

import 'package:flutter/physics.dart';

/// Horizontal swipe-to-dismiss with spring physics.
/// The card follows the finger. On release it either springs back to rest, or, when it is past
/// 40% of its width or flung fast in the same direction, springs off-screen and calls
/// [onDismissed]. The spring matches the chrome spring: settles without visible overshoot.
/// With "Remove animations" on, the move is instant.
class SwipeDismiss extends StatefulWidget {
  final Widget child;

  /// Shown behind the card while it is dragged to the right.
  final Widget background;

  /// Shown behind the card while it is dragged to the left.
  final Widget secondaryBackground;

  final VoidCallback onDismissed;

  /// False turns the swipe off, for example while a tab is being dragged to a group.
  final bool enabled;

  const SwipeDismiss({
    super.key,
    this.enabled = true,
    required this.child,
    required this.background,
    required this.secondaryBackground,
    required this.onDismissed,
  });

  @override
  State<SwipeDismiss> createState() => _SwipeDismissState();
}

class _SwipeDismissState extends State<SwipeDismiss>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _spring = SpringDescription(
    mass: 1,
    stiffness: 420,
    damping: 36,
  );
  static const double _dismissFraction = 0.4;
  static const double _flingVelocity = 700;

  late final AnimationController _offset = AnimationController.unbounded(
    vsync: this,
  );
  double _width = 0;
  bool _leaving = false;

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  bool get _reduceMotion =>
      (MediaQuery.maybeOf(context)?.disableAnimations ?? false) ||
      OxideMotion.reduced;

  void _onDragUpdate(DragUpdateDetails d) {
    if (_leaving) return;
    _offset.stop();
    _offset.value += d.delta.dx;
  }

  /// A cancelled drag springs back instead of leaving the card
  /// displaced over its delete background.
  void _onDragCancel() {
    if (_leaving) return;
    if (_reduceMotion) {
      _offset.value = 0;
      return;
    }
    _offset.animateWith(SpringSimulation(_spring, _offset.value, 0, 0));
  }

  @override
  void didUpdateWidget(covariant SwipeDismiss oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Disabling mid-drag (e.g. selection mode) also springs back.
    if (oldWidget.enabled && !widget.enabled) _onDragCancel();
  }

  void _onDragEnd(DragEndDetails d) {
    if (_leaving) return;
    final dx = _offset.value;
    final v = d.primaryVelocity ?? 0;
    final flungSameWay = v.abs() > _flingVelocity && v.sign == dx.sign;
    final pastThreshold = dx.abs() > _width * _dismissFraction;

    if (flungSameWay || pastThreshold) {
      _leaving = true;
      final dir = dx == 0 ? -1.0 : dx.sign;
      final target = dir * (_width + 40);
      if (_reduceMotion) {
        _offset.value = target;
        widget.onDismissed();
        return;
      }
      _offset.animateWith(SpringSimulation(_spring, dx, target, v)).then((_) {
        // Only dismiss if the spring actually reached the target; a
        // cancelled animation (dispose/re-grab) must not dismiss. A spring
        // simulation settles near, not exactly on, the target, so compare
        // with a tolerance (exact equality left long swipes undismissed).
        if (mounted && _leaving && (_offset.value - target).abs() < 1) {
          widget.onDismissed();
        }
      });
    } else {
      if (_reduceMotion) {
        _offset.value = 0;
        return;
      }
      _offset.animateWith(SpringSimulation(_spring, dx, 0, v));
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _width = constraints.maxWidth;
        return AnimatedBuilder(
          animation: _offset,
          builder: (context, _) {
            final dx = _offset.value;
            return Stack(
              children: [
                if (dx != 0)
                  Positioned.fill(
                    child: dx > 0
                        ? widget.background
                        : widget.secondaryBackground,
                  ),
                Transform.translate(
                  offset: Offset(dx, 0),
                  child: GestureDetector(
                    onHorizontalDragUpdate: widget.enabled
                        ? _onDragUpdate
                        : null,
                    onHorizontalDragEnd: widget.enabled ? _onDragEnd : null,
                    onHorizontalDragCancel: widget.enabled
                        ? _onDragCancel
                        : null,
                    child: widget.child,
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}
