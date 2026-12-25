// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'package:flutter/material.dart';

import '../services/app_language.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

/// Bridge/circuit settings changes used to be silently not applied
/// to a running Tor. Native now reports `configPending` (a circuit setting
/// is still being applied) and `restartRequired` (bridge changes only take
/// effect after a restart) on [TorStatus]; this is the one wording every
/// Tor surface shows for them. Null when there is nothing to surface.
/// `restartRequired` wins over `configPending`: until Tor restarts, the
/// running instance is still using the old bridges, which is the fact the
/// user must not miss. While Tor is off nothing is silently unapplied —
/// the settings simply take effect on the next start, and the text says so.
String? torConfigNoticeText(TorStatus status) {
  if (status.restartRequired) {
    return status.phase == TorPhase.off
        ? 'Bridge settings changed. They will apply when Tor next starts.'
        : 'Bridge settings changed. Tor must restart to use them — '
              'current connections still use the old bridges.';
  }
  if (status.configPending) {
    return status.phase == TorPhase.off
        ? 'Tor settings changed. They will apply when Tor next starts.'
        : 'Applying Tor settings…';
  }
  return null;
}

/// The shown exit is the newest built circuit rather than the one
/// carrying this tab's streams, so it may not be the exit in use. Every
/// surface that shows an exit labels it with this when `approximate`.
const String torApproximateExitLabel =
    'Approximate exit — may differ from the circuit in use';

/// Short form for one-line exit rows (shield popover).
const String torApproximateExitShort = 'approximate';

/// Amber notice line for [torConfigNoticeText]; renders nothing when null.
class TorConfigNotice extends StatelessWidget {
  const TorConfigNotice({super.key, required this.status, this.color});

  final TorStatus status;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final text = torConfigNoticeText(status);
    if (text == null) return const SizedBox.shrink();
    final c = color ?? OxideColors.statusSlow;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: OxideIcon('alert_circle', size: 14, color: c),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 12,
                height: 1.35,
                fontWeight: FontWeight.w600,
                color: c,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
