import 'dart:math' as math;
import '../theme/oxide_colors.dart';

import 'package:flutter/material.dart';

import '../theme/oxide_motion.dart';

/// Shows [child] with a size and fade transition (Material 3 motion).
/// The child stays mounted while it animates out, so a hide is smooth.
class AnimatedReveal extends StatefulWidget {
  final bool visible;
  final Widget child;
  final Duration duration;

  const AnimatedReveal({
    super.key,
    required this.visible,
    required this.child,
    this.duration = const Duration(milliseconds: 150),
  });

  @override
  State<AnimatedReveal> createState() => _AnimatedRevealState();
}

class _AnimatedRevealState extends State<AnimatedReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: OxideMotion.d(widget.duration),
    value: widget.visible ? 1 : 0,
  );
  late final Animation<double> _curve = CurvedAnimation(
    parent: _ctrl,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void didUpdateWidget(covariant AnimatedReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      widget.visible ? _ctrl.forward() : _ctrl.reverse();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      child: widget.child,
      builder: (context, child) {
        if (_ctrl.isDismissed) return const SizedBox.shrink();
        // While collapsing/hidden the child must not take taps or
        // appear in semantics — it is (nearly) invisible.
        return IgnorePointer(
          ignoring: !widget.visible,
          child: ExcludeSemantics(
            excluding: !widget.visible,
            child: SizeTransition(
              sizeFactor: _curve,
              axisAlignment: -1,
              child: FadeTransition(opacity: _curve, child: child),
            ),
          ),
        );
      },
    );
  }
}

/// A 350 ms ember wipe that spreads from the Fire button. [onDone] runs when it ends.
class EmberWipe {
  EmberWipe._();

  /// A wipe already in flight ignores re-triggers entirely (their
  /// onDone is NOT run), so a double-tap on Burn cannot queue a second
  /// burn of whatever mode is active when the second wipe would end.
  static bool _inFlight = false;

  /// Plays the wipe from the box under [key] (a Fire button), then runs [onDone]. Runs [onDone] at once
  /// when that box is not laid out.
  static void playFromKey(GlobalKey key, VoidCallback onDone) {
    if (_inFlight) return;
    final ctx = key.currentContext;
    final box = ctx?.findRenderObject();
    if (ctx != null && box is RenderBox && box.hasSize && box.attached) {
      play(ctx, box.localToGlobal(Offset.zero) & box.size, onDone: onDone);
    } else {
      onDone();
    }
  }

  static void play(BuildContext context, Rect from, {VoidCallback? onDone}) {
    if (_inFlight) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      onDone?.call();
      return;
    }
    _inFlight = true;
    late OverlayEntry entry;
    var finished = false;
    entry = OverlayEntry(
      builder: (_) => _EmberWipeView(
        from: from,
        onDone: () {
          if (finished) return;
          finished = true;
          _inFlight = false;
          entry.remove();
          onDone?.call();
        },
      ),
    );
    overlay.insert(entry);
  }
}

class _EmberWipeView extends StatefulWidget {
  final Rect from;
  final VoidCallback onDone;

  const _EmberWipeView({required this.from, required this.onDone});

  @override
  State<_EmberWipeView> createState() => _EmberWipeViewState();
}

class _EmberWipeViewState extends State<_EmberWipeView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: OxideMotion.d(const Duration(milliseconds: 650)),
  );

  bool _completed = false;

  void _finish() {
    if (_completed) return;
    _completed = true;
    widget.onDone();
  }

  @override
  void initState() {
    super.initState();
    _ctrl.addStatusListener((s) {
      if (s == AnimationStatus.completed) _finish();
    });
    if (OxideMotion.d(const Duration(milliseconds: 650)) == Duration.zero) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _finish());
    } else {
      _ctrl.forward();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    // If the overlay is torn down mid-wipe the animation never
    // completes; without this the re-entrancy guard would stay set and
    // every later burn would be silently ignored. Finish (post-frame, so
    // entry removal is not re-entrant with teardown) instead.
    if (!_completed) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _finish());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Absorb pointers for the whole wipe, so taps cannot reach the
    // UI underneath (a second Burn, a mode switch, a tab) while the burn
    // scope is being acted on. The re-entrancy guard in EmberWipe covers
    // non-pointer re-triggers.
    return AbsorbPointer(
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (context, _) {
          final size = MediaQuery.sizeOf(context);
          final t = Curves.easeOutCubic.transform(_ctrl.value);
          final maxRadius = math.sqrt(
            size.width * size.width + size.height * size.height,
          );
          final radius =
              widget.from.shortestSide / 2 +
              (maxRadius - widget.from.shortestSide / 2) * t;
          // The ember holds for most of the wipe, then fades out in the last 30%.
          final fade = 1 - ((_ctrl.value - 0.7) / 0.3).clamp(0.0, 1.0);
          return CustomPaint(
            size: size,
            painter: _EmberPainter(
              center: widget.from.center,
              radius: radius,
              opacity: fade,
              progress: _ctrl.value,
            ),
          );
        },
      ),
    );
  }
}

class _EmberPainter extends CustomPainter {
  final Offset center;
  final double radius;
  final double opacity;
  final double progress;

  _EmberPainter({
    required this.center,
    required this.radius,
    required this.opacity,
    this.progress = 1,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (opacity <= 0 || radius <= 0) return;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          OxideColors.accentGradientStart.withValues(alpha: opacity),
          OxideColors.accentPrimary.withValues(alpha: 0.92 * opacity),
          OxideColors.accentGradientEnd.withValues(alpha: 0.85 * opacity),
        ],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(rect);
    canvas.drawCircle(center, radius, paint);
    // Ember particles bursting from the fire button and rising as the
    // wipe spreads. Deterministic seeds: no jitter between frames.
    final particle = Paint();
    for (var i = 0; i < 42; i++) {
      final seed = (i * 53 % 100) / 100.0;
      final seed2 = (i * 29 % 100) / 100.0;
      final phase = ((progress - seed * 0.35) / 0.65).clamp(0.0, 1.0);
      if (phase <= 0) continue;
      final angle = seed2 * math.pi * 2;
      final dist = 24 + 190 * phase * (0.5 + seed);
      final pos = Offset(
        center.dx + math.cos(angle) * dist,
        center.dy + math.sin(angle) * dist * 0.7 - 130 * phase * phase,
      );
      particle.color = Color.lerp(
        OxideColors.accentGradientStart,
        OxideColors.accentPrimary,
        phase,
      )!.withValues(alpha: (1 - phase) * opacity);
      canvas.drawCircle(pos, 3.2 * (1 - phase) + 0.7, particle);
    }
  }

  @override
  bool shouldRepaint(covariant _EmberPainter old) =>
      old.center != center ||
      old.radius != radius ||
      old.opacity != opacity ||
      old.progress != progress;
}
