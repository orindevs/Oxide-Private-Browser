import 'package:flutter/material.dart';

import '../models/reading_item.dart';
import '../models/tab_model.dart';
import '../services/page_actions.dart' show isMenuLink;
import '../services/page_context.dart';
import '../state/split_view.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_glass.dart';
import 'oxide_icon.dart';
import 'page_context_sheet.dart' show cleanPageUrl;

/// Peek: the floating card for a long-pressed link. It shows what is
/// already known locally — the link's title text, its domain and whether
/// Shields are on for that site — and offers Open, Open in split, Save
/// and Copy clean link.
/// Privacy rules:
/// - Nothing is fetched to build the card. No prefetch, no preview
/// request, no favicon lookup: the destination site learns nothing
/// until the user actually opens the link.
/// - Open and Open in split keep the source tab's kind. A private tab
/// peeks into a private tab, an onion tab into an onion (Tor) tab, a
/// standard tab into a standard tab. Peek never downgrades a private
/// or Tor link into a standard tab, and never upgrades one either.
/// - Save (Reading List, written to disk) is standard-only and refuses
/// .onion addresses, exactly like every other save path.
/// - Copy copies the clean link (tracking parameters removed).
enum PeekAction { open, openInSplit, save, copyClean }

/// The kind an Open / Open in split from [source] must use: always the
/// source kind itself.
TabKind peekOpenKind(TabKind source) => source;

/// Actions for a peek at [url] from a tab of [source] kind, in card
/// order. Empty for non-web links (the engine default owns those).
List<PeekAction> peekActionsFor(
  TabKind source,
  String url, {
  bool splitSupported = true,
}) {
  if (!isMenuLink(url)) return const [];
  return [
    PeekAction.open,
    // Split view is tablet/foldable-only (>= 600dp); on a phone the
    // action is not offered at all.
    if (splitSupported) PeekAction.openInSplit,
    if (source == TabKind.standard && ReadingItem.isSaveableUrl(url))
      PeekAction.save,
    PeekAction.copyClean,
  ];
}

String peekActionLabel(PeekAction a, TabKind source) => switch (a) {
  PeekAction.open => switch (source) {
    TabKind.standard => 'Open',
    TabKind.privateTab => 'Open in Private',
    TabKind.onion => 'Open in Tor',
  },
  PeekAction.openInSplit => 'Open in split',
  PeekAction.save => 'Save',
  PeekAction.copyClean => 'Copy clean link',
};

/// Everything the card shows, derived locally from the long-press target.
class PeekPreviewData {
  const PeekPreviewData({
    required this.title,
    required this.domain,
    required this.cleanUrl,
    required this.isSecure,
    required this.shieldsOn,
    required this.source,
  });

  /// Link title text when the page reported one, else the domain.
  final String title;
  final String domain;

  /// The link with tracking parameters removed (display + copy + save).
  final String cleanUrl;
  final bool isSecure;

  /// False only when the user turned Shields off for this exact host.
  final bool shieldsOn;
  final TabKind source;

  String get shieldLabel =>
      shieldsOn ? 'Shields on for this site' : 'Shields off for this site';

  String get kindLabel => switch (source) {
    TabKind.standard => '',
    TabKind.privateTab => 'Private · stays private',
    TabKind.onion => 'Tor · stays in Tor',
  };

  factory PeekPreviewData.fromTarget(
    PageContextTarget target, {
    required TabKind source,
    Set<String> shieldOffHosts = const {},
  }) {
    final uri = Uri.tryParse(target.linkUrl);
    final domain = uri?.host ?? '';
    final reported = target.title.trim().isNotEmpty
        ? target.title.trim()
        : target.altText.trim();
    return PeekPreviewData(
      title: reported.isNotEmpty ? reported : domain,
      domain: domain,
      cleanUrl: cleanPageUrl(target.linkUrl),
      isSecure: uri?.scheme == 'https',
      shieldsOn: !shieldOffHosts.contains(domain.toLowerCase()),
      source: source,
    );
  }
}

/// Shows the Peek card for a long-pressed link. [onAction] runs after the
/// card closes; the caller opens with [peekOpenKind] so the kind rules
/// above hold. Returns false (showing nothing) for non-web links.
bool showPeekPreview(
  BuildContext context, {
  required PageContextTarget target,
  required TabKind source,
  Set<String> shieldOffHosts = const {},
  required void Function(PeekAction action) onAction,
}) {
  if (peekActionsFor(
    source,
    target.linkUrl,
    splitSupported: splitViewSupported(MediaQuery.sizeOf(context).width),
  ).isEmpty) {
    return false;
  }
  final data = PeekPreviewData.fromTarget(
    target,
    source: source,
    shieldOffHosts: shieldOffHosts,
  );
  showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss link preview',
    barrierColor: const Color(0x99000000),
    transitionDuration: const Duration(milliseconds: 180),
    transitionBuilder: (context, animation, _, child) {
      final curved = CurvedAnimation(parent: animation, curve: Curves.easeOut);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
          child: child,
        ),
      );
    },
    pageBuilder: (dialogContext, _, _) => SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
          child: PeekPreviewCard(
            data: data,
            onAction: (action) {
              Navigator.pop(dialogContext);
              onAction(action);
            },
          ),
        ),
      ),
    ),
  );
  return true;
}

/// The floating Peek card itself (OLED surface, ember accent), kept
/// separate so tests can pump it without the dialog route.
class PeekPreviewCard extends StatelessWidget {
  const PeekPreviewCard({
    super.key,
    required this.data,
    required this.onAction,
  });

  final PeekPreviewData data;
  final void Function(PeekAction action) onAction;

  @override
  Widget build(BuildContext context) {
    final actions = peekActionsFor(
      data.source,
      data.cleanUrl,
      splitSupported: splitViewSupported(MediaQuery.sizeOf(context).width),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: OxideGlassSheet(
        margin: EdgeInsets.zero,
        overWeb: true,
        solid: data.source != TabKind.standard,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: OxideColors.accentTint,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Center(
                    child: OxideIcon(
                      data.source == TabKind.onion
                          ? 'onion_circuit'
                          : data.source == TabKind.privateTab
                          ? 'incognito_glasses'
                          : 'globe',
                      size: 19,
                      color: OxideColors.accentPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        data.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: OxideColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        data.domain,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 12.5,
                          color: OxideColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                OxideIcon(
                  data.isSecure ? 'lock' : 'lock_open',
                  size: 16,
                  color: data.isSecure
                      ? OxideColors.statusSuccess
                      : OxideColors.statusBurn,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _chip(
                  icon: data.shieldsOn ? 'shield_check' : 'shield_off',
                  label: data.shieldLabel,
                  color: data.shieldsOn
                      ? OxideColors.statusSuccess
                      : OxideColors.statusBurn,
                ),
                if (data.kindLabel.isNotEmpty)
                  _chip(
                    icon: data.source == TabKind.onion
                        ? 'onion_circuit'
                        : 'incognito_glasses',
                    label: data.kindLabel,
                    color: data.source == TabKind.onion
                        ? OxideColors.statusOnion
                        : OxideColors.textSecondary,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              data.cleanUrl,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 11.5,
                color: OxideColors.textMuted,
              ),
            ),
            const SizedBox(height: 12),
            // Compact 2-column action grid; an odd last action spans.
            for (var i = 0; i < actions.length; i += 2) ...[
              if (i > 0) const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: _actionButton(actions[i], primary: i == 0)),
                  if (i + 1 < actions.length) ...[
                    const SizedBox(width: 8),
                    Expanded(child: _actionButton(actions[i + 1])),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chip({
    required String icon,
    required String label,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          OxideIcon(icon, size: 13, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: OxideColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _actionButton(PeekAction action, {bool primary = false}) {
    final label = peekActionLabel(action, data.source);
    final icon = switch (action) {
      PeekAction.open => 'external_link',
      PeekAction.openInSplit => 'split_view',
      PeekAction.save => 'bookmark',
      PeekAction.copyClean => 'copy',
    };
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: () => onAction(action),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: primary ? OxideColors.accentTint : OxideColors.surfaceCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: primary
                  ? OxideColors.accentPrimary
                  : OxideColors.borderSubtle,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              OxideIcon(
                icon,
                size: 17,
                color: primary
                    ? OxideColors.accentPrimary
                    : OxideColors.textSecondary,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: primary
                        ? OxideColors.accentPrimary
                        : OxideColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
