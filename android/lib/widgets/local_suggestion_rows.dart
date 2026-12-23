import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/local_suggestions.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

/// Rows for on-device omnibox suggestions (history/bookmarks/speed dials).
/// Shared by the browser address bar and the Home search prompt.
class LocalSuggestionRows extends StatelessWidget {
  const LocalSuggestionRows({
    super.key,
    required this.suggestions,
    required this.onTap,
  });

  final List<LocalSuggestion> suggestions;
  final ValueChanged<LocalSuggestion> onTap;

  String _iconFor(LocalSuggestionKind kind) => switch (kind) {
    LocalSuggestionKind.bookmark => 'bookmark',
    LocalSuggestionKind.speedDial => 'star',
    LocalSuggestionKind.history => 'history',
  };

  @override
  Widget build(BuildContext context) {
    if (suggestions.isEmpty) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final s in suggestions)
          Semantics(
            button: true,
            label: '${s.title}, ${s.host}',
            child: InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                onTap(s);
              },
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Row(
                  children: [
                    OxideIcon(
                      _iconFor(s.kind),
                      color: OxideColors.textSecondary,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 14,
                              color: OxideColors.textPrimary,
                            ),
                          ),
                          Text(
                            s.host,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 11,
                              color: OxideColors.textMuted,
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
      ],
    );
  }
}
