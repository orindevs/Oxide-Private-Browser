// Biometric Tab Lock overlay. Covers the shell with an opaque black screen while the
// private tabs are locked. It shows no tab content. Unlock asks for a fingerprint or face. Close Private
// Tabs is the escape when biometrics are not set up, so the user is never locked out of the app.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/app_language.dart';

import '../models/tab_model.dart';
import '../state/browser_provider.dart';
import '../state/burn_scope.dart';
import '../state/private_session.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

class PrivateLockOverlay extends ConsumerStatefulWidget {
  const PrivateLockOverlay({super.key});

  @override
  ConsumerState<PrivateLockOverlay> createState() => _PrivateLockOverlayState();
}

class _PrivateLockOverlayState extends ConsumerState<PrivateLockOverlay> {
  bool _busy = false;
  String? _message;
  bool _autoPrompted = false;

  @override
  void initState() {
    super.initState();
    // Chrome-style: ask immediately when the lock appears instead of
    // waiting for a tap on Unlock. Once only — cancelling leaves the
    // button, it does not loop the prompt.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _autoPrompted) return;
      if (ref.read(privateLockedProvider) &&
          ref.read(browserProvider).privateTabs.isNotEmpty) {
        _autoPrompted = true;
        _unlock();
      }
    });
  }

  Future<void> _unlock() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    final result = await unlockPrivateTabs(ref);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (result != 'ok') {
        _message = result == 'biometrics_unavailable'
            ? 'No fingerprint, face, or device PIN is set up on this device. Close private tabs to continue.'
            : 'Not unlocked. Try again.';
      }
    });
  }

  /// Escape hatch: closes EVERY kind that triggered the lock
  /// (private and onion), Tor first, and only releases the lock once no
  /// locked tab remains. Previously only private tabs were burned while
  /// the lock was cleared unconditionally, unlocking onion tabs with no
  /// authentication at all.
  Future<void> _closePrivate() async {
    if (_busy) return;
    final tabs = ref.read(browserProvider).privateTabs;
    final hasOnion = tabs.any((t) => t.kind == TabKind.onion);
    final hasPrivate = tabs.any((t) => t.kind == TabKind.privateTab);
    setState(() => _busy = true);
    try {
      if (hasOnion) await runBurnScope(ref, BurnScope.tor);
      if (!mounted) return;
      if (hasPrivate) await runBurnScope(ref, BurnScope.private);
    } catch (_) {
      // Fall through to the remaining-tabs check; never unlock on error.
    }
    if (!mounted) return;
    final remaining = ref.read(browserProvider).privateTabs.isNotEmpty;
    // Re-assert the lock if anything locked survived (the private burn
    // clears it); release it only when nothing locked is left.
    ref.read(privateLockedProvider.notifier).state = remaining;
    setState(() {
      _busy = false;
      if (remaining) {
        _message = 'Some locked tabs could not be closed. Unlock to continue.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final locked = ref.watch(privateLockedProvider);
    final hasPrivate = ref.watch(
      browserProvider.select((s) => s.privateTabs.isNotEmpty),
    );
    final hasOnionTab = ref.watch(
      browserProvider.select(
        (s) => s.privateTabs.any((t) => t.kind == TabKind.onion),
      ),
    );
    final hasPrivateTab = ref.watch(
      browserProvider.select(
        (s) => s.privateTabs.any((t) => t.kind == TabKind.privateTab),
      ),
    );
    final closeLabel = hasOnionTab && hasPrivateTab
        ? 'Close Private & Tor Tabs'
        : (hasOnionTab ? 'Close Tor Tabs' : 'Close Private Tabs');
    // Show while locked even if the setting was flipped off elsewhere.
    if (!(locked && hasPrivate)) return const SizedBox.shrink();

    return ColoredBox(
      color: OxideColors.privateBlack,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: OxideColors.privateEmblemFill,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: OxideColors.privateEmblemBorder,
                      width: 1,
                    ),
                  ),
                  child: const OxideIcon(
                    'fingerprint',
                    size: 32,
                    color: OxideColors.privateInk,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  'Private tabs are locked'.tr,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: OxideColors.privateInk,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Unlock with your fingerprint, face, or device PIN to show them again.'.tr,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                    height: 1.4,
                    color: OxideColors.privateMuted,
                  ),
                ),
                if (_message != null) ...[
                  const SizedBox(height: 14),
                  Text(
                    _message!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 13,
                      height: 1.4,
                      color: OxideColors.privateMuted,
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                SizedBox(
                  width: 220,
                  height: 48,
                  child: FilledButton(
                    // Keyboard/switch users land on Unlock, so Enter
                    // or Space starts authentication without hunting for it.
                    autofocus: true,
                    onPressed: _busy ? null : _unlock,
                    style: FilledButton.styleFrom(
                      backgroundColor: OxideColors.privateInk,
                      foregroundColor: OxideColors.privateBlack,
                      disabledBackgroundColor: OxideColors.privateChipBorder,
                      disabledForegroundColor: OxideColors.privateMuted,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    child: Text(
                      _busy ? 'Waiting…' : 'Unlock',
                      style: const TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _busy ? null : _closePrivate,
                  style: TextButton.styleFrom(
                    foregroundColor: OxideColors.privateMuted,
                  ),
                  child: Text(
                    closeLabel,
                    style: const TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
