import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/oxide_motion.dart';

/// What a system Back at the root shell will do, in priority order.
/// Secondary screens (Settings, History..) are pushed [OxidePageRoute]s
/// and already get the platform predictive-back preview from
/// `PredictiveBackPageTransitionsBuilder`. The root shell is the first
/// route, so it can never pop and the platform preview never runs for it:
/// Back there closes a layer (tab grid, Reader, find, omnibox), steps back
/// in web history, goes Home, or backgrounds the app. The shell claims the
/// predictive gesture itself (see `BrowserShell`) and publishes its
/// progress here so the layer Back is about to close can preview it.
enum RootBackAction {
  /// Private tabs are locked: Back is swallowed, no preview.
  locked,

  /// The tab-grid overlay closes, revealing the page/Home under it.
  closeTabGrid,

  /// Reader, find bar, expanded omnibox, or fullscreen closes.
  closeTopLayer,

  /// GeckoView steps back in the page's own history.
  webBack,

  /// No history left: the active tab goes Home.
  goHome,

  /// Already on Home: the app moves to the background.
  background,
}

/// Pure priority order for root Back. The shell re-checks live state when
/// the gesture commits, so a stale resolution here can only mis-preview,
/// never mis-navigate.
RootBackAction resolveRootBackAction({
  required bool locked,
  required bool tabGridOpen,
  required bool onWebPage,
  required bool topLayerOpen,
  required bool canGoBack,
}) {
  if (locked) return RootBackAction.locked;
  if (tabGridOpen) return RootBackAction.closeTabGrid;
  if (!onWebPage) return RootBackAction.background;
  if (topLayerOpen) return RootBackAction.closeTopLayer;
  if (canGoBack) return RootBackAction.webBack;
  return RootBackAction.goHome;
}

/// One in-flight predictive-back gesture at the root shell.
@immutable
class RootBackPreview {
  const RootBackPreview({
    required this.progress,
    required this.edge,
    required this.action,
  });

  /// 0 at the starting edge, 1 at full swipe (platform progress).
  final double progress;
  final SwipeEdge edge;
  final RootBackAction action;
}

/// The shell's current predictive-back gesture, or null. Written only by
/// the shell's back-gesture observer; read by [PredictiveBackPreview].
final ValueNotifier<RootBackPreview?> rootBackPreview =
    ValueNotifier<RootBackPreview?>(null);

/// Previews a root predictive-back gesture on the layer it will close:
/// the layer shrinks slightly, rounds its corners, and drifts away from
/// the swipe edge as the gesture progresses, and returns with it if the
/// gesture is cancelled (the platform animates progress back to 0).
/// [actions] gates which resolutions this layer previews, so only the
/// layer Back actually closes moves. With [shrink] false the layer only
/// fades/drifts (Reader, find bar, omnibox tools over a live page, where
/// scaling would fight the platform view under them). Reduced motion
/// renders the child untouched; the gesture still commits as before.
class PredictiveBackPreview extends StatelessWidget {
  const PredictiveBackPreview({
    super.key,
    required this.actions,
    required this.child,
    this.shrink = true,
    this.fade = false,
  });

  final Set<RootBackAction> actions;
  final Widget child;
  final bool shrink;
  final bool fade;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<RootBackPreview?>(
      valueListenable: rootBackPreview,
      builder: (context, preview, child) {
        if (preview == null ||
            !actions.contains(preview.action) ||
            preview.progress <= 0 ||
            OxideMotion.reduced) {
          return child!;
        }
        final p = preview.progress.clamp(0.0, 1.0);
        final dx = (preview.edge == SwipeEdge.left ? 1.0 : -1.0) * 28.0 * p;
        Widget result = child!;
        if (fade) {
          result = Opacity(opacity: 1.0 - 0.3 * p, child: result);
        }
        if (shrink) {
          result = ClipRRect(
            borderRadius: BorderRadius.circular(24.0 * p),
            child: Transform.scale(scale: 1.0 - 0.07 * p, child: result),
          );
        }
        return Transform.translate(offset: Offset(dx, 0), child: result);
      },
      child: child,
    );
  }
}
