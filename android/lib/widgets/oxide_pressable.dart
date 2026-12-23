import 'package:flutter/material.dart';

import '../theme/oxide_motion.dart';

/// Press feedback for the surfaces that are plain [GestureDetector]s
/// (dock buttons, speed dials, top sites, tab-card close): without this
/// they gave no visual response until the tap *completed*, which reads as
/// lag even when the action itself is instant.
/// Contract (UX smoothness batch B):
/// - Feedback starts on pointer-down, not tap-up: a scale dip to
/// [pressedScale] over [pressDuration] (80 ms, inside the <100 ms
/// perception budget), released over 120 ms.
/// - Reduced motion keeps the state change but drops the scale (opacity
/// dip instead), so the press is still visible, never animated.
/// - [semanticLabel] makes the surface one TalkBack button; the child's
/// own semantics (icon glyphs, duplicate title text) are excluded so
/// the label is read once. Long-press gets its own hint when present.
class OxidePressable extends StatefulWidget {
  const OxidePressable({
    super.key,
    required this.onTap,
    required this.child,
    this.onLongPress,
    this.semanticLabel,
    this.semanticHint,
    this.selected,
    this.pressedScale = 0.94,
    this.behavior = HitTestBehavior.opaque,
  });

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget child;

  /// TalkBack label. Null leaves semantics to the child (only for
  /// surfaces whose child already carries a complete label).
  final String? semanticLabel;
  final String? semanticHint;

  /// Toggle/selected state for TalkBack, when the surface has one.
  final bool? selected;

  final double pressedScale;
  final HitTestBehavior behavior;

  /// Pointer-down to fully-pressed. Must stay under 100 ms.
  static const Duration pressDuration = Duration(milliseconds: 80);
  static const Duration releaseDuration = Duration(milliseconds: 120);

  @override
  State<OxidePressable> createState() => _OxidePressableState();
}

class _OxidePressableState extends State<OxidePressable> {
  bool _pressed = false;

  void _set(bool value) {
    if (_pressed != value && mounted) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final reduced = OxideMotion.reducedIn(context);
    final enabled = widget.onTap != null || widget.onLongPress != null;
    Widget result = AnimatedScale(
      scale: _pressed && !reduced ? widget.pressedScale : 1.0,
      duration: OxideMotion.dIn(
        context,
        _pressed
            ? OxidePressable.pressDuration
            : OxidePressable.releaseDuration,
      ),
      curve: Curves.easeOutCubic,
      child: AnimatedOpacity(
        opacity: _pressed && reduced ? 0.65 : 1.0,
        duration: OxideMotion.dIn(context, OxidePressable.pressDuration),
        child: widget.child,
      ),
    );
    result = GestureDetector(
      behavior: widget.behavior,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      onTapUp: enabled ? (_) => _set(false) : null,
      onTapCancel: enabled ? () => _set(false) : null,
      // A long-press must not leave the surface stuck dipped.
      onLongPressEnd: enabled ? (_) => _set(false) : null,
      child: result,
    );
    // Pointer-down feedback via Listener, not GestureDetector.onTapDown:
    // the tap recogniser only reports onTapDown after its 100 ms press
    // deadline (or arena win), which would blow the <100 ms budget above.
    // Listener sees the raw down event immediately; tap/long-press and
    // arena-loss (onTapCancel, e.g. a parent scroll takes over) still go
    // through the GestureDetector, so the dip also releases correctly.
    result = Listener(
      onPointerDown: enabled ? (_) => _set(true) : null,
      onPointerUp: enabled ? (_) => _set(false) : null,
      onPointerCancel: enabled ? (_) => _set(false) : null,
      child: result,
    );
    final label = widget.semanticLabel;
    if (label != null) {
      result = Semantics(
        button: true,
        enabled: enabled,
        selected: widget.selected,
        label: label,
        hint: widget.semanticHint,
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: ExcludeSemantics(child: result),
      );
    }
    return result;
  }
}
