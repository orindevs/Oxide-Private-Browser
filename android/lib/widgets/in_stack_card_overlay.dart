import 'package:flutter/material.dart';

import '../theme/oxide_motion.dart';

/// Closes an in-stack card. [then] runs after the card has gone, so the screen under it is not
/// rebuilt while the close animation plays.
typedef InStackCardClose = void Function([VoidCallback? then]);

/// Opens a card above the current screen. The card fades and scales from
/// 0.94 to 1.0 over 180 ms with easeOutCubic, above a #CC000000 scrim. Closing plays the same curve in reverse.
/// It is a transparent modal route, not a root-overlay entry: Android Back dismisses the
/// card (instead of the screen under it), and the returned callback dismisses it at once,
/// so the owning screen can remove it from dispose() and it never outlives that screen.
class InStackCardOverlay {
  InStackCardOverlay._();

  static VoidCallback show(
    BuildContext context,
    Widget Function(BuildContext context, InStackCardClose close) builder,
  ) {
    final navigator = Navigator.of(context, rootNavigator: true);
    var dismissed = false;
    late final Route<void> route;
    void dismiss() {
      if (dismissed) return;
      dismissed = true;
      if (route.isActive) navigator.removeRoute(route);
    }

    route = PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.transparent,
      // The host's own scrim handles tap-to-close, with the close animation.
      barrierDismissible: false,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, __, ___) =>
          _InStackCardHost(builder: builder, onExited: dismiss),
    );
    navigator.push(route).whenComplete(() => dismissed = true);
    return dismiss;
  }
}

class _InStackCardHost extends StatefulWidget {
  const _InStackCardHost({required this.builder, required this.onExited});

  final Widget Function(BuildContext context, InStackCardClose close) builder;
  final VoidCallback onExited;

  @override
  State<_InStackCardHost> createState() => _InStackCardHostState();
}

class _InStackCardHostState extends State<_InStackCardHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: OxideMotion.d(const Duration(milliseconds: 180)),
  );
  late final Animation<double> _anim = CurvedAnimation(
    parent: _ctrl,
    curve: Curves.easeOutCubic,
  );
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _close([VoidCallback? then]) {
    if (_closing || !mounted) return;
    _closing = true;
    _ctrl.reverse().whenComplete(() {
      // Back/dispose may have removed the route mid-animation; then the action
      // (which captures the owning screen) must not run.
      if (!mounted) return;
      widget.onExited();
      then?.call();
    });
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.8;
    // Back plays the same close animation as a scrim tap instead of the
    // route vanishing in one frame. The route itself stays zero-duration,
    // so there is no platform predictive preview for this card; the
    // animated exit is what a committed gesture lands on.
    // Material ancestor is required: without it Flutter paints every
    // Text with the yellow double-underline "missing Material" style.
    return Material(
      type: MaterialType.transparency,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _close();
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _close(),
                child: FadeTransition(
                  opacity: _anim,
                  child: const ColoredBox(color: Color(0xCC000000)),
                ),
              ),
            ),
            Center(
              child: FadeTransition(
                opacity: _anim,
                child: ScaleTransition(
                  scale: Tween<double>(begin: 0.94, end: 1.0).animate(_anim),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 560,
                      maxHeight: maxHeight,
                    ),
                    child: SingleChildScrollView(
                      child: widget.builder(context, _close),
                    ),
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
