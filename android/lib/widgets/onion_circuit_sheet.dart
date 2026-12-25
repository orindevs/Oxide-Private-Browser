import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/app_language.dart';

import '../services/onion_circuit.dart';
import '../services/tor_exit.dart';
import '../state/burn_scope.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_toast.dart';
import 'tor_status_notice.dart';

/// Opens the onion circuit view. Shows the three relays of the newest onion
/// circuit with IP and country. Onion sites have no exit relay, so none is shown.
Future<void> showOnionCircuitSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => const _OnionCircuitSheet(),
  );
}

class _OnionCircuitSheet extends ConsumerStatefulWidget {
  const _OnionCircuitSheet();

  @override
  ConsumerState<_OnionCircuitSheet> createState() => _OnionCircuitSheetState();
}

class _OnionCircuitSheetState extends ConsumerState<_OnionCircuitSheet> {
  OnionCircuit? _circuit;
  bool _circuitBusy = false;
  bool _identityBusy = false;
  int _loadSeq = 0;
  bool get _busy => _circuitBusy || _identityBusy;
  // The browsing circuit (guard, middle, exit) that the Tor Home route card shows. It is the one
  // shared exit state (torExitStateProvider), so this sheet and the Home card always show the same circuit.
  TorExit? get _route => ref.watch(torExitStateProvider);

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Rotates the Tor circuits. The circuit shown here is loaded again.
  Future<void> _newCircuit() async {
    if (_busy) return;
    final oldExit = ref.read(torExitStateProvider)?.ip;
    setState(() => _circuitBusy = true);
    // Through the Tor notifier, so the shared exit is refreshed for the
    // Home card as well and start/stop/New Circuit stay serialised.
    final ok = await ref.read(torProvider.notifier).newCircuit();
    if (!mounted) return;
    setState(() {
      _circuitBusy = false;
      _circuit = null;
    });
    await _load();
    if (!mounted) return;
    final newExit = ref.read(torExitStateProvider)?.ip;
    OxideToast.show(
      context,
      !ok
          ? 'Could not rotate the circuit. Is Tor connected?'.tr
          : (newExit != null && newExit.isNotEmpty && newExit != oldExit)
          ? 'New circuit ready. New exit: {0}'.trf([newExit])
          : 'New circuit ready. New connections use the new exit.'.tr,
    );
  }

  /// New identity, same as Tor Home: burn every onion tab (cookies/storage
  /// wiped natively on close), rotate circuits through the Tor notifier so
  /// the shared exit refreshes, then open one fresh onion tab. Normal and
  /// private tabs are not touched. Asks first, because it cannot be undone.
  /// (Previously this called the native newIdentity directly, which kept
  /// the same Dart tabs/URLs and reloaded the shown page, bypassed the
  /// Tor queue/exit refresh, and reported nothing on failure.)
  Future<void> _confirmNewIdentity() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('New identity?'.tr),
        content: Text(
          'Close all onion tabs, wipe their cookies and saved data, and start fresh. A new onion tab opens. Normal and private tabs are not affected.'
              .tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('New identity'.tr),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _identityBusy = true);
    final ok = await runNewTorIdentity(ref);
    if (!mounted) return;
    // Close the sheet: the circuits it showed belonged to the old identity.
    // Toast via the navigator's context, which outlives the sheet.
    final navigator = Navigator.of(context);
    navigator.pop();
    OxideToast.show(
      navigator.context,
      ok
          ? 'New Tor identity ready.'.tr
          : 'New identity did not finish. Some Tor data may not be wiped.'.tr,
    );
  }

  Future<void> _load() async {
    // Capture the notifier before any await: ref must not be
    // touched after the sheet may have been dismissed.
    final seq = ++_loadSeq;
    final exitNotifier = ref.read(torExitStateProvider.notifier);
    final c = await OnionCircuit.load();
    // The browsing circuit is refreshed through the shared state, so it matches the Home card.
    await exitNotifier.refresh();
    if (!mounted || seq != _loadSeq) return;
    setState(() => _circuit = c);
  }

  String _message(OnionCircuit c) {
    switch (c.reason) {
      case 'tor_not_ready':
        return 'Tor is not connected. Turn Tor on, then open an onion site to see its circuit.';
      case 'no_onion_circuit':
        return 'No onion circuit is open yet. Open an onion site and this view will show its relays.';
      default:
        return 'Could not read the circuit right now. Try again in a moment.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _circuit;
    final torPhase = ref.watch(torProvider).phase;
    final torUsable =
        torPhase == TorPhase.connected || torPhase == TorPhase.starting;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
      decoration: BoxDecoration(
        color: OxideColors.surfaceElevated,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: SafeArea(
        top: false,
        // Cap height and scroll so actions stay reachable in
        // landscape / small heights / large fonts.
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: OxideColors.borderSubtle,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Tor circuits'.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: OxideColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        'Browsing circuit'.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: OxideColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Web traffic from your Tor tabs goes through these relays. The last one is the exit that websites see.'
                            .tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 12,
                          height: 1.4,
                          color: OxideColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      _routeSection(_route),
                      const SizedBox(height: 16),
                      Text(
                        'Onion service circuit'.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: OxideColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Your onion traffic passes through these three Tor relays. The last one is where the onion site is reached. Onion sites have no exit relay.'
                            .tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 12,
                          height: 1.4,
                          color: OxideColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (c == null)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 24),
                          child: Center(child: CircularProgressIndicator()),
                        )
                      else if (c.ok && c.relays.isNotEmpty)
                        for (final r in c.relays) _relayRow(r, _onionLabel(r))
                      else
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            _message(c).tr,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 13,
                              height: 1.4,
                              color: OxideColors.textSecondary,
                            ),
                          ),
                        ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: () {
                            setState(() => _circuit = null);
                            _load();
                          },
                          child: Text(
                            'Refresh'.tr,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              color: OxideColors.statusOnion,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              // Tor controls. New identity wipes Tor tabs, so it asks first.
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('tor-new-circuit'),
                      onPressed: (_busy || !torUsable) ? null : _newCircuit,
                      child: Text(
                        _circuitBusy ? 'Rotating…'.tr : 'New circuit'.tr,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('tor-new-identity'),
                      onPressed: _busy ? null : _confirmNewIdentity,
                      child: Text(
                        _identityBusy ? 'Wiping…'.tr : 'New identity'.tr,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _onionLabel(CircuitRelay r) => switch (r.position) {
    1 => 'Relay 1 · entry'.tr,
    2 => 'Relay 2 · middle'.tr,
    _ => 'Relay {0} · meeting point'.trf([r.position]),
  };

  /// Guard, middle and exit of the browsing circuit. Same hops as the Tor Home route card.
  Widget _routeSection(TorExit? r) {
    if (r == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (!r.ok || r.hops.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          r.message.tr,
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 13,
            height: 1.4,
            color: OxideColors.textSecondary,
          ),
        ),
      );
    }
    final total = r.hops.length;
    final tor = ref.watch(torProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Pending/restart-required settings, where the circuit is shown.
        if (torConfigNoticeText(tor) != null) ...[
          TorConfigNotice(status: tor),
          const SizedBox(height: 10),
        ],
        for (final h in r.hops)
          _relayRow(
            h,
            h.position == 1
                ? 'Guard'.tr
                : (h.position == total ? 'Exit'.tr : 'Middle'.tr),
          ),
        // This circuit may not be the one carrying the tab's streams.
        if (r.approximate)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 6),
            child: Text(
              torApproximateExitLabel.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 12,
                height: 1.35,
                color: OxideColors.statusSlow,
              ),
            ),
          ),
      ],
    );
  }

  Widget _relayRow(CircuitRelay r, String label) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: OxideColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  r.ip.isEmpty ? 'IP hidden'.tr : r.ip,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 12,
                    color: OxideColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          Text(
            r.countryLabel.tr,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: OxideColors.statusOnion,
            ),
          ),
        ],
      ),
    );
  }
}
