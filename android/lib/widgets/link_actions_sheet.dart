import 'package:flutter/material.dart';

import '../models/tab_model.dart';
import '../services/app_language.dart';
import '../services/page_actions.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'oxide_glass.dart';

/// The menu shown after a long press on a web link. [onAction] runs the chosen action.
void showLinkActionsSheet(
  BuildContext context, {
  required String url,
  required TabKind source,
  required void Function(LinkAction action) onAction,
}) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => OxideGlassSheet(
      overWeb: true,
      solid: source != TabKind.standard,
      padding: const EdgeInsets.fromLTRB(8, 14, 8, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Text(
              url,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 12,
                color: OxideColors.textSecondary,
              ),
            ),
          ),
          for (final action in linkActionsFor(source))
            InkWell(
              onTap: () {
                Navigator.pop(sheetContext);
                onAction(action);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                child: Row(
                  children: [
                    _iconFor(action),
                    const SizedBox(width: 14),
                    Text(
                      _labelFor(action).tr,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 15,
                        color: OxideColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

String _labelFor(LinkAction a) => switch (a) {
  LinkAction.openNewTab => 'Open in new tab',
  LinkAction.openPrivateTab => 'Open in private tab',
  LinkAction.download => 'Download link',
  LinkAction.copy => 'Copy link',
  LinkAction.share => 'Share link',
};

Widget _iconFor(LinkAction a) {
  switch (a) {
    case LinkAction.openPrivateTab:
      return OxideIcon(
        'incognito_glasses',
        size: 20,
        color: OxideColors.textSecondary,
      );
    case LinkAction.openNewTab:
      return OxideIcon('tabs', size: 20, color: OxideColors.textSecondary);
    case LinkAction.download:
      return OxideIcon('download', size: 20, color: OxideColors.textSecondary);
    case LinkAction.copy:
      return OxideIcon('copy', size: 20, color: OxideColors.textSecondary);
    case LinkAction.share:
      return OxideIcon('share', size: 20, color: OxideColors.textSecondary);
  }
}
