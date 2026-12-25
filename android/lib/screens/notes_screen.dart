import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_language.dart';

import '../services/notes_store.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_glass.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

/// Local notes & clippings for the active profile. Everything stays on
/// this device. Clippings can only come from standard tabs — that rule
/// is enforced in [NotesStore], this screen only edits what is stored.
/// Integration: push `NotesScreen(onOpenSource: (url) => …)` where the
/// callback opens the source in a new standard tab. Without a callback
/// the source is shown but not tappable.
class NotesScreen extends StatefulWidget {
  const NotesScreen({super.key, this.onOpenSource});

  final ValueChanged<String>? onOpenSource;

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  List<OxideNote> _notes = const [];
  bool _loaded = false;
  bool _loadFailed = false;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final notes = await NotesStore.list();
      if (!mounted) return;
      setState(() {
        _notes = notes;
        _loaded = true;
        _loadFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _loadFailed = _notes.isEmpty;
      });
    }
  }

  String _ago(int ms) {
    if (ms <= 0) return '';
    final d = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(ms),
    );
    if (d.inMinutes < 1) return 'just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  Future<void> _edit(OxideNote? note) async {
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: kOxideSheetMaxWidth),
      backgroundColor: Colors.transparent,
      builder: (_) =>
          _NoteEditor(note: note, onOpenSource: widget.onOpenSource),
    );
    if (saved == true) await _reload();
  }

  Future<void> _togglePin(OxideNote note) async {
    HapticFeedback.selectionClick();
    final ok = await NotesStore.setPinned(note.id, !note.pinned);
    if (!mounted) return;
    if (!ok) OxideToast.show(context, 'Could not update that note.');
    await _reload();
  }

  Future<void> _delete(OxideNote note) async {
    final ok = await NotesStore.delete(note.id);
    if (!mounted) return;
    if (!ok) {
      OxideToast.show(context, 'Could not delete that note.');
    } else {
      OxideToast.show(context, 'Note deleted.');
    }
    await _reload();
  }

  Widget _emptyState({required bool searching}) {
    return CardBlock(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 28),
          child: Column(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: OxideColors.accentTint,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Center(
                  child: OxideIcon(
                    'file_text',
                    size: 24,
                    color: OxideColors.accentPrimary,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                searching ? 'No matching notes' : 'No notes yet',
                style: OxideTypography.settingTitle,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                searching
                    ? 'Try a different search.'
                    : 'Write a note, or save selected text from a '
                          'standard tab as a clipping. Notes stay on '
                          'this device, in this profile.',
                style: OxideTypography.settingSubtitle,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _noteRow(OxideNote note) {
    final meta = [
      if (note.host.isNotEmpty) note.host,
      _ago(note.updatedAt),
    ].where((s) => s.isNotEmpty).join(' · ');
    return InkWell(
      onTap: () => _edit(note),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: OxideIcon(
                note.pinned ? 'pin' : 'file_text',
                size: 20,
                color: note.pinned
                    ? OxideColors.accentPrimary
                    : OxideColors.textSecondary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    note.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OxideTypography.settingTitle,
                  ),
                  if (note.body.trim().isNotEmpty &&
                      note.body.trim() != note.displayTitle) ...[
                    const SizedBox(height: 3),
                    Text(
                      note.body.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: OxideTypography.settingSubtitle,
                    ),
                  ],
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: OxideTypography.settingSubtitle.copyWith(
                        color: OxideColors.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: note.pinned ? 'Unpin note' : 'Pin note',
              onPressed: () => _togglePin(note),
              icon: OxideIcon(
                'pin',
                size: 18,
                color: note.pinned
                    ? OxideColors.accentPrimary
                    : OxideColors.textMuted,
              ),
            ),
            IconButton(
              tooltip: 'Delete note'.tr,
              onPressed: () => _delete(note),
              icon: OxideIcon('trash', size: 18, color: OxideColors.textMuted),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = NotesStore.search(_notes, _search.text);
    final pinned = [
      for (final n in visible)
        if (n.pinned) n,
    ];
    final rest = [
      for (final n in visible)
        if (!n.pinned) n,
    ];
    return SubScreen(
      title: 'Notes'.tr,
      subtitle:
          ('Local only, in this profile. Clippings come from '
                  'standard tabs only.')
              .tr,
      children: [
        TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 14,
            color: OxideColors.textPrimary,
          ),
          decoration: dialogDeco('Search notes').copyWith(
            prefixIcon: Padding(
              padding: const EdgeInsets.all(12),
              child: OxideIcon(
                'search',
                size: 18,
                color: OxideColors.textMuted,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        CardBlock(
          children: [
            ActionRow(
              title: 'New note'.tr,
              subtitle: 'Stored only on this device'.tr,
              iconName: 'plus',
              iconColor: OxideColors.accentPrimary,
              onTap: () => _edit(null),
            ),
          ],
        ),
        if (!_loaded) ...[
          const SizedBox(height: 12),
          CardBlock(
            children: [
              OxideLoadingState(compact: true, label: 'Loading notes…'.tr),
            ],
          ),
        ] else if (_loadFailed) ...[
          const SizedBox(height: 12),
          CardBlock(
            children: [
              OxideErrorState(
                compact: true,
                title: 'Could not load notes'.tr,
                message: 'Your notes are still on this device. Try again.'.tr,
                onRetry: _reload,
              ),
            ],
          ),
        ] else if (visible.isEmpty) ...[
          const SizedBox(height: 12),
          _emptyState(searching: _search.text.trim().isNotEmpty),
        ] else ...[
          if (pinned.isNotEmpty) ...[
            const GroupLabel('Pinned'),
            CardBlock(
              children: [
                for (var i = 0; i < pinned.length; i++) ...[
                  if (i > 0) const DividerLine(),
                  _noteRow(pinned[i]),
                ],
              ],
            ),
          ],
          if (rest.isNotEmpty) ...[
            const GroupLabel('Notes'),
            CardBlock(
              children: [
                for (var i = 0; i < rest.length; i++) ...[
                  if (i > 0) const DividerLine(),
                  _noteRow(rest[i]),
                ],
              ],
            ),
          ],
        ],
      ],
    );
  }
}

/// Create/edit sheet. Returns true when something was saved.
class _NoteEditor extends StatefulWidget {
  const _NoteEditor({this.note, this.onOpenSource});
  final OxideNote? note;
  final ValueChanged<String>? onOpenSource;

  @override
  State<_NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<_NoteEditor> {
  late final _title = TextEditingController(text: widget.note?.title ?? '');
  late final _body = TextEditingController(text: widget.note?.body ?? '');
  late bool _pinned = widget.note?.pinned ?? false;
  bool _saving = false;

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_title.text.trim().isEmpty && _body.text.trim().isEmpty) {
      OxideToast.show(context, 'Write something first.');
      return;
    }
    setState(() => _saving = true);
    final note = widget.note;
    final ok = note == null
        ? await NotesStore.create(
                title: _title.text,
                body: _body.text,
                pinned: _pinned,
              ) !=
              null
        : await NotesStore.update(
            note.id,
            title: _title.text,
            body: _body.text,
            pinned: _pinned,
          );
    if (!mounted) return;
    if (!ok) {
      setState(() => _saving = false);
      OxideToast.show(context, 'Could not save that note.');
      return;
    }
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final note = widget.note;
    final sourceUrl = note?.sourceUrl;
    return Padding(
      padding: EdgeInsets.only(
        left: 12,
        right: 12,
        top: 12,
        bottom: 12 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: OxideGlassSheet(
        margin: EdgeInsets.zero,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.88,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(top: 2, bottom: 12),
                    decoration: BoxDecoration(
                      color: OxideColors.borderSubtle,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(
                  note == null ? 'New note'.tr : 'Edit note'.tr,
                  style: OxideTypography.screenHeader.copyWith(fontSize: 18),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _title,
                  maxLength: NotesStore.maxTitleChars,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                    color: OxideColors.textPrimary,
                  ),
                  decoration: dialogDeco('Title (optional)')
                      .copyWith(counterText: ''),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _body,
                  minLines: 5,
                  maxLines: 12,
                  maxLength: NotesStore.maxBodyChars,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                    color: OxideColors.textPrimary,
                  ),
                  decoration: dialogDeco('Note').copyWith(counterText: ''),
                ),
                if (sourceUrl != null) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      OxideIcon('link', size: 16, color: OxideColors.textMuted),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          (note!.sourceTitle ?? '').trim().isNotEmpty
                              ? '${note.sourceTitle!.trim()} · ${note.host}'
                              : note.host,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: OxideTypography.settingSubtitle,
                        ),
                      ),
                      if (widget.onOpenSource != null)
                        TextButton(
                          onPressed: () {
                            Navigator.pop(context);
                            widget.onOpenSource!(sourceUrl);
                          },
                          child: Text(
                            'Open source'.tr,
                            style: TextStyle(
                              color: OxideColors.accentPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 6),
                ToggleRow(
                  title: 'Pinned'.tr,
                  subtitle: 'Pinned notes stay at the top'.tr,
                  value: _pinned,
                  onChanged: (v) => setState(() => _pinned = v),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    dialogCancelButton(context),
                    const SizedBox(width: 4),
                    dialogActionButton(
                      _saving ? 'Saving…' : 'Save',
                      _saving ? () {} : _save,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
