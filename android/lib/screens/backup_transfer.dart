import 'package:flutter/material.dart';

import '../services/app_language.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/settings_json.dart';
import '../services/backup_service.dart';
import '../services/data_store.dart';
import '../services/platform_service.dart';
import '../services/profiles.dart';
import '../state/browser_provider.dart';
import '../state/settings_provider.dart';
import '../state/site_shield_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';
import 'vault_transfer.dart';

/// Encrypted local backup/restore UI.
/// One passphrase-locked file, no account, no server. Reuses the vault
/// passphrase dialog and native vaultExport/vaultImport channel.
/// Restore always previews counts and lets the user choose sections;
/// apply snapshots every selected section first and rolls back to the
/// exact snapshot on any failure. The vault is never included —
/// logins keep their own encrypted export.

bool _backupBusy = false;

Future<void> exportBackup(BuildContext context, WidgetRef ref) async {
  if (_backupBusy) return;
  _backupBusy = true;
  try {
    await _exportBackup(context, ref);
  } finally {
    _backupBusy = false;
  }
}

Future<void> restoreBackup(BuildContext context, WidgetRef ref) async {
  if (_backupBusy) return;
  _backupBusy = true;
  try {
    await _restoreBackup(context, ref);
  } finally {
    _backupBusy = false;
  }
}

/// An encrypted backup ready to write or upload: file [name] plus the
/// native vaultExport envelope [text]. Never plaintext.
class EncryptedBackupFile {
  final String name;
  final String text;
  const EncryptedBackupFile(this.name, this.text);
}

/// Shared by the local file backup and NAS (WebDAV) backup: asks what to
/// include, asks for the passphrase, builds the envelope, warns about
/// trimming, and encrypts via native vaultExport. Null = cancelled or
/// failed (already toasted). Callers must serialise calls (the local
/// flow uses the busy guard above; the NAS screen has its own).
Future<EncryptedBackupFile?> prepareEncryptedBackup(
  BuildContext context,
  WidgetRef ref, {
  String Function(DateTime now)? nameFor,
}) async {
  var includeHistory = false;
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text('Back up Oxide'.tr, style: OxideTypography.screenHeader),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'One encrypted file with bookmarks, speed dials, tab groups, reading list, site shield exceptions and settings. No account, no server.\n\nSaved logins are not included — use Export Logins for those. Tor bridges, download folder and custom search/filter addresses stay on this phone.'
                  .tr,
              style: OxideTypography.settingSubtitle,
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: includeHistory,
              onChanged: (v) => setLocal(() => includeHistory = v ?? false),
              title: Text(
                'Include history'.tr,
                style: OxideTypography.settingTitle,
              ),
              subtitle: Text(
                'Off by default. History is sensitive.'.tr,
                style: OxideTypography.settingSubtitle,
              ),
            ),
          ],
        ),
        actions: [
          dialogCancelButton(ctx),
          dialogActionButton('Continue', () => Navigator.pop(ctx, true)),
        ],
      ),
    ),
  );
  if (go != true || !context.mounted) return null;

  final pass = await askPassphrase(
    context,
    title: 'Encrypt backup',
    confirm: true,
  );
  if (pass == null || !context.mounted) return null;

  final settings = ref.read(settingsProvider);
  final reading = await DataStore.readingList();
  final build = BackupService.build(
    bookmarks: await DataStore.bookmarks(),
    history: includeHistory ? await DataStore.history() : const [],
    includeHistory: includeHistory,
    speedDials: await DataStore.speedDials(),
    tabGroups: await DataStore.tabGroups(),
    readingList: [for (final r in reading) r.toJson()],
    siteShieldOff: (await DataStore.siteShieldOff()).toList(),
    settings: settings.toJson(),
    now: DateTime.now().millisecondsSinceEpoch,
  );
  if (!context.mounted) return null;
  if (!build.fits) {
    OxideToast.show(
      context,
      'Backup is too large for one file. Nothing was written.',
    );
    return null;
  }
  if (build.articleBodiesDropped > 0 || build.historyDropped > 0) {
    final trimmedText =
        build.articleBodiesDropped > 0 && build.historyDropped > 0
        ? 'To fit one file, this backup leaves out {0} reading-list article texts (links and titles are kept) and {1} oldest history entries. Nothing on this phone is deleted.'
              .trf([build.articleBodiesDropped, build.historyDropped])
        : build.articleBodiesDropped > 0
        ? 'To fit one file, this backup leaves out {0} reading-list article texts (links and titles are kept). Nothing on this phone is deleted.'
              .trf([build.articleBodiesDropped])
        : 'To fit one file, this backup leaves out {0} oldest history entries. Nothing on this phone is deleted.'
              .trf([build.historyDropped]);
    final proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text('Backup trimmed'.tr, style: OxideTypography.screenHeader),
        content: Text(trimmedText, style: OxideTypography.settingSubtitle),
        actions: [
          dialogCancelButton(ctx),
          dialogActionButton('Back up anyway', () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (proceed != true || !context.mounted) return null;
  }

  final enc = await PlatformService.instance.vaultExport(build.json, pass);
  if (enc['ok'] != true || enc['text'] is! String) {
    if (context.mounted) {
      OxideToast.show(context, 'Backup failed. Nothing was written.');
    }
    return null;
  }
  final now = DateTime.now();
  final stamp = now.toIso8601String().substring(0, 10);
  return EncryptedBackupFile(
    nameFor?.call(now) ?? 'oxide-backup-$stamp.oxidebackup',
    enc['text'] as String,
  );
}

Future<void> _exportBackup(BuildContext context, WidgetRef ref) async {
  final file = await prepareEncryptedBackup(context, ref);
  if (file == null || !context.mounted) return;
  final pick = await PlatformService.instance.pickDestination(
    'create',
    suggestedName: file.name,
    mimeType: 'application/octet-stream',
  );
  if (pick['ok'] != true || pick['uri'] is! String || !context.mounted) {
    return;
  }
  final res = await PlatformService.instance.writeTextToUri(
    pick['uri'] as String,
    file.text,
  );
  if (!context.mounted) return;
  OxideToast.show(
    context,
    res['ok'] == true
        ? 'Backup saved, encrypted. Keep the passphrase safe.'
        : 'Backup failed. Try another location.',
  );
}

Future<void> _restoreBackup(BuildContext context, WidgetRef ref) async {
  final pick = await PlatformService.instance.pickDestination('open');
  if (pick['ok'] != true || pick['uri'] is! String || !context.mounted) {
    return;
  }
  final read = await PlatformService.instance.readTextFromUri(
    pick['uri'] as String,
  );
  if (!context.mounted) return;
  if (read['ok'] != true || read['text'] is! String) {
    OxideToast.show(
      context,
      read['reason'] == 'too_large'
          ? 'That file is larger than 5 MB.'
          : 'Could not read that file.',
    );
    return;
  }
  await restoreEncryptedBackupText(context, ref, read['text'] as String);
}

/// Shared by local restore and NAS restore: passphrase, native
/// vaultImport, parse, preview-before-apply, snapshot/rollback apply.
/// Toasts the outcome; returns true only when a restore was applied.
Future<bool> restoreEncryptedBackupText(
  BuildContext context,
  WidgetRef ref,
  String encryptedText,
) async {
  final pass = await askPassphrase(
    context,
    title: 'Passphrase for this backup',
    confirm: false,
  );
  if (pass == null || !context.mounted) return false;
  final dec = await PlatformService.instance.vaultImport(encryptedText, pass);
  if (!context.mounted) return false;
  if (dec['ok'] != true || dec['text'] is! String) {
    OxideToast.show(
      context,
      'Wrong passphrase, or this is not an Oxide backup.',
    );
    return false;
  }
  final data = BackupService.parse(dec['text'] as String);
  if (data == null) {
    OxideToast.show(context, 'That backup file is damaged or too new.');
    return false;
  }
  if (data.isEmpty) {
    OxideToast.show(context, 'That backup has nothing to restore.');
    return false;
  }

  final burnOnExit = ref.read(settingsProvider).burnOnExit;
  final selection = await _previewRestore(context, data, burnOnExit);
  if (selection == null || !context.mounted) return false;

  final result = await applyBackup(ref, data, selection);
  if (!context.mounted) return result.ok;
  OxideToast.show(context, result.message);
  return result.ok;
}

/// Preview-before-apply: counts per section, user chooses. Null = cancel.
Future<BackupSelection?> _previewRestore(
  BuildContext context,
  BackupData data,
  bool burnOnExit,
) {
  var bookmarks = data.bookmarks?.isNotEmpty ?? false;
  var history = data.history?.isNotEmpty ?? false;
  var historyReplace = false;
  var dials = data.speedDials?.isNotEmpty ?? false;
  var groups = (data.tabGroups?.isNotEmpty ?? false) && !burnOnExit;
  var reading = data.readingList?.isNotEmpty ?? false;
  var shieldOff = data.siteShieldOff?.isNotEmpty ?? false;
  var settings = data.settings?.isNotEmpty ?? false;
  final date = DateTime.fromMillisecondsSinceEpoch(data.exportedAt);
  final stamp =
      '${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  return showDialog<BackupSelection>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        Widget row(
          String title,
          int? count,
          bool value,
          ValueChanged<bool> onChanged, {
          String? subtitle,
        }) {
          if (count == null) return const SizedBox.shrink();
          return CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            dense: true,
            value: value,
            onChanged: count == 0
                ? null
                : (v) => setLocal(() => onChanged(v ?? false)),
            title: Text(
              '{0} ({1})'.trf([title.tr, count]),
              style: OxideTypography.settingTitle.copyWith(
                color: count == 0
                    ? OxideColors.textMuted
                    : OxideColors.textPrimary,
              ),
            ),
            subtitle: subtitle == null
                ? null
                : Text(subtitle.tr, style: OxideTypography.settingSubtitle),
          );
        }

        return AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: oxideDialogShape,
          title: Text(
            'Restore backup from {0}?'.trf([stamp]),
            style: OxideTypography.screenHeader,
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Bookmarks, dials, groups and reading list merge with what is here — nothing is deleted. Settings replace the matching options on this phone.'
                      .tr,
                  style: OxideTypography.settingSubtitle,
                ),
                row(
                  'Bookmarks',
                  data.bookmarks?.length,
                  bookmarks,
                  (v) => bookmarks = v,
                ),
                row(
                  'History',
                  data.history?.length,
                  history,
                  (v) => history = v,
                ),
                if (history && (data.history?.isNotEmpty ?? false))
                  Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      dense: true,
                      value: historyReplace,
                      onChanged: (v) =>
                          setLocal(() => historyReplace = v ?? false),
                      title: Text(
                        'Replace history instead of merging'.tr,
                        style: OxideTypography.settingTitle,
                      ),
                      subtitle: Text(
                        'Deletes current history. Off = merge, nothing deleted.'
                            .tr,
                        style: OxideTypography.settingSubtitle,
                      ),
                    ),
                  ),
                row(
                  'Speed dials',
                  data.speedDials?.length,
                  dials,
                  (v) => dials = v,
                ),
                row(
                  'Tab groups',
                  data.tabGroups?.length,
                  groups,
                  (v) => groups = v,
                  subtitle: burnOnExit
                      ? 'Unavailable while Burn Session on Exit is on.'
                      : null,
                ),
                row(
                  'Reading list',
                  data.readingList?.length,
                  reading,
                  (v) => reading = v,
                ),
                row(
                  'Site shield exceptions',
                  data.siteShieldOff?.length,
                  shieldOff,
                  (v) => shieldOff = v,
                  subtitle: 'Sites where shields were turned off.',
                ),
                row(
                  'Settings',
                  data.settings?.length,
                  settings,
                  (v) => settings = v,
                ),
              ],
            ),
          ),
          actions: [
            dialogCancelButton(ctx),
            dialogActionButton(
              'Restore',
              () => Navigator.pop(
                ctx,
                BackupSelection(
                  bookmarks: bookmarks,
                  history: history,
                  historyReplace: historyReplace,
                  speedDials: dials,
                  tabGroups: groups,
                  readingList: reading,
                  siteShieldOff: shieldOff,
                  settings: settings,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class BackupApplyResult {
  final bool ok;
  final bool rolledBack;
  final String message;
  const BackupApplyResult(this.ok, this.rolledBack, this.message);
}

/// Applies a previewed restore with snapshot + rollback.
/// Safeguards: every selected section is snapshot first with a checked
/// read — if current data cannot be read, nothing is applied. Merges
/// run under DataStore key locks. Any failure rolls touched sections
/// back to the exact snapshot (settings included) and says so; if
/// rollback itself fails, the message says restore was partial.
Future<BackupApplyResult> applyBackup(
  WidgetRef ref,
  BackupData data,
  BackupSelection sel,
) async {
  final settingsNotifier = ref.read(settingsProvider.notifier);
  final browserNotifier = ref.read(browserProvider.notifier);
  // Restore acts on the active profile only; a switch mid-restore
  // stops it before anything lands in the other profile.
  final profileId = Profiles.cachedActiveId ?? Profiles.defaultId;
  bool profileChanged() =>
      Profiles.switchInFlight ||
      (Profiles.cachedActiveId ?? Profiles.defaultId) != profileId;
  if (profileChanged()) {
    return const BackupApplyResult(
      false,
      false,
      'Restore stopped: the profile changed. Nothing was changed.',
    );
  }

  final sections = <String, bool>{
    'bookmarks': sel.bookmarks && data.bookmarks != null,
    'history': sel.history && data.history != null,
    'speedDials': sel.speedDials && data.speedDials != null,
    'tabGroups': sel.tabGroups && data.tabGroups != null,
    'readingList': sel.readingList && data.readingList != null,
  };
  final snapshots = <String, List<Map<String, dynamic>>>{};
  for (final e in sections.entries) {
    if (!e.value) continue;
    final snap = await DataStore.backupSection(e.key);
    if (!snap.ok) {
      return const BackupApplyResult(
        false,
        false,
        'Restore stopped: current data could not be read safely. '
        'Nothing was changed.',
      );
    }
    snapshots[e.key] = snap.items;
  }
  final shieldSnapshot = await DataStore.siteShieldOff();
  final settingsSnapshot = ref.read(settingsProvider).toJson();
  final settingsAtSnapshot = await settingsNotifier.localChangedAt();

  final touched = <String>{};
  var shieldTouched = false;
  var settingsTouched = false;
  var addedTotal = 0;

  Future<void> verifyPresent(
    String section,
    List<Map<String, dynamic>> incoming,
  ) async {
    if (incoming.isEmpty) return;
    final after = await DataStore.backupSection(section);
    final urls = after.items.map((e) => '${e['url']}').toSet();
    final missing = incoming.where((e) => !urls.contains('${e['url']}'));
    if (!after.ok || missing.isNotEmpty) {
      throw StateError('$section write did not persist');
    }
  }

  try {
    if (profileChanged()) throw StateError('profile_switched');
    if (profileChanged()) throw StateError('profile_switched');
    if (sections['bookmarks']!) {
      touched.add('bookmarks');
      addedTotal += await DataStore.mergeBookmarks(data.bookmarks!);
      await verifyPresent('bookmarks', data.bookmarks!);
    }
    if (profileChanged()) throw StateError('profile_switched');
    if (sections['speedDials']!) {
      touched.add('speedDials');
      final merged = await DataStore.mergeSpeedDials(data.speedDials!);
      if (!merged.persisted) throw StateError('speedDials');
      addedTotal += merged.added;
      await browserNotifier.reloadSpeedDials();
    }
    if (profileChanged()) throw StateError('profile_switched');
    if (sections['readingList']!) {
      touched.add('readingList');
      final merged = await DataStore.mergeReadingBackup(data.readingList!);
      if (!merged.persisted) throw StateError('readingList');
      addedTotal += merged.added;
    }
    if (profileChanged()) throw StateError('profile_switched');
    if (sections['tabGroups']!) {
      touched.add('tabGroups');
      final merged = await DataStore.mergeTabGroupsBackup(data.tabGroups!);
      if (!merged.persisted) throw StateError('tabGroups');
      addedTotal += merged.added;
      await browserNotifier.reloadTabGroups();
    }
    if (profileChanged()) throw StateError('profile_switched');
    if (sel.siteShieldOff && data.siteShieldOff != null) {
      shieldTouched = true;
      final union = {...shieldSnapshot, ...data.siteShieldOff!};
      if (!await DataStore.saveSiteShieldOff(union)) {
        throw StateError('siteShieldOff');
      }
      ref.read(siteShieldOffProvider.notifier).state = union;
      await PlatformService.instance.replaceSiteShield(union);
    }
    if (profileChanged()) throw StateError('profile_switched');
    if (sections['history']!) {
      touched.add('history');
      if (sel.historyReplace) {
        if (!await DataStore.replaceBackupSection('history', data.history!)) {
          throw StateError('history');
        }
        addedTotal += data.history!.length;
      } else {
        final merged = await DataStore.mergeHistoryBackup(data.history!);
        if (!merged.persisted) throw StateError('history');
        addedTotal += merged.added;
      }
    }
    if (profileChanged()) throw StateError('profile_switched');
    if (sel.settings && data.settings != null && data.settings!.isNotEmpty) {
      settingsTouched = true;
      await settingsNotifier.applyBackupSettings(data.settings!);
    }
    return BackupApplyResult(
      true,
      false,
      'Backup restored. $addedTotal new items added'
      '${settingsTouched ? ', settings applied' : ''}.',
    );
  } catch (_) {
    // If the profile changed mid-restore, rolling back would write
    // the snapshot into the other profile: stop instead and say so.
    if (profileChanged()) {
      return const BackupApplyResult(
        false,
        false,
        'Restore stopped: the profile changed partway. '
        'Check bookmarks and history in both profiles.',
      );
    }
    var rollbackOk = true;
    for (final section in touched) {
      try {
        if (!await DataStore.replaceBackupSection(
          section,
          snapshots[section] ?? const [],
        )) {
          rollbackOk = false;
        }
      } catch (_) {
        rollbackOk = false;
      }
    }
    if (shieldTouched) {
      try {
        if (!await DataStore.saveSiteShieldOff(shieldSnapshot)) {
          rollbackOk = false;
        } else {
          ref.read(siteShieldOffProvider.notifier).state = shieldSnapshot;
          await PlatformService.instance.replaceSiteShield(shieldSnapshot);
        }
      } catch (_) {
        rollbackOk = false;
      }
    }
    if (settingsTouched) {
      try {
        await settingsNotifier.restoreBackupSettings(
          settingsSnapshot,
          settingsAtSnapshot,
        );
      } catch (_) {
        rollbackOk = false;
      }
    }
    try {
      await browserNotifier.reloadSpeedDials();
      await browserNotifier.reloadTabGroups();
    } catch (_) {}
    return BackupApplyResult(
      false,
      rollbackOk,
      rollbackOk
          ? 'Restore failed and was rolled back. Nothing was changed.'
          : 'Restore failed partway and rollback was incomplete. '
                'Check bookmarks and history.',
    );
  }
}
