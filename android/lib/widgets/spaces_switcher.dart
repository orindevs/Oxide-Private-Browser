import 'package:flutter/material.dart';

import '../services/app_language.dart';

import 'oxide_glass.dart';

import 'package:flutter/services.dart';

import '../models/tab_group.dart';
import '../services/profiles.dart';
import '../services/spaces.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

/// Compact Spaces switcher: a swipeable pill (swipe sideways, or use the
/// chevrons) showing the active Space in its theme colour, with dots for
/// the rest. Tapping it opens the Spaces sheet. The host owns the actual
/// switch (profile, accent, tab focus); this widget only reports intent.
class SpacesStrip extends StatelessWidget {
  const SpacesStrip({
    super.key,
    required this.spaces,
    required this.activeId,
    required this.onSwitch,
    required this.onOpenSheet,
  });

  final List<OxideSpace> spaces;
  final String? activeId;
  final void Function(OxideSpace space) onSwitch;
  final VoidCallback onOpenSheet;

  @override
  Widget build(BuildContext context) {
    if (spaces.isEmpty) return const SizedBox.shrink();
    final active = spaces.firstWhere(
      (s) => s.id == activeId,
      orElse: () => spaces.first,
    );
    final index = spaces.indexOf(active);
    return Semantics(
      label: 'Space {0}, {1} of {2}. Swipe to switch Space.'.trf([
        active.name,
        index + 1,
        spaces.length,
      ]),
      child: GestureDetector(
        // Swipe/switch: a sideways fling moves to the neighbouring Space.
        onHorizontalDragEnd: (details) {
          final velocity = details.primaryVelocity ?? 0;
          if (velocity.abs() < 220) return;
          final next = Spaces.neighbour(
            spaces,
            active.id,
            forward: velocity < 0,
          );
          if (next == null) return;
          HapticFeedback.selectionClick();
          onSwitch(next);
        },
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: OxideColors.surfaceCard,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active.color.withValues(alpha: 0.55)),
          ),
          child: Row(
            children: [
              _chevron(
                icon: 'chevron_left',
                label: 'Previous Space'.tr,
                onTap: () {
                  final prev = Spaces.neighbour(
                    spaces,
                    active.id,
                    forward: false,
                  );
                  if (prev != null) onSwitch(prev);
                },
              ),
              Expanded(
                child: InkWell(
                  onTap: onOpenSheet,
                  borderRadius: BorderRadius.circular(999),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: active.color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          active.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: OxideColors.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      // Position dots, capped so many Spaces stay compact.
                      for (var i = 0; i < spaces.length && i < 8; i++)
                        Container(
                          width: i == index ? 14 : 5,
                          height: 5,
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          decoration: BoxDecoration(
                            color: i == index
                                ? active.color
                                : OxideColors.borderDashed,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              _chevron(
                icon: 'chevron_right',
                label: 'Next Space'.tr,
                onTap: () {
                  final next = Spaces.neighbour(
                    spaces,
                    active.id,
                    forward: true,
                  );
                  if (next != null) onSwitch(next);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chevron({
    required String icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return IconButton(
      tooltip: label,
      onPressed: spaces.length < 2 ? null : onTap,
      icon: OxideIcon(icon, size: 18, color: OxideColors.textSecondary),
    );
  }
}

/// What the create dialog collected. The host persists it via
/// [Spaces.create] and reports success/failure.
class SpaceDraft {
  const SpaceDraft({
    required this.name,
    required this.profileId,
    this.groupId,
    this.containerSlot,
    required this.colorValue,
  });

  final String name;
  final String profileId;
  final String? groupId;
  final int? containerSlot;
  final int colorValue;
}

/// The Spaces sheet: every Space with its bindings, tap to switch,
/// delete for stored Spaces, and New Space. [bindingLabel] lets the host
/// name the profile/group/container a Space is bound to.
Future<void> showSpacesSheet(
  BuildContext context, {
  required List<OxideSpace> spaces,
  required String? activeId,
  required String Function(OxideSpace space) bindingLabel,
  required void Function(OxideSpace space) onSwitch,
  required Future<bool> Function(SpaceDraft draft) onCreate,
  required Future<bool> Function(OxideSpace space) onDelete,
  required List<OxideProfile> profiles,
  required List<TabGroup> groups,
  required List<String> containerNames,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _SpacesSheetBody(
      spaces: spaces,
      activeId: activeId,
      bindingLabel: bindingLabel,
      onSwitch: onSwitch,
      onCreate: onCreate,
      onDelete: onDelete,
      profiles: profiles,
      groups: groups,
      containerNames: containerNames,
    ),
  );
}

class _SpacesSheetBody extends StatefulWidget {
  const _SpacesSheetBody({
    required this.spaces,
    required this.activeId,
    required this.bindingLabel,
    required this.onSwitch,
    required this.onCreate,
    required this.onDelete,
    required this.profiles,
    required this.groups,
    required this.containerNames,
  });

  final List<OxideSpace> spaces;
  final String? activeId;
  final String Function(OxideSpace space) bindingLabel;
  final void Function(OxideSpace space) onSwitch;
  final Future<bool> Function(SpaceDraft draft) onCreate;
  final Future<bool> Function(OxideSpace space) onDelete;
  final List<OxideProfile> profiles;
  final List<TabGroup> groups;
  final List<String> containerNames;

  @override
  State<_SpacesSheetBody> createState() => _SpacesSheetBodyState();
}

class _SpacesSheetBodyState extends State<_SpacesSheetBody> {
  late List<OxideSpace> _spaces = widget.spaces;

  Future<void> _create() async {
    final draft = await showDialog<SpaceDraft>(
      context: context,
      builder: (_) => _CreateSpaceDialog(
        existing: _spaces,
        profiles: widget.profiles,
        groups: widget.groups,
        containerNames: widget.containerNames,
      ),
    );
    if (draft == null || !mounted) return;
    final ok = await widget.onCreate(draft);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not create that Space.'.tr)),
      );
      return;
    }
    // The host reloads its list; close so the strip shows the new Space.
    Navigator.pop(context);
  }

  Future<void> _delete(OxideSpace space) async {
    final ok = await widget.onDelete(space);
    if (!mounted) return;
    if (ok) {
      setState(() => _spaces = _spaces.where((s) => s.id != space.id).toList());
    }
  }

  @override
  Widget build(BuildContext context) {
    return OxideGlassSheet(
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: OxideColors.borderSubtle,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                  child: Text('Spaces'.tr, style: OxideTypography.screenHeader),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: Text(
                    ('Each Space has its own tabs and colour. '
                            'Swipe the Space pill in Tabs to move between them.')
                        .tr,
                    style: OxideTypography.settingSubtitle,
                  ),
                ),
                for (final space in _spaces)
                  InkWell(
                    onTap: () {
                      Navigator.pop(context);
                      widget.onSwitch(space);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: space.color.withValues(alpha: 0.16),
                              shape: BoxShape.circle,
                              border: Border.all(color: space.color),
                            ),
                            child: Center(
                              child: Text(
                                space.name.trim().isEmpty
                                    ? '?'
                                    : space.name.trim()[0].toUpperCase(),
                                style: TextStyle(
                                  fontFamily: OxideTypography.ui,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: space.color,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  space.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: OxideTypography.settingTitle,
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _bindingLabelText(widget.bindingLabel(space)),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: OxideTypography.settingSubtitle,
                                ),
                              ],
                            ),
                          ),
                          if (space.id == widget.activeId)
                            OxideIcon(
                              'check',
                              size: 20,
                              color: OxideColors.accentPrimary,
                            ),
                          if (!space.isDerived)
                            IconButton(
                              tooltip: 'Delete Space'.tr,
                              onPressed: () => _delete(space),
                              icon: OxideIcon(
                                'trash',
                                size: 18,
                                color: OxideColors.textMuted,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 6),
                InkWell(
                  onTap: _create,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        OxideIcon(
                          'plus',
                          size: 20,
                          color: OxideColors.accentPrimary,
                        ),
                        const SizedBox(width: 14),
                        Text(
                          'New Space'.tr,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: OxideColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      OxideIcon(
                        'info',
                        size: 18,
                        color: OxideColors.textSecondary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          Spaces.isolationNote.tr,
                          style: OxideTypography.settingSubtitle,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The host's binding label joins English parts with ' · ' (some carry a
/// user-chosen profile/group/container name); translate each part as a
/// template, keeping those names untranslated.
String _bindingLabelText(String label) {
  String part(String p) {
    if (p.endsWith(' profile')) {
      return '{0} profile'.trf([p.substring(0, p.length - 8)]);
    }
    if (p.endsWith(' group')) {
      return '{0} group'.trf([p.substring(0, p.length - 6)]);
    }
    if (p.endsWith(' container')) {
      return '{0} container'.trf([p.substring(0, p.length - 10)]);
    }
    final container = RegExp(r'^Container (\d+)$').firstMatch(p);
    if (container != null) return 'Container {0}'.trf([container.group(1)]);
    return p.tr;
  }

  return label.split(' · ').map(part).join(' · ');
}

/// [Spaces.nameError] sentences; the length one carries the limit.
String _spaceErrorText(String error) {
  final m = RegExp(r'^Keep the name under (\d+) characters\.$')
      .firstMatch(error);
  if (m != null) {
    return 'Keep the name under {0} characters.'.trf([m.group(1)]);
  }
  return error.tr;
}

class _CreateSpaceDialog extends StatefulWidget {
  const _CreateSpaceDialog({
    required this.existing,
    required this.profiles,
    required this.groups,
    required this.containerNames,
  });

  final List<OxideSpace> existing;
  final List<OxideProfile> profiles;
  final List<TabGroup> groups;
  final List<String> containerNames;

  @override
  State<_CreateSpaceDialog> createState() => _CreateSpaceDialogState();
}

class _CreateSpaceDialogState extends State<_CreateSpaceDialog> {
  final _name = TextEditingController();
  String? _error;
  late String _profileId = widget.profiles.first.id;
  String? _groupId;
  int? _containerSlot;
  int _colorValue = Spaces.colors.first;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  TextStyle get _label => TextStyle(
    fontFamily: OxideTypography.ui,
    fontSize: 12,
    fontWeight: FontWeight.w600,
    color: OxideColors.textSecondary,
  );

  Widget _dropdown<T>({
    required String label,
    required T? value,
    required List<DropdownMenuItem<T?>> items,
    required void Function(T?) onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label.tr, style: _label),
        const SizedBox(height: 4),
        DropdownButton<T?>(
          value: value,
          isExpanded: true,
          dropdownColor: OxideColors.surfaceElevated,
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 14,
            color: OxideColors.textPrimary,
          ),
          underline: Container(height: 1, color: OxideColors.borderSubtle),
          items: items,
          onChanged: onChanged,
        ),
        const SizedBox(height: 12),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final namedContainers = [
      for (var i = 0; i < widget.containerNames.length; i++)
        if (widget.containerNames[i].trim().isNotEmpty) i,
    ];
    return AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: OxideColors.borderSubtle),
      ),
      title: Text(
        'New Space'.tr,
        style: OxideTypography.screenHeader.copyWith(fontSize: 18),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              maxLength: Spaces.maxNameChars,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 14,
                color: OxideColors.textPrimary,
              ),
              decoration: InputDecoration(
                labelText: 'Space name'.tr,
                counterText: '',
                labelStyle: _label,
                enabledBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: OxideColors.borderSubtle),
                ),
                focusedBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: OxideColors.accentPrimary),
                ),
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(
                _spaceErrorText(_error!),
                style: OxideTypography.settingSubtitle.copyWith(
                  color: OxideColors.statusBurn,
                ),
              ),
            ],
            const SizedBox(height: 14),
            Text('Theme colour'.tr, style: _label),
            const SizedBox(height: 8),
            Row(
              children: [
                for (final color in Spaces.colors)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: InkWell(
                      onTap: () => setState(() => _colorValue = color),
                      customBorder: const CircleBorder(),
                      // 44dp hit area around the 30dp swatch.
                      child: Container(
                        width: 44,
                        height: 44,
                        alignment: Alignment.center,
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: Color(color),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: _colorValue == color
                                  ? OxideColors.textPrimary
                                  : Colors.transparent,
                              width: 2,
                            ),
                          ),
                          child: _colorValue == color
                              ? const OxideIcon(
                                  'check',
                                  size: 16,
                                  color: Color(0xFF121214),
                                )
                              : null,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            _dropdown<String>(
              label: 'Profile',
              value: _profileId,
              items: [
                for (final p in widget.profiles)
                  DropdownMenuItem(value: p.id, child: Text(p.name)),
              ],
              onChanged: (v) => setState(() => _profileId = v ?? _profileId),
            ),
            _dropdown<String>(
              label: 'Tab group',
              value: _groupId,
              items: [
                DropdownMenuItem(value: null, child: Text('No group'.tr)),
                for (final g in widget.groups)
                  DropdownMenuItem(value: g.id, child: Text(g.name)),
              ],
              onChanged: (v) => setState(() => _groupId = v),
            ),
            _dropdown<int>(
              label: 'Container',
              value: _containerSlot,
              items: [
                DropdownMenuItem(value: null, child: Text('No container'.tr)),
                for (final i in namedContainers)
                  DropdownMenuItem(
                    value: i,
                    child: Text(widget.containerNames[i]),
                  ),
              ],
              onChanged: (v) => setState(() => _containerSlot = v),
            ),
            Text(
              'A new Space starts fresh; tabs you already have stay in your first Space. Only a container keeps a site\'s cookies and logins apart; without one, Spaces on the same profile share them.'
                  .tr,
              style: OxideTypography.settingSubtitle,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            'Cancel'.tr,
            style: TextStyle(color: OxideColors.textSecondary),
          ),
        ),
        TextButton(
          onPressed: () {
            final problem = Spaces.nameError(_name.text, widget.existing);
            if (problem != null) {
              setState(() => _error = problem);
              return;
            }
            Navigator.pop(
              context,
              SpaceDraft(
                name: _name.text.trim(),
                profileId: _profileId,
                groupId: _groupId,
                containerSlot: _containerSlot,
                colorValue: _colorValue,
              ),
            );
          },
          child: Text(
            'Create'.tr,
            style: TextStyle(
              color: OxideColors.accentPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}
