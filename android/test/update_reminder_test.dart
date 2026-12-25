// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/services/app_language.dart';
import 'package:oxide_browser/services/update_reminder.dart';
import 'package:oxide_browser/widgets/update_reminder_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final release = DateTime.utc(2026, 12, 24);
  DateTime daysAfter(int days) => release.add(Duration(days: days));

  bool due({
    bool enabled = true,
    required DateTime now,
    DateTime? releaseDate,
    DateTime? lastRemindedAt,
    DateTime? snoozedUntil,
  }) => updateReminderDue(
    enabled: enabled,
    now: now,
    releaseDate: releaseDate ?? release,
    lastRemindedAt: lastRemindedAt,
    snoozedUntil: snoozedUntil,
  );

  group('updateReminderDue', () {
    test('fresh build is not due', () {
      expect(due(now: daysAfter(0)), isFalse);
      expect(due(now: daysAfter(29)), isFalse);
    });

    test('month-old build never reminded is due', () {
      expect(due(now: daysAfter(30)), isTrue);
      expect(due(now: daysAfter(90)), isTrue);
    });

    test('disabled is never due', () {
      expect(due(enabled: false, now: daysAfter(365)), isFalse);
      expect(
        due(
          enabled: false,
          now: daysAfter(365),
          snoozedUntil: daysAfter(40),
          lastRemindedAt: daysAfter(33),
        ),
        isFalse,
      );
    });

    test('recent reminder suppresses, month-old reminder is due again', () {
      final reminded = daysAfter(31);
      expect(due(now: daysAfter(32), lastRemindedAt: reminded), isFalse);
      expect(due(now: daysAfter(60), lastRemindedAt: reminded), isFalse);
      expect(due(now: daysAfter(61), lastRemindedAt: reminded), isTrue);
    });

    test('updating resets the clock to the new release date', () {
      // Reminded long ago on the old build; this build is 2 days old.
      expect(due(now: daysAfter(2), lastRemindedAt: daysAfter(-60)), isFalse);
      expect(due(now: daysAfter(30), lastRemindedAt: daysAfter(-60)), isTrue);
    });

    test('snooze blocks for 7 days, then is due', () {
      final reminded = daysAfter(31);
      final snoozedUntil = reminded.add(kUpdateReminderSnooze);
      expect(
        due(
          now: daysAfter(37),
          lastRemindedAt: reminded,
          snoozedUntil: snoozedUntil,
        ),
        isFalse,
      );
      expect(
        due(
          now: snoozedUntil,
          lastRemindedAt: reminded,
          snoozedUntil: snoozedUntil,
        ),
        isTrue,
      );
    });

    test('snooze from before an update does not fire on the new build', () {
      // Snoozed on the old build (until 3 days after this release),
      // then updated: the new build's own month decides.
      final reminded = daysAfter(-4);
      final snoozedUntil = daysAfter(3);
      expect(
        due(
          now: daysAfter(4),
          lastRemindedAt: reminded,
          snoozedUntil: snoozedUntil,
        ),
        isFalse,
      );
      expect(
        due(
          now: daysAfter(30),
          lastRemindedAt: reminded,
          snoozedUntil: snoozedUntil,
        ),
        isTrue,
      );
    });

    test('stale snooze behind a newer reminder is ignored', () {
      final reminded = daysAfter(40);
      expect(
        due(
          now: daysAfter(45),
          lastRemindedAt: reminded,
          snoozedUntil: daysAfter(38),
        ),
        isFalse,
      );
    });

    test('future timestamps (clock moved back) are not due', () {
      expect(due(now: daysAfter(-10)), isFalse);
      expect(due(now: daysAfter(40), lastRemindedAt: daysAfter(50)), isFalse);
    });

    test('embedded release date is the current build, Play URL is Oxide', () {
      expect(kOxideReleaseDate, DateTime.utc(2026, 12, 24));
      expect(
        kOxidePlayStoreUrl,
        'https://play.google.com/store/apps/details?id=com.oxide.orin',
      );
    });
  });

  group('UpdateReminderStore', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('markReminded and snooze round-trip', () async {
      final empty = await UpdateReminderStore.load();
      expect(empty.lastRemindedAt, isNull);
      expect(empty.snoozedUntil, isNull);

      final now = DateTime(2027, 1, 24, 10);
      await UpdateReminderStore.markReminded(now);
      await UpdateReminderStore.snooze(now);
      final loaded = await UpdateReminderStore.load();
      expect(loaded.lastRemindedAt, now);
      expect(loaded.snoozedUntil, now.add(kUpdateReminderSnooze));
    });
  });

  group('settings', () {
    test('reminder defaults on, persists, legacy payload defaults on', () {
      const s = SettingsState();
      expect(s.updateReminderEnabled, isTrue);
      final off = settingsStateFromJson(
        s.copyWith(updateReminderEnabled: false).toJson(),
        const SettingsState(),
      );
      expect(off.updateReminderEnabled, isFalse);
      // Payloads from before the setting existed have no key: on.
      final legacy = settingsStateFromJson({}, const SettingsState());
      expect(legacy.updateReminderEnabled, isTrue);
    });
  });

  group('strings', () {
    tearDown(() => AppStrings.current = AppLanguage.english);

    test('reminder strings translate in all five languages', () {
      const keys = [
        'Automatic update notifications',
        'Checks Google Play about once a day and notifies you when a newer Oxide is ready. Tap the notification to update inside Oxide.',
        'Check for updates',
        'Checks Google Play now',
        'Oxide update available',
        'Update downloaded',
        'Restart to install',
        'Oxide is up to date.',
        'Time to check for an Oxide update',
        'Update now',
        'Remind me later',
        'Turn off reminders',
      ];
      for (final lang in AppLanguage.values.skip(1)) {
        AppStrings.current = lang;
        for (final key in keys) {
          expect(key.tr, isNot(key), reason: '${lang.name}: $key');
          expect(key.tr.trim(), isNotEmpty);
        }
      }
    });
  });

  group('dialog', () {
    Future<UpdateReminderChoice?> pumpAndTap(
      WidgetTester tester,
      String label,
    ) async {
      UpdateReminderChoice? result;
      var completed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    result = await showUpdateReminderDialog(context);
                    completed = true;
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Time to check for an Oxide update'), findsOneWidget);
      expect(find.text('Update now'), findsOneWidget);
      expect(find.text('Remind me later'), findsOneWidget);
      expect(find.text('Turn off reminders'), findsOneWidget);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(completed, isTrue);
      return result;
    }

    testWidgets('Update now', (tester) async {
      expect(
        await pumpAndTap(tester, 'Update now'),
        UpdateReminderChoice.updateNow,
      );
    });

    testWidgets('Remind me later', (tester) async {
      expect(
        await pumpAndTap(tester, 'Remind me later'),
        UpdateReminderChoice.remindLater,
      );
    });

    testWidgets('Turn off reminders', (tester) async {
      expect(
        await pumpAndTap(tester, 'Turn off reminders'),
        UpdateReminderChoice.turnOff,
      );
    });

    testWidgets('Play update available dialog', (tester) async {
      UpdateReminderChoice? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    result = await showUpdateReminderDialog(
                      context,
                      kind: UpdateDialogKind.available,
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Oxide update available'), findsOneWidget);
      expect(find.text('Update now'), findsOneWidget);
      await tester.tap(find.text('Update now'));
      await tester.pumpAndSettle();
      expect(result, UpdateReminderChoice.updateNow);
    });

    testWidgets('Downloaded update dialog offers restart', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: UpdateReminderDialog(kind: UpdateDialogKind.downloaded),
          ),
        ),
      );
      expect(find.text('Update downloaded'), findsOneWidget);
      expect(find.text('Restart to install'), findsOneWidget);
    });
  });
}
