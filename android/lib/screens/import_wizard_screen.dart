import 'package:flutter/material.dart';

import '../services/app_language.dart';

import '../services/bookmark_io.dart';
import '../services/data_store.dart';
import '../services/platform_service.dart';
import '../services/vault_csv.dart';
import '../services/vault_store.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

/// Import wizard: one guided place to bring bookmarks
/// and passwords over from another browser, over the existing parsers
/// ([BookmarkIo.parse], [VaultCsv.decodeImport]) with a preview before
/// anything is applied. History has no file export in any major browser,
/// so the wizard says so honestly instead of pretending.
/// File picking/reading and the two merges are injectable so widget tests
/// can drive the whole flow without a device.
class ImportWizardScreen extends StatefulWidget {
  const ImportWizardScreen({
    super.key,
    this.pickFileText,
    this.existingBookmarks,
    this.mergeBookmarks,
    this.importLogins,
  });

  /// Returns the picked file's text, or null when cancelled/unreadable.
  /// [onError] receives a user-facing message for unreadable files.
  final Future<String?> Function(void Function(String message) onError)?
  pickFileText;
  final Future<List<Map<String, dynamic>>> Function()? existingBookmarks;
  final Future<int> Function(List<Map<String, dynamic>> items)? mergeBookmarks;
  final Future<({int added, int updated, String? error})> Function(
    List<({String site, String username, String password})> rows,
  )?
  importLogins;

  @override
  State<ImportWizardScreen> createState() => _ImportWizardScreenState();
}

enum _Source { brave, chrome, firefox, other }

extension on _Source {
  String get label => switch (this) {
    _Source.brave => 'Brave',
    _Source.chrome => 'Chrome',
    _Source.firefox => 'Firefox',
    _Source.other => 'Other browser',
  };

  String get bookmarkSteps => switch (this) {
    _Source.brave =>
      'In Brave: menu → Bookmarks → ⋮ → Export bookmarks. '
          'Save the HTML file, then choose it here.',
    _Source.chrome =>
      'In Chrome: menu → Bookmarks → Bookmark manager → ⋮ → '
          'Export bookmarks. Save the HTML file, then choose it here.',
    _Source.firefox =>
      'In Firefox: menu → Bookmarks → Manage bookmarks → '
          'Import and Backup → Export Bookmarks to HTML. '
          'Save the file, then choose it here.',
    _Source.other =>
      'Export your bookmarks as an HTML file from your browser '
          '(usually under Bookmarks → Export), then choose it here.',
  };

  String get passwordSteps => switch (this) {
    _Source.brave =>
      'In Brave: Settings → Autofill → Password Manager → '
          'Settings → Export passwords. You get a CSV file.',
    _Source.chrome =>
      'In Chrome: Settings → Autofill → Google Password Manager → '
          'Settings → Export passwords. You get a CSV file.',
    _Source.firefox =>
      'In Firefox: menu → Passwords → ⋯ → Export Passwords. '
          'You get a CSV file.',
    _Source.other =>
      'Export your passwords as a CSV file from your browser or '
          'password manager (Chrome, Brave, Firefox and Bitwarden '
          'layouts are recognised).',
  };
}

class _ImportWizardScreenState extends State<ImportWizardScreen> {
  _Source _source = _Source.brave;
  bool _busy = false;

  // Bookmark preview state.
  List<Map<String, dynamic>>? _bookmarkPreview;
  int _bookmarkDuplicates = 0;
  String? _bookmarksDone;

  // Password preview state.
  VaultCsvImport? _passwordPreview;
  String? _passwordsDone;

  Future<String?> _pickText() async {
    if (widget.pickFileText != null) {
      return widget.pickFileText!((m) => OxideToast.show(context, m));
    }
    final pick = await PlatformService.instance.pickDestination(
      'open',
      mimeType: '*/*',
    );
    if (pick['ok'] != true || pick['uri'] is! String || !mounted) {
      return null;
    }
    final read = await PlatformService.instance.readTextFromUri(
      pick['uri'] as String,
    );
    if (!mounted) return null;
    if (read['ok'] != true || read['text'] is! String) {
      OxideToast.show(
        context,
        read['reason'] == 'too_large'
            ? 'That file is larger than 5 MB.'
            : 'Could not read that file.',
      );
      return null;
    }
    return read['text'] as String;
  }

  Future<void> _chooseBookmarks() async {
    setState(() => _busy = true);
    try {
      final text = await _pickText();
      if (text == null || !mounted) return;
      final parsed = BookmarkIo.parse(text);
      if (parsed.isEmpty) {
        OxideToast.show(
          context,
          'No bookmarks found in that file. '
          'Choose the HTML file your browser exported.',
        );
        return;
      }
      final existing =
          await (widget.existingBookmarks ?? DataStore.bookmarks)();
      if (!mounted) return;
      final known = existing.map((e) => '${e['url'] ?? ''}').toSet();
      setState(() {
        _bookmarkPreview = parsed;
        _bookmarkDuplicates = parsed
            .where((b) => known.contains(b['url']))
            .length;
        _bookmarksDone = null;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyBookmarks() async {
    final preview = _bookmarkPreview;
    if (preview == null) return;
    setState(() => _busy = true);
    try {
      final added = await (widget.mergeBookmarks ?? DataStore.mergeBookmarks)(
        preview,
      );
      if (!mounted) return;
      setState(() {
        _bookmarksDone =
            'Imported $added new bookmark${added == 1 ? '' : 's'}'
            '${_bookmarkDuplicates > 0 ? ', skipped $_bookmarkDuplicates already in Oxide' : ''}.';
        _bookmarkPreview = null;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choosePasswords() async {
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text(
          'Import a plain CSV?'.tr,
          style: OxideTypography.screenHeader,
        ),
        content: Text(
          'A CSV file is not encrypted. Anyone who can open it can read every password in it. Import only a file you exported yourself, and delete it afterwards.'
              .tr,
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          dialogCancelButton(ctx),
          dialogActionButton('Choose file', () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (go != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final text = await _pickText();
      if (text == null || !mounted) return;
      final VaultCsvImport parsed;
      try {
        parsed = VaultCsv.decodeImport(text);
      } on FormatException catch (e) {
        OxideToast.show(
          context,
          e.message == 'too_many'
              ? 'That file has more than ${VaultCsv.maxRows} logins.'
              : 'This CSV is not from Chrome, Brave, Firefox, '
                    'Bitwarden or Oxide.',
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
      setState(() {
        _passwordPreview = parsed;
        _passwordsDone = null;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyPasswords() async {
    final preview = _passwordPreview;
    if (preview == null) return;
    setState(() => _busy = true);
    try {
      final res = await (widget.importLogins ?? VaultStore.instance.importRows)(
        preview.rows,
      );
      if (!mounted) return;
      if (res.error != null) {
        OxideToast.show(context, 'Could not save the imported logins.');
        return;
      }
      setState(() {
        _passwordsDone =
            'Imported ${res.added} new and updated ${res.updated} '
            'logins from ${preview.formatLabel}. '
            'Now delete the CSV file — it still holds every password '
            'in plain text.';
        _passwordPreview = null;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: 'Import from another browser',
      subtitle:
          'Everything is read on this phone. Nothing is uploaded, '
          'and nothing is applied until you confirm the preview.',
      children: [
        const GroupLabel('Coming from'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [for (final s in _Source.values) _sourceChip(s)],
        ),
        const SizedBox(height: 16),
        _card(
          icon: 'bookmark',
          title: 'Bookmarks',
          steps: _source.bookmarkSteps,
          done: _bookmarksDone,
          preview: _bookmarkPreview == null ? null : _bookmarkPreviewText(),
          chooseLabel: 'Choose bookmarks file',
          onChoose: _chooseBookmarks,
          applyLabel: 'Import bookmarks',
          onApply: _bookmarkPreview == null ? null : _applyBookmarks,
        ),
        const SizedBox(height: 14),
        _card(
          icon: 'key',
          title: 'Passwords',
          steps: _source.passwordSteps,
          done: _passwordsDone,
          preview: _passwordPreview == null
              ? null
              : '${_passwordPreview!.rows.length} logins found '
                    '(${_passwordPreview!.formatLabel})'
                    '${_passwordPreview!.skipped > 0 ? ', ${_passwordPreview!.skipped} rows skipped' : ''}. '
                    'Existing logins for the same site and username '
                    'will be updated.',
          chooseLabel: 'Choose passwords CSV',
          onChoose: _choosePasswords,
          applyLabel: 'Import passwords',
          onApply: _passwordPreview == null ? null : _applyPasswords,
        ),
        const SizedBox(height: 14),
        _card(
          icon: 'history',
          title: 'History',
          steps:
              'Browsers do not export history as a file, so there '
              'is nothing to import here. Your bookmarks cover the '
              'pages that matter, and Oxide builds its own history '
              'as you browse — on this phone only.',
          done: null,
          preview: null,
          chooseLabel: null,
          onChoose: null,
          applyLabel: null,
          onApply: null,
        ),
      ],
    );
  }

  /// Source picker pill, matching the tab-grid mode pills / group chip:
  /// accent tint + accent border when selected, card surface otherwise.
  Widget _sourceChip(_Source s) {
    final selected = _source == s;
    return Semantics(
      button: true,
      selected: selected,
      label: s.label,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: _busy ? null : () => setState(() => _source = s),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? OxideColors.accentTint : OxideColors.surfaceCard,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? OxideColors.accentPrimary
                  : OxideColors.borderSubtle,
            ),
          ),
          child: Text(
            s.label,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected
                  ? OxideColors.accentPrimary
                  : OxideColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  String _bookmarkPreviewText() {
    final preview = _bookmarkPreview!;
    final folders =
        preview
            .map((b) => '${b['folder'] ?? ''}')
            .where((f) => f.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final fresh = preview.length - _bookmarkDuplicates;
    return '${preview.length} bookmarks found'
        '${folders.isEmpty ? '' : ' in ${folders.length} folder${folders.length == 1 ? '' : 's'} (${folders.take(4).join(', ')}${folders.length > 4 ? ', …' : ''})'}. '
        '$fresh new'
        '${_bookmarkDuplicates > 0 ? ', $_bookmarkDuplicates already in Oxide and will be skipped' : ''}.';
  }

  Widget _card({
    required String icon,
    required String title,
    required String steps,
    required String? done,
    required String? preview,
    required String? chooseLabel,
    required VoidCallback? onChoose,
    required String? applyLabel,
    required VoidCallback? onApply,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: OxideGlass.cardDecoration(context, radius: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              OxideIcon(icon, size: 20, color: OxideColors.textSecondary),
              const SizedBox(width: 10),
              Text(title, style: OxideTypography.settingTitle),
              if (done != null) ...[
                const SizedBox(width: 8),
                const OxideIcon(
                  'check_circle',
                  size: 18,
                  color: OxideColors.statusSuccess,
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Text(steps, style: OxideTypography.settingSubtitle),
          if (preview != null) ...[
            const SizedBox(height: 10),
            Text(preview, style: OxideTypography.body),
          ],
          if (done != null) ...[
            const SizedBox(height: 10),
            Text(done, style: OxideTypography.body),
          ],
          if (chooseLabel != null) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                OutlinedButton(
                  onPressed: _busy ? null : onChoose,
                  child: Text(chooseLabel),
                ),
                if (applyLabel != null && onApply != null)
                  FilledButton(
                    onPressed: _busy ? null : onApply,
                    child: Text(applyLabel),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
