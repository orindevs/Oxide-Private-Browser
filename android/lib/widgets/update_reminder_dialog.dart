// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'package:flutter/material.dart';

import '../services/app_language.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

/// What the user chose in the update dialog. Dismissing it (Back /
/// tapping outside) returns null from [showUpdateReminderDialog]: the
/// system notification stays in the shade as the persistent way back.
enum UpdateReminderChoice { updateNow, remindLater, turnOff }

/// Which update situation the dialog explains.
enum UpdateDialogKind {
  /// Google Play reports a newer Oxide is available for this user.
  available,

  /// The update is downloaded; restart installs it.
  downloaded,

  /// Monthly calendar fallback (non-Play installs): never claims an
  /// update exists, only that a month has passed.
  monthly,
}

Future<UpdateReminderChoice?> showUpdateReminderDialog(
  BuildContext context, {
  UpdateDialogKind kind = UpdateDialogKind.monthly,
}) {
  return showDialog<UpdateReminderChoice>(
    context: context,
    builder: (ctx) => UpdateReminderDialog(kind: kind),
  );
}

class UpdateReminderDialog extends StatelessWidget {
  const UpdateReminderDialog({super.key, this.kind = UpdateDialogKind.monthly});

  final UpdateDialogKind kind;

  String get _title => switch (kind) {
    UpdateDialogKind.available => 'Oxide update available',
    UpdateDialogKind.downloaded => 'Update downloaded',
    UpdateDialogKind.monthly => 'Time to check for an Oxide update',
  };

  String get _body => switch (kind) {
    UpdateDialogKind.available =>
      'A newer version of Oxide is ready on Google Play. Update now and it downloads in the background while you keep browsing.',
    UpdateDialogKind.downloaded =>
      'The new version is downloaded. Restart Oxide to finish installing it.',
    UpdateDialogKind.monthly =>
      'Oxide gets security updates about once a month. Open Google Play to see if a newer version is ready for you.',
  };

  String get _primaryLabel => switch (kind) {
    UpdateDialogKind.downloaded => 'Restart to install',
    _ => 'Update now',
  };

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: OxideColors.accentTint,
              shape: BoxShape.circle,
            ),
            child: OxideIcon(
              'shield_check',
              size: 20,
              color: OxideColors.accentPrimary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(_title.tr, style: OxideTypography.screenHeader),
          ),
        ],
      ),
      content: Text(_body.tr, style: OxideTypography.settingSubtitle),
      // Stacked full-width actions: three side-by-side buttons overflow
      // in the longer translations (German especially).
      actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
      actions: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              onPressed: () =>
                  Navigator.pop(context, UpdateReminderChoice.updateNow),
              child: Text(_primaryLabel.tr),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () =>
                  Navigator.pop(context, UpdateReminderChoice.remindLater),
              child: Text('Remind me later'.tr),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.pop(context, UpdateReminderChoice.turnOff),
              child: Text('Turn off reminders'.tr),
            ),
          ],
        ),
      ],
    );
  }
}
