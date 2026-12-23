import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/oxide_motion.dart';

/// Predictive-back preview for modal sheets and dialogs (UX smoothness
/// batch B).
/// Pushed pages already preview via `PredictiveBackPageTransitionsBuilder`
/// and the root shell claims its own gesture (see predictive_back_preview),
/// but a `showModalBottomSheet`/`showDialog` route got neither: the back
/// swipe did nothing visible until it committed, then the sheet vanished.
/// Wrapping the sheet/dialog content in this claims the gesture while —
/// and only while — this route is current, and previews the dismissal:
/// the surface shrinks, rounds, drifts from the swipe edge and fades as
/// progress grows; cancelling returns it, committing pops the route.
/// Only wrap dismissible surfaces. A non-dismissible dialog (forced
/// choice, progress) must keep the platform behaviour, so [enabled]
/// exists for surfaces that become non-dismissible while open (e.g. a
/// sheet mid-save): when false the gesture is not claimed at all.
/// Button Back is untouched: it keeps the normal popRoute path.
class PredictiveBackDismiss extends StatefulWidget {
  const PredictiveBackDismiss({
    super.key,
    required this.child,
    this.enabled = true,

    /// True for bottom sheets (drift down as well as sideways, matching
    /// where the sheet will exit); false for centred dialogs.
    this.sheet = true,
  });

  final Widget child;
  final bool enabled;
  final bool sheet;

  @override
  State<PredictiveBackDismiss> createState() => _PredictiveBackDismissState();
}

class _PredictiveBackDismissState extends State<PredictiveBackDismiss>
    with WidgetsBindingObserver {
  double _progress = 0;
  SwipeEdge _edge = SwipeEdge.left;
  bool _claiming = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool get _canClaim =>
      widget.enabled &&
      mounted &&
      !OxideMotion.reduced &&
      (ModalRoute.of(context)?.isCurrent ?? false);

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || !_canClaim) return false;
    _claiming = true;
    setState(() {
      _progress = backEvent.progress.clamp(0.0, 1.0);
      _edge = backEvent.swipeEdge;
    });
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_claiming || !mounted) return;
    setState(() {
      _progress = backEvent.progress.clamp(0.0, 1.0);
      _edge = backEvent.swipeEdge;
    });
  }

  @override
  void handleCommitBackGesture() {
    if (!_claiming) return;
    _claiming = false;
    if (!mounted) return;
    // The route's own exit animation takes it from here; reset first so
    // the exiting surface is not double-transformed.
    setState(() => _progress = 0);
    Navigator.of(context).maybePop();
  }

  @override
  void handleCancelBackGesture() {
    if (!_claiming) return;
    _claiming = false;
    if (mounted) setState(() => _progress = 0);
  }

  @override
  Widget build(BuildContext context) {
    final p = _progress;
    if (p <= 0) return widget.child;
    final dx = (_edge == SwipeEdge.left ? 1.0 : -1.0) * 24.0 * p;
    final dy = widget.sheet ? 36.0 * p : 0.0;
    return Transform.translate(
      offset: Offset(dx, dy),
      child: Opacity(
        opacity: 1.0 - 0.25 * p,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24.0 * p),
          child: Transform.scale(
            scale: 1.0 - 0.06 * p,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
