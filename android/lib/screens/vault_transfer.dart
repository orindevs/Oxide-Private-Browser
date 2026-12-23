import 'package:flutter/material.dart';

import '../services/platform_service.dart';
import '../services/vault_csv.dart';
import '../services/vault_store.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/dialog_controllers.dart';
import '../widgets/settings_kit.dart';

/// Asks for a passphrase. Export asks twice; import asks once. Returns null on cancel.
Future<String?> askPassphrase(
  BuildContext context, {
  required String title,
  required bool confirm,
}) {
  // Created once here, not inside the builder, so a rebuild does not make new ones.
  final first = TextEditingController();
  final second = TextEditingController();
  final route = showDialog<String>(
    context: context,
    builder: (ctx) {
      String? error;
      return StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: oxideDialogShape,
          title: Text(title, style: OxideTypography.screenHeader),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: first,
                obscureText: true,
                autofocus: true,
                style: TextStyle(
                  color: OxideColors.textPrimary,
                  fontFamily: OxideTypography.ui,
                  fontSize: 14,
                ),
                decoration: dialogDeco('Passphrase (8 or more characters)'),
              ),
              if (confirm) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: second,
                  obscureText: true,
                  style: TextStyle(
                    color: OxideColors.textPrimary,
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                  ),
                  decoration: dialogDeco('Repeat passphrase'),
                ),
              ],
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: OxideColors.statusBurn,
                      fontSize: 13,
                    ),
                  ),
                ),
              if (confirm)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Keep this passphrase safe. Without it the export cannot be opened, and Oxide cannot recover it.',
                    style: OxideTypography.settingSubtitle,
                  ),
                ),
            ],
          ),
          actions: [
            dialogCancelButton(ctx),
            dialogActionButton('Continue', () {
              final a = first.text;
              if (a.length < VaultLimits.minPassphrase) {
                setLocal(
                  () => error =
                      'Use at least ${VaultLimits.minPassphrase} characters.',
                );
                return;
              }
              if (confirm && a != second.text) {
                setLocal(() => error = 'The two passphrases do not match.');
                return;
              }
              Navigator.pop(ctx, a);
            }),
          ],
        ),
      );
    },
  );
  disposeWhenDone(route, [first, second]);
  return route;
}

/// Shared with the native side (VaultTransfer.MIN_PASSPHRASE).
class VaultLimits {
  VaultLimits._();
  static const int minPassphrase = 8;
}

/// One transfer at a time. Set synchronously, before any await or picker, so a
/// double-tap cannot stack biometric prompts, passphrase dialogs, or file pickers.
bool _transferBusy = false;

/// Wrapper: runs one transfer, then always locks the vault. These flows unlock
/// (directly or via importRows) but have no idle timer of their own, so without this the
/// decrypted logins stayed in memory, openable with no biometric check, for the rest of the
/// process. Locking is unconditional (even on cancel/failure, and even if the vault was
/// already unlocked): privacy-preserving, at the cost of one extra unlock afterwards.
Future<void> _runTransfer(
  BuildContext context,
  Future<void> Function(BuildContext) flow,
) async {
  if (_transferBusy) return;
  _transferBusy = true;
  try {
    await flow(context);
  } finally {
    _transferBusy = false;
    VaultStore.instance.lock();
  }
}

/// Export every saved login as one passphrase-encrypted file. Needs one unlock.
Future<void> exportVault(BuildContext context) =>
    _runTransfer(context, _exportVault);

Future<void> _exportVault(BuildContext context) async {
  final store = VaultStore.instance;
  final unlockErr = await store.ensureUnlocked();
  if (!context.mounted) return;
  if (unlockErr != null) {
    OxideToast.show(context, 'Could not open the vault. Nothing was exported.');
    return;
  }
  if (store.entries.isEmpty) {
    OxideToast.show(context, 'No saved logins to export.');
    return;
  }
  final pass = await askPassphrase(
    context,
    title: 'Encrypt export',
    confirm: true,
  );
  if (pass == null || !context.mounted) return;
  final stamp = DateTime.now().toIso8601String().substring(0, 10);
  final pick = await PlatformService.instance.pickDestination(
    'create',
    suggestedName: 'oxide-logins-$stamp.oxidevault',
    mimeType: 'application/octet-stream',
  );
  if (pick['ok'] != true || pick['uri'] is! String || !context.mounted) return;
  final enc = await PlatformService.instance.vaultExport(
    VaultCsv.encode(store.entries),
    pass,
  );
  if (enc['ok'] != true || enc['text'] is! String) {
    if (context.mounted) {
      OxideToast.show(context, 'Export failed. Nothing was written.');
    }
    return;
  }
  final res = await PlatformService.instance.writeTextToUri(
    pick['uri'] as String,
    enc['text'] as String,
  );
  if (!context.mounted) return;
  OxideToast.show(
    context,
    res['ok'] == true
        ? 'Exported ${store.entries.length} logins, encrypted.'
        : 'Export failed. Try another location.',
  );
}

/// Import an encrypted export. Same site and user name: the saved password is replaced.
Future<void> importVault(BuildContext context) =>
    _runTransfer(context, _importVault);

Future<void> _importVault(BuildContext context) async {
  final pick = await PlatformService.instance.pickDestination('open');
  if (pick['ok'] != true || pick['uri'] is! String || !context.mounted) return;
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
  final pass = await askPassphrase(
    context,
    title: 'Passphrase for this file',
    confirm: false,
  );
  if (pass == null || !context.mounted) return;
  final dec = await PlatformService.instance.vaultImport(
    read['text'] as String,
    pass,
  );
  if (!context.mounted) return;
  if (dec['ok'] != true || dec['text'] is! String) {
    OxideToast.show(
      context,
      'Wrong passphrase, or this is not an Oxide login export.',
    );
    return;
  }
  final List<({String site, String username, String password})> rows;
  try {
    rows = VaultCsv.decode(dec['text'] as String);
  } on FormatException {
    OxideToast.show(context, 'The file does not contain a valid login list.');
    return;
  }
  final res = await VaultStore.instance.importRows(rows);
  if (!context.mounted) return;
  if (res.error != null) {
    OxideToast.show(context, 'Could not save the imported logins.');
    return;
  }
  OxideToast.show(
    context,
    'Imported ${res.added} new and updated ${res.updated} logins.',
  );
}

/// Imports logins from a plain CSV made by Chrome, Brave, Firefox, Bitwarden or Oxide.
/// A CSV is not encrypted, so the user is warned before picking the file and again after the import,
/// when Oxide tells them to delete it. Same site and user name: the saved password is replaced.
Future<void> importCsvLogins(BuildContext context) =>
    _runTransfer(context, _importCsvLogins);

Future<void> _importCsvLogins(BuildContext context) async {
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      title: Text('Import a plain CSV?', style: OxideTypography.screenHeader),
      content: Text(
        'A CSV file is not encrypted. Anyone who can open it can read every password in it. '
        'Import only a file you exported yourself, and delete it afterwards.',
        style: OxideTypography.settingSubtitle,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Choose file'),
        ),
      ],
    ),
  );
  if (go != true || !context.mounted) return;
  final pick = await PlatformService.instance.pickDestination(
    'open',
    mimeType: '*/*',
  );
  if (pick['ok'] != true || pick['uri'] is! String || !context.mounted) return;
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
  final VaultCsvImport parsed;
  try {
    parsed = VaultCsv.decodeImport(read['text'] as String);
  } on FormatException catch (e) {
    OxideToast.show(
      context,
      e.message == 'too_many'
          ? 'That file has more than ${VaultCsv.maxRows} logins.'
          : 'This CSV is not from Chrome, Brave, Firefox, Bitwarden or Oxide.',
    );
    return;
  }
  if (parsed.rows.isEmpty) {
    OxideToast.show(
      context,
      'No logins with a web address and a password were found.',
    );
    return;
  }
  final res = await VaultStore.instance.importRows(parsed.rows);
  if (!context.mounted) return;
  if (res.error != null) {
    OxideToast.show(
      context,
      'Could not save the imported logins. ${vaultErrorText(res.error!)}',
    );
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      title: Text('Delete the CSV file', style: OxideTypography.screenHeader),
      content: Text(
        'Imported ${res.added} new and updated ${res.updated} logins from ${parsed.formatLabel}'
        '${parsed.skipped > 0 ? '. ${parsed.skipped} rows were not logins and were skipped' : ''}.\n\n'
        'The CSV file still holds every password in plain text. Open Files, find it (often in Downloads), '
        'and delete it now. Empty the Trash too if your phone has one.',
        style: OxideTypography.settingSubtitle,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
