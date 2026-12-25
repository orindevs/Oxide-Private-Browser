import 'oxide_glass.dart';
import '../services/customise_layout.dart';
import '../services/app_language.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/settings_model.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../theme/oxide_motion.dart';
import 'oxide_icon.dart';
import 'motion_transitions.dart';
import 'oxide_pressable.dart';
import 'predictive_back_dismiss.dart';
import '../theme/oxide_haptics.dart';

/// Fire button colour: burnt orange.
/// Burn flame in the dock follows the accent colour.
Color get kDockFireColor => OxideColors.accentPrimary;

/// Slides the bottom bar down out of the screen in auto-hide mode. The slide is a translate by the
/// bar's whole reserved height ([offset] = clearance * (1 - v)), so the bar is entirely off-screen when hidden.
/// Opacity follows [opacity]. No scale shrink. Outside auto-hide ([active] false) it returns the child unchanged.
class DockAutoHideSlide extends StatelessWidget {
  final bool active;
  final double offset;
  final double opacity;
  final Widget child;
  const DockAutoHideSlide({
    super.key,
    required this.active,
    required this.offset,
    required this.opacity,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (!active) return child;
    return Transform.translate(
      offset: Offset(0, offset),
      child: Opacity(opacity: opacity.clamp(0.0, 1.0), child: child),
    );
  }
}

/// Floating bottom dock (frosted dark pill) for the active browsing screen.
class FloatingNavDock extends StatelessWidget {
  final int tabCount;
  final VoidCallback onSearch;
  final VoidCallback onNewTab;
  final VoidCallback onNewPrivateTab;
  final VoidCallback onNewOnionTab;

  /// Container names by slot. Empty names are unused slots. When any name is set, the + button opens a picker.
  final List<String> containerNames;

  /// Opens a new standard tab in the container at this slot.
  final ValueChanged<int>? onNewContainerTab;
  final VoidCallback onTabs;
  final VoidCallback onBurn;
  final DockCenterAction centerAction;
  final VoidCallback? onSettings;

  /// Opens the browsing menu (⋮). It sits at the right end of the dock for one-handed reach.
  final VoidCallback onMore;

  /// Lets the browsing menu find this button and open just above it.
  final GlobalKey? moreKey;
  final double scale;
  final bool compact;
  final double opacity;

  /// Bottom address-bar row merged into the dock (Bottom layout). Null in Top layout.
  final Widget? header;

  /// Look of the bar. floating: the rounded pill (default, unchanged). docked: an edge-to-edge bar.
  final DockStyle style;

  /// Optional extra button (toolbar shortcut setting), shown just before the
  /// menu button. [ToolbarShortcut.none] (default) keeps the five-button dock.
  final ToolbarShortcut shortcut;

  /// Customise layout (Appearance): toolbar button order + hidden buttons.
  /// The menu button can never be hidden (see customise_layout.dart).
  final CustomiseLayout layout;

  /// Runs the [shortcut] action. Required for the button to appear.
  final VoidCallback? onShortcut;

  /// True when the shortcut's state is on (page bookmarked / Reader active):
  /// the icon is filled/accented, mirroring the overflow menu.
  final bool shortcutActive;

  /// [ 1 ] long press: close the current tab, or every tab in this mode.
  final VoidCallback? onCloseCurrentTab;
  final VoidCallback? onCloseAllTabs;

  const FloatingNavDock({
    super.key,
    this.onCloseCurrentTab,
    this.onCloseAllTabs,
    required this.tabCount,
    required this.onSearch,
    required this.onNewTab,
    required this.onNewPrivateTab,
    required this.onNewOnionTab,
    this.containerNames = const [],
    this.onNewContainerTab,
    required this.onTabs,
    required this.onBurn,
    this.centerAction = DockCenterAction.burn,
    this.onSettings,
    required this.onMore,
    this.moreKey,
    this.scale = 1.0,
    this.compact = false,
    this.opacity = 1.0,
    this.header,
    this.style = DockStyle.floating,
    this.shortcut = ToolbarShortcut.none,
    this.layout = const CustomiseLayout(),
    this.onShortcut,
    this.shortcutActive = false,
  });

  /// Shows a compact popup above [context]'s widget. Returns the chosen value, or null.
  Future<String?> _showPopup(
    BuildContext context,
    List<PopupMenuEntry<String>> items,
  ) {
    final box = context.findRenderObject() as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final rect = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
    return showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(rect, Offset.zero & overlay.size),
      color: OxideColors.surfaceElevated,
      elevation: 6,
      items: items,
    );
  }

  Widget _popupRow(String icon, String label, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      OxideIcon(icon, size: 18, color: color),
      const SizedBox(width: 10),
      Text(
        label.tr,
        style: TextStyle(
          color: OxideColors.textPrimary,
          fontFamily: OxideTypography.ui,
          fontSize: 14,
        ),
      ),
    ],
  );

  /// + long press: New Private Tab, New Tor Tab, and the configured containers.
  /// There is no New Tab row here, because a tap on + already opens one.
  void _showNewTabMenu(BuildContext context) {
    HapticFeedback.mediumImpact();
    _showPopup(context, [
      PopupMenuItem<String>(
        value: 'private',
        child: _popupRow(
          'incognito_glasses',
          'New Private Tab',
          OxideColors.textSecondary,
        ),
      ),
      PopupMenuItem<String>(
        value: 'tor',
        child: _popupRow(
          'onion_circuit',
          'New Tor Tab',
          OxideColors.statusOnion,
        ),
      ),
      for (var slot = 0; slot < containerNames.length; slot++)
        if (containerNames[slot].isNotEmpty)
          PopupMenuItem<String>(
            value: 'c$slot',
            child: _popupRow(
              'briefcase',
              'New tab in ${containerNames[slot]}',
              OxideColors.textSecondary,
            ),
          ),
    ]).then((v) {
      if (v == null) return;
      if (v == 'private') {
        onNewPrivateTab();
      } else if (v == 'tor') {
        onNewOnionTab();
      } else if (v.startsWith('c')) {
        onNewContainerTab?.call(int.parse(v.substring(1)));
      }
    });
  }

  /// [ 1 ] long press: Close Current Tab, or Close All Tabs (confirmed by the caller).
  void _showTabsMenu(BuildContext context) {
    HapticFeedback.mediumImpact();
    _showPopup(context, [
      PopupMenuItem<String>(
        value: 'current',
        child: _popupRow('close', 'Close Current Tab', OxideColors.textPrimary),
      ),
      PopupMenuItem<String>(
        value: 'all',
        child: _popupRow('tabs', 'Close All Tabs', OxideColors.statusBurn),
      ),
    ]).then((v) {
      if (v == 'current') onCloseCurrentTab?.call();
      if (v == 'all') onCloseAllTabs?.call();
    });
  }

  /// Height of the docked button row. 46 when compact. The browser screen reserves the same height.
  static double dockedRowHeight({required bool compact}) =>
      compact ? 44.0 : 50.0;

  /// Height of the Bottom address-bar row inside the docked bar. Fixed, so the reserved space matches.
  static const double dockedHeaderHeight = 50.0;

  Widget build(BuildContext context) {
    if (style == DockStyle.docked) return _buildDocked(context);
    final safeBottom = MediaQuery.of(context).padding.bottom;
    final bottomPad = (safeBottom > 0 ? safeBottom * 0.4 : 0.0) + 16.0;

    return Padding(
      padding: EdgeInsets.fromLTRB(28, 0, 28, bottomPad),
      // The parent drives scale and opacity with a spring; no second animation here.
      child: Opacity(
        opacity: opacity.clamp(0.0, 1.0),
        child: Transform.scale(
          scale: scale,
          alignment: Alignment.bottomCenter,
          child: OxideGlassBox(
            radius: 28,
            overWeb: true,
            child: SizedBox(
              height: header == null ? (compact ? 46 : 54) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (header != null) header!,
                    // Container border takes 2dp; without a header the row fills the 60dp content box.
                    SizedBox(
                      height: header == null
                          ? (compact ? 44 : 52)
                          : (compact ? 46 : 54),
                      child: _buttonRow(context),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Docked style: an edge-to-edge bar flush with the bottom of the screen. A 1px top divider sits on
  /// its edge, and the phone's bottom inset is absorbed inside its own background. The Bottom address-bar row, when
  /// present, stacks above the buttons. The buttons, gestures and callbacks are the same as the pill's.
  Widget _buildDocked(BuildContext context) {
    final safeBottom = MediaQuery.of(context).padding.bottom;
    return Container(
      key: const ValueKey('dock-docked'),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        border: Border(
          top: BorderSide(color: OxideColors.borderSubtle, width: 1),
        ),
      ),
      padding: EdgeInsets.fromLTRB(10, 0, 10, safeBottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (header != null)
            SizedBox(height: dockedHeaderHeight, child: header!),
          SizedBox(
            height: dockedRowHeight(compact: compact),
            child: _buttonRow(context),
          ),
        ],
      ),
    );
  }

  bool get _hasShortcut =>
      shortcut != ToolbarShortcut.none && onShortcut != null;

  /// Slot width: 44 dp — the minimum tap target, with the smaller 21 dp
  /// icons centred inside (balanced smaller dock).
  double get _slotWidth => 44.0;

  /// Toolbar ids to render, in the user's order. The shortcut slot only
  /// exists when a shortcut is configured.
  List<String> get _visibleIds => [
    for (final id in layout.visibleToolbar)
      if (id != 'shortcut' || _hasShortcut) id,
  ];

  /// The dock buttons, in the same order and with the same callbacks for both
  /// styles. The optional toolbar-shortcut button sits before the menu, so
  /// the menu stays at the right end for one-handed reach.
  Widget _buttonRow(BuildContext context) {
    return Row(
      // Equal slots, evenly spaced. Without a shortcut Fire is
      // slot 3 of 5, so it sits dead centre.
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        for (final id in _visibleIds)
          switch (id) {
            'search' => _dockIcon(
              iconName: 'search',
              label: 'Search'.tr,
              onTap: onSearch,
            ),
            'newTab' => _newTabButton(context),
            'burn' => _fireButton(),
            'tabs' => _tabsButton(context),
            'shortcut' => _shortcutButton(),
            _ => KeyedSubtree(
              key: moreKey,
              child: _dockIcon(
                iconName: 'more_vert',
                label: 'Menu'.tr,
                onTap: onMore,
              ),
            ),
          },
      ],
    );
  }

  /// The optional toolbar-shortcut button. Icon and label follow the setting;
  /// bookmark/reader show their on state like the overflow menu does.
  Widget _shortcutButton() {
    final (icon, label) = switch (shortcut) {
      ToolbarShortcut.bookmark => (
        shortcutActive ? 'star_filled' : 'star',
        shortcutActive ? 'Remove bookmark' : 'Bookmark',
      ),
      ToolbarShortcut.share => ('share', 'Share'),
      ToolbarShortcut.downloads => ('download', 'Downloads'),
      ToolbarShortcut.reader => ('reader', 'Reader'),
      ToolbarShortcut.none => ('star', 'Bookmark'), // unreachable: _hasShortcut
    };
    return Semantics(
      button: true,
      label: label,
      toggled:
          shortcut == ToolbarShortcut.bookmark ||
              shortcut == ToolbarShortcut.reader
          ? shortcutActive
          : null,
      child: ExcludeSemantics(
        child: _dockIcon(
          key: ValueKey('dock-shortcut-${shortcut.name}'),
          iconName: icon,
          label: label,
          iconColor:
              shortcutActive &&
                  (shortcut == ToolbarShortcut.bookmark ||
                      shortcut == ToolbarShortcut.reader)
              ? OxideColors.accentPrimary
              : null,
          onTap: onShortcut!,
        ),
      ),
    );
  }

  Widget _dockIcon({
    Key? key,
    String? iconName,
    Widget? iconWidget,
    required String label,
    required VoidCallback onTap,
    Color? iconColor,
  }) {
    // TalkBack: [label] was accepted but never exposed, so the
    // icon-only dock buttons were unlabelled. One button node per slot.
    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      child: ExcludeSemantics(
        child: InkWell(
          key: key,
          onTap: () {
            OxideHaptics.tick();
            onTap();
          },
          borderRadius: BorderRadius.circular(14),
          child: SizedBox(
            width: _slotWidth,
            height: 44,
            child: Center(
              child:
                  iconWidget ??
                  OxideIcon(
                    iconName!,
                    size: 21,
                    color: iconColor ?? OxideColors.textPrimary,
                  ),
            ),
          ),
        ),
      ),
    );
  }

  /// New Tab: a plain monochrome plus (no orange box). A tap opens a new standard tab straight away.
  /// Long-press opens the menu with Private, Onion and any named containers.
  Widget _newTabButton(BuildContext context) {
    return SizedBox(
      width: _slotWidth,
      height: 44,
      child: OxidePressable(
        key: const ValueKey('dock-new-tab'),
        semanticLabel: 'New tab',
        semanticHint: 'Long press for Private, Onion and container tabs',
        onTap: () {
          OxideHaptics.tick();
          onNewTab();
        },
        onLongPress: () => _showNewTabMenu(context),
        child: Center(
          child: OxideIcon('plus', size: 21, color: OxideColors.textPrimary),
        ),
      ),
    );
  }

  /// Fire / Burn: the hero button in the middle of the pill, burnt-orange rounded square (#F05A24).
  Widget _fireButton() {
    return SizedBox(
      width: _slotWidth,
      height: 44,
      child: Center(
        child: Builder(
          builder: (fireContext) => OxidePressable(
            semanticLabel: centerAction == DockCenterAction.settings
                ? 'Settings'
                : 'Burn',
            semanticHint: centerAction == DockCenterAction.settings
                ? 'Opens Settings'
                : 'Clears browsing data for this mode',
            pressedScale: 0.92,
            onTap: () {
              if (centerAction == DockCenterAction.settings) {
                OxideHaptics.tick();
                onSettings?.call();
                return;
              }
              // Destructive: the heavy word of the haptic vocabulary.
              OxideHaptics.heavy();
              // A 350 ms ember wipe from the button, then Burn.
              final box = fireContext.findRenderObject();
              if (box is RenderBox && box.hasSize && box.attached) {
                EmberWipe.play(
                  fireContext,
                  box.localToGlobal(Offset.zero) & box.size,
                  onDone: onBurn,
                );
              } else {
                onBurn();
              }
            },
            child: Container(
              width: 40,
              height: 38,
              decoration: BoxDecoration(
                color: kDockFireColor,
                borderRadius: BorderRadius.circular(12),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x55F05A24),
                    blurRadius: 10,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Center(
                child: OxideIcon(
                  centerAction == DockCenterAction.settings
                      ? 'settings'
                      : 'burn_flame',
                  size: 21,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tabsButton(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Tabs, $tabCount open',
      hint: 'Long press for tab actions',
      onTap: onTabs,
      onLongPress: () => _showTabsMenu(context),
      child: ExcludeSemantics(
        child: InkWell(
          onTap: () {
            OxideHaptics.tick();
            onTabs();
          },
          onLongPress: () => _showTabsMenu(context),
          borderRadius: BorderRadius.circular(14),
          child: SizedBox(
            width: _slotWidth,
            height: 44,
            child: Center(
              // Tab-count pop: when the count changes the badge scales in with
              // a slight overshoot, so opening/closing a tab is visible in the
              // dock. Same size in/out, so the row never shifts.
              child: AnimatedSwitcher(
                duration: OxideMotion.short,
                switchInCurve: Curves.easeOutBack,
                switchOutCurve: OxideMotion.emphasizedAccelerate,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.6, end: 1).animate(animation),
                    child: child,
                  ),
                ),
                child: Container(
                  key: ValueKey<String>('dock-tab-count-$tabCount'),
                  // Small square matching the 21 dp dock icons (
                  // Qasim asked for it reduced — `alignment: center` made it
                  // expand to fill the whole slot). Min size, not
                  // fixed: 3-digit counts and 2x font grow the badge instead
                  // of clipping. The 44x44 slot around it keeps the tap
                  // target and semantics at full size.
                  constraints: const BoxConstraints(
                    minWidth: 20,
                    minHeight: 20,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 3,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: OxideColors.textPrimary,
                      width: 1.5,
                    ),
                  ),
                  child: Text(
                    '$tabCount',
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: OxideColors.textPrimary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// True when at least one of the five container slots has a name.
bool hasNamedContainers(List<String> names) => names.any((n) => n.isNotEmpty);

/// The "where should this new tab go" sheet. "New Tab" comes first,
/// then one row per named container. With no named containers it opens a plain
/// new tab straight away, so nothing changes for people who never use containers.
Future<void> showContainerPickerSheet(
  BuildContext context, {
  required List<String> containerNames,
  required VoidCallback onNewTab,
  required ValueChanged<int> onNewContainerTab,
}) {
  if (!hasNamedContainers(containerNames)) {
    onNewTab();
    return Future<void>.value();
  }
  HapticFeedback.selectionClick();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) {
      // Material, not a decorated Container: ListTile needs a Material ancestor for its ink.
      return PredictiveBackDismiss(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: OxideGlassSheet(
            margin: EdgeInsets.zero,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
              ),
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 20),
                      ListTile(
                        leading: OxideIcon(
                          'plus',
                          size: 22,
                          color: OxideColors.textPrimary,
                        ),
                        title: Text(
                          'New Tab'.tr,
                          style: TextStyle(
                            color: OxideColors.textPrimary,
                            fontFamily: OxideTypography.ui,
                          ),
                        ),
                        onTap: () {
                          Navigator.pop(sheetContext);
                          onNewTab();
                        },
                      ),
                      for (int slot = 0; slot < containerNames.length; slot++)
                        if (containerNames[slot].isNotEmpty)
                          ListTile(
                            leading: OxideIcon(
                              'tabs',
                              size: 22,
                              color: OxideColors.textPrimary,
                            ),
                            title: Text(
                              containerNames[slot],
                              style: TextStyle(
                                color: OxideColors.textPrimary,
                                fontFamily: OxideTypography.ui,
                              ),
                            ),
                            subtitle: Text(
                              'Own cookies and logins'.tr,
                              style: TextStyle(
                                color: OxideColors.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                            onTap: () {
                              Navigator.pop(sheetContext);
                              onNewContainerTab(slot);
                            },
                          ),
                      const SizedBox(height: 6),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
