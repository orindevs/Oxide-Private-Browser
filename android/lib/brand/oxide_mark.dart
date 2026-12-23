import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/oxide_motion.dart';
import '../theme/oxide_typography.dart';

/// Oxide brand mark and lockup, from the brand kit (brand/README_brand_kit.md).
/// Colours are fixed brand values. The wordmark uses the app font (Google Sans Flex).
/// Currently referenced only by test/phase20_brand_test.dart, not by
/// app screens. Kept deliberately: it is the code-drawn brand asset (no image
/// files) for splash/onboarding/about use and is covered by tests, so
/// deleting it would lose the mark and break the test. Wire it into a
/// surface or remove it together with its test as a product decision.
abstract final class OxideBrandColors {
  static const Color ember = Color(0xFFFF6B2B);
  static const Color emberDeep = Color(0xFFE04F16);
  static const Color ink = Color(0xFF0D1211);
  static const Color muted = Color(0xFF9E9EA8);
}

/// The Oxide "Split" mark, drawn in code (no assets, any size, any colour).
/// [split] 0.1 slides the two halves from aligned (0) to the final offset (1).
class OxideMark extends StatelessWidget {
  const OxideMark({
    super.key,
    this.size = 96,
    this.topColor = OxideBrandColors.ember,
    this.bottomColor = OxideBrandColors.emberDeep,
    this.split = 1.0,
  });

  /// One-colour version, e.g. on an ember background: OxideMark.mono(color: OxideBrandColors.ink)
  const OxideMark.mono({
    super.key,
    this.size = 96,
    required Color color,
    this.split = 1.0,
  }) : topColor = color,
       bottomColor = color;

  final double size;
  final Color topColor;
  final Color bottomColor;
  final double split;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Oxide Browser',
    image: true,
    child: SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: _MarkPainter(topColor, bottomColor, split)),
    ),
  );
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.top, this.bottom, this.split);
  final Color top, bottom;
  final double split;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 200;
    const r = 60.0;
    final a = math.asin(12 / r); // half of the 24-unit gap, as an angle
    final stroke = 24 * s;
    Paint p(Color c) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt
      ..isAntiAlias = true;

    final dx = 8 * split; // each half moves 8 units from centre at split == 1
    canvas.drawArc(
      Rect.fromCircle(center: Offset((100 - dx) * s, 100 * s), radius: r * s),
      -math.pi + a,
      math.pi - 2 * a,
      false,
      p(top),
    );
    canvas.drawArc(
      Rect.fromCircle(center: Offset((100 + dx) * s, 100 * s), radius: r * s),
      math.pi - a,
      -(math.pi - 2 * a),
      false,
      p(bottom),
    );
  }

  @override
  bool shouldRepaint(_MarkPainter o) =>
      o.top != top || o.bottom != bottom || o.split != split;
}

/// Mark whose halves slide into place. Handy for a first-launch moment.
class OxideMarkAnimated extends StatefulWidget {
  const OxideMarkAnimated({
    super.key,
    this.size = 120,
    this.duration = const Duration(milliseconds: 900),
    this.onCompleted,
  });
  final double size;
  final Duration duration;
  final VoidCallback? onCompleted;

  @override
  State<OxideMarkAnimated> createState() => _OxideMarkAnimatedState();
}

class _OxideMarkAnimatedState extends State<OxideMarkAnimated>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: OxideMotion.d(widget.duration),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (OxideMotion.reducedIn(context)) {
      _c.value = 1;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => widget.onCompleted?.call(),
      );
    } else {
      _c.forward().whenComplete(() => widget.onCompleted?.call());
    }
  }

  bool _started = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, __) => OxideMark(
      size: widget.size,
      split: Curves.easeOutCubic.transform(_c.value),
    ),
  );
}

/// Mark + "oxide BROWSER" wordmark, set in the app font.
class OxideLockup extends StatelessWidget {
  const OxideLockup({super.key, this.height = 56, this.textColor});
  final double height;
  final Color? textColor;

  @override
  Widget build(BuildContext context) {
    final color = textColor ?? Theme.of(context).colorScheme.onSurface;
    final fs = height * 0.56; // "oxide" size relative to mark height
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        OxideMark(size: height),
        SizedBox(width: height * 0.2),
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text.rich(
              const TextSpan(
                children: [
                  TextSpan(text: 'o'),
                  TextSpan(
                    text: 'x',
                    style: TextStyle(color: OxideBrandColors.ember),
                  ),
                  TextSpan(text: 'ide'),
                ],
              ),
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: fs,
                height: 1,
                letterSpacing: -fs * 0.03,
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(height: fs * 0.12),
            Text(
              'BROWSER',
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: fs * 0.2,
                letterSpacing: fs * 0.2 * 0.42,
                color: OxideBrandColors.muted,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
