// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'package:shared_preferences/shared_preferences.dart';

import 'platform_service.dart';

/// When burn-on-exit wipes after the app goes to the background. The choice is kept in
/// SharedPreferences and sent to native with every settings change, so it survives a restart.
/// 0 is Immediately, 60000 is 1 minute (the default), 300000 is 5 minutes. Any other stored value falls back to 1 minute.
const int burnDelayImmediate = 0;
const int burnDelayOneMinute = 60000;
const int burnDelayFiveMinutes = 300000;

const String _kBurnDelayKey = 'burn_on_exit_delay_ms';

const Map<String, int> burnDelayChoices = {
  'Immediately': burnDelayImmediate,
  '1 minute': burnDelayOneMinute,
  '5 minutes': burnDelayFiveMinutes,
};

/// The delay in milliseconds, as last read or set. Synchronous, so a settings push never waits on storage.
int burnDelayCache = burnDelayOneMinute;

String burnDelayLabel(int ms) {
  for (final e in burnDelayChoices.entries) {
    if (e.value == ms) return e.key;
  }
  return '1 minute';
}

/// Bumped by [setBurnDelayLabel], so a start-up load that finishes after the
/// user already picked a delay cannot overwrite that newer choice.
int _setSeq = 0;

/// Reads the saved delay once at start-up and pushes it to native.
/// The shell's first config push can win the race against this read and send
/// the 1-minute default; pushing again here, once the saved value is known,
/// is what makes the saved delay reach native on every launch. Failure keeps
/// the current cache (the default, unless the user already changed it).
Future<void> loadBurnDelay() async {
  final seq = _setSeq;
  try {
    final prefs = await SharedPreferences.getInstance();
    if (seq != _setSeq) return;
    final ms = prefs.getInt(_kBurnDelayKey);
    burnDelayCache =
        (ms == burnDelayImmediate ||
            ms == burnDelayOneMinute ||
            ms == burnDelayFiveMinutes)
        ? ms!
        : burnDelayOneMinute;
  } catch (_) {
    if (seq != _setSeq) return;
  }
  try {
    await PlatformService.instance.setNativeConfig({
      'burnOnExitDelayMs': burnDelayCache,
    });
  } catch (_) {}
}

/// Saves a label from [burnDelayChoices] and sends it to native. Unknown
/// labels are ignored. Returns false when the choice could not be
/// persisted, so callers do not report success for a delay that
/// will revert on restart; the native push still happens either way.
Future<bool> setBurnDelayLabel(String label) async {
  final ms = burnDelayChoices[label];
  if (ms == null) return false;
  _setSeq++;
  burnDelayCache = ms;
  var persisted = false;
  try {
    final prefs = await SharedPreferences.getInstance();
    persisted = await prefs.setInt(_kBurnDelayKey, ms);
  } catch (_) {}
  await PlatformService.instance.setNativeConfig({'burnOnExitDelayMs': ms});
  return persisted;
}
