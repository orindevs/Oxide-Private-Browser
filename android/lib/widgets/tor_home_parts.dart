// Oxide Tor Home (polished the same day): the Home shown on an onion tab. These parts are built only
// from Tor state and the local control port. No clearnet request for IP, location or favicons.
// Polish: obsidian and deep violet palette (TorHomePalette), one-line route stepper, single-line protections
// header, and a four-tile speed dial with bundled vector marks.
import 'dart:async';
import '../services/app_language.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../screens/settings_screen.dart' show TorBridgeSettingsPage;
import '../services/onion_circuit.dart';
import '../services/tor_bridges.dart';
import '../services/tor_countries.dart';
import '../services/tor_exit.dart';
import '../services/tor_ip.dart';
import '../state/settings_provider.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';
import '../theme/oxide_typography.dart';
import '../theme/tor_home_palette.dart';
import 'onion_circuit_sheet.dart';
import 'oxide_icon.dart';
import 'oxide_toast.dart';
import 'tor_dial_marks.dart';
import 'tor_status_notice.dart';
import '../theme/oxide_route.dart';

/// The emblem artwork, kept in code so the only bundled SVG stays the brand logo.
const String kOnionEmblemSvg = '''
<svg xmlns="http://www.w3.org/2000/svg" width="96" height="96" viewBox="0 0 96 96">
  <defs>
    <radialGradient id="core" cx="50%" cy="50%" r="50%">
      <stop offset="0%" stop-color="#A78BFA"/>
      <stop offset="100%" stop-color="#6D3FD6"/>
    </radialGradient>
  </defs>
  <circle cx="48" cy="48" r="46" fill="none" stroke="#9B6DFF" stroke-opacity="0.14" stroke-width="1.2"/>
  <circle cx="48" cy="48" r="36" fill="none" stroke="#9B6DFF" stroke-opacity="0.28" stroke-width="1.2"/>
  <circle cx="48" cy="48" r="26" fill="none" stroke="#9B6DFF" stroke-opacity="0.5" stroke-width="1.2"/>
  <circle cx="48" cy="48" r="16" fill="url(#core)"/>
  <circle cx="48" cy="48" r="5" fill="#F4F4F6"/>
</svg>
''';

/// Onion emblem: concentric rings with a faint breathing glow. Still when the OS or app asks for reduced motion.
class OnionEmblem extends StatefulWidget {
  const OnionEmblem({super.key});

  @override
  State<OnionEmblem> createState() => _OnionEmblemState();
}

class _OnionEmblemState extends State<OnionEmblem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _breath;

  @override
  void initState() {
    super.initState();
    _breath = AnimationController(
      vsync: this,
      duration: OxideMotion.reduced
          ? const Duration(milliseconds: 3200)
          : OxideMotion.d(const Duration(milliseconds: 3200)),
    );
    if (!OxideMotion.reduced) _breath.repeat(reverse: true);
  }

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _breath,
      child: SvgPicture.string(
        kOnionEmblemSvg,
        width: 64,
        height: 64,
        semanticsLabel: 'Onion emblem'.tr,
      ),
      builder: (context, child) {
        final t = OxideMotion.reducedIn(context) ? 0.5 : _breath.value;
        return Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: TorHomePalette.accent.withValues(alpha: 0.08 + 0.10 * t),
                blurRadius: 14 + 6 * t,
              ),
            ],
          ),
          child: child,
        );
      },
    );
  }
}

/// Status under the title. Starting shows the percentage, connected shows a green dot, and an error or a blocked
/// bridge is amber (Tor Connection Paused).
class TorStatusCapsule extends StatelessWidget {
  final TorStatus status;

  const TorStatusCapsule({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    // A connected Tor that still needs a restart (or is applying
    // circuit settings) must not read as plainly "Connected".
    final (Color dot, String text, bool pulse) = switch (status.phase) {
      TorPhase.connected when status.restartRequired => (
        OxideColors.statusSlow,
        'Tor Connected · Restart Needed',
        false,
      ),
      TorPhase.connected when status.configPending => (
        TorHomePalette.accent,
        'Tor Connected · Applying Settings',
        true,
      ),
      TorPhase.connected => (
        TorHomePalette.greenText,
        'Tor Network Connected',
        false,
      ),
      TorPhase.error => (
        OxideColors.statusSlow,
        'Tor Connection Paused',
        false,
      ),
      _ => (
        TorHomePalette.accent,
        'Connecting to Tor… ${_clampPercent(status.bootstrap)}%',
        true,
      ),
    };
    return Semantics(
      label: text,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: TorHomePalette.cardSurface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: TorHomePalette.cardBorder),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _PulseDot(color: dot, pulse: pulse),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: TorHomePalette.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

int _clampPercent(int v) => v < 0 ? 0 : (v > 100 ? 100 : v);

class _PulseDot extends StatefulWidget {
  final Color color;
  final bool pulse;

  const _PulseDot({required this.color, required this.pulse});

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: OxideMotion.reduced
          ? const Duration(milliseconds: 900)
          : OxideMotion.d(const Duration(milliseconds: 900)),
    );
    if (widget.pulse && !OxideMotion.reduced) _c.repeat(reverse: true);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) {
        final pulsing = widget.pulse && !OxideMotion.reducedIn(context);
        final t = pulsing ? _c.value : 0.0;
        return SizedBox(
          width: 10,
          height: 10,
          child: Center(
            child: Container(
              width: 6 + 2 * t,
              height: 6 + 2 * t,
              decoration: BoxDecoration(
                color: widget.color.withValues(
                  alpha: pulsing ? 0.55 + 0.45 * t : 1,
                ),
                shape: BoxShape.circle,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Shared card surface for the Tor Home: matte, with a 1px hairline in a faint violet tint.
BoxDecoration _torCardDecoration() {
  return BoxDecoration(
    color: TorHomePalette.cardSurface,
    borderRadius: BorderRadius.circular(16),
    border: Border.all(color: TorHomePalette.cardBorder),
  );
}

/// Tor Circuit card. It shows one of three states: starting (percentage and Tor's stage), connected (exit IP,
/// the route stepper and New Circuit), or error (reason, Retry).
class TorCircuitCard extends ConsumerStatefulWidget {
  const TorCircuitCard({super.key});

  /// How often the card re-reads the circuit while connected, so it follows circuit changes.
  static const Duration refreshEvery = Duration(seconds: 10);

  @override
  ConsumerState<TorCircuitCard> createState() => _TorCircuitCardState();
}

class _TorCircuitCardState extends ConsumerState<TorCircuitCard> {
  // The exit is the shared one (torExitStateProvider), the same value the circuit sheet shows.
  TorExit? get _exit => ref.watch(torExitStateProvider);
  bool _rotating = false;
  Timer? _timer;
  ProviderSubscription<TorPhase>? _phaseSub;

  @override
  void initState() {
    super.initState();
    _phaseSub = ref.listenManual<TorPhase>(torProvider.select((t) => t.phase), (
      prev,
      next,
    ) {
      if (!mounted) return;
      _syncWith(next);
    });
    // Bootstrap may already be done when the Home mounts.
    _syncWith(ref.read(torProvider).phase);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _phaseSub?.close();
    super.dispose();
  }

  /// Connected: read the route now (bootstrap just finished, or the Home opened late) and keep it live.
  /// Any other phase: stop the timer and forget the old circuit.
  void _syncWith(TorPhase phase) {
    if (phase == TorPhase.connected) {
      unawaited(_refresh());
      _timer ??= Timer.periodic(
        TorCircuitCard.refreshEvery,
        (_) => unawaited(_refresh()),
      );
    } else {
      _timer?.cancel();
      _timer = null;
      ref.read(torExitStateProvider.notifier).clear();
    }
  }

  Future<void> _refresh() async {
    await ref.read(torExitStateProvider.notifier).refresh();
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _rotate() async {
    if (_rotating) return;
    HapticFeedback.selectionClick();
    setState(() => _rotating = true);
    final ok = await ref.read(torProvider.notifier).newCircuit();
    if (!mounted) return;
    setState(() => _rotating = false);
    OxideToast.show(
      context,
      ok
          ? 'New circuit ready. New connections use the new exit.'
          : 'Could not rotate the circuit. Try again.',
    );
  }

  void _retry() {
    HapticFeedback.selectionClick();
    // A bridge this build cannot use stays blocked here too, so Tor never starts without it.
    final s = ref.read(settingsProvider);
    final blocked = torBridgeUnavailable(s.torBridge)
        ? torBridgeUnavailableMessage(s.torBridge)
        : null;
    ref.read(torProvider.notifier).ensureRunning(blockedReason: blocked);
  }

  void _openBridges() {
    Navigator.of(
      context,
    ).push(OxidePageRoute<void>(builder: (_) => const TorBridgeSettingsPage()));
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(torProvider);
    final Widget body = switch (status.phase) {
      TorPhase.connected => _connected(),
      TorPhase.error => _error(status.error),
      _ => _starting(status),
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: _torCardDecoration(),
      child: body,
    );
  }

  Widget _header(Widget pill) {
    return Row(
      children: [
        const OxideIcon(
          'onion_circuit',
          size: 16,
          color: TorHomePalette.accentSoft,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'Tor Circuit'.tr,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: TorHomePalette.textPrimary,
            ),
          ),
        ),
        const SizedBox(width: 8),
        pill,
      ],
    );
  }

  Widget _starting(TorStatus s) {
    final pct = _clampPercent(s.bootstrap);
    final stage = torStageText(pct, s.summary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(_statusPill('Starting'.tr, TorHomePalette.accentSoft)),
        const SizedBox(height: 12),
        Text(
          '$pct%',
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 24,
            fontWeight: FontWeight.w700,
            color: TorHomePalette.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: pct / 100,
            minHeight: 4,
            backgroundColor: TorHomePalette.cardBorder,
            color: TorHomePalette.accent,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          stage,
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 13,
            height: 1.4,
            color: TorHomePalette.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        _torButton('Configure Bridges'.tr, onTap: _openBridges, tonal: false),
      ],
    );
  }

  Widget _connected() {
    final e = _exit;
    final hops = e?.hops ?? const <CircuitRelay>[];
    final ip = cleanTorIp(e?.ip);
    final cc = _knownCountry(e?.country);
    final headline = ip ?? 'Masked via Tor';

    // The subtitle says what is known. A missing IP is never shown as an address.
    final String sub;
    if (ip != null) {
      sub = cc == null ? 'Multi-hop exit' : torCountryName(cc);
    } else if (e == null) {
      sub = 'Reading circuit…';
    } else if (hops.isEmpty) {
      sub = 'Circuit ready · Awaiting first request';
    } else {
      sub = 'Multi-hop exit';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(
          _statusPill(
            '● Connected'.tr,
            TorHomePalette.greenText,
            fill: TorHomePalette.greenFill,
            border: TorHomePalette.greenBorder,
          ),
        ),
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'EXIT NODE'.tr,
                    maxLines: 1,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.0,
                      color: TorHomePalette.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    headline,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      color: TorHomePalette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 12,
                      color: TorHomePalette.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            _torButton(
              _rotating ? 'Rotating…' : 'New Circuit',
              onTap: _rotate,
              icon: 'rotate_cw',
              busy: _rotating,
            ),
          ],
        ),
        const SizedBox(height: 14),
        _routeStepper(hops),
        // Label an exit that may not be the circuit in use.
        if (e != null && e.ok && e.approximate) ...[
          const SizedBox(height: 10),
          Text(
            torApproximateExitLabel,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 12,
              height: 1.35,
              color: OxideColors.statusSlow,
            ),
          ),
        ],
      ],
    );
  }

  Widget _error(String? code) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(
          _statusPill(
            'Paused'.tr,
            OxideColors.statusSlow,
            fill: OxideColors.statusSlow.withValues(alpha: 0.12),
            border: OxideColors.statusSlow.withValues(alpha: 0.4),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          torErrorText(code),
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 13,
            height: 1.4,
            color: TorHomePalette.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            _torButton('Retry'.tr, onTap: _retry, tonal: true),
            _torButton('Configure Bridges'.tr, onTap: _openBridges, tonal: false),
          ],
        ),
      ],
    );
  }

  /// Your Device → Guard → Middle → Exit → Web on one horizontal line. Each relay shows its two-letter country
  /// code when known. Tapping the row opens the full circuit sheet with IPs and fingerprints.
  Widget _routeStepper(List<CircuitRelay> hops) {
    final guard = hops.isNotEmpty ? hops.first : null;
    final middle = hops.length >= 3 ? hops[1] : null;
    final exit = hops.length >= 2 ? hops.last : null;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () {
        HapticFeedback.selectionClick();
        showOnionCircuitSheet(context);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 66,
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _RouteLinePainter(nodes: 5, nodeRadius: 14),
                  ),
                ),
                Positioned.fill(
                  child: Row(
                    children: [
                      _stepNode('Device', icon: 'desktop'),
                      _stepNode(
                        'Guard',
                        cc: _knownCountry(guard?.country),
                        dot: true,
                      ),
                      _stepNode(
                        'Middle',
                        cc: _knownCountry(middle?.country),
                        dot: true,
                      ),
                      _stepNode(
                        'Exit',
                        cc: _knownCountry(exit?.country),
                        dot: true,
                      ),
                      _stepNode('Web', icon: 'globe'),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Text(
                'Tap for details'.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: TorHomePalette.accentSoft,
                ),
              ),
              const SizedBox(width: 4),
              const OxideIcon(
                'chevron_right',
                size: 12,
                color: TorHomePalette.accentSoft,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stepNode(String label, {String? cc, String? icon, bool dot = false}) {
    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: TorHomePalette.nodeFill,
              shape: BoxShape.circle,
              border: Border.all(color: TorHomePalette.nodeBorder),
            ),
            child: Center(
              child: icon != null
                  ? OxideIcon(
                      icon,
                      size: 14,
                      color: TorHomePalette.textSecondary,
                    )
                  : (dot
                        ? Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: TorHomePalette.accent,
                              shape: BoxShape.circle,
                            ),
                          )
                        : const SizedBox.shrink()),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 16,
            child: Text(
              label.tr,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: TorHomePalette.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 2),
          SizedBox(
            height: 14,
            child: Text(
              cc ?? '',
              maxLines: 1,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 10,
                color: TorHomePalette.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusPill(String text, Color color, {Color? fill, Color? border}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: fill ?? TorHomePalette.tonalFill,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border ?? TorHomePalette.tonalBorder),
      ),
      child: Text(
        text,
        maxLines: 1,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  /// Compact 36dp button. [tonal] is the dark violet fill. Otherwise it is an outline. Never a bright fill.
  Widget _torButton(
    String label, {
    required VoidCallback onTap,
    bool tonal = true,
    String? icon,
    bool busy = false,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: busy ? null : onTap,
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: tonal ? TorHomePalette.tonalFill : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: TorHomePalette.tonalBorder),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy) ...[
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: TorHomePalette.tonalText,
                ),
              ),
              const SizedBox(width: 8),
            ] else if (icon != null) ...[
              OxideIcon(icon, size: 14, color: TorHomePalette.tonalText),
              const SizedBox(width: 6),
            ],
            Text(
              label.tr,
              maxLines: 1,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: TorHomePalette.tonalText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Thin connecting lines between the route nodes. The nodes are equal columns, so the lines run between centres.
class _RouteLinePainter extends CustomPainter {
  final int nodes;
  final double nodeRadius;

  const _RouteLinePainter({required this.nodes, required this.nodeRadius});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = TorHomePalette.connector
      ..strokeWidth = 1;
    final column = size.width / nodes;
    const y = 14.0; // centre of a 28dp node
    for (var i = 0; i < nodes - 1; i++) {
      final x1 = (i + 0.5) * column + nodeRadius;
      final x2 = (i + 1.5) * column - nodeRadius;
      canvas.drawLine(Offset(x1, y), Offset(x2, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _RouteLinePainter old) =>
      old.nodes != nodes || old.nodeRadius != nodeRadius;
}

/// Two-letter country code in upper case, or null when unknown. The UI never shows a placeholder for it.
String? _knownCountry(String? code) {
  if (code == null || code.length != 2 || code == '??') return null;
  return code.toUpperCase();
}

/// Onion Protections card: one header line, then three evenly spaced metrics with faint dividers.
class TorProtectionsCard extends StatelessWidget {
  final bool active;

  const TorProtectionsCard({super.key, required this.active});

  @override
  Widget build(BuildContext context) {
    final pillColor = active
        ? TorHomePalette.greenText
        : TorHomePalette.textSecondary;
    final pillText = active ? '● Active' : '● Waiting';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: _torCardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Onion Protections'.tr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: TorHomePalette.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: active
                      ? TorHomePalette.greenFill
                      : TorHomePalette.tonalFill,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: active
                        ? TorHomePalette.greenBorder
                        : TorHomePalette.tonalBorder,
                  ),
                ),
                child: Text(
                  pillText,
                  maxLines: 1,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: pillColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          IntrinsicHeight(
            child: Row(
              children: [
                Expanded(
                  child: _Metric(
                    icon: 'onion_circuit',
                    title: '3 Hops'.tr,
                    sub: 'Onion Routing',
                  ),
                ),
                _metricDivider(),
                Expanded(
                  child: _Metric(
                    icon: 'eye_off',
                    title: 'Hidden'.tr,
                    sub: 'IP & Location',
                  ),
                ),
                _metricDivider(),
                Expanded(
                  child: _Metric(
                    icon: 'fingerprint',
                    title: 'Strict'.tr,
                    sub: 'Anti-Fingerprint',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricDivider() => const SizedBox(
    width: 1,
    child: ColoredBox(color: TorHomePalette.cardBorder),
  );
}

class _Metric extends StatelessWidget {
  final String icon;
  final String title;
  final String sub;

  const _Metric({required this.icon, required this.title, required this.sub});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          OxideIcon(icon, size: 16, color: TorHomePalette.accentSoft),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              title.tr,
              maxLines: 1,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: TorHomePalette.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              sub,
              maxLines: 1,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 11,
                color: TorHomePalette.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One onion speed dial entry. [mark] is a key for a bundled vector mark (see TorDialMark), so no favicon is fetched.
class TorDialEntry {
  final String title;
  final String url;
  final String mark;

  const TorDialEntry(this.title, this.url, this.mark);
}

/// Four entries, one row. Real addresses only. The bundled marks are drawn in code (tor_dial_marks.dart).
const List<TorDialEntry> kTorSpeedDial = [
  TorDialEntry(
    'DuckDuckGo',
    'https://duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion/',
    'duckduckgo',
  ),
  TorDialEntry('Tor Project', 'https://www.torproject.org/', 'tor'),
  TorDialEntry(
    'Proton',
    'https://protonmailrmez3lotccipshtkleegetolb73fuirgj7r4o4vfu7ozyd.onion/',
    'proton',
  ),
  TorDialEntry('Wikipedia', 'https://en.wikipedia.org/', 'wikipedia'),
];

/// Onion speed dial: one balanced row of four tiles. It never fetches a site icon.
class TorSpeedDial extends StatelessWidget {
  final ValueChanged<String> onOpen;

  const TorSpeedDial({super.key, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 10),
          child: Text(
            'SPEED DIAL'.tr,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 10,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.1,
              color: TorHomePalette.textSecondary,
            ),
          ),
        ),
        Row(
          children: [
            for (var i = 0; i < kTorSpeedDial.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(
                child: _TorDialTile(
                  entry: kTorSpeedDial[i],
                  onTap: () => onOpen(kTorSpeedDial[i].url),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _TorDialTile extends StatelessWidget {
  final TorDialEntry entry;
  final VoidCallback onTap;

  const _TorDialTile({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Open ${entry.title}',
      child: GestureDetector(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: TorHomePalette.tileFill,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: TorHomePalette.tileBorder),
              ),
              child: Center(child: TorDialMark(mark: entry.mark, size: 28)),
            ),
            const SizedBox(height: 8),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                entry.title,
                maxLines: 1,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: TorHomePalette.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
