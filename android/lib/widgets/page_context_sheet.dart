import 'package:flutter/material.dart';

import '../services/app_language.dart';

import 'oxide_glass.dart';

import '../models/tab_model.dart';
import '../services/page_context.dart';
import '../services/request_policy.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

// Long-press menus, Chrome-shaped in Oxide ember glass: preview
// header, then a 56px icon action list with dividers. A link gets
// the link list, an image gets its own image list (Open Image in
// New Tab / Save Image / Copy / Share Image, Chrome's order), media
// its own; link+image shows both under LINK / IMAGE section labels.

/// Every action the page long-press sheet can run.
enum PageAction {
  openNewTab,
  openPrivateTab,
  openTorTab,
  openContainer,
  copyCleanLink,
  downloadLink,
  shareLink,
  openImageNewTab,
  saveImage,
  copyImageUrl,
  shareImage,
  openMediaNewTab,
  saveMedia,
  shareMedia,
  copyUrl,
}

/// The actions for one long press, in the order the sheet shows them.
/// Links come first, then images. Private tabs never get a download (downloads are refused there).
/// Only standard tabs get "Open in Container..", because containers apply to standard tabs.
/// [extensionPage] is true on an add-on page (moz-extension). Share is never offered there, the same as the overflow menu.
List<PageAction> pageActionsFor(
  TabKind source, {
  required bool hasLink,
  required bool hasImage,
  bool hasMedia = false,
  bool extensionPage = false,
}) {
  final out = <PageAction>[];
  if (hasLink) {
    out
      ..add(PageAction.openNewTab)
      ..add(PageAction.openPrivateTab)
      ..add(PageAction.openTorTab);
    if (source == TabKind.standard) out.add(PageAction.openContainer);
    out.add(PageAction.copyCleanLink);
    if (source != TabKind.privateTab) out.add(PageAction.downloadLink);
    if (!extensionPage) out.add(PageAction.shareLink);
  }
  if (hasImage) {
    out.add(PageAction.openImageNewTab);
    if (source != TabKind.privateTab) out.add(PageAction.saveImage);
    out.add(PageAction.copyImageUrl);
    if (!extensionPage) out.add(PageAction.shareImage);
  }
  // Long-pressed video/audio: without these the sheet opened empty.
  if (hasMedia) {
    out.add(PageAction.openMediaNewTab);
    if (source != TabKind.privateTab) out.add(PageAction.saveMedia);
    if (!extensionPage) out.add(PageAction.shareMedia);
  }
  return out;
}

/// The link with tracking parameters removed, for display and copying.
String cleanPageUrl(String url) =>
    RequestPolicy.cleanForShare(url, extraParams: const {'si'}).url;

String pageActionLabel(PageAction a) => switch (a) {
  PageAction.openNewTab => 'Open in New Tab',
  PageAction.openPrivateTab => 'Open in Private Tab',
  PageAction.openTorTab => 'Open in Tor Tab',
  PageAction.openContainer => 'Open in Container...',
  PageAction.copyCleanLink => 'Copy Clean Link',
  PageAction.downloadLink => 'Download Link',
  PageAction.shareLink => 'Share Link',
  PageAction.openImageNewTab => 'Open Image in New Tab',
  PageAction.saveImage => 'Save Image',
  PageAction.copyImageUrl => 'Copy',
  PageAction.shareImage => 'Share Image',
  PageAction.openMediaNewTab => 'Open Media in New Tab',
  PageAction.saveMedia => 'Save Media',
  PageAction.shareMedia => 'Share Media',
  PageAction.copyUrl => 'Copy',
};

String _iconFor(PageAction a) => switch (a) {
  PageAction.openNewTab || PageAction.openMediaNewTab => 'tabs',
  PageAction.openImageNewTab => 'image',
  PageAction.openPrivateTab => 'incognito_glasses',
  PageAction.openTorTab => 'onion_circuit',
  PageAction.openContainer => 'briefcase',
  PageAction.copyCleanLink ||
  PageAction.copyUrl ||
  PageAction.copyImageUrl => 'copy',
  PageAction.downloadLink ||
  PageAction.saveImage ||
  PageAction.saveMedia => 'download',
  PageAction.shareLink ||
  PageAction.shareImage ||
  PageAction.shareMedia => 'share',
};

/// The long-press sheet. [onAction] runs after the sheet closes. [slot] is set only for
/// [PageAction.openContainer], and it is the container the user picked.
Future<void> showPageContextSheet(
  BuildContext context, {
  required PageContextTarget target,
  required TabKind source,
  required List<String> containerNames,
  required void Function(PageAction action, int? slot) onAction,
  bool extensionPage = false,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _PageContextBody(
      target: target,
      source: source,
      containerNames: containerNames,
      onAction: onAction,
      extensionPage: extensionPage,
    ),
  );
}

class _PageContextBody extends StatefulWidget {
  final PageContextTarget target;
  final TabKind source;
  final List<String> containerNames;
  final void Function(PageAction action, int? slot) onAction;
  final bool extensionPage;

  const _PageContextBody({
    required this.target,
    required this.source,
    required this.containerNames,
    required this.onAction,
    this.extensionPage = false,
  });

  @override
  State<_PageContextBody> createState() => _PageContextBodyState();
}

class _PageContextBodyState extends State<_PageContextBody> {
  bool _pickingContainer = false;

  void _run(BuildContext sheetContext, PageAction action, {int? slot}) {
    Navigator.pop(sheetContext);
    widget.onAction(action, slot);
  }

  bool _isImageAction(PageAction a) =>
      a == PageAction.openImageNewTab ||
      a == PageAction.saveImage ||
      a == PageAction.copyImageUrl ||
      a == PageAction.shareImage;
  bool _isMediaAction(PageAction a) =>
      a == PageAction.openMediaNewTab ||
      a == PageAction.saveMedia ||
      a == PageAction.shareMedia;

  @override
  Widget build(BuildContext context) {
    final t = widget.target;
    final actions = pageActionsFor(
      widget.source,
      hasLink: t.hasLink,
      hasImage: t.hasImage,
      hasMedia: t.hasMedia,
      extensionPage: widget.extensionPage,
    );
    final names = widget.containerNames;
    // Section labels only when the press holds more than one kind
    // (link+image); a pure image press is just the image menu.
    final kinds =
        (t.hasLink ? 1 : 0) + (t.hasImage ? 1 : 0) + (t.hasMedia ? 1 : 0);
    String? sectionFor(PageAction a) {
      if (kinds < 2) return null;
      if (_isImageAction(a)) return 'IMAGE';
      if (_isMediaAction(a)) return 'MEDIA';
      return 'LINK';
    }

    final rows = <Widget>[];
    String? lastSection;
    for (var i = 0; i < actions.length; i++) {
      final section = sectionFor(actions[i]);
      if (section != null && section != lastSection) {
        rows.add(_sectionLabel(section));
        lastSection = section;
      } else if (i > 0) {
        rows.add(
          Divider(
            height: 1,
            indent: 68,
            color: OxideColors.borderSubtle.withValues(alpha: 0.6),
          ),
        );
      }
      final action = actions[i];
      rows.add(
        _row(
          context,
          label: pageActionLabel(action),
          icon: _iconFor(action),
          primary: i == 0,
          trailing: action == PageAction.openContainer ? 'chevron_right' : null,
          onTap: action == PageAction.openContainer
              ? () => setState(() => _pickingContainer = true)
              : () => _run(context, action),
        ),
      );
    }
    return OxideGlassSheet(
      overWeb: true,
      solid: widget.source != TabKind.standard,
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      padding: EdgeInsets.zero,
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 560,
            maxHeight: MediaQuery.sizeOf(context).height * 0.88,
          ),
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
                _header(context),
                Divider(height: 1, color: OxideColors.borderSubtle),
                if (_pickingContainer) ...[
                  _row(
                    context,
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
                        context,
                        label: names[slot],
                        translate: false,
                        icon: 'briefcase',
                        onTap: () =>
                            _run(context, PageAction.openContainer, slot: slot),
                      ),
                ] else
                  ...rows,
                const SizedBox(height: 14),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Chrome preview header: icon tile, title/alt text, domain with
  /// lock, and the clean URL. Nothing is fetched to build it — an
  /// image preview would leak the press to the image host, so the
  /// tile is a local icon, never the remote image.
  Widget _header(BuildContext context) {
    final t = widget.target;
    final shown = t.hasLink ? cleanPageUrl(t.linkUrl) : t.srcUrl;
    final uri = Uri.tryParse(shown);
    final domain = uri?.host ?? '';
    final reported = t.altText.trim().isNotEmpty
        ? t.altText.trim()
        : t.title.trim();
    final title = reported.isNotEmpty
        ? reported
        : (domain.isNotEmpty ? domain : shown);
    final secure = uri?.scheme == 'https';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      child: Row(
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
                t.hasImage
                    ? 'image'
                    : t.hasMedia
                    ? 'circle_play'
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
                  title,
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
                      secure ? 'lock' : 'lock_open',
                      size: 13,
                      color: secure
                          ? OxideColors.statusSuccess
                          : OxideColors.statusBurn,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        '$domain · ${(secure ? 'Secure' : 'Not secure').tr}',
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
                const SizedBox(height: 6),
                Text(
                  shown,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 11.5,
                    height: 1.35,
                    color: OxideColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Copy'.tr,
            onPressed: () => _run(context, PageAction.copyUrl),
            icon: OxideIcon('copy', size: 18, color: OxideColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
          color: OxideColors.textMuted,
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context, {
    required String label,
    required String icon,
    required VoidCallback onTap,
    bool translate = true,
    bool primary = false,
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
}
