import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../services/app_language.dart';

import '../state/browser_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'oxide_glass.dart';
import 'oxide_layout.dart';

/// Lists the standard tabs closed this session. Tapping one reopens it in a new standard tab.
void showRecentlyClosedSheet(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (sheetContext) => Consumer(
      builder: (context, ref, _) {
        final items = ref.watch(browserProvider).recentlyClosed;
        return OxideGlassSheet(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
          // Up to 10 rows must scroll within a capped height.
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.85,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Recently closed'.tr, style: OxideTypography.screenHeader),
                  const SizedBox(height: 4),
                  Text(
                    'Standard tabs you closed since opening Oxide. The list clears when Oxide restarts.'.tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 12,
                      height: 1.4,
                      color: OxideColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (items.isEmpty)
                    Center(
                      child: OxideEmptyState(
                        compact: true,
                        icon: 'history',
                        title: 'No recently closed tabs'.tr,
                        message:
                            ('Standard tabs you close '
                            'appear here so you can reopen them.').tr,
                      ),
                    )
                  else
                    for (final item in items)
                      InkWell(
                        onTap: () {
                          Navigator.pop(sheetContext);
                          ref
                              .read(browserProvider.notifier)
                              .reopenClosedTab(item);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          child: Row(
                            children: [
                              OxideIcon(
                                'tabs',
                                size: 18,
                                color: OxideColors.textSecondary,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.title.isEmpty
                                          ? (Uri.tryParse(item.url)?.host ??
                                                item.url)
                                          : item.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontFamily: OxideTypography.ui,
                                        fontSize: 14,
                                        color: OxideColors.textPrimary,
                                      ),
                                    ),
                                    Text(
                                      Uri.tryParse(item.url)?.host ?? item.url,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontFamily: OxideTypography.ui,
                                        fontSize: 12,
                                        color: OxideColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  if (items.isNotEmpty)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () => ref
                            .read(browserProvider.notifier)
                            .forgetClosedTabs(),
                        child: Text(
                          'Clear list'.tr,
                          style: TextStyle(
                            color: OxideColors.statusBurn,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
