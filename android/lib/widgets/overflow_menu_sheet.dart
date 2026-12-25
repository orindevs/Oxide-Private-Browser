import 'package:flutter/material.dart';

import 'oxide_glass.dart';

import '../theme/oxide_motion.dart';

import 'package:flutter/services.dart';

import '../services/customise_layout.dart';
import '../services/app_language.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

// The menu card is opaque and fixed-dark, so bright page content cannot bleed through.
// The colours are local to the menu, so the other screens keep their theme colours.
const Color _kScrim = Color(0x66000000); // 40% black behind the menu
const Color _kDivider = Color(0xFF2C2C2E);
const Color _kText = Color(0xFFF2F2F7);
const Color _kTextSecondary = Color(0xFFAEAEB2);
const Color _kTextMuted = Color(0xFF6C6C70);
const Color _kToggleOff = Color(0xFF3A3A3C);
// Rows are 44 dp (minimum touch target), icons 18 dp, text 14 dp; the list scrolls if needed.
const double _kRowHeight = 44;
const double _kMenuIcon = 18;
const double _kMenuWidth = 276;
const double _kMenuMaxFraction =
    0.67; // with 44 dp rows the list scrolls; top of screen stays uncovered

/// 3-dot overflow menu. It opens above the ⋮ button when anchorRect is given (bottom bar),
/// and under the top-right corner otherwise.
/// One-handed layout: Settings sits at the top, and the quick actions sit at the
/// bottom, nearest the ⋮ button and the thumb.
class OverflowMenuSheet extends StatefulWidget {
  final bool anchorTopRight;
  final VoidCallback onOpenSettings;
  final VoidCallback onNewTab;

  /// Names of the containers (empty string = unused slot). Only standard tabs use them.
  final List<String> containerNames;
  final ValueChanged<int>? onNewContainerTab;
  final VoidCallback onNewPrivateTab;
  final VoidCallback? onNewOnionTab;
  final VoidCallback onOpenBookmarks;
  final VoidCallback onOpenHistory;
  final VoidCallback onOpenDownloads;

  /// Opens the Extensions screen ( the row is wired from both callers).
  final VoidCallback? onOpenExtensions;

  /// Reload in the first slot of the quick row (replaces Back). Shows Stop while loading.
  /// Hidden when null, e.g. on the Home screen.
  final VoidCallback? onReload;
  final bool isLoading;
  final VoidCallback onFindInPage;
  final VoidCallback? onRecentlyClosed; // Shown only when provided
  final VoidCallback onToggleReader;
  final VoidCallback? onSaveToReadingList;

  /// Send this tab to another synced device. Shown only when set; the
  /// caller sets it only for a standard tab on a web page (private and
  /// onion tabs never offer it).
  final VoidCallback? onSendToDevice;

  /// Split view (dual-live): opens the second-pane picker, or ends split
  /// view when [isSplitView]. Shown only when set (a second eligible tab
  /// exists, or split is already on).
  final VoidCallback? onSplitView;
  final bool isSplitView;
  final VoidCallback? onTranslatePage;

  /// Page actions, shown only when set (standard web tabs):
  /// full-page screenshot, local page archive, and the page-archives
  /// list. (No Share-as-QR row: QR lives in the Clean Share sheet
  /// behind the Share quick action — owner.)
  final VoidCallback? onFullPageScreenshot;
  final VoidCallback? onArchivePage;
  final VoidCallback? onOpenPageArchives;
  final VoidCallback? onDownloadMedia;
  final VoidCallback? onSaveClipping;

  /// Add to Home screen (pinned shortcut). Shown only when set; the caller
  /// sets it only for a standard tab on an https page.
  final VoidCallback? onAddToHome;
  final VoidCallback onToggleDesktop;
  final VoidCallback? onFillPassword;
  final VoidCallback onOpenShields;
  final VoidCallback onForward;
  final VoidCallback onBookmark;
  final VoidCallback onSaveOffline;
  final VoidCallback onShareClean;
  final bool canGoForward;
  final bool isBookmarked;
  final bool isDesktopSite;
  final bool isReaderMode;

  /// False on Home / no web page: page-only rows (Find, Reader, Translate,
  /// screenshot, archive, media, clipping, Desktop, Fill, Site
  /// controls) and the quick-action row are hidden entirely, not shown
  /// disabled — Home has nothing to translate, find in, or share. Library
  /// rows (Page archives, Extensions, Bookmarks, History, Downloads) stay.
  final bool pageActionsEnabled;

  /// Customise layout (Appearance): menu row order + hidden rows.
  /// Defaults keep the built-in order; callers pass the saved layout.
  final CustomiseLayout layout;

  /// Where the ⋮ button that opened the menu sits, in screen coordinates. When given, the menu
  /// opens just above that button (bottom bar). When null, it opens under the top-right corner.
  final Rect? anchorRect;

  /// Height of the bottom bar when the menu opens from it. The menu sits 16 px above that.
  final double bottomClearance;

  const OverflowMenuSheet({
    super.key,
    this.anchorTopRight = true,
    this.anchorRect,
    this.bottomClearance = 0,
    required this.onOpenSettings,
    required this.onNewTab,
    this.containerNames = const [],
    this.onNewContainerTab,
    required this.onNewPrivateTab,
    this.onNewOnionTab,
    required this.onOpenBookmarks,
    required this.onOpenHistory,
    required this.onOpenDownloads,
    this.onOpenExtensions,
    this.onReload,
    this.isLoading = false,
    required this.onFindInPage,
    this.onRecentlyClosed,
    required this.onToggleReader,
    this.onSaveToReadingList,
    this.onSendToDevice,
    this.onSplitView,
    this.isSplitView = false,
    this.onTranslatePage,
    this.onFullPageScreenshot,
    this.onArchivePage,
    this.onOpenPageArchives,
    this.onDownloadMedia,
    this.onSaveClipping,
    this.onAddToHome,
    required this.onToggleDesktop,
    this.onFillPassword,
    required this.onOpenShields,
    required this.onForward,
    required this.onBookmark,
    required this.onSaveOffline,
    required this.onShareClean,
    this.canGoForward = false,
    this.isBookmarked = false,
    this.isDesktopSite = false,
    this.isReaderMode = false,
    this.pageActionsEnabled = true,
    this.layout = const CustomiseLayout(),
  });

  @override
  State<OverflowMenuSheet> createState() => _OverflowMenuSheetState();
}

class _OverflowMenuSheetState extends State<OverflowMenuSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _scale;
  late final Animation<double> _fade;

  @override
  void initState() {
    super.initState();
    // Large token: the card scales/fades in over the first half, rows
    // stagger in from the anchor over the rest (see _stagger).
    _ctrl = AnimationController(vsync: this, duration: OxideMotion.large);
    _scale = Tween<double>(begin: 0.92, end: 1.0).animate(
      CurvedAnimation(
        parent: _ctrl,
        curve: const Interval(0, 0.55, curve: OxideMotion.emphasizedDecelerate),
      ),
    );
    _fade = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0, 0.45, curve: OxideMotion.emphasizedDecelerate),
    );
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _close() => Navigator.of(context).pop();

  /// Rows cascade in from the anchor corner: the row nearest the ⋮ button
  /// (bottom of the card) appears first, each row above it ~16 ms later
  /// (capped, so a long menu does not keep the top rows waiting), fading
  /// and rising 8 dp into place. Under Reduced Motion the controller
  /// duration is zero and every row is simply there.
  List<Widget> _staggeredRows(List<Widget> rows) => [
    for (var i = 0; i < rows.length; i++)
      _stagger(rows[i], rows.length - 1 - i),
  ];

  Widget _stagger(Widget child, int stepFromAnchor) {
    final start = (stepFromAnchor > 12 ? 12 : stepFromAnchor) * 0.04;
    return AnimatedBuilder(
      animation: _ctrl,
      child: child,
      builder: (context, child) {
        final t = Interval(
          start,
          start + 0.5,
          curve: OxideMotion.emphasizedDecelerate,
        ).transform(_ctrl.value);
        return IgnorePointer(
          // A row still waiting its stagger turn is invisible; it must not
          // take the tap meant for what is actually on screen.
          ignoring: t < 0.05,
          child: Opacity(
            opacity: t,
            child: Transform.translate(
              offset: Offset(0, 8 * (1 - t)),
              child: child,
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top + 8;
    final screen = MediaQuery.of(context).size;
    final anchor = widget.anchorRect;
    final fromBottom = anchor != null;
    // Above the bottom bar, at the right edge (owner spec): bottom = bar height + 16, right = 12.
    final menuRight = fromBottom ? 12.0 : 8.0;
    // 12 dp above the bottom dock, and at most 67% of the screen tall.
    final menuBottom = fromBottom ? widget.bottomClearance + 12 : 0.0;
    // The 1 dp border adds 2 dp to the card, so the inner limit is 2 dp smaller.
    final menuMaxHeight = fromBottom
        ? screen.height * _kMenuMaxFraction - 2
        : screen.height - top - 24;
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          // 40% black scrim behind the card. Tapping it closes the menu.
          Positioned.fill(
            child: Semantics(
              button: true,
              enabled: true,
              label: 'Close menu'.tr,
              onTap: _close,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _close,
                child: FadeTransition(
                  opacity: _fade,
                  child: const ColoredBox(
                    color: _kScrim,
                    child: SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: fromBottom ? null : top,
            bottom: fromBottom ? menuBottom : null,
            right: menuRight,
            // 276 dp, so the five quick-action columns each have room for "Bookmark" at 10 dp.
            width: _kMenuWidth,
            child: FadeTransition(
              opacity: _fade,
              child: ScaleTransition(
                // Grow out of the ⋮ button's corner: bottom-right for the
                // bottom bar (both current callers), top-right otherwise.
                alignment: fromBottom
                    ? Alignment.bottomRight
                    : Alignment.topRight,
                scale: _scale,
                child: OxideGlassBox(
                  radius: 20,
                  overWeb: true,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: menuMaxHeight),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // The rows scroll if the screen is short. The quick actions are pinned below them,
                        // so they are always within thumb reach.
                        Flexible(
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: _staggeredRows(_orderedRows()),
                            ),
                          ),
                        ),
                        // Bottom of the card, closest to the ⋮ button and the thumb. Pinned, not
                        // scrolled. Page-only: hidden on Home, where Reload/Forward/Bookmark/
                        // Save/Share have nothing to act on.
                        if (widget.pageActionsEnabled) ...[
                          _stagger(_divider(), 0),
                          _stagger(_quickActionsRow(), 0),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Menu rows by id, in the user's Customise order with hidden rows removed.
  /// Conditional rows exist only when their callback/page state allows them;
  /// the quick-action row stays pinned below and is not customisable.
  List<Widget> _orderedRows() {
    final page = widget.pageActionsEnabled;
    final byId = <String, List<Widget>>{
      'settings': [
        _menuItem(
          iconName: 'settings',
          label: 'Settings'.tr,
          onTap: widget.onOpenSettings,
        ),
      ],
      'newTab': [
        _menuItem(iconName: 'plus', label: 'New tab'.tr, onTap: widget.onNewTab),
      ],
      'containerTabs': [
        if (widget.onNewContainerTab != null)
          for (int slot = 0; slot < widget.containerNames.length; slot++)
            if (widget.containerNames[slot].isNotEmpty)
              _menuItem(
                iconName: 'tabs',
                label: 'New tab in ${widget.containerNames[slot]}',
                onTap: () => widget.onNewContainerTab!(slot),
              ),
      ],
      'privateTab': [
        _menuItem(
          iconWidget: OxideIcon(
            'incognito_glasses',
            size: _kMenuIcon,
            color: _kTextSecondary,
          ),
          label: 'New private tab'.tr,
          onTap: widget.onNewPrivateTab,
        ),
      ],
      'onionTab': [
        if (widget.onNewOnionTab != null)
          _menuItem(
            iconWidget: OxideIcon(
              'onion_circuit',
              size: _kMenuIcon,
              color: OxideColors.statusOnion,
            ),
            label: 'New onion tab'.tr,
            onTap: widget.onNewOnionTab!,
          ),
      ],
      'recentlyClosed': [
        if (widget.onRecentlyClosed != null)
          _menuItem(
            iconName: 'tabs',
            label: 'Recently closed'.tr,
            onTap: widget.onRecentlyClosed!,
          ),
      ],
      'find': [
        if (page)
          _menuItem(
            iconName: 'find',
            label: 'Find in page'.tr,
            onTap: widget.onFindInPage,
          ),
      ],
      'reader': [
        if (page)
          _menuItem(
            iconName: 'reader',
            label: 'Reader Mode'.tr,
            onTap: widget.onToggleReader,
            toggled: widget.isReaderMode,
            trailing: _toggle(widget.isReaderMode),
          ),
      ],
      'splitView': [
        if (page && widget.onSplitView != null)
          _menuItem(
            iconName: 'split_view',
            label: widget.isSplitView ? 'Close split view' : 'Split view',
            onTap: widget.onSplitView!,
            toggled: widget.isSplitView,
            trailing: _toggle(widget.isSplitView),
          ),
      ],
      'readingList': [
        if (page && widget.onSaveToReadingList != null)
          _menuItem(
            iconName: 'book_marked',
            label: 'Save to Reading List'.tr,
            onTap: widget.onSaveToReadingList!,
          ),
      ],
      'sendToDevice': [
        if (page && widget.onSendToDevice != null)
          _menuItem(
            iconName: 'send',
            label: 'Send this tab to device'.tr,
            onTap: widget.onSendToDevice!,
          ),
      ],
      'translate': [
        if (page && widget.onTranslatePage != null)
          _menuItem(
            iconName: 'languages',
            label: 'Translate page'.tr,
            onTap: widget.onTranslatePage!,
          ),
      ],
      'screenshot': [
        if (page && widget.onFullPageScreenshot != null)
          _menuItem(
            iconName: 'camera',
            label: 'Full-page screenshot'.tr,
            onTap: widget.onFullPageScreenshot!,
          ),
      ],
      'archivePage': [
        if (page && widget.onArchivePage != null)
          _menuItem(
            iconName: 'archive',
            label: 'Archive page (local)'.tr,
            onTap: widget.onArchivePage!,
          ),
      ],
      'downloadMedia': [
        if (page && widget.onDownloadMedia != null)
          _menuItem(
            iconName: 'circle_play',
            label: 'Download media'.tr,
            onTap: widget.onDownloadMedia!,
          ),
      ],
      'clipping': [
        if (page && widget.onSaveClipping != null)
          _menuItem(
            iconName: 'file_text',
            label: 'Save clipping to Notes'.tr,
            onTap: widget.onSaveClipping!,
          ),
      ],
      'addToHome': [
        if (page && widget.onAddToHome != null)
          _menuItem(
            iconName: 'pin',
            label: 'Add to Home screen'.tr,
            onTap: widget.onAddToHome!,
          ),
      ],
      'desktop': [
        if (page)
          _menuItem(
            iconName: 'desktop',
            label: 'Desktop site'.tr,
            onTap: widget.onToggleDesktop,
            toggled: widget.isDesktopSite,
            trailing: _toggle(widget.isDesktopSite),
          ),
      ],
      'fillPassword': [
        if (page && widget.onFillPassword != null)
          _menuItem(
            iconName: 'key',
            label: 'Fill password'.tr,
            onTap: widget.onFillPassword!,
          ),
      ],
      'siteControls': [
        if (page)
          _menuItem(
            iconWidget: OxideIcon(
              'oxide_shield',
              size: _kMenuIcon,
              color: OxideColors.accentPrimary,
            ),
            label: 'Site controls'.tr,
            onTap: widget.onOpenShields,
          ),
      ],
      'pageArchives': [
        if (widget.onOpenPageArchives != null)
          _menuItem(
            iconName: 'archive',
            label: 'Page archives'.tr,
            onTap: widget.onOpenPageArchives!,
          ),
      ],
      'extensions': [
        if (widget.onOpenExtensions != null)
          _menuItem(
            iconName: 'extensions',
            label: 'Extensions'.tr,
            onTap: widget.onOpenExtensions!,
          ),
      ],
      'bookmarks': [
        _menuItem(
          iconName: 'bookmark',
          label: 'Bookmarks'.tr,
          onTap: widget.onOpenBookmarks,
        ),
      ],
      'history': [
        _menuItem(
          iconName: 'history',
          label: 'History'.tr,
          onTap: widget.onOpenHistory,
        ),
      ],
      'downloads': [
        _menuItem(
          iconName: 'download',
          label: 'Downloads'.tr,
          onTap: widget.onOpenDownloads,
        ),
      ],
    };
    final rows = <Widget>[];
    // Group dividers follow their anchor row, so the default layout keeps
    // its Settings / tabs / page / library grouping after a reorder.
    const dividerAfter = {'settings', 'recentlyClosed', 'siteControls'};
    final visible = [
      for (final id in widget.layout.menuOrder)
        if (widget.layout.menuVisible(id) && (byId[id]?.isNotEmpty ?? false))
          id,
    ];
    for (var i = 0; i < visible.length; i++) {
      rows.addAll(byId[visible[i]]!);
      if (dividerAfter.contains(visible[i]) && i < visible.length - 1) {
        rows.add(_divider());
      }
    }
    return rows;
  }

  /// Five equal columns. Each column is Expanded, so the labels share the width evenly.
  Widget _quickActionsRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
      child: Row(
        children: [
          // Reload is always the first column. Disabled only when no handler is given (Home).
          // While the page loads the same slot is Stop, matching what the handler does.
          Expanded(
            child: _quickAction(
              iconName: widget.isLoading ? 'close' : 'refresh',
              label: widget.isLoading ? 'Stop' : 'Reload',
              enabled: widget.pageActionsEnabled && widget.onReload != null,
              onTap: widget.onReload ?? () {},
            ),
          ),
          Expanded(
            child: _quickAction(
              iconName: 'forward',
              label: 'Forward'.tr,
              enabled: widget.canGoForward,
              onTap: widget.onForward,
            ),
          ),
          Expanded(
            child: _quickAction(
              iconName: widget.isBookmarked ? 'star_filled' : 'star',
              label: 'Bookmark'.tr,
              semanticLabel: widget.isBookmarked
                  ? 'Remove bookmark'
                  : 'Bookmark',
              iconColor: widget.isBookmarked
                  ? OxideColors.accentPrimary
                  : _kText,
              enabled: widget.pageActionsEnabled,
              onTap: widget.onBookmark,
            ),
          ),
          Expanded(
            child: _quickAction(
              iconName: 'download',
              label: 'Save'.tr,
              enabled: widget.pageActionsEnabled,
              onTap: widget.onSaveOffline,
            ),
          ),
          Expanded(
            child: _quickAction(
              iconName: 'share',
              label: 'Share'.tr,
              enabled: widget.pageActionsEnabled,
              onTap: widget.onShareClean,
            ),
          ),
        ],
      ),
    );
  }

  Widget _quickAction({
    required String iconName,
    required String label,
    required VoidCallback onTap,
    bool enabled = true,
    Color? iconColor,
    String? semanticLabel,
  }) {
    final color = enabled ? (iconColor ?? _kText) : _kTextMuted;
    void handleTap() {
      if (!enabled) return;
      HapticFeedback.selectionClick();
      onTap();
    }

    return Semantics(
      button: true,
      enabled: enabled,
      label: (semanticLabel ?? label).tr,
      onTap: enabled ? handleTap : null,
      child: ExcludeSemantics(
        child: InkWell(
          onTap: enabled ? handleTap : null,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                OxideIcon(iconName, size: 22, color: color),
                const SizedBox(height: 4),
                // 10 dp labels. FittedBox only shrinks a label that would still overlap its neighbour.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label.tr,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 10,
                      fontWeight: FontWeight.w500,
                      color: enabled ? _kTextSecondary : _kTextMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// One menu row. Every row is 44 dp tall, and the icon and label are centred on the same line.
  Widget _menuItem({
    String? iconName,
    Widget? iconWidget,
    required String label,
    required VoidCallback onTap,
    Widget? trailing,
    Color? labelColor,
    bool enabled = true,
    bool? toggled,
  }) {
    void handleTap() {
      HapticFeedback.selectionClick();
      onTap();
    }

    return Semantics(
      button: true,
      enabled: enabled,
      label: label.tr,
      toggled: toggled,
      onTap: enabled ? handleTap : null,
      child: ExcludeSemantics(
        child: InkWell(
          onTap: enabled ? handleTap : null,
          child: SizedBox(
            height: _kRowHeight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: _kMenuIcon,
                    height: _kMenuIcon,
                    child:
                        iconWidget ??
                        OxideIcon(
                          iconName!,
                          size: _kMenuIcon,
                          color: enabled ? _kTextSecondary : _kTextMuted,
                        ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      label.tr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 14,
                        fontWeight: FontWeight.w400,
                        color: enabled ? (labelColor ?? _kText) : _kTextMuted,
                      ),
                    ),
                  ),
                  if (trailing != null) trailing,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _divider() => Container(
    height: 1,
    margin: const EdgeInsets.symmetric(vertical: 4),
    color: _kDivider,
  );

  /// On/off switch for the toggle rows. One width on every row, so the switches line up.
  Widget _toggle(bool on, {bool enabled = true}) {
    // Switches are drawn at 85% to match the row proportions. Toggled state is announced by the row semantics.
    return Opacity(
      opacity: enabled ? 1.0 : 0.4,
      child: Transform.scale(
        scale: 0.85,
        child: AnimatedContainer(
          duration: OxideMotion.short,
          curve: OxideMotion.standard,
          width: 38,
          height: 22,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            color: on ? OxideColors.accentPrimary : _kToggleOff,
            border: Border.all(
              color: on ? OxideColors.accentPrimary : _kToggleOff,
            ),
          ),
          child: AnimatedAlign(
            duration: OxideMotion.short,
            curve: OxideMotion.standard,
            alignment: on ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 16,
              height: 16,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
