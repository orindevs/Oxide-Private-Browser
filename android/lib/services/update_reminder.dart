// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'package:shared_preferences/shared_preferences.dart';

/// Monthly security-update reminder — the FALLBACK for installs Google
/// Play cannot update (sideloaded APKs). Play installs get the real
/// automatic check + notification instead (native PlayUpdateManager,
/// Play In-App Updates API: daily background check, notification only
/// when Play reports a newer version, flexible in-app download).
///
/// This fallback is a calendar, not a version check: once the installed
/// build is about a month old it reminds the user to look in Google
/// Play, where Play itself says whether a newer Oxide is ready.
///
/// RELEASE CHECKLIST: bump [kOxideReleaseDate] on every release, together
/// with `version:` in pubspec.yaml and the version badge in
/// Settings > About Oxide Browser. If it is not bumped, users who just
/// updated get reminded again a month after the *previous* release date
/// instead of a month after theirs.

/// Release date of the build this code ships in (1.2.10, build 22).
final DateTime kOxideReleaseDate = DateTime.utc(2026, 12, 25);

/// How old the installed build (or the last reminder) must be before the
/// user is reminded again.
const Duration kUpdateReminderInterval = Duration(days: 30);

/// "Remind me later" snooze.
const Duration kUpdateReminderSnooze = Duration(days: 7);

/// Play Store listing for Oxide. The native side tries the `market://`
/// form first and falls back to this https form.
const String kOxidePlayStoreUrl =
    'https://play.google.com/store/apps/details?id=com.oxide.orin';

/// Pure due-check, with [now] injected so it is unit-testable.
///
/// Due when the reminder is [enabled] and either the installed build is
/// at least [kUpdateReminderInterval] old or the last reminder was at
/// least that long ago — whichever anchor is later wins, so:
/// - a fresh install of a month-old build is reminded on first launch
///   after onboarding (never reminded, release date is the anchor);
/// - a reminder shown today suppresses the next one for a month, even
///   though the build keeps ageing;
/// - updating to a newer build resets the clock to that build's release
///   date, even if the last reminder (on the old build) was long ago.
///
/// A snooze ("Remind me later") brings the reminder back after
/// [kUpdateReminderSnooze] instead of a month, unless the user has
/// updated since snoozing. Timestamps in the future (clock moved
/// backwards) simply mean "not due yet".
bool updateReminderDue({
  required bool enabled,
  required DateTime now,
  DateTime? releaseDate,
  DateTime? lastRemindedAt,
  DateTime? snoozedUntil,
}) {
  if (!enabled) return false;
  final release = releaseDate ?? kOxideReleaseDate;

  // An unexpired snooze always wins; an expired one makes the reminder
  // due at once — but only if it is still the latest word. Showing the
  // reminder again moves lastRemindedAt past it, and updating to a build
  // released after the snooze was set makes it stale.
  if (snoozedUntil != null &&
      (lastRemindedAt == null || snoozedUntil.isAfter(lastRemindedAt))) {
    final snoozedAt = snoozedUntil.subtract(kUpdateReminderSnooze);
    if (!release.isAfter(snoozedAt)) {
      return !now.isBefore(snoozedUntil);
    }
  }

  var anchor = release;
  if (lastRemindedAt != null && lastRemindedAt.isAfter(anchor)) {
    anchor = lastRemindedAt;
  }
  return now.difference(anchor) >= kUpdateReminderInterval;
}

/// Device-local reminder timestamps.
///
/// Deliberately NOT part of SettingsState: writing them must not count
/// as a settings change (that timestamp drives sync last-writer-wins),
/// and they must never sync or be backed up — they describe this phone's
/// installed build, nothing else. The on/off choice itself does live in
/// settings (`updateReminderEnabled`, default on).
class UpdateReminderStore {
  UpdateReminderStore._();

  static const String lastRemindedKey = 'update_reminder_last_reminded_ms';
  static const String snoozedUntilKey = 'update_reminder_snoozed_until_ms';

  static Future<({DateTime? lastRemindedAt, DateTime? snoozedUntil})>
  load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (
        lastRemindedAt: _at(prefs.getInt(lastRemindedKey)),
        snoozedUntil: _at(prefs.getInt(snoozedUntilKey)),
      );
    } catch (_) {
      return (lastRemindedAt: null, snoozedUntil: null);
    }
  }

  /// Records that the reminder was shown, so it does not reappear on
  /// every launch. Call before showing it: a crash or a kill while it is
  /// on screen must not turn into a reminder on the next launch too.
  static Future<void> markReminded(DateTime now) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(lastRemindedKey, now.millisecondsSinceEpoch);
    } catch (_) {}
  }

  /// "Remind me later": due again after [kUpdateReminderSnooze].
  static Future<void> snooze(DateTime now) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(
        snoozedUntilKey,
        now.add(kUpdateReminderSnooze).millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  static DateTime? _at(int? ms) =>
      ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
}
