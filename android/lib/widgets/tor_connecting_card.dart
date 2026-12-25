import 'dart:async';
import '../services/app_language.dart';

import 'package:flutter/material.dart';

import '../state/tor_provider.dart' show TorStatus, torStageText;
import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'tor_status_notice.dart';

/// How long Tor can sit at the same progress before the card offers bridges.
const Duration kTorStallAfter = Duration(seconds: 20);

/// Covers an onion tab while Tor connects. Opaque, so the page underneath never shows.
class TorConnectingOverlay extends StatelessWidget {
  /// Tor's bootstrap progress, 0.100. 0 means not known yet, so the bar is indeterminate.
  final int percent;
  final String summary;
  final VoidCallback onCancel;
  final VoidCallback onConfigureBridges;

  /// Full status so configPending/restartRequired can be surfaced.
  final TorStatus? status;

  const TorConnectingOverlay({
    super.key,
    required this.percent,
    required this.summary,
    required this.onCancel,
    required this.onConfigureBridges,
    this.status,
  });

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: OxideColors.bgCanvas,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: TorConnectingCard(
            percent: percent,
            summary: summary,
            onCancel: onCancel,
            onConfigureBridges: onConfigureBridges,
            status: status,
          ),
        ),
      ),
    );
  }
}

/// The centred Tor Connecting card.
class TorConnectingCard extends StatefulWidget {
  final int percent;
  final String summary;
  final VoidCallback onCancel;
  final VoidCallback onConfigureBridges;
  final TorStatus? status;

  const TorConnectingCard({
    super.key,
    required this.percent,
    required this.summary,
    required this.onCancel,
    required this.onConfigureBridges,
    this.status,
  });

  @override
  State<TorConnectingCard> createState() => _TorConnectingCardState();
}

class _TorConnectingCardState extends State<TorConnectingCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  late final Animation<double> _curve;
  Timer? _stallTimer;
  bool _stalled = false;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      // Repeat period; _syncPulse holds it still under reduced motion.
      duration: OxideMotion.reduced
          ? const Duration(milliseconds: 1400)
          : OxideMotion.d(const Duration(milliseconds: 1400)),
    );
    _curve = CurvedAnimation(parent: _pulse, curve: Curves.easeInOut);
    _armStallTimer();
  }

  @override
  void didUpdateWidget(covariant TorConnectingCard old) {
    super.didUpdateWidget(old);
    // Any change in progress means Tor is moving, so the stall clears and the timer restarts.
    if (old.percent != widget.percent || old.summary != widget.summary) {
      _stalled = false;
      _armStallTimer();
    }
    _syncPulse();
  }

  void _armStallTimer() {
    _stallTimer?.cancel();
    _stallTimer = Timer(kTorStallAfter, () {
      if (mounted) setState(() => _stalled = true);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  void _syncPulse() {
    // Respect reduced motion (app setting or OS): hold the icon still.
    if (OxideMotion.reducedIn(context)) {
      _pulse.stop();
      _pulse.value = 0.5;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _stallTimer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final known = widget.percent > 0;
    final stage = torStageText(widget.percent, widget.summary);
    final subtitle = known ? '${widget.percent}% · $stage' : stage;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 340),
      child: Container(
        padding: const EdgeInsets.fromLTRB(22, 24, 22, 14),
        decoration: BoxDecoration(
          color: OxideColors.surfaceCard,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: OxideColors.borderSubtle),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Pulsing Tor Violet onion mark.
            AnimatedBuilder(
              animation: _curve,
              builder: (context, child) {
                final t = OxideMotion.reducedIn(context) ? 0.5 : _curve.value;
                return Transform.scale(
                  scale: 0.92 + 0.08 * t,
                  child: Opacity(opacity: 0.7 + 0.3 * t, child: child),
                );
              },
              child: Container(
                width: 68,
                height: 68,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: OxideColors.statusOnionBg,
                ),
                child: const OxideIcon(
                  'onion_circuit',
                  size: 34,
                  color: OxideColors.statusOnion,
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Connecting to Tor Network...'.tr,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: OxideColors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle.tr,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 13,
                color: OxideColors.textSecondary,
              ),
            ),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              // Indeterminate until Tor reports a percentage, then smooth and determinate.
              child: LinearProgressIndicator(
                // No indeterminate sweep under reduced motion.
                value: known
                    ? widget.percent / 100
                    : (OxideMotion.reducedIn(context) ? 0 : null),
                minHeight: 6,
                color: OxideColors.statusOnion,
                backgroundColor: OxideColors.statusOnionBg,
              ),
            ),
            if (widget.status != null &&
                torConfigNoticeText(widget.status!) != null) ...[
              const SizedBox(height: 10),
              TorConfigNotice(status: widget.status!),
            ],
            if (_stalled) ...[
              const SizedBox(height: 10),
              Text(
                'Taking longer than usual. Bridges can help on networks that block Tor.'.tr,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 12,
                  color: OxideColors.textMuted,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: widget.onConfigureBridges,
                  style: TextButton.styleFrom(
                    foregroundColor: _stalled
                        ? OxideColors.statusOnion
                        : OxideColors.textSecondary,
                    textStyle: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 13,
                    ),
                  ),
                  child: Text('Configure Tor Bridges'.tr),
                ),
                TextButton(
                  onPressed: widget.onCancel,
                  style: TextButton.styleFrom(
                    foregroundColor: OxideColors.textPrimary,
                    textStyle: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: Text('Cancel'.tr),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
