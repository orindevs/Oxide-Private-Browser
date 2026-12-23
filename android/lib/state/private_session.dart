// Oxide Private session helpers. Shared by the Private Home, the Settings row, and the
// Biometric Tab Lock overlay, so every path does the same thing.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/platform_service.dart';
import '../state/burn_scope.dart';

/// True while the Biometric Tab Lock holds the private tabs after the app left the screen.
final privateLockedProvider = StateProvider<bool>((ref) => false);

/// How long an unlock (or a visit to the private tabs) stays trusted
/// after switching back to a standard tab. Returning to private tabs
/// inside this window does not re-prompt, so quick standard/private
/// toggles are not a fingerprint every time; after it, entering
/// private tabs inside the app locks again, same as returning to the
/// app. Two minutes matches the "handed the phone over" threat the
/// lock exists for without punishing normal tab switching.
const Duration kPrivateUnlockGrace = Duration(minutes: 2);

/// Session state for the in-app entry lock: when private tabs were
/// last unlocked, and when the user last left them for a standard tab.
class PrivateUnlockSession {
  const PrivateUnlockSession({this.unlockedAt, this.leftPrivateAt});

  final DateTime? unlockedAt;
  final DateTime? leftPrivateAt;

  PrivateUnlockSession copyWith({
    DateTime? unlockedAt,
    DateTime? leftPrivateAt,
    bool clearLeftPrivateAt = false,
  }) => PrivateUnlockSession(
    unlockedAt: unlockedAt ?? this.unlockedAt,
    leftPrivateAt: clearLeftPrivateAt
        ? null
        : (leftPrivateAt ?? this.leftPrivateAt),
  );

  /// True when entering private tabs at [now] is still inside the
  /// grace window from the last unlock or the last private visit.
  bool withinGrace(DateTime now) {
    for (final t in [leftPrivateAt, unlockedAt]) {
      if (t != null && now.difference(t) < kPrivateUnlockGrace) {
        return true;
      }
    }
    return false;
  }
}

final privateUnlockSessionProvider = StateProvider<PrivateUnlockSession>(
  (ref) => const PrivateUnlockSession(),
);

/// Whether switching into private/onion tabs should engage the lock.
/// [hadPrivateTabs] is false when this switch created the first
/// private tab: there is no existing private content to protect yet,
/// and prompting before the user can even use the tab they just made
/// (or reach the toggle on Private Home) would be pure friction.
bool shouldLockOnPrivateEntry({
  required bool lockEnabled,
  required bool hadPrivateTabs,
  required PrivateUnlockSession session,
  required DateTime now,
}) =>
    lockEnabled && hadPrivateTabs && !session.withinGrace(now);

/// Tab-lock availability: weak biometrics (most face unlock) or the device
/// PIN/pattern count, unlike the vault which needs a strong biometric.
/// A failed or missing check counts as unavailable.
Future<bool> biometricTabLockAvailable() async {
  try {
    final r = await PlatformService.instance.tabLockAvailable();
    return r['available'] == true;
  } catch (_) {
    return false;
  }
}

/// Closes every open PRIVATE tab (privateTab only) and releases its native page. The last native close clears the
/// PRIVATE storage context (TabManager.wipe). Standard and onion (Tor) tabs are not touched ( the
/// onion tabs were closed here before, which the mode guard forbids). Runs the scoped Burn (state/burn_scope.dart).
Future<bool> burnPrivateTabs(WidgetRef ref) =>
    runBurnScope(ref, BurnScope.private);

/// Asks for a fingerprint or face. Returns 'ok' when the lock opens, otherwise the native reason
/// (biometrics_unavailable, auth_error:<code>, or a plugin error code).
Future<String> unlockPrivateTabs(WidgetRef ref) async {
  try {
    final r = await PlatformService.instance.privateUnlock();
    if (r['ok'] == true) {
      ref.read(privateLockedProvider.notifier).state = false;
      // Start the grace window: switching to a standard tab and back
      // within kPrivateUnlockGrace does not re-prompt.
      ref.read(privateUnlockSessionProvider.notifier).state =
          PrivateUnlockSession(unlockedAt: DateTime.now());
      return 'ok';
    }
    return (r['reason'] as String?) ?? 'failed';
  } catch (_) {
    return 'failed';
  }
}
