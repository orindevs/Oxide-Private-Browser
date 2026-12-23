import 'package:flutter/material.dart';

import 'oxide_glass.dart';

import '../models/tab_model.dart';
import '../services/page_context.dart';
import '../services/request_policy.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

// The page long-press sheet is opaque and fixed-dark, like the ⋮ menu.
const Color _kSheetBorder = Color(0xFF2C2C2E);
const Color _kText = Color(0xFFF2F2F7);
const Color _kTextSecondary = Color(0xFFAEAEB2);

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
  PageAction.shareImage => 'Share Image',
  PageAction.openMediaNewTab => 'Open Media in New Tab',
  PageAction.saveMedia => 'Save Media',
  PageAction.shareMedia => 'Share Media',
  PageAction.copyUrl => 'Copy',
};

String _iconFor(PageAction a) => switch (a) {
  PageAction.openNewTab ||
  PageAction.openImageNewTab ||
  PageAction.openMediaNewTab => 'tabs',
  PageAction.openPrivateTab => 'incognito_glasses',
  PageAction.openTorTab => 'onion_circuit',
  PageAction.openContainer => 'briefcase',
  PageAction.copyCleanLink || PageAction.copyUrl => 'copy',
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
    final shown = t.hasLink ? cleanPageUrl(t.linkUrl) : t.srcUrl;
    final names = widget.containerNames;
    return OxideGlassSheet(
      overWeb: true,
      solid: widget.source != TabKind.standard,
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
      child: SafeArea(
        top: false,
        // Link+image actions (and container rows) scroll in a capped sheet.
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
                      color: _kSheetBorder,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                // Header: the clean URL, with a copy icon.
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 4, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          shown,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 12,
                            color: _kTextSecondary,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Copy',
                        onPressed: () => _run(context, PageAction.copyUrl),
                        icon: OxideIcon(
                          'copy',
                          size: 18,
                          color: _kTextSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_pickingContainer) ...[
                  InkWell(
                    onTap: () => setState(() => _pickingContainer = false),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      child: Text(
                        'Back',
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 14,
                          color: _kTextSecondary,
                        ),
                      ),
                    ),
                  ),
                  if (names.every((n) => n.isEmpty))
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                      child: Text(
                        'No containers yet. Set them up in Settings.',
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 13,
                          color: _kTextSecondary,
                        ),
                      ),
                    ),
                  for (var slot = 0; slot < names.length; slot++)
                    if (names[slot].isNotEmpty)
                      _row(
                        context,
                        label: names[slot],
                        icon: 'briefcase',
                        onTap: () =>
                            _run(context, PageAction.openContainer, slot: slot),
                      ),
                ] else
                  for (final action in actions)
                    _row(
                      context,
                      label: pageActionLabel(action),
                      icon: _iconFor(action),
                      onTap: action == PageAction.openContainer
                          ? () => setState(() => _pickingContainer = true)
                          : () => _run(context, action),
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context, {
    required String label,
    required String icon,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(
          children: [
            OxideIcon(icon, size: 20, color: _kTextSecondary),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 15,
                  color: _kText,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
