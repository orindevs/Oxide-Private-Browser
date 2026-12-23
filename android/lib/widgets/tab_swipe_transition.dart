import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';

/// Commit rule for the omnibox tab swipe (animation).
/// Commits past 28% of the screen width, or on a flick faster than
/// 350 px/s in the same direction as the drag. A fast flick back against
/// the drag cancels even past the distance threshold, and velocity alone
/// (no drag in its direction) never commits — the old rule let the
/// velocity sign commit a switch opposite to where the finger went.
bool tabSwipeShouldCommit({
  required double dx,
  required double width,
  required double velocity,
}) {
  if (dx == 0 || width <= 0) return false;
  final sameWay = velocity == 0 || velocity.sign == dx.sign;
  if (!sameWay && velocity.abs() > 350) return false;
  if (dx.abs() * 100 >= width * 28) return true;
  return sameWay && velocity.abs() > 350;
}

/// Rubber-band resistance at the ends of the tab list: the page follows
/// the finger with diminishing returns and never travels past ~96 dp,
/// so an end-of-list drag feels like hitting a soft wall instead of
/// doing nothing (or sliding into empty space).
double tabSwipeRubberBand(double rawDx) {
  const limit = 96.0;
  final a = rawDx.abs();
  return rawDx.sign * (limit * a) / (limit + a);
}

/// Snapshot-backed tab swipe. While the URL bar is dragged sideways, the
/// outgoing and incoming tabs are shown side by side from their cached
/// snapshots, moving with the finger at a 0.94 scale.
/// The settle is a spring seeded with the release velocity, so a hard
/// flick lands fast and a slow release eases home. The moving pages can
/// be re-grabbed mid-settle ([grab] hands the current offset back to the
/// drag). On a commit the caller swaps the live session at settle start,
/// underneath this overlay, and the overlay crossfades into the live page
/// over the final stretch — no fixed hide timer, no hard reveal. The
/// live GeckoView sits under this layer throughout.
class TabSwipeTransition extends StatefulWidget {
  /// Live horizontal drag of the URL bar, in logical pixels. Negative
  /// means the next tab. Ignored while a settle spring is running; the
  /// spring reports through [onDxChanged] instead.
  final double dx;

  /// Called with the current offset on every settle frame, so the
  /// omnibox pill contents can slide in sync with the pages.
  final ValueChanged<double>? onDxChanged;

  const TabSwipeTransition({super.key, required this.dx, this.onDxChanged});

  @override
  State<TabSwipeTransition> createState() => TabSwipeTransitionState();
}

class TabSwipeTransitionState extends State<TabSwipeTransition>
    with SingleTickerProviderStateMixin {
  static const double _minScale = 0.94;

  /// Near-critically damped: fast, no visible overshoot past the target
  /// (overshoot would show the canvas backing at the screen edge). The
  /// Fast motion setting stiffens it via [OxideMotion.spring].
  static SpringDescription get _spring =>
      OxideMotion.spring(stiffness: 380, damping: 2 * math.sqrt(380) * 0.98);

  /// Unbounded: its value is the current page offset in logical pixels.
  late final AnimationController _ctrl = AnimationController.unbounded(
    vsync: this,
  )..addListener(_onTick);

  bool _visible = false;
  bool _settling = false;

  /// Crossfade into the live page over the final stretch of the settle
  /// (commit, or cancel after the session was already swapped).
  bool _crossfadeReveal = false;
  double _settleFrom = 0;
  double _settleTo = 0;

  /// Bumped by begin/grab/hide so a settle superseded by a new drag
  /// never runs its onSettled mid-gesture.
  int _generation = 0;

  /// Completed by begin/grab/hide so a superseded settle() returns
  /// instead of awaiting a stopped ticker forever.
  Completer<void>? _settleInterrupt;

  int _direction = 0;
  Uint8List? _outgoing;
  Uint8List? _incoming;
  String _incomingTitle = '';

  bool get isVisible => _visible;
  bool get isSettling => _settling;

  /// 1 for the next tab, -1 for the previous one, 0 when idle.
  int get direction => _direction;

  /// The offset the pages are at right now, drag or settle. The
  /// controller mirrors the drag dx (see didUpdateWidget), so this is
  /// right in both phases and after the spring lands.
  double get currentDx => _ctrl.value;

  @override
  void didUpdateWidget(covariant TabSwipeTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_settling && _ctrl.value != widget.dx) _ctrl.value = widget.dx;
  }

  void _interruptSettle() {
    final c = _settleInterrupt;
    _settleInterrupt = null;
    if (c != null && !c.isCompleted) c.complete();
  }

  void _onTick() {
    if (!_settling) return;
    widget.onDxChanged?.call(_ctrl.value);
    if (mounted) setState(() {});
  }

  /// Shows the overlay for a drag. [direction] is 1 for the next tab,
  /// 1 for the previous one.
  void begin({
    required int direction,
    required Uint8List? outgoing,
    required Uint8List? incoming,
    required String incomingTitle,
  }) {
    _generation++;
    _interruptSettle();
    _ctrl.stop();
    setState(() {
      _visible = true;
      _settling = false;
      _crossfadeReveal = false;
      _direction = direction;
      _outgoing = outgoing;
      _incoming = incoming;
      _incomingTitle = incomingTitle;
    });
  }

  /// Re-grab: stops a running settle where it is and returns the offset
  /// the pages froze at, so the drag resumes from there with no jump.
  /// The superseded settle's onSettled never runs. Returns null when no
  /// settle is running.
  double? grab() {
    if (!_visible || !_settling) return null;
    _generation++;
    _interruptSettle();
    _ctrl.stop();
    final dx = _ctrl.value;
    setState(() {
      _settling = false;
      _crossfadeReveal = false;
    });
    return dx;
  }

  /// Springs from [from] to [to] (logical pixels), seeded with the
  /// release [velocity] so the motion continues the finger's speed.
  /// [onSettled] runs when the spring lands; it does not run if the
  /// settle is re-grabbed, hidden, or superseded.
  /// With [crossfadeReveal] the overlay fades into the live page
  /// underneath over the final 18% of travel: the caller swaps the
  /// session at settle start, so by then the live page is the one the
  /// incoming snapshot shows and the two blend instead of popping.
  Future<void> settle({
    required double from,
    required double to,
    double velocity = 0,
    bool crossfadeReveal = false,
    required VoidCallback onSettled,
  }) async {
    if (!mounted) return;
    final generation = ++_generation;
    _settleFrom = from;
    _settleTo = to;
    setState(() {
      _settling = true;
      _crossfadeReveal = crossfadeReveal;
    });
    _ctrl.value = from;
    if (OxideMotion.reduced || from == to) {
      _ctrl.value = to;
      widget.onDxChanged?.call(to);
      if (!mounted || generation != _generation) return;
      setState(() => _settling = false);
      onSettled();
      return;
    }
    final interrupt = Completer<void>();
    _settleInterrupt = interrupt;
    try {
      await Future.any([
        _ctrl.animateWith(
          SpringSimulation(
            _spring,
            from,
            to,
            velocity.clamp(-2600, 2600),
            // Land within half a pixel: the default tolerance is
            // asymptotic and would keep the settle (and pill labels)
            // alive long after the pages visually arrive.
            tolerance: const Tolerance(distance: 0.5, velocity: 10),
          ),
        ),
        interrupt.future,
      ]);
    } catch (_) {
      // Ticker cancelled (hide/dispose): settle is superseded, not done.
      return;
    } finally {
      if (identical(_settleInterrupt, interrupt)) _settleInterrupt = null;
    }
    if (!mounted || generation != _generation) return;
    _ctrl.value = to;
    widget.onDxChanged?.call(to);
    setState(() => _settling = false);
    onSettled();
  }

  /// Hides the overlay, so the live page is shown again.
  void hide() {
    if (!mounted || !_visible) return;
    _generation++;
    _interruptSettle();
    _ctrl.stop();
    setState(() {
      _visible = false;
      _settling = false;
      _crossfadeReveal = false;
      _direction = 0;
    });
  }

  @override
  void dispose() {
    _interruptSettle();
    _ctrl.dispose();
    super.dispose();
  }

  Widget _snapshot(Uint8List? bytes) {
    if (bytes == null) {
      return ColoredBox(
        color: OxideColors.bgCanvas,
        child: const SizedBox.expand(),
      );
    }
    return Image.memory(
      bytes,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      width: double.infinity,
      height: double.infinity,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final width = MediaQuery.sizeOf(context).width;
    final dx = _settling ? _ctrl.value : widget.dx;
    final progress = (dx.abs() / width).clamp(0.0, 1.0);
    final incomingX = dx + _direction * width;
    final incomingProgress = (1 - incomingX.abs() / width).clamp(0.0, 1.0);
    final outgoingScale = 1 - (1 - _minScale) * progress;
    final incomingScale = _minScale + (1 - _minScale) * incomingProgress;

    // Reveal crossfade: fully opaque until the incoming page covers
    // 82% of the screen, then blend into the live page underneath.
    var opacity = 1.0;
    if (_settling && _crossfadeReveal) {
      final span = (_settleTo - _settleFrom).abs();
      final travelled = span == 0
          ? 1.0
          : ((dx - _settleFrom).abs() / span).clamp(0.0, 1.0);
      opacity = 1 - ((travelled - 0.82) / 0.18).clamp(0.0, 1.0);
    }

    return Opacity(
      opacity: opacity,
      child: ClipRect(
        child: Stack(
          children: [
            // Opaque backing: the raw surface stays hidden while the
            // session swaps underneath (it is only uncovered by the
            // reveal crossfade, once the live page is the incoming one).
            Positioned.fill(child: ColoredBox(color: OxideColors.bgCanvas)),
            Positioned.fill(
              child: Transform.translate(
                offset: Offset(dx, 0),
                child: Transform.scale(
                  scale: outgoingScale,
                  child: _snapshot(_outgoing),
                ),
              ),
            ),
            Positioned.fill(
              child: Transform.translate(
                offset: Offset(incomingX, 0),
                child: Transform.scale(
                  scale: incomingScale,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _snapshot(_incoming),
                      if (_incoming == null)
                        Center(
                          child: Text(
                            _incomingTitle,
                            style: TextStyle(
                              color: OxideColors.textSecondary,
                              fontSize: 14,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
