// Container setup, management and the auto-assign page.
// Crash rule: every TextEditingController and FocusNode is created and disposed by a State. Nothing is
// disposed after a showDialog or showModalBottomSheet future, because the route's close animation can still
// build the field. No context is used after an await without a mounted check.
import 'package:flutter/material.dart';

import '../services/app_language.dart';

import '../widgets/oxide_glass.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/container_style.dart';
import '../models/settings_model.dart';
import '../models/tab_model.dart';
import '../services/container_rules.dart';
import '../services/platform_service.dart';
import '../state/browser_provider.dart';
import '../state/settings_provider.dart';
import '../state/webview_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';
import '../theme/oxide_route.dart';

/// What the setup sheet returns for one slot.
class ContainerSpec {
  const ContainerSpec({
    required this.name,
    required this.colorKey,
    required this.iconKey,
  });
  final String name;
  final String colorKey;
  final String iconKey;
}

/// The actions on a configured container, returned by the management sheet.
enum ContainerManageAction { openTab, domains, clear, edit, reset }

/// Open tabs in one container. Only standard tabs can join a container.
int countOpenContainerTabs(List<TabModel> tabs, int slot) {
  var n = 0;
  for (final t in tabs) {
    if (t.containerSlot == slot && t.kind == TabKind.standard) n++;
  }
  return n;
}

/// Coloured rounded badge with the container's icon. An unset slot shows a muted badge.
class ContainerBadge extends StatelessWidget {
  const ContainerBadge({
    super.key,
    required this.colorKey,
    required this.iconKey,
    this.size = 36,
    this.muted = false,
  });
  final String colorKey;
  final String iconKey;
  final double size;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final color = muted ? OxideColors.textMuted : containerColorFor(colorKey);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: muted ? OxideColors.surfaceCard : color.withAlpha(0x33),
        borderRadius: BorderRadius.circular(size * 0.3),
        border: Border.all(
          color: muted ? OxideColors.borderSubtle : color.withAlpha(0x88),
        ),
      ),
      child: OxideIcon(
        muted ? 'tabs' : iconKey,
        size: size * 0.5,
        color: color,
      ),
    );
  }
}

/// One row of the Containers list. A set container shows its badge, name and live stats. An unset one invites setup.
class ContainerRow extends StatelessWidget {
  const ContainerRow({
    super.key,
    required this.slot,
    required this.name,
    required this.colorKey,
    required this.iconKey,
    required this.openTabs,
    required this.onTap,
  });
  final int slot;
  final String name;
  final String colorKey;
  final String iconKey;
  final int openTabs;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final configured = name.isNotEmpty;
    final tabWord = openTabs == 1 ? 'open tab' : 'open tabs';
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            ContainerBadge(
              colorKey: colorKey,
              iconKey: iconKey,
              muted: !configured,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    configured ? name : 'Container ${slot + 1}: not set',
                    style: OxideTypography.settingTitle,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    configured
                        ? '$openTabs $tabWord · storage size not measured'
                        : 'Tap to set up',
                    style: OxideTypography.settingSubtitle,
                  ),
                ],
              ),
            ),
            OxideIcon('chevron_right', color: OxideColors.textMuted, size: 20),
          ],
        ),
      ),
    );
  }
}

/// Setup sheet for an unset slot (with one-tap presets), or the edit sheet for a set one.
/// It owns its controller and focus node and disposes them in its own State.
class ContainerEditSheet extends StatefulWidget {
  const ContainerEditSheet({
    super.key,
    required this.slot,
    required this.takenNames,
    required this.initialName,
    required this.initialColor,
    required this.initialIcon,
    required this.showPresets,
  });
  final int slot;
  final List<String> takenNames;
  final String initialName;
  final String initialColor;
  final String initialIcon;
  final bool showPresets;

  @override
  State<ContainerEditSheet> createState() => _ContainerEditSheetState();
}

class _ContainerEditSheetState extends State<ContainerEditSheet> {
  late final TextEditingController _name = TextEditingController(
    text: widget.initialName,
  );
  final FocusNode _nameFocus = FocusNode();
  late String _color = widget.initialColor;
  late String _icon = widget.initialIcon;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  bool _taken(String name) {
    for (var i = 0; i < widget.takenNames.length; i++) {
      if (i != widget.slot && widget.takenNames[i] == name) return true;
    }
    return false;
  }

  /// A preset is one tap: it creates the container with its name, colour and icon.
  void _usePreset(ContainerPreset preset) {
    if (_taken(preset.name)) {
      setState(
        () => _error = '"{0}" is already used by another container.'.trf([
          preset.name.tr,
        ]),
      );
      return;
    }
    Navigator.of(context).pop(
      ContainerSpec(
        name: preset.name,
        colorKey: preset.colorKey,
        iconKey: preset.iconKey,
      ),
    );
  }

  void _save() {
    final name = cleanContainerName(_name.text);
    if (name.isEmpty) {
      setState(() => _error = 'Enter a name.'.tr);
      return;
    }
    if (_taken(name)) {
      setState(() => _error = 'Another container already has this name.'.tr);
      return;
    }
    Navigator.of(context)
        .pop(ContainerSpec(name: name, colorKey: _color, iconKey: _icon));
  }

  @override
  Widget build(BuildContext context) {
    final accent = containerColorFor(_color);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: OxideGlassSheet(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: OxideColors.borderSubtle,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Text(
                widget.showPresets
                    ? 'Set up container {0}'.trf([widget.slot + 1])
                    : 'Edit container'.tr,
                style: OxideTypography.screenHeader.copyWith(fontSize: 18),
              ),
              if (widget.showPresets) ...[
                const SizedBox(height: 14),
                const GroupLabel('Quick presets'),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final preset in kContainerPresets)
                      _PresetChip(
                        preset: preset,
                        onTap: () => _usePreset(preset),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              const GroupLabel('Name'),
              TextField(
                controller: _name,
                focusNode: _nameFocus,
                maxLength: kContainerNameMax,
                style: TextStyle(color: OxideColors.textPrimary),
                decoration: dialogDeco('Work, Shopping, Banking'),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
              const SizedBox(height: 4),
              const GroupLabel('Colour'),
              Row(
                children: [
                  for (final tag in kContainerColorTags)
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: _Swatch(
                        tag: tag,
                        selected: _color == tag.key,
                        onTap: () => setState(() => _color = tag.key),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              const GroupLabel('Icon'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final key in kContainerIconKeys)
                    _IconTile(
                      iconKey: key,
                      accent: accent,
                      selected: _icon == key,
                      onTap: () => setState(() => _icon = key),
                    ),
                ],
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    _error!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: OxideColors.statusBurn,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(
                        'Cancel'.tr,
                        style: TextStyle(color: OxideColors.textSecondary),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: accent),
                      onPressed: _save,
                      child: Text('Save'.tr),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({required this.preset, required this.onTap});
  final ContainerPreset preset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
        decoration: BoxDecoration(
          color: OxideColors.surfaceCard,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: OxideColors.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ContainerBadge(
              colorKey: preset.colorKey,
              iconKey: preset.iconKey,
              size: 22,
            ),
            const SizedBox(width: 8),
            Text(preset.name.tr, style: OxideTypography.settingTitle),
          ],
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.tag,
    required this.selected,
    required this.onTap,
  });
  final ContainerColorTag tag;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: tag.label.tr,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: tag.color,
            border: Border.all(
              color: selected ? Colors.white : Colors.transparent,
              width: 2,
            ),
          ),
          child: selected
              ? const OxideIcon('check', size: 16, color: Colors.white)
              : null,
        ),
      ),
    );
  }
}

class _IconTile extends StatelessWidget {
  const _IconTile({
    required this.iconKey,
    required this.accent,
    required this.selected,
    required this.onTap,
  });
  final String iconKey;
  final Color accent;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: iconKey,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Container(
          width: 44,
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? accent.withAlpha(0x33) : OxideColors.surfaceCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? accent : OxideColors.borderSubtle,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: OxideIcon(
            iconKey,
            size: 20,
            color: selected ? accent : OxideColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Management sheet for a configured container. It only returns the chosen action. The caller runs it,
/// so no sheet opens on top of another.
class ContainerManageSheet extends StatelessWidget {
  const ContainerManageSheet({
    super.key,
    required this.name,
    required this.colorKey,
    required this.iconKey,
    required this.openTabs,
    required this.siteCount,
  });
  final String name;
  final String colorKey;
  final String iconKey;
  final int openTabs;
  final int siteCount;

  @override
  Widget build(BuildContext context) {
    final tabLine = openTabs == 1
        ? '{0} open tab · storage size not measured'.trf([openTabs])
        : '{0} open tabs · storage size not measured'.trf([openTabs]);
    return OxideGlassSheet(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: OxideColors.borderSubtle,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                ContainerBadge(colorKey: colorKey, iconKey: iconKey, size: 44),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: OxideTypography.screenHeader.copyWith(
                          fontSize: 18,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(tabLine, style: OxideTypography.settingSubtitle),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            CardBlock(
              children: [
                ActionRow(
                  title: 'Open New Tab in {0}'.trf([name]),
                  subtitle: 'Starts a blank tab in this container',
                  iconName: 'plus',
                  onTap: () =>
                      Navigator.of(context).pop(ContainerManageAction.openTab),
                ),
                const DividerLine(),
                ActionRow(
                  title: 'Always Open These Sites in {0}'.trf([name]),
                  subtitle: siteCount == 0
                      ? 'No sites yet'
                      : siteCount == 1
                      ? '{0} site open here'.trf([siteCount])
                      : '{0} sites open here'.trf([siteCount]),
                  iconName: 'globe',
                  onTap: () =>
                      Navigator.of(context).pop(ContainerManageAction.domains),
                ),
                const DividerLine(),
                ActionRow(
                  title: 'Clear Container Cookies & Storage',
                  subtitle: 'Other containers are not touched',
                  iconName: 'eraser',
                  onTap: () =>
                      Navigator.of(context).pop(ContainerManageAction.clear),
                ),
                const DividerLine(),
                ActionRow(
                  title: 'Edit name, colour & icon',
                  iconName: 'edit',
                  onTap: () =>
                      Navigator.of(context).pop(ContainerManageAction.edit),
                ),
                const DividerLine(),
                ActionRow(
                  title: 'Reset / Delete Container',
                  subtitle: 'Closes its tabs and deletes its data',
                  iconName: 'trash',
                  titleColor: OxideColors.statusBurn,
                  iconColor: OxideColors.statusBurn,
                  onTap: () =>
                      Navigator.of(context).pop(ContainerManageAction.reset),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Auto-assign page for one container. Owns its input controller and focus node.
class ContainerDomainsPage extends ConsumerStatefulWidget {
  const ContainerDomainsPage({super.key, required this.slot});
  final int slot;

  @override
  ConsumerState<ContainerDomainsPage> createState() =>
      _ContainerDomainsPageState();
}

class _ContainerDomainsPageState extends ConsumerState<ContainerDomainsPage> {
  final TextEditingController _input = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  /// The slot that already lists this exact host, or null.
  int? _ownerOf(String host, Map<int, List<String>> all) {
    for (final entry in all.entries) {
      if (entry.value.contains(host)) return entry.key;
    }
    return null;
  }

  void _add() {
    final host = ContainerRules.normalizeHost(_input.text);
    if (host == null) {
      setState(() => _error = 'Enter a domain such as work.example.com.');
      return;
    }
    final settings = ref.read(settingsProvider);
    final all = ContainerRules.parse(settings.containerDomainsJson);
    final owner = _ownerOf(host, all);
    if (owner != null) {
      setState(
        () => _error = owner == widget.slot
            ? 'Already listed here.'
            : 'Already opens in ${settings.containerNames[owner]}.',
      );
      return;
    }
    final hosts = [...(all[widget.slot] ?? const <String>[]), host];
    ref.read(settingsProvider.notifier).setContainerDomains(widget.slot, hosts);
    _input.clear();
    setState(() => _error = null);
  }

  void _remove(String host) {
    final all = ContainerRules.parse(
      ref.read(settingsProvider).containerDomainsJson,
    );
    final hosts = [...(all[widget.slot] ?? const <String>[])]..remove(host);
    ref.read(settingsProvider.notifier).setContainerDomains(widget.slot, hosts);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final name = s.containerNames[widget.slot];
    final hosts =
        ContainerRules.parse(s.containerDomainsJson)[widget.slot] ??
        const <String>[];
    return SubScreen(
      title: 'Sites in $name',
      subtitle: 'Always open in this container',
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: OxideGlass.cardDecoration(context, radius: 14),
          child: Text(
            'Type a domain such as work.example.com. It also covers its subdomains. A link or address for it '
            'opens in this container when it is opened from a standard tab.',
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              height: 1.5,
              color: OxideColors.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 14),
        const GroupLabel('Add a domain'),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _input,
                focusNode: _inputFocus,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _add(),
                style: TextStyle(color: OxideColors.textPrimary),
                decoration: dialogDeco('work.example.com'),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: OxideColors.accentPrimary,
              ),
              onPressed: _add,
              child: Text('Add'.tr),
            ),
          ],
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8, left: 4),
            child: Text(
              _error!,
              style: const TextStyle(
                fontSize: 12,
                color: OxideColors.statusBurn,
              ),
            ),
          ),
        const SizedBox(height: 14),
        const GroupLabel('Always open here'),
        if (hosts.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
            child: Text(
              'No sites yet.'.tr,
              style: TextStyle(color: OxideColors.textSecondary, fontSize: 12),
            ),
          )
        else
          CardBlock(
            children: [
              for (int i = 0; i < hosts.length; i++) ...[
                if (i > 0) const DividerLine(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          hosts[i],
                          style: OxideTypography.settingTitle,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove ${hosts[i]}',
                        icon: OxideIcon(
                          'close',
                          color: OxideColors.textSecondary,
                          size: 18,
                        ),
                        onPressed: () => _remove(hosts[i]),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
      ],
    );
  }
}

/// Opens the setup sheet for an unset slot, or the edit sheet for a set one, then saves the result.
Future<void> editContainerFlow(
  BuildContext context,
  WidgetRef ref,
  int slot,
) async {
  final s = ref.read(settingsProvider);
  final configured = s.containerNames[slot].isNotEmpty;
  final spec = await showModalBottomSheet<ContainerSpec>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => ContainerEditSheet(
      slot: slot,
      takenNames: s.containerNames,
      initialName: s.containerNames[slot],
      initialColor: s.containerColors[slot],
      initialIcon: s.containerIcons[slot],
      showPresets: !configured,
    ),
  );
  if (spec == null || !context.mounted) return;
  ref
      .read(settingsProvider.notifier)
      .saveContainer(
        slot,
        name: spec.name,
        colorKey: spec.colorKey,
        iconKey: spec.iconKey,
      );
}

/// Opens the management sheet for a configured container and runs the action it returns.
Future<void> manageContainerFlow(
  BuildContext context,
  WidgetRef ref,
  int slot,
) async {
  final s = ref.read(settingsProvider);
  final openTabs = countOpenContainerTabs(ref.read(browserProvider).tabs, slot);
  final siteCount =
      (ContainerRules.parse(s.containerDomainsJson)[slot] ?? const <String>[])
          .length;
  final action = await showModalBottomSheet<ContainerManageAction>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) => ContainerManageSheet(
      name: s.containerNames[slot],
      colorKey: s.containerColors[slot],
      iconKey: s.containerIcons[slot],
      openTabs: openTabs,
      siteCount: siteCount,
    ),
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case ContainerManageAction.openTab:
      ref
          .read(browserProvider.notifier)
          .createTab(kind: TabKind.standard, containerSlot: slot);
      Navigator.of(context).popUntil((route) => route.isFirst);
    case ContainerManageAction.domains:
      Navigator.of(
        context,
      ).push(OxidePageRoute(builder: (_) => ContainerDomainsPage(slot: slot)));
    case ContainerManageAction.clear:
      await clearContainerStorageFlow(context, ref, slot);
    case ContainerManageAction.edit:
      await editContainerFlow(context, ref, slot);
    case ContainerManageAction.reset:
      await deleteContainerFlow(context, ref, slot);
  }
}

/// Clears one container's cookies, logins and site storage. Other containers are not touched.
/// The container's tabs close and their native sessions are awaited dead
/// BEFORE the clear, so nothing can write storage back after it; a failed close
/// is a clear failure and the clear does not run. (This reverses
/// clear-first order: a failed clear now leaves the tabs closed, but the
/// container itself is kept and the clear can be retried.)
Future<void> clearContainerStorageFlow(
  BuildContext context,
  WidgetRef ref,
  int slot,
) async {
  final name = ref.read(settingsProvider).containerNames[slot];
  final sure = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      title: Text(
        'Clear "{0}"?'.trf([name]),
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          color: OxideColors.textPrimary,
        ),
      ),
      content: Text(
        'Its cookies, logins and saved site data are deleted, and its open tabs close. Other containers are not touched.'
            .tr,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          color: OxideColors.textSecondary,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text('Cancel'.tr),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(
            'Clear'.tr,
            style: TextStyle(color: OxideColors.statusBurn),
          ),
        ),
      ],
    ),
  );
  if (sure != true) return;
  // Capture the notifiers and the container's tab ids before closing, so the
  // flow still completes even if this screen was popped while it ran.
  final browser = ref.read(browserProvider.notifier);
  final pages = ref.read(webViewManagerProvider);
  final ids = [
    for (final t in ref.read(browserProvider).tabs)
      if (t.containerSlot == slot) t.id,
  ];
  browser.closeContainerTabs(slot);
  final closes = await Future.wait([
    for (final id in ids) pages.disposeTabNow(id),
  ]);
  var ok = closes.every((c) => c);
  if (ok) {
    try {
      ok = (await PlatformService.instance.clearContainer(slot))['ok'] == true;
    } catch (_) {
      ok = false;
    }
  }
  if (!context.mounted) return;
  OxideToast.show(
    context,
    ok
        ? 'Cleared "$name".'
        : 'Could not clear "$name". Its tabs were closed. Try again.',
  );
}

/// Resets or deletes one container after one confirmation. its tabs
/// close and their sessions are awaited dead before the clear (see
/// [clearContainerStorageFlow]); if the close or clear fails, the name/slot
/// stays so it can be tried again, though the tabs are already closed.
Future<void> deleteContainerFlow(
  BuildContext context,
  WidgetRef ref,
  int slot,
) async {
  final name = ref.read(settingsProvider).containerNames[slot];
  final sure = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      title: Text(
        'Delete "{0}"?'.trf([name]),
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          color: OxideColors.textPrimary,
        ),
      ),
      content: Text(
        'Its cookies, logins and site data are deleted, its open tabs close, and its name, colour, icon and sites are removed. This cannot be undone.'
            .tr,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          color: OxideColors.textSecondary,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text('Cancel'.tr),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(
            'Delete'.tr,
            style: TextStyle(color: OxideColors.statusBurn),
          ),
        ),
      ],
    ),
  );
  if (sure != true) return;
  // Capture the notifiers and the container's tab ids before closing, so a
  // successful clear is fully applied (slot removed) even if this screen was
  // popped while it was running.
  final browser = ref.read(browserProvider.notifier);
  final settings = ref.read(settingsProvider.notifier);
  final pages = ref.read(webViewManagerProvider);
  final ids = [
    for (final t in ref.read(browserProvider).tabs)
      if (t.containerSlot == slot) t.id,
  ];
  browser.closeContainerTabs(slot);
  final closes = await Future.wait([
    for (final id in ids) pages.disposeTabNow(id),
  ]);
  var ok = closes.every((c) => c);
  if (ok) {
    try {
      ok = (await PlatformService.instance.clearContainer(slot))['ok'] == true;
    } catch (_) {
      ok = false;
    }
  }
  if (ok) settings.clearContainerSlot(slot);
  if (!context.mounted) return;
  OxideToast.show(
    context,
    ok
        ? 'Container deleted.'
        : 'Could not delete all data for "$name". The container is kept and its tabs were closed. Try again.',
  );
}
