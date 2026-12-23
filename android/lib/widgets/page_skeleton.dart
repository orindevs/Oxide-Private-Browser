import 'package:flutter/material.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';

/// Full-page skeleton. Grey blocks in the shape of a page, shown while a page loads before its first paint.
/// The shimmer is matte: a faint sweep of light across the blocks, on the dark card colour. Under reduced motion
/// (Oxide's setting or the OS flag) it is still, with no sweep. The progress line in the address bar is separate.
class PageSkeleton extends StatefulWidget {
  const PageSkeleton({super.key});

  @override
  State<PageSkeleton> createState() => _PageSkeletonState();
}

class _PageSkeletonState extends State<PageSkeleton>
    with SingleTickerProviderStateMixin {
  AnimationController? _shimmer;

  @override
  void initState() {
    super.initState();
    if (!OxideMotion.reduced) {
      _shimmer = AnimationController(
        vsync: this,
        duration: OxideMotion.d(const Duration(milliseconds: 1600)),
      )..repeat();
    }
  }

  @override
  void dispose() {
    _shimmer?.dispose();
    super.dispose();
  }

  Widget _block({double? width, required double height, double radius = 6}) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = Padding(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _block(width: 140, height: 14),
          const SizedBox(height: 22),
          _block(height: 150, radius: 12),
          const SizedBox(height: 18),
          _block(height: 12),
          const SizedBox(height: 10),
          _block(height: 12),
          const SizedBox(height: 10),
          _block(width: 220, height: 12),
          const SizedBox(height: 22),
          _block(height: 12),
          const SizedBox(height: 10),
          _block(width: 260, height: 12),
        ],
      ),
    );
    // Still under reduced motion even if it was turned on after initState.
    final shimmer = OxideMotion.reducedIn(context) ? null : _shimmer;
    return ColoredBox(
      color: OxideColors.bgCanvas,
      child: shimmer == null
          ? body
          : AnimatedBuilder(
              animation: shimmer,
              child: body,
              builder: (context, child) {
                // A soft band of light (6% white at its peak) crosses the blocks once per cycle.
                final centre = -1.6 + 3.2 * shimmer.value;
                return ShaderMask(
                  blendMode: BlendMode.srcATop,
                  shaderCallback: (rect) => LinearGradient(
                    begin: Alignment(centre - 0.4, 0),
                    end: Alignment(centre + 0.4, 0),
                    colors: const [
                      Color(0x00FFFFFF),
                      Color(0x10FFFFFF),
                      Color(0x00FFFFFF),
                    ],
                    stops: const [0.0, 0.5, 1.0],
                  ).createShader(rect),
                  child: child,
                );
              },
            ),
    );
  }
}
