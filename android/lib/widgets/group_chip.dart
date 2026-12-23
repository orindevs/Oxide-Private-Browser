import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/tab_group.dart';
import '../models/tab_model.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';

/// The group a tab belongs to, or null. Standard tabs only: a private or
/// onion tab never carries a group, whatever a stale model says.
TabGroup? groupOfTab(TabModel tab, List<TabGroup> groups) {
  if (tab.kind != TabKind.standard || tab.groupId == null) return null;
  for (final g in groups) {
    if (g.id == tab.groupId) return g;
  }
  return null;
}

/// How many open tabs are in [groupId].
int groupMemberCount(String groupId, List<TabModel> tabs) =>
    tabs.where((t) => t.groupId == groupId).length;

/// Group chip for the browser chrome: the group's colour dot and name (with
/// its open-tab count), shown next to the address pill when the active tab
/// is in a group. Tapping it opens the tab grid, where the group card lives.
class GroupChip extends StatelessWidget {
  final TabGroup group;
  final int memberCount;
  final VoidCallback? onTap;

  const GroupChip({
    super.key,
    required this.group,
    required this.memberCount,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final chip = Container(
      key: const ValueKey('group-chip'),
      constraints: const BoxConstraints(maxWidth: 132),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: group.color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: group.color.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: group.color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              group.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: OxideColors.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 5),
          Text(
            '$memberCount',
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: group.color,
            ),
          ),
        ],
      ),
    );
    return Semantics(
      button: onTap != null,
      label:
          'Group ${group.name}, $memberCount tab${memberCount == 1 ? '' : 's'}'
          '${onTap == null ? '' : '. Tap to open the tab grid.'}',
      child: ExcludeSemantics(
        child: onTap == null
            ? chip
            : GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  HapticFeedback.selectionClick();
                  onTap!();
                },
                child: chip,
              ),
      ),
    );
  }
}
