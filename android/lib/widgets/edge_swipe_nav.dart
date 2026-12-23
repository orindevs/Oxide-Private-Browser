import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_haptics.dart';
import 'oxide_icon.dart';

/// Chrome-style edge swipe. Drag from the left 24 dp edge to go back, and from the
/// right edge to go forward. A picture of the page being returned to slides in. Release past 35%
/// of the width, or flick faster than 300 px/s, to navigate. Otherwise the picture slides away.
class EdgeSwipeNav extends StatefulWidget {
  const EdgeSwipeNav({
    super.key,
    required this.canGoBack,
    required this.canGoForward,
    required this.previewFor,
    required this.onBack,
    required this.onForward,
  });

  static const double edgeWidth = 24;

  final bool canGoBack;
  final bool canGoForward;

  /// Picture of the back (false) or forward (true) page, or null when none was kept.
  final Future<Uint8List?> Function(bool forward) previewFor;
  final VoidCallback onBack;
  final VoidCallback onForward;

  @override
  State<EdgeSwipeNav> createState() => _EdgeSwipeNavState();
}

class _EdgeSwipeNavState extends State<EdgeSwipeNav> {
  static const double _commitFraction = 0.35;
  static const double _flickSpeed = 300;
  static const Duration _settle = Duration(milliseconds: 180);

  /// Direction of the current drag: null when idle, false for back, true for forward.
  bool? _forward;

  /// Distance pulled in from the edge, in logical pixels.
  double _pull = 0;
  Future<Uint8List?>? _preview;

  /// Commit-point detent: tick once when the pull crosses the
  /// distance at which releasing will navigate, and again if it retreats
  /// back under it, so the point of no return is felt, not guessed.
  ThresholdDetent? _detent;

  /// Drag generation: each drag gets a fresh key so FutureBuilder
  /// can never retain the previous drag's (possibly other tab/mode) image.
  int _generation = 0;

  void _start(bool forward) {
    setState(() {
      _forward = forward;
      _pull = 0;
      _generation++;
      _preview = null; // clear first: no stale frame for this drag
      _preview = widget.previewFor(forward);
    });
  }

  @override
  void didUpdateWidget(covariant EdgeSwipeNav oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Tab/mode changed under us (availability flips): drop any retained
    // preview so it cannot flash over the new tab.
    if (oldWidget.canGoBack != widget.canGoBack ||
        oldWidget.canGoForward != widget.canGoForward) {
      _preview = null;
      _generation++;
    }
  }

  void _move(bool forward, double dx, double width) {
    if (_forward != forward) return;
    // Back pulls toward the right (positive dx); forward pulls toward the left.
    final next = _pull + (forward ? -dx : dx);
    final pull = next < 0 ? 0.0 : next;
    _detent ??= ThresholdDetent(width * _commitFraction);
    if (_detent!.update(pull)) OxideHaptics.tick();
    setState(() => _pull = pull);
  }

  void _end(bool forward, double width, double velocity) {
    if (_forward != forward) return;
    final toward = forward ? -velocity : velocity;
    final commit = _pull > width * _commitFraction || toward > _flickSpeed;
    _reset();
    if (!commit) return;
    OxideHaptics.commit();
    if (forward) {
      widget.onForward();
    } else {
      widget.onBack();
    }
  }

  void _reset() {
    _detent = null;
    // Clear the preview as the panel slides out. Keeping it let the
    // next drag (other direction/tab/mode) show this page's snapshot.
    setState(() {
      _forward = null;
      _pull = 0;
      _preview = null;
      _generation++;
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final panelWidth = width * 0.8;
        final forward = _forward;
        final pull = _pull;
        // Back slides in from the left edge; forward slides in from the right edge.
        final left = forward == true ? width - pull : pull - panelWidth;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: EdgeSwipeNav.edgeWidth,
              child: _strip(forward: false, width: width),
            ),
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: EdgeSwipeNav.edgeWidth,
              child: _strip(forward: true, width: width),
            ),
            AnimatedPositioned(
              duration: forward == null ? _settle : Duration.zero,
              curve: Curves.easeOutCubic,
              top: 0,
              bottom: 0,
              width: panelWidth,
              left: left,
              child: IgnorePointer(child: _panel(forward: forward ?? false)),
            ),
          ],
        );
      },
    );
  }

  Widget _strip({required bool forward, required double width}) {
    final enabled = forward ? widget.canGoForward : widget.canGoBack;
    return IgnorePointer(
      ignoring: !enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (_) => _start(forward),
        onHorizontalDragUpdate: (d) => _move(forward, d.delta.dx, width),
        onHorizontalDragEnd: (d) =>
            _end(forward, width, d.primaryVelocity ?? 0),
        onHorizontalDragCancel: _reset,
      ),
    );
  }

  Widget _panel({required bool forward}) {
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: OxideColors.surfaceElevated,
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 18)],
      ),
      child: FutureBuilder<Uint8List?>(
        key: ValueKey(_generation),
        future: _preview,
        builder: (context, snapshot) {
          // Only a completed future for THIS drag may show an image.
          final bytes = snapshot.connectionState == ConnectionState.done
              ? snapshot.data
              : null;
          return Stack(
            fit: StackFit.expand,
            children: [
              if (bytes != null)
                Image.memory(
                  bytes,
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                  gaplessPlayback: true,
                )
              else
                Container(color: OxideColors.surfaceCard),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: const BoxDecoration(
                    color: Colors.black54,
                    shape: BoxShape.circle,
                  ),
                  child: OxideIcon(
                    forward ? 'forward' : 'back',
                    color: Colors.white,
                    size: 22,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
