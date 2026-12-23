import 'package:shared_preferences/shared_preferences.dart';

import 'addon_service.dart';
import 'connectivity.dart';

/// uBlock Origin is ON by default (owner choice, superseding the earlier
/// suggestion-only rule): a fresh install and an existing user who never
/// chose get it installed+enabled in the background by native
/// (UBlockExtension), without blocking onboarding or Home. Offline or Tor-on
/// defers it; Oxide Shield blocks meanwhile and native retries later.
/// An explicit user OFF always wins. Native persists that choice
/// (AddonManager.ublockChoice: never-chosen vs on vs off) and is the source
/// of truth for installing. [ublockOptedOutMirror] is only a Dart-side copy
/// for the Extensions card switch while uBlock is still missing (there is no
/// add-on row to read then); a pre-default installed-but-disabled copy needs
/// no mirror, because its row already shows the off switch.
/// Checks: the add-on id is uBlock0@raymondhill.net. The native install compares the id with list() first, and Gecko
/// verifies the add-on signature when it installs. Oxide does not check the signature itself.
/// [UblockState.installed] means activated: present in the native add-on list AND
/// enabled there (`AddonInfo.enabled`, from Gecko's `metaData.enabled` in
/// AddonManager's list rows — the same flag native uses for the Shield
/// stand-down). Present but switched off is [UblockState.disabled], never
/// activated, so the Shield uBlock options stay hidden until uBlock is on.
enum UblockState { checking, installed, disabled, missing, offline, failed }

extension UblockStateActivation on UblockState {
  /// True only when uBlock is installed and enabled.
  bool get isActivated => this == UblockState.installed;
}

const String kUblockId = 'uBlock0@raymondhill.net';

/// The user's explicit uBlock choice, mirroring native AddonManager.UBlockChoice.
enum UblockChoice { neverChosen, on, off }

/// What the default-on ensure does for one observed state. Mirrors the
/// native decision table in UBlockExtension.reconcileDefault; the source
/// pins in test/ublock_default_on_test.dart keep the two in step.
enum UblockDefaultAction {
  /// Missing and not opted out: install+enable in the background.
  install,

  /// Present but disabled, and the default (or an explicit ON) applies.
  enable,

  /// Present and enabled but the recorded choice is OFF: disable it.
  disable,

  /// Present and enabled, no opt-out: leave it on.
  leaveOn,

  /// Opted out (or a pre-default disabled copy, recorded as OFF): leave off.
  leaveOff,
}

UblockDefaultAction ublockDefaultAction({
  required bool present,
  required bool enabled,
  required UblockChoice choice,
  required bool seenInstalled,
}) {
  if (!present) {
    return choice == UblockChoice.off
        ? UblockDefaultAction.leaveOff
        : UblockDefaultAction.install;
  }
  if (enabled) {
    return choice == UblockChoice.off
        ? UblockDefaultAction.disable
        : UblockDefaultAction.leaveOn;
  }
  // Present but disabled.
  switch (choice) {
    case UblockChoice.off:
      return UblockDefaultAction.leaveOff;
    case UblockChoice.on:
      return UblockDefaultAction.enable;
    case UblockChoice.neverChosen:
      // Never seen under the default-on regime: a pre-default opt-out.
      // Seen: our own default install landed disabled, so turn it on.
      return seenInstalled
          ? UblockDefaultAction.enable
          : UblockDefaultAction.leaveOff;
  }
}

/// Pure classification of a native add-on list. Only an enabled uBlock counts
/// as activated; a disabled one is [UblockState.disabled].
UblockState ublockStateFromAddons(List<AddonInfo> addons) {
  for (final a in addons) {
    if (a.id == kUblockId) {
      return a.enabled ? UblockState.installed : UblockState.disabled;
    }
  }
  return UblockState.missing;
}

/// Installed uBlock version from a native add-on list, or null when it
/// is not installed. Single source of truth for every version label:
/// uBlock installs/updates from AMO, so a hardcoded version in About
/// went stale (1.77.4 shown while Extensions showed 1.78.0).
String? ublockVersionFromAddons(List<AddonInfo> addons) {
  for (final a in addons) {
    if (a.id == kUblockId && a.version.trim().isNotEmpty) {
      return a.version.trim();
    }
  }
  return null;
}

Future<String?> readUblockVersion() async {
  try {
    return ublockVersionFromAddons(await AddonService.list());
  } catch (_) {
    return null;
  }
}

/// Reads the current state. A channel error counts as [UblockState.failed], never as installed.
Future<UblockState> readUblockState() async {
  try {
    return ublockStateFromAddons(await AddonService.list());
  } catch (_) {
    return UblockState.failed;
  }
}

const String _kOptedOutMirror = 'ublock_opted_out_mirror';

/// Dart-side copy of an explicit opt-out, for the missing-uBlock card only.
/// Native's recorded choice decides installs; this only positions the switch.
Future<bool> ublockOptedOutMirror() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kOptedOutMirror) ?? false;
  } catch (_) {
    return false;
  }
}

Future<void> setUblockOptedOutMirror(bool optedOut) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kOptedOutMirror, optedOut);
  } catch (_) {
    // Best effort: native still holds the real choice.
  }
}

/// The user explicitly asks for uBlock now (Extensions switch / Try again).
/// Returns [UblockState.offline] when there is no connection, without trying;
/// the background default install will still retry when back online.
/// Native success means uBlock is present and was explicitly enabled
/// (installIfMissing records the ON and turns a disabled copy back on), so
/// it counts as activated.
Future<UblockState> retryUblockInstall() async {
  try {
    final online = await networkOnline();
    if (online == false) return UblockState.offline;
    if (online == null) return UblockState.failed;
    final res = await AddonService.installUblockFromStore();
    if (res['ok'] == true) return UblockState.installed;
    return UblockState.failed;
  } catch (_) {
    return UblockState.failed;
  }
}

/// The one line shown for each state. Plain words, no URL.
String ublockStateLine(UblockState s) {
  switch (s) {
    case UblockState.checking:
      return 'Checking uBlock Origin…';
    case UblockState.installed:
      return 'uBlock Origin is installed and on.';
    case UblockState.disabled:
      return 'uBlock Origin is installed but turned off. Oxide Shield is blocking instead.';
    case UblockState.missing:
      return 'On by default: Oxide installs uBlock Origin in the background. '
          'Oxide Shield blocks ads until it is ready.';
    case UblockState.offline:
      return 'uBlock Origin is not installed yet. You are offline, so Oxide '
          'will install it when you are back online. Oxide Shield blocks ads meanwhile.';
    case UblockState.failed:
      return 'uBlock Origin could not be installed yet. Oxide will try again '
          'in the background; Oxide Shield blocks ads meanwhile.';
  }
}
