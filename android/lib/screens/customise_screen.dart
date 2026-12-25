import 'package:flutter/material.dart';

import '../services/app_language.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/customise_layout.dart';
import '../state/settings_provider.dart';
import '../state/split_view.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/settings_kit.dart';

/// Appearance > Customise toolbar & menu: one compact screen to reorder
/// (drag) and hide toolbar buttons and overflow-menu rows. The menu button
/// and Settings can never be hidden, so nothing can strand the user.
/// Saved locally in settings; applies the next time the dock/menu builds.
class CustomiseScreen extends ConsumerWidget {
  const CustomiseScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final layout = parseCustomiseLayout(
      ref.watch(settingsProvider).customiseLayoutJson,
    );
    final notifier = ref.read(settingsProvider.notifier);
    // Split view is tablet/foldable only: on a phone its menu row does
    // not exist, so it is not customisable there either. The stored
    // order/hidden state is kept untouched for wider windows.
    final splitSupported = splitViewSupported(MediaQuery.sizeOf(context).width);
    final visibleMenuIds = [
      for (final id in layout.menuOrder)
        if (splitSupported || id != 'splitView') id,
    ];
    void save(CustomiseLayout next) =>
        notifier.setCustomiseLayoutJson(next.encode());

    return SubScreen(
      title: 'Customise toolbar & menu',
      subtitle: 'Drag to reorder. Eye hides a button or row.',
      children: [
        const GroupLabel('Toolbar'),
        CardBlock(
          children: [
            _ReorderSection(
              ids: layout.toolbarOrder,
              labels: kToolbarItemLabels,
              hidden: layout.toolbarHidden,
              protectedIds: kToolbarProtectedIds,
              onReorder: (oldIndex, newIndex) => save(
                layout.copyWith(
                  toolbarOrder: movedOrder(
                    layout.toolbarOrder,
                    oldIndex,
                    newIndex,
                  ),
                ),
              ),
              onToggleHidden: (id, hide) {
                final hidden = {...layout.toolbarHidden};
                hide ? hidden.add(id) : hidden.remove(id);
                save(layout.copyWith(toolbarHidden: hidden));
              },
            ),
          ],
        ),
        const GroupLabel('Menu'),
        CardBlock(
          children: [
            _ReorderSection(
              ids: visibleMenuIds,
              labels: kMenuItemLabels,
              hidden: layout.menuHidden,
              protectedIds: kMenuProtectedIds,
              onReorder: (oldIndex, newIndex) {
                // Reorder within the visible rows, then merge back into
                // the stored order so a hidden-on-this-window row (split
                // view on a phone) keeps its slot.
                final reordered = movedOrder(
                  visibleMenuIds,
                  oldIndex,
                  newIndex,
                );
                var next = 0;
                save(
                  layout.copyWith(
                    menuOrder: [
                      for (final id in layout.menuOrder)
                        if (visibleMenuIds.contains(id))
                          reordered[next++]
                        else
                          id,
                    ],
                  ),
                );
              },
              onToggleHidden: (id, hide) {
                final hidden = {...layout.menuHidden};
                hide ? hidden.add(id) : hidden.remove(id);
                save(layout.copyWith(menuHidden: hidden));
              },
            ),
          ],
        ),
        const SizedBox(height: 10),
        CardBlock(
          children: [
            ActionRow(
              iconName: 'refresh',
              title: 'Reset to default order',
              subtitle: layout.isDefault
                  ? 'Already the default layout.'
                  : 'Restores every button and row.',
              trailing: layout.isDefault ? const SizedBox.shrink() : null,
              onTap: () {
                if (layout.isDefault) return;
                save(const CustomiseLayout());
              },
            ),
          ],
        ),
      ],
    );
  }
}

/// One reorderable, hideable list inside a settings card. Compact 44 dp rows.
class _ReorderSection extends StatelessWidget {
  final List<String> ids;
  final Map<String, String> labels;
  final Set<String> hidden;
  final Set<String> protectedIds;
  final void Function(int oldIndex, int newIndex) onReorder;
  final void Function(String id, bool hide) onToggleHidden;

  const _ReorderSection({
    required this.ids,
    required this.labels,
    required this.hidden,
    required this.protectedIds,
    required this.onReorder,
    required this.onToggleHidden,
  });

  @override
  Widget build(BuildContext context) {
    return ReorderableListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: ids.length,
      onReorder: (oldIndex, newIndex) {
        HapticFeedback.selectionClick();
        onReorder(oldIndex, newIndex);
      },
      itemBuilder: (context, index) {
        final id = ids[index];
        final isHidden = hidden.contains(id);
        final isProtected = protectedIds.contains(id);
        return SizedBox(
          key: ValueKey(id),
          height: 44,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 6, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    (labels[id] ?? id).tr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OxideTypography.settingTitle.copyWith(
                      color: isHidden
                          ? OxideColors.textMuted
                          : OxideColors.textPrimary,
                    ),
                  ),
                ),
                if (isProtected)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 10),
                    child: Text(
                      'Always shown'.tr,
                      style: OxideTypography.settingSubtitle,
                    ),
                  )
                else
                  IconButton(
                    tooltip: isHidden
                        ? 'Show ${labels[id] ?? id}'
                        : 'Hide ${labels[id] ?? id}',
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      onToggleHidden(id, !isHidden);
                    },
                    icon: OxideIcon(
                      isHidden ? 'eye_off' : 'eye',
                      size: 18,
                      color: isHidden
                          ? OxideColors.textMuted
                          : OxideColors.accentPrimary,
                    ),
                  ),
                ReorderableDragStartListener(
                  index: index,
                  child: Semantics(
                    label: 'Reorder ${labels[id] ?? id}',
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 12,
                      ),
                      child: OxideIcon(
                        'grip',
                        size: 18,
                        color: OxideColors.textMuted,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
