import 'package:flutter/material.dart';

import '../services/app_language.dart';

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

/// Long-press link menu, Chrome-shaped: a preview header (title,
/// domain, clean URL — all already known locally) over the exact
/// Chrome action list, mapped to Oxide: Open, Open in new tab,
/// Open in Private Tab, Open in Tor Tab, Open in Container...,
/// Save to Reading List, Copy clean link, Download Link, Share Link
/// (plus Open in split on tablet/foldable). Ember glass, Lucide icons,
/// 56px rows, dividers, drag handle, bottom spacing.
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
enum PeekAction {
  open,
  openNewTab,
  openInSplit,
  openPrivateTab,
  openTorTab,
  openContainer,
  save,
  copyClean,
  downloadLink,
  shareLink,
}

/// [slot] is set only for [PeekAction.openContainer].
typedef PeekActionCallback = void Function(PeekAction action, int? slot);

/// The kind an Open / Open in split from [source] must use: always the
/// source kind itself.
TabKind peekOpenKind(TabKind source) => source;

/// Actions for a peek at [url] from a tab of [source] kind, in card
/// order. Empty for non-web links (the engine default owns those).
List<PeekAction> peekActionsFor(
  TabKind source,
  String url, {
  bool splitSupported = true,
  bool extensionPage = false,
}) {
  if (!isMenuLink(url)) return const [];
  return [
    PeekAction.open,
    PeekAction.openNewTab,
    if (splitSupported) PeekAction.openInSplit,
    // Chrome's Incognito row, Oxide-mapped. Only from standard: from
    // Private it is redundant, from Tor it would downgrade the link
    // out of Tor, so it is never offered there.
    if (source == TabKind.standard) PeekAction.openPrivateTab,
    if (source != TabKind.onion) PeekAction.openTorTab,
    if (source == TabKind.standard) PeekAction.openContainer,
    if (source == TabKind.standard && ReadingItem.isSaveableUrl(url))
      PeekAction.save,
    PeekAction.copyClean,
    // Downloads are refused in Private tabs, so no dead row there.
    if (source != TabKind.privateTab) PeekAction.downloadLink,
    if (!extensionPage) PeekAction.shareLink,
  ];
}

String peekActionLabel(PeekAction a, TabKind source) => switch (a) {
  PeekAction.open => switch (source) {
    TabKind.standard => 'Open',
    TabKind.privateTab => 'Open in Private',
    TabKind.onion => 'Open in Tor',
  },
  PeekAction.openNewTab => 'Open in New Tab',
  PeekAction.openInSplit => 'Open in split',
  PeekAction.openPrivateTab => 'Open in Private Tab',
  PeekAction.openTorTab => 'Open in Tor Tab',
  PeekAction.openContainer => 'Open in Container...',
  PeekAction.save => 'Save to Reading List',
  PeekAction.copyClean => 'Copy clean link',
  PeekAction.downloadLink => 'Download Link',
  PeekAction.shareLink => 'Share Link',
};

String peekActionIcon(PeekAction a) => switch (a) {
  PeekAction.open => 'external_link',
  PeekAction.openNewTab => 'tabs',
  PeekAction.openInSplit => 'split_view',
  PeekAction.openPrivateTab => 'incognito_glasses',
  PeekAction.openTorTab => 'onion_circuit',
  PeekAction.openContainer => 'briefcase',
  PeekAction.save => 'bookmark',
  PeekAction.copyClean => 'copy',
  PeekAction.downloadLink => 'download',
  PeekAction.shareLink => 'share',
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

/// Shows the long-press link menu as a Chrome-style bottom sheet.
/// [onAction] runs after the sheet closes; the caller opens with
/// [peekOpenKind] so the kind rules above hold. Returns false
/// (showing nothing) for non-web links.
bool showPeekPreview(
  BuildContext context, {
  required PageContextTarget target,
  required TabKind source,
  Set<String> shieldOffHosts = const {},
  List<String> containerNames = const [],
  bool extensionPage = false,
  required PeekActionCallback onAction,
}) {
  if (peekActionsFor(
    source,
    target.linkUrl,
    splitSupported: splitViewSupported(MediaQuery.sizeOf(context).width),
    extensionPage: extensionPage,
  ).isEmpty) {
    return false;
  }
  final data = PeekPreviewData.fromTarget(
    target,
    source: source,
    shieldOffHosts: shieldOffHosts,
  );
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0x99000000),
    builder: (sheetContext) => PeekPreviewCard(
      data: data,
      containerNames: containerNames,
      extensionPage: extensionPage,
      onAction: (action, slot) {
        Navigator.pop(sheetContext);
        onAction(action, slot);
      },
    ),
  );
  return true;
}

/// The Chrome-shaped link menu itself: preview header, then the
/// action list. Kept separate so tests/goldens can pump it directly.
class PeekPreviewCard extends StatefulWidget {
  const PeekPreviewCard({
    super.key,
    required this.data,
    required this.onAction,
    this.containerNames = const [],
    this.extensionPage = false,
  });

  final PeekPreviewData data;
  final PeekActionCallback onAction;
  final List<String> containerNames;
  final bool extensionPage;

  @override
  State<PeekPreviewCard> createState() => _PeekPreviewCardState();
}

class _PeekPreviewCardState extends State<PeekPreviewCard> {
  bool _pickingContainer = false;

  PeekPreviewData get data => widget.data;

  @override
  Widget build(BuildContext context) {
    final actions = peekActionsFor(
      data.source,
      data.cleanUrl,
      splitSupported: splitViewSupported(MediaQuery.sizeOf(context).width),
      extensionPage: widget.extensionPage,
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: 560,
        maxHeight: MediaQuery.sizeOf(context).height * 0.88,
      ),
      child: OxideGlassSheet(
        margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
        overWeb: true,
        solid: data.source != TabKind.standard,
        padding: EdgeInsets.zero,
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 10),
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: OxideColors.borderSubtle,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                _header(),
                Divider(height: 1, color: OxideColors.borderSubtle),
                if (_pickingContainer)
                  ..._containerRows()
                else
                  for (var i = 0; i < actions.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        indent: 68,
                        color: OxideColors.borderSubtle.withValues(alpha: 0.6),
                      ),
                    _row(
                      label: peekActionLabel(actions[i], data.source),
                      icon: peekActionIcon(actions[i]),
                      primary: actions[i] == PeekAction.open,
                      trailing: actions[i] == PeekAction.openContainer
                          ? 'chevron_right'
                          : null,
                      onTap: actions[i] == PeekAction.openContainer
                          ? () => setState(() => _pickingContainer = true)
                          : () => widget.onAction(actions[i], null),
                    ),
                  ],
                const SizedBox(height: 14),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: OxideColors.accentTint,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: OxideColors.borderSubtle),
                ),
                child: Center(
                  child: OxideIcon(
                    data.source == TabKind.onion
                        ? 'onion_circuit'
                        : data.source == TabKind.privateTab
                        ? 'incognito_glasses'
                        : 'globe',
                    size: 22,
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
                        fontSize: 16,
                        height: 1.25,
                        fontWeight: FontWeight.w600,
                        color: OxideColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        OxideIcon(
                          data.isSecure ? 'lock' : 'lock_open',
                          size: 13,
                          color: data.isSecure
                              ? OxideColors.statusSuccess
                              : OxideColors.statusBurn,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            '${data.domain} · '
                            '${(data.isSecure ? 'Secure' : 'Not secure').tr}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 12.5,
                              color: OxideColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            data.cleanUrl,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 11.5,
              height: 1.35,
              color: OxideColors.textMuted,
            ),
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
        ],
      ),
    );
  }

  List<Widget> _containerRows() {
    final names = widget.containerNames;
    return [
      _row(
        label: 'Back',
        icon: 'back',
        onTap: () => setState(() => _pickingContainer = false),
      ),
      if (names.every((n) => n.isEmpty))
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Text(
            'No containers yet. Set them up in Settings.'.tr,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              color: OxideColors.textSecondary,
            ),
          ),
        ),
      for (var slot = 0; slot < names.length; slot++)
        if (names[slot].isNotEmpty)
          _row(
            label: names[slot],
            icon: 'briefcase',
            translate: false,
            onTap: () => widget.onAction(PeekAction.openContainer, slot),
          ),
    ];
  }

  Widget _row({
    required String label,
    required String icon,
    required VoidCallback onTap,
    bool primary = false,
    bool translate = true,
    String? trailing,
  }) {
    final shown = translate ? label.tr : label;
    return Semantics(
      button: true,
      label: shown,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              OxideIcon(
                icon,
                size: 22,
                color: primary
                    ? OxideColors.accentPrimary
                    : OxideColors.textSecondary,
              ),
              const SizedBox(width: 26),
              Expanded(
                child: Text(
                  shown,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 15.5,
                    fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
                    color: primary
                        ? OxideColors.accentPrimary
                        : OxideColors.textPrimary,
                  ),
                ),
              ),
              if (trailing != null)
                OxideIcon(trailing, size: 18, color: OxideColors.textMuted),
            ],
          ),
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
            label.tr,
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
}
