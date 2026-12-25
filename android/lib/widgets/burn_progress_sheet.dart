import 'dart:math' as math;

import '../services/app_language.dart';

import 'package:flutter/material.dart';

import '../state/burn_scope.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';
import 'oxide_icon.dart';

/// Burn progress sheet: the Burn flame with
/// ember particles while the real burn stages run, determinate progress
/// tied to those stages, then a check + summary. Reduced motion: static
/// icon, no particles, no flicker.
class BurnProgressSheet extends StatefulWidget {
  const BurnProgressSheet({
    super.key,
    required this.progress,
    required this.scope,
  });

  final ValueNotifier<BurnProgress> progress;
  final BurnScope scope;

  @override
  State<BurnProgressSheet> createState() => _BurnProgressSheetState();
}

class _BurnProgressSheetState extends State<BurnProgressSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _flame = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (!OxideMotion.reduced) _flame.repeat();
  }

  @override
  void dispose() {
    _flame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = OxideMotion.reducedIn(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
        child: ValueListenableBuilder<BurnProgress>(
          valueListenable: widget.progress,
          builder: (context, p, _) {
            final done = p.stage == BurnStage.done;
            final failed = p.stage == BurnStage.failed;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  liveRegion: true,
                  label: p.label,
                  child: SizedBox(
                    width: 96,
                    height: 96,
                    child: AnimatedBuilder(
                      animation: _flame,
                      builder: (context, _) {
                        final t = reduced ? 0.0 : _flame.value;
                        final flicker = reduced
                            ? 1.0
                            : 1.0 + 0.08 * math.sin(t * math.pi * 4);
                        return Stack(
                          alignment: Alignment.center,
                          children: [
                            if (!reduced && !done && !failed)
                              CustomPaint(
                                size: const Size(96, 96),
                                painter: _EmberParticles(t),
                              ),
                            Transform.scale(
                              scale: done || failed ? 1.0 : flicker,
                              child: OxideIcon(
                                done
                                    ? 'check'
                                    : failed
                                    ? 'triangle_alert'
                                    : 'burn_flame',
                                size: 52,
                                color: failed
                                    ? OxideColors.statusBurn
                                    : OxideColors.accentPrimary,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  done
                      ? 'Burned'.tr
                      : failed
                      ? 'Burn did not finish'.tr
                      : 'Burning…'.tr,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: OxideColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  done
                      ? burnSummaryFor(widget.scope, p)
                      : failed
                      ? (p.errors.isEmpty
                            ? 'Some data may not be wiped. Try again.'.tr
                            : 'Some data may not be wiped ({0}). Try again.'
                                  .trf([p.errors.join(', ')]))
                      : p.label.tr,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: OxideColors.textSecondary),
                ),
                const SizedBox(height: 18),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: p.fraction,
                    minHeight: 6,
                    backgroundColor: OxideColors.surfaceElevated,
                    color: failed
                        ? OxideColors.statusBurn
                        : OxideColors.accentPrimary,
                  ),
                ),
                if (failed) ...[
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text('Close'.tr),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Deterministic ember particles rising around the flame.
class _EmberParticles extends CustomPainter {
  _EmberParticles(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (var i = 0; i < 26; i++) {
      final seed = i * 37 % 100 / 100.0;
      final phase = (t + seed) % 1.0;
      final angle = seed * math.pi * 2;
      final radius = 14 + 30 * phase;
      final x = size.width / 2 + math.cos(angle) * radius * 0.8;
      final y = size.height / 2 + 18 - 52 * phase;
      paint.color = Color.lerp(
        OxideColors.accentGradientStart,
        OxideColors.accentPrimary,
        phase,
      )!.withValues(alpha: (1 - phase) * 0.9);
      canvas.drawCircle(Offset(x, y), 2.6 * (1 - phase) + 0.6, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _EmberParticles old) => true; // accent can change
}
