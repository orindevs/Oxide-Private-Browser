import 'dart:async';

import '../services/app_language.dart';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../state/burn_scope.dart';
import '../widgets/close_all_tabs.dart';
import '../widgets/oxide_glass.dart';
import '../widgets/site_icon.dart';
import '../widgets/tab_icon.dart';
import '../theme/oxide_motion.dart';
import '../theme/oxide_text_scaling.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../models/batch_b_models.dart';
import '../models/settings_model.dart';
import '../theme/oxide_route.dart';
import 'batch_b_screens.dart';
import '../models/tab_model.dart';
import '../models/tab_group.dart';
import '../services/thumbnail_store.dart';
import '../services/data_store.dart';
import '../state/browser_provider.dart';
import '../state/profile_switch_provider.dart';
import '../state/go_home.dart';
import '../state/settings_provider.dart';
import '../state/split_view.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/motion_transitions.dart';
import '../widgets/reflow_grid.dart';
import '../widgets/oxide_layout.dart';
import '../widgets/swipe_dismiss.dart';
import '../services/profiles.dart';
import '../services/spaces.dart';
import '../services/tab_hygiene.dart';
import '../widgets/spaces_switcher.dart';
import '../widgets/oxide_pressable.dart';
import '../theme/oxide_haptics.dart';

class TabGridScreen extends ConsumerStatefulWidget {
  final VoidCallback onClose;
  final VoidCallback onOpenSettings;
  final VoidCallback onBurn;

  const TabGridScreen({
    super.key,
    required this.onClose,
    required this.onOpenSettings,
    required this.onBurn,
  });

  @override
  ConsumerState<TabGridScreen> createState() => _TabGridScreenState();
}

class _TabGridScreenState extends ConsumerState<TabGridScreen> {
  /// Search Tabs: the field is open while [_searching]; [_query] filters the grid.
  final TextEditingController _searchCtrl = TextEditingController();
  bool _searching = false;
  String _query = '';

  /// Select Tabs mode and the tabs picked in it.
  bool _selecting = false;
  final Set<String> _selectedIds = {};

  /// Drag state: the dragged item ('group:<id>' for a group card), the card hovered and the zone
  /// ('before', 'after' or 'center'), and the last edge placement, so one edge move reorders once.
  String? _dragId;

  /// Cards playing their exit (shrink/fade) before the tab actually
  /// closes and the grid reflows, and the card currently pressed.
  final Set<String> _exitingIds = {};
  final Map<String, Timer> _exitTimers = {};

  /// Closes still playing their exit, flushed on dispose so tearing
  /// the grid down mid-exit cannot swallow the user's close.
  final List<VoidCallback> _pendingExitCloses = [];
  String? _pressedId;
  String? _hoverId;
  String? _hoverZone;
  String? _lastPlaced;
  final Map<String, GlobalKey> _cardKeys = {};

  /// One scroll controller for whichever tab surface is on screen (reflow
  /// grid, inactive-section list, or compact list), so a drag held at the
  /// top/bottom edge can auto-scroll it. Only one is mounted at a time.
  final ScrollController _gridScroll = ScrollController();
  final GlobalKey _gridViewportKey = GlobalKey();
  Timer? _autoScrollTimer;
  Offset? _dragPointer;

  /// Card header: the host, with the container name in front when the tab is in one.
  String _tabHeader(TabModel tab) {
    final host = tab.displayHost == 'oxide://newtab'
        ? 'New Tab'
        : tab.displayHost;
    final slot = tab.containerSlot;
    if (slot == null) return host;
    final names = ref.watch(settingsProvider).containerNames;
    final name = slot < names.length ? names[slot] : '';
    return name.isEmpty ? host : '$name · $host';
  }

  @override
  void initState() {
    super.initState();
    // Default to the active mode from state.
    _loadSpaces();
  }

  // ---- Spaces: profile + group + container + theme colour in one switch.
  // Standard mode only; private/onion tabs never join a Space.
  List<OxideSpace> _spaces = const [];
  List<OxideProfile> _spaceProfiles = const [];
  String? _activeSpaceId;

  Future<void> _loadSpaces() async {
    final stored = await Spaces.list();
    final profiles = await Profiles.list();
    final activeProfileId = await Profiles.activeId();
    final persisted = await Spaces.activeId();
    if (!mounted) return;
    final effective = Spaces.effective(stored, profiles);
    // The browser state is the truth for which Space's tabs are
    // showing; the persisted/resolved id only seeds the derived
    // per-profile strip before any Space is created.
    final showing = ref.read(browserProvider).activeSpaceId;
    setState(() {
      _spaces = effective;
      _spaceProfiles = profiles;
      _activeSpaceId =
          (showing != null && effective.any((s) => s.id == showing))
          ? showing
          : Spaces.resolveActive(
              effective,
              persistedId: persisted,
              activeProfileId: activeProfileId,
            )?.id;
    });
  }

  String _spaceBindingLabel(OxideSpace space) {
    final parts = <String>[];
    for (final p in _spaceProfiles) {
      if (p.id == space.profileId) parts.add('${p.name} profile');
    }
    if (space.groupId != null) {
      final group = _findGroup(
        ref.read(browserProvider).groups,
        space.groupId!,
      );
      parts.add(group == null ? 'Group (missing)' : '${group.name} group');
    }
    if (space.containerSlot != null) {
      final names = ref.read(settingsProvider).containerNames;
      final slot = space.containerSlot!;
      final name = slot < names.length ? names[slot].trim() : '';
      parts.add(name.isEmpty ? 'Container ${slot + 1}' : '$name container');
    }
    if (!space.isDerived) parts.add('its own tabs');
    if (parts.isEmpty) parts.add('Profile and colour only');
    return parts.join(' · ');
  }

  /// Switches profile, applies the Space accent, then shows that
  /// Space's own tabs in the grid: its last tab is focused behind the
  /// grid, and a Space with no tabs yet gets a fresh Home tab. The
  /// grid stays open so the user sees exactly which tabs belong to
  /// the Space they switched to; tapping a tab leaves as usual.
  Future<void> _switchSpace(OxideSpace space) async {
    HapticFeedback.selectionClick();
    // Full session swap first; the accent then lands in the Space's
    // own profile settings, and focus runs over its restored tabs.
    final profileOk = await ref
        .read(profileSwitcherProvider)
        .switchTo(space.profileId);
    if (!mounted) return;
    if (!profileOk) {
      OxideToast.show(context, 'Could not switch to ${space.name}.');
      return;
    }
    ref.read(settingsProvider.notifier).setAccentColor(space.accent);
    final notifier = ref.read(browserProvider.notifier);
    notifier.activateSpace(space);
    if (!mounted) return;
    setState(() {
      _activeSpaceId = space.id;
      _pruneSelection();
    });
    if (space.groupId != null &&
        !ref.read(browserProvider).groups.any((g) => g.id == space.groupId)) {
      OxideToast.show(
        context,
        'That Space\'s tab group is not in this profile.',
      );
      return;
    }
    OxideToast.show(context, 'Switched to ${space.name}.');
  }

  void _openSpacesSheet() {
    showSpacesSheet(
      context,
      spaces: _spaces,
      activeId: _activeSpaceId,
      bindingLabel: _spaceBindingLabel,
      onSwitch: _switchSpace,
      onCreate: (draft) async {
        final created = await Spaces.create(
          name: draft.name,
          profileId: draft.profileId,
          groupId: draft.groupId,
          containerSlot: draft.containerSlot,
          colorValue: draft.colorValue,
        );
        if (created == null) return false;
        // The first Space on a profile claims its current tabs; a
        // new Space after that starts empty. Creation does not switch.
        await ref.read(browserProvider.notifier).refreshSpaces();
        await _loadSpaces();
        return true;
      },
      onDelete: (space) async {
        final ok = await Spaces.delete(space.id);
        if (ok) {
          // Its tabs are kept: they move to another Space on the
          // same profile, or stay visible when none is left.
          await ref.read(browserProvider.notifier).refreshSpaces();
          await _loadSpaces();
          if (mounted) {
            OxideToast.show(
              context,
              '${space.name} deleted. Its tabs were kept.',
            );
          }
        }
        return ok;
      },
      profiles: _spaceProfiles,
      groups: ref.read(browserProvider).groups,
      containerNames: ref.read(settingsProvider).containerNames,
    );
  }

  /// Sheet body that can be dragged taller or shorter and scrolls when long.
  Widget _draggableSheet({required Widget child, double initial = 0.5}) {
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: initial,
      minChildSize: 0.25,
      maxChildSize: 0.92,
      builder: (context, scrollController) =>
          SingleChildScrollView(controller: scrollController, child: child),
    );
  }

  void _showTabMenu() {
    HapticFeedback.selectionClick();
    final hostContext = context;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return _draggableSheet(
          initial: 0.4,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Material(
              color: Colors.transparent,
              child: OxideGlassBox(
                radius: 20,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(top: 6, bottom: 10),
                        decoration: BoxDecoration(
                          color: OxideColors.borderSubtle,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      ListTile(
                        leading: OxideIcon(
                          'plus',
                          color: OxideColors.textSecondary,
                          size: 20,
                        ),
                        title: Text(
                          'New Tab Group'.tr,
                          style: TextStyle(color: OxideColors.textPrimary),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          _startSelection();
                          OxideToast.show(
                            this.context,
                            'Select tabs, then tap Group.',
                          );
                        },
                      ),
                      ListTile(
                        leading: OxideIcon(
                          'check',
                          color: OxideColors.textSecondary,
                          size: 20,
                        ),
                        title: Text(
                          'Select Tabs'.tr,
                          style: TextStyle(color: OxideColors.textPrimary),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          _startSelection();
                        },
                      ),
                      ListTile(
                        leading: OxideIcon(
                          'incognito_glasses',
                          size: 22,
                          color: OxideColors.textSecondary,
                        ),
                        title: Text(
                          'New Private Tab'.tr,
                          style: TextStyle(color: OxideColors.textPrimary),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          ref
                              .read(browserProvider.notifier)
                              .createTab(kind: TabKind.privateTab);
                          widget.onClose();
                        },
                      ),
                      ListTile(
                        leading: OxideIcon(
                          'onion_circuit',
                          size: 22,
                          color: OxideColors.statusOnion,
                        ),
                        title: Text(
                          'New Onion Tab'.tr,
                          style: TextStyle(color: OxideColors.textPrimary),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          ref
                              .read(browserProvider.notifier)
                              .createTab(kind: TabKind.onion);
                          widget.onClose();
                        },
                      ),
                      ListTile(
                        leading: OxideIcon(
                          'bookmark',
                          color: OxideColors.textSecondary,
                          size: 20,
                        ),
                        title: Text(
                          'Bookmark all tabs'.tr,
                          style: TextStyle(color: OxideColors.textPrimary),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          // Only the displayed mode, and only real web pages: private/Tor tabs are
                          // never bookmarked, and new-tab/blank pages are not bookmarks.
                          final b = ref.read(browserProvider);
                          if (b.tabSwitcherMode != TabKind.standard) {
                            OxideToast.show(
                              this.context,
                              'Private and Tor tabs are not bookmarked.',
                            );
                            return;
                          }
                          var count = 0;
                          for (final t in b.visibleStandardTabs) {
                            final url = t.url.toLowerCase();
                            if (!t.isBookmarked &&
                                (url.startsWith('http://') ||
                                    url.startsWith('https://'))) {
                              if (ref
                                  .read(browserProvider.notifier)
                                  .toggleBookmark(t.id)) {
                                count++;
                              }
                            }
                          }
                          OxideToast.show(
                            this.context,
                            count == 0
                                ? 'No new standard web tabs to bookmark.'
                                : 'Bookmarked $count tab${count == 1 ? '' : 's'}.',
                          );
                        },
                      ),
                      ListTile(
                        leading: OxideIcon(
                          'archive',
                          color: OxideColors.textSecondary,
                          size: 20,
                        ),
                        title: Text(
                          'Archived tabs'.tr,
                          style: TextStyle(color: OxideColors.textPrimary),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          _openArchivedTabs();
                        },
                      ),
                      Builder(
                        builder: (context) {
                          final browser = ref.read(browserProvider);
                          final dupes = duplicateTabs(
                            browser.tabs,
                            kind: browser.tabSwitcherMode,
                            activeSpaceId: browser.activeSpaceId,
                          ).length;
                          return ListTile(
                            leading: OxideIcon(
                              'block',
                              color: OxideColors.textSecondary,
                              size: 20,
                            ),
                            title: Text(
                              'Close duplicate tabs'.tr,
                              style: TextStyle(color: OxideColors.textPrimary),
                            ),
                            subtitle: Text(
                              dupes == 0
                                  ? 'No duplicate tabs here.'.tr
                                  : '{0} duplicate tabs found'.trf([dupes]),
                              style: TextStyle(
                                color: OxideColors.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                            onTap: () {
                              Navigator.pop(context);
                              _closeDuplicatesInDisplayedMode();
                            },
                          );
                        },
                      ),
                      ListTile(
                        leading: OxideIcon(
                          'wand',
                          color: OxideColors.textSecondary,
                          size: 20,
                        ),
                        title: Text(
                          'Tidy tabs'.tr,
                          style: TextStyle(color: OxideColors.textPrimary),
                        ),
                        subtitle: Text(
                          'Group tabs from the same site'.tr,
                          style: TextStyle(
                            color: OxideColors.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          _showTidySheet();
                        },
                      ),
                      ListTile(
                        leading: const OxideIcon(
                          'close',
                          color: OxideColors.statusBurn,
                          size: 20,
                        ),
                        title: Text(
                          'Close all tabs'.tr,
                          style: TextStyle(color: OxideColors.statusBurn),
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          // The current mode only (the active tab's kind), after a confirmation.
                          final st = ref.read(browserProvider);
                          final kind = burnTabKindFor(burnScopeForState(st));
                          confirmCloseAllTabsOfKind(hostContext, ref, kind);
                        },
                      ),
                      const SizedBox(height: 6),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final browser = ref.watch(browserProvider);
    final mode = browser.tabSwitcherMode;
    final tabs = _tabsForMode(browser, mode);
    final query = _query.trim().toLowerCase();
    final filtered = query.isEmpty
        ? tabs
        : tabs.where((t) => _matchesQuery(t, query)).toList();
    // Each kind has its own active pointer (Tor mode highlights the
    // active onion tab, not the private one).
    final activeId = browser.activeTabIdFor(mode);
    final layout = ref.watch(settingsProvider.select((s) => s.tabLayout));
    // Foldable/tablet: more columns, same card proportions (2/3/4).
    final gridColumns = oxideTabGridColumns(
      MediaQuery.sizeOf(context).width,
      cardStack: layout == TabLayout.cardStack,
    );
    // Simplified Tab List shows the switcher as a large-text list, whatever the layout.
    final simplified = ref.watch(
      settingsProvider.select((s) => s.simplifiedTabList),
    );
    final isList = layout == TabLayout.compactList || simplified;

    // Inactive section (standard mode only): tabs not in front, not pinned
    // and unused past the Settings threshold (21 days by default) move
    // below the main grid/list. The search filter applies to both
    // sections, so "Close all inactive" only ever closes tabs the user
    // can see. Grouped inactive tabs show here as their own cards;
    // their group card keeps the remaining members.
    final inactiveAfter = ref.watch(
      settingsProvider.select((s) => s.inactiveTabsAfter),
    );
    final inactiveThreshold = inactiveThresholdFor(inactiveAfter);
    final inactiveAll = mode == TabKind.standard
        ? browser.inactiveTabsFor(inactiveThreshold)
        : const <TabModel>[];
    final inactiveIds = inactiveAll.map((t) => t.id).toSet();
    final duplicateCount = mode == TabKind.standard
        ? duplicateTabs(
            browser.tabs,
            kind: TabKind.standard,
            activeSpaceId: browser.activeSpaceId,
          ).length
        : 0;
    final showInactiveCard =
        mode == TabKind.standard &&
        query.isEmpty &&
        !_selecting &&
        (duplicateCount > 0 || inactiveAll.isNotEmpty);
    final inactive = filtered.where((t) => inactiveIds.contains(t.id)).toList();
    final main = filtered.where((t) => !inactiveIds.contains(t.id)).toList();

    Widget content;
    if (isList) {
      content = _buildStackList(main, activeId, inactive: inactive);
    } else {
      final entries = _gridEntries(browser, main);
      if (entries.isEmpty && inactive.isEmpty) {
        content = Center(
          child: OxideEmptyState(
            icon: 'tabs',
            title: query.isEmpty ? 'No tabs here yet' : 'No matching tabs',
            message: query.isEmpty
                ? 'Tap + below to open a new tab.'
                : 'Try a different search, or clear it to see every tab.',
          ),
        );
      } else if (inactive.isEmpty) {
        content = ReflowGrid(
          controller: _gridScroll,
          // Cards glide into place when a tab is closed or moved.
          padding: const EdgeInsets.only(bottom: 120),
          // Card Stack is one tall column; the grid is 2/3/4 columns
          // by window width (phone / foldable / tablet).
          crossAxisCount: gridColumns,
          aspectRatio: _cardAspect(layout),
          itemIds: [
            for (final e in entries)
              e.group != null ? 'group_${e.group!.id}' : 'tab_${e.tab!.id}',
          ],
          itemBuilder: (index) {
            final e = entries[index];
            if (e.group != null) {
              return _buildGroupCard(e.group!, e.members);
            }
            final tab = e.tab!;
            return _buildTabCard(tab, tab.id == activeId);
          },
        );
      } else {
        // With an Inactive section both parts share one scroll view, so
        // the grids shrink-wrap inside it instead of scrolling on their own.
        content = ListView(
          controller: _gridScroll,
          padding: const EdgeInsets.only(bottom: 120),
          children: [
            if (entries.isNotEmpty)
              _sectionGrid(layout, gridColumns, entries.length, (index) {
                final e = entries[index];
                if (e.group != null) {
                  return _buildGroupCard(e.group!, e.members);
                }
                final tab = e.tab!;
                return _buildTabCard(tab, tab.id == activeId);
              }),
            _buildInactiveHeader(inactive),
            _sectionGrid(
              layout,
              gridColumns,
              inactive.length,
              (index) => _buildTabCard(inactive[index], false),
            ),
          ],
        );
      }
    }

    // Dense chrome: honour large font scales up to 2x, clamp beyond that
    // so the dock/pills/cards cannot overflow (see OxideTextScaling).
    return OxideTextScaling.clamped(
      context,
      Material(
        color: OxideColors.bgCanvas,
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              _buildHeader(browser),
              if (_searching) _buildSearchField(),
              if (showInactiveCard)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: OxideContentWidth(
                    maxWidth: 1080,
                    child: _buildInactiveItemsCard(
                      duplicateCount: duplicateCount,
                      inactive: inactiveAll,
                      threshold: inactiveThreshold,
                    ),
                  ),
                ),
              Expanded(
                child: OxideContentWidth(
                  maxWidth: 1080,
                  child: Padding(
                    key: _gridViewportKey,
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    child: content,
                  ),
                ),
              ),
              _selecting
                  ? _buildSelectionBar()
                  : _buildBottomDock(tabs.length, mode),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    for (final t in _exitTimers.values) {
      t.cancel();
    }
    _exitTimers.clear();
    for (final flush in _pendingExitCloses) {
      flush();
    }
    _pendingExitCloses.clear();
    _autoScrollTimer?.cancel();
    _gridScroll.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  List<TabModel> _tabsForMode(BrowserState browser, TabKind mode) {
    // Standard mode shows the active Space's tabs only, so the grid,
    // search-in-tabs and selection can never surface another Space's.
    return browser.visibleTabsForKind(mode);
  }

  // Tokenised search: every word must match title, URL or host,
  // so "wiki privacy" finds the Wikipedia privacy article.
  bool _matchesQuery(TabModel t, String q) => tabSearchMatches(
    title: t.title,
    url: t.url,
    host: t.displayHost,
    query: q,
  );

  /// Archives standard web tabs: each is saved locally first,
  /// and only closed when the save persisted. Undo restores the tabs and
  /// removes the archived entries. Private/onion/new-tab pages are
  /// skipped, never persisted.
  Future<void> _archiveTabs(List<TabModel> tabs) async {
    final browser = ref.read(browserProvider);
    final candidates = [
      for (final t in tabs)
        if (t.kind == TabKind.standard && isArchivableUrl(t.url)) t,
    ];
    if (candidates.isEmpty) {
      OxideToast.show(context, 'Only standard web tabs can be archived.');
      return;
    }
    final snapshots = <(TabModel, int)>[
      for (var i = 0; i < browser.tabs.length; i++)
        if (candidates.any((t) => t.id == browser.tabs[i].id))
          (browser.tabs[i], i),
    ];
    final saved = <TabModel>[];
    for (final t in candidates) {
      final ok = await DataStore.addArchivedTab(
        ArchivedTab(
          url: t.url,
          title: t.title,
          archivedAt: DateTime.now().millisecondsSinceEpoch,
          containerSlot: t.containerSlot,
        ),
      );
      if (ok) saved.add(t);
    }
    if (!mounted) return;
    if (saved.isEmpty) {
      OxideToast.show(
        context,
        'Could not archive. Burn Session on Exit keeps tabs off disk.',
      );
      return;
    }
    final notifier = ref.read(browserProvider.notifier);
    for (final t in saved) {
      notifier.closeTab(t.id, remember: false);
    }
    _selectedIds.removeAll(saved.map((t) => t.id));
    if (_selecting) _endSelection();
    final undoable = snapshots
        .where((e) => saved.any((t) => t.id == e.$1.id))
        .toList();
    _showUndo(
      'Archived ${saved.length} tab${saved.length == 1 ? '' : 's'}',
      () {
        for (final e in undoable) {
          notifier.restoreTab(e.$1, e.$2);
          DataStore.removeArchivedTab(e.$1.url);
        }
      },
    );
  }

  void _openArchivedTabs() {
    Navigator.of(context).push(
      OxidePageRoute(
        builder: (_) => ArchivedTabsScreen(onRestored: widget.onClose),
      ),
    );
  }

  /// Tabs the user can currently see: the displayed mode, narrowed by the search query.
  /// Group members count as visible through their Group Card.
  List<TabModel> _visibleTabs(BrowserState browser) {
    final tabs = _tabsForMode(browser, browser.tabSwitcherMode);
    final query = _query.trim().toLowerCase();
    return query.isEmpty
        ? tabs
        : tabs.where((t) => _matchesQuery(t, query)).toList();
  }

  /// Selected ids that are still visible. Selection actions use only these, so a mode or
  /// search change can never close/group/bookmark tabs the user cannot see.
  Set<String> _visibleSelectedIds(BrowserState browser) =>
      _selectedIds.intersection(_visibleTabs(browser).map((t) => t.id).toSet());

  /// Drops selected ids that [mode]/[query] would hide. Call inside setState.
  void _pruneSelection({TabKind? mode, String? query}) {
    if (_selectedIds.isEmpty) return;
    final browser = ref.read(browserProvider);
    final tabs = _tabsForMode(browser, mode ?? browser.tabSwitcherMode);
    final q = (query ?? _query).trim().toLowerCase();
    final visibleIds =
        (q.isEmpty ? tabs : tabs.where((t) => _matchesQuery(t, q)).toList())
            .map((t) => t.id)
            .toSet();
    _selectedIds.removeWhere((id) => !visibleIds.contains(id));
  }

  /// Closes duplicate tabs in the displayed mode only, via the
  /// provider's scoped close so the duplicate rule cannot drift from it.
  /// The closed count is the mode's tab-count drop across the call.
  void _closeDuplicatesInDisplayedMode() {
    final mode = ref.read(browserProvider).tabSwitcherMode;
    final before = _tabsForMode(ref.read(browserProvider), mode).length;
    ref.read(browserProvider.notifier).closeDuplicateTabs(kind: mode);
    final closed =
        before - _tabsForMode(ref.read(browserProvider), mode).length;
    if (!mounted) return;
    OxideToast.show(
      context,
      closed <= 0
          ? 'No duplicate tabs here.'
          : 'Closed $closed duplicate tab${closed == 1 ? '' : 's'}.',
    );
  }

  /// Tab tidy: suggests grouping ungrouped standard tabs that share
  /// a site (3+). Nothing moves until the user taps Group on a
  /// suggestion; an existing group with the site's name is reused.
  void _showTidySheet() {
    final browser = ref.read(browserProvider);
    if (browser.tabSwitcherMode != TabKind.standard) {
      OxideToast.show(context, 'Private and Tor tabs are not grouped.'.tr);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return _draggableSheet(
          initial: 0.45,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Material(
              color: Colors.transparent,
              child: OxideGlassBox(
                radius: 20,
                child: StatefulBuilder(
                  builder: (context, setSheetState) {
                    final state = ref.read(browserProvider);
                    final suggestions = tidySuggestions(
                      state.tabs,
                      activeSpaceId: state.activeSpaceId,
                    );
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 22),
                          Text(
                            'Tidy tabs'.tr,
                            style: OxideTypography.screenHeader,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            suggestions.isEmpty
                                ? 'No site has 3 or more ungrouped tabs. Nothing to tidy.'
                                      .tr
                                : 'These sites have several ungrouped tabs. Grouping only moves tabs — nothing is closed.'
                                      .tr,
                            style: OxideTypography.settingSubtitle,
                          ),
                          for (final suggestion in suggestions) ...[
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                SiteIcon(
                                  host: suggestion.host,
                                  size: 20,
                                  fetchMissing: true,
                                  fallback: SiteLetterFallback(
                                    host: suggestion.host,
                                    size: 20,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        suggestion.host,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: OxideTypography.settingTitle,
                                      ),
                                      Text(
                                        '{0} tabs'.trf([
                                          suggestion.tabs.length,
                                        ]),
                                        style: OxideTypography.settingSubtitle,
                                      ),
                                    ],
                                  ),
                                ),
                                FilledButton(
                                  onPressed: () {
                                    _applyTidySuggestion(suggestion);
                                    setSheetState(() {});
                                  },
                                  child: Text('Group'.tr),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _applyTidySuggestion(TidySuggestion suggestion) {
    final notifier = ref.read(browserProvider.notifier);
    final browser = ref.read(browserProvider);
    var groupId = browser.groups
        .where((g) => g.name == suggestion.groupName)
        .map((g) => g.id)
        .firstOrNull;
    groupId ??= notifier.createGroup(
      suggestion.groupName,
      kTabGroupColors[browser.groups.length % kTabGroupColors.length],
    );
    if (groupId == null) {
      OxideToast.show(context, 'You can have up to $kMaxTabGroups groups.');
      return;
    }
    var moved = 0;
    for (final tab in suggestion.tabs) {
      if (notifier.moveTabToGroup(tab.id, groupId)) moved++;
    }
    OxideToast.show(context, 'Grouped $moved tabs from ${suggestion.host}.');
  }

  /// A shrink-wrapped card grid for one section of the shared scroll view
  /// used when the Inactive section is on screen. Same columns and card
  /// shape as the ReflowGrid it stands in for.
  Widget _sectionGrid(
    TabLayout layout,
    int columns,
    int count,
    Widget Function(int index) itemBuilder,
  ) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: count,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: _cardAspect(layout),
      ),
      itemBuilder: (context, index) => itemBuilder(index),
    );
  }

  /// Card aspect for [layout], taller as the font scale grows so the card
  /// header and domain pill keep room instead of squeezing the preview out.
  double _cardAspect(TabLayout layout) {
    final base = layout == TabLayout.cardStack ? 1.6 : 0.78;
    final scale = OxideTextScaling.scaleOf(context).clamp(1.0, 2.0);
    return base / (1 + (scale - 1) * 0.22);
  }

  /// Chrome-style "Inactive items" card at the top of the standard
  /// tab grid: "(n) inactive items / Unused or duplicate tabs and
  /// groups >". The whole card opens the separate Inactive items
  /// page, exactly like Chrome; close actions live on that page.
  Widget _buildInactiveItemsCard({
    required int duplicateCount,
    required List<TabModel> inactive,
    required Duration? threshold,
  }) {
    final total = duplicateCount + inactive.length;
    return OxideGlassBox(
      key: const ValueKey('inactive-items-card'),
      radius: 24,
      child: InkWell(
        onTap: _showInactiveReview,
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 12, 16),
          child: Row(
            children: [
              OxideIcon('copy', size: 30, color: OxideColors.textSecondary),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '($total) ${'Inactive items'.tr.toLowerCase()}',
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: OxideColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Unused or duplicate tabs and groups'.tr,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 14,
                        color: OxideColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              OxideIcon(
                'chevron_right',
                size: 26,
                color: OxideColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Opens the separate Inactive items page (Chrome-style): info
  /// card, group cards and single-tab cards in a two-column grid,
  /// and a full-width Close all at the bottom.
  void _showInactiveReview() {
    Navigator.of(context).push(
      OxidePageRoute(
        builder: (_) => _InactiveItemsScreen(
          onCloseGrid: widget.onClose,
          onOpenSettings: widget.onOpenSettings,
          onCloseAllItems: _closeAllInactiveItems,
        ),
      ),
    );
  }

  /// Closes every tab on the Inactive items page (duplicates and
  /// inactive alike), with one Undo for the subset that can be put
  /// back (a container session is wiped at close).
  void _closeAllInactiveItems(List<TabModel> items) {
    if (items.isEmpty) return;
    HapticFeedback.selectionClick();
    final notifier = ref.read(browserProvider.notifier);
    final browser = ref.read(browserProvider);
    final ids = items.map((t) => t.id).toSet();
    final snapshots = <(TabModel, int)>[
      for (var i = 0; i < browser.tabs.length; i++)
        if (ids.contains(browser.tabs[i].id)) (browser.tabs[i], i),
    ];
    for (final tab in items) {
      notifier.closeTab(tab.id);
    }
    if (!mounted || snapshots.isEmpty) return;
    _selectedIds.removeAll(ids);
    final undoable = snapshots
        .where((e) => e.$1.containerSlot == null)
        .toList();
    final message = 'Closed ${snapshots.length} inactive tabs';
    if (undoable.isEmpty) {
      OxideToast.show(context, message);
      return;
    }
    _showUndo(
      undoable.length == snapshots.length
          ? message
          : '$message. Undo restores ${undoable.length}.',
      () {
        for (final e in undoable) {
          notifier.restoreTab(e.$1, e.$2);
        }
      },
    );
  }

  /// "Inactive (n)" header with its Close all inactive action. [inactive]
  /// is the visible (search-filtered) section, which is all the action
  /// closes.
  Widget _buildInactiveHeader(List<TabModel> inactive) {
    return Padding(
      key: const ValueKey('inactive-tabs-section'),
      padding: const EdgeInsets.fromLTRB(2, 20, 2, 10),
      child: Row(
        children: [
          OxideIcon('clock', size: 16, color: OxideColors.textSecondary),
          const SizedBox(width: 6),
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Inactive (${inactive.length})',
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: OxideColors.textPrimary,
                  ),
                ),
                Text(
                  'Not used in {0}+ days'.trf([
                    inactiveThresholdFor(
                          ref.read(settingsProvider).inactiveTabsAfter,
                        )?.inDays ??
                        kInactiveTabThreshold.inDays,
                  ]),
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 11,
                    color: OxideColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          Flexible(
            flex: 3,
            child: Wrap(
              alignment: WrapAlignment.end,
              children: [
                Semantics(
                  button: true,
                  label: 'Archive all inactive tabs'.tr,
                  child: GestureDetector(
                    key: const ValueKey('archive-all-inactive'),
                    onTap: () => _archiveTabs(inactive),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 8,
                      ),
                      child: Text(
                        'Archive all'.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: OxideColors.accentPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
                Semantics(
                  button: true,
                  label: 'Close all inactive tabs'.tr,
                  child: GestureDetector(
                    key: const ValueKey('close-all-inactive'),
                    onTap: () => _closeAllInactive(inactive),
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                      child: Text(
                        'Close all inactive'.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: OxideColors.statusBurn,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Closes the visible inactive tabs, with Undo for the subset that can
  /// be put back ( a container session is wiped at close).
  void _closeAllInactive(List<TabModel> inactive) {
    if (inactive.isEmpty) return;
    HapticFeedback.selectionClick();
    final notifier = ref.read(browserProvider.notifier);
    final browser = ref.read(browserProvider);
    final ids = inactive.map((t) => t.id).toSet();
    final snapshots = <(TabModel, int)>[
      for (var i = 0; i < browser.tabs.length; i++)
        if (ids.contains(browser.tabs[i].id)) (browser.tabs[i], i),
    ];
    final closed = notifier.closeAllInactiveTabs(
      onlyIds: ids,
      threshold: inactiveThresholdFor(
        ref.read(settingsProvider).inactiveTabsAfter,
      ),
    );
    if (closed.isEmpty || !mounted) return;
    _selectedIds.removeAll(closed);
    final undoable = snapshots
        .where((e) => closed.contains(e.$1.id) && e.$1.containerSlot == null)
        .toList();
    final message = closed.length == 1
        ? closedTabToastMessage(
            snapshots.firstWhere((e) => e.$1.id == closed.single).$1,
          )
        : 'Closed ${closed.length} inactive tabs';
    if (undoable.isEmpty) {
      OxideToast.show(context, message);
      return;
    }
    _showUndo(
      undoable.length == closed.length
          ? message
          : '$message. Undo restores ${undoable.length}.',
      () {
        for (final e in undoable) {
          notifier.restoreTab(e.$1, e.$2);
        }
      },
    );
  }

  /// Pin toggle for a standard tab card/row. Pinned shows as an accent
  /// disc (the indicator); unpinned is a muted pin. Private/onion tabs
  /// get nothing: they are never pinned.
  Widget _pinButton(TabModel tab, {double iconSize = 15}) {
    if (tab.kind != TabKind.standard) return const SizedBox.shrink();
    final pinned = tab.isPinned;
    return Semantics(
      button: true,
      selected: pinned,
      label: pinned ? 'Unpin tab' : 'Pin tab',
      child: GestureDetector(
        key: ValueKey('pin_${tab.id}'),
        onTap: () {
          HapticFeedback.selectionClick();
          final nowPinned = !pinned;
          if (ref.read(browserProvider.notifier).togglePin(tab.id)) {
            OxideToast.show(
              context,
              nowPinned
                  ? 'Tab pinned. It will not be auto-closed.'
                  : 'Tab unpinned.',
            );
          }
        },
        child: Container(
          width: 26,
          height: 26,
          margin: const EdgeInsetsDirectional.only(start: 2),
          decoration: BoxDecoration(
            color: pinned ? OxideColors.accentTint : Colors.transparent,
            shape: BoxShape.circle,
            border: pinned
                ? Border.all(color: OxideColors.accentPrimary)
                : null,
          ),
          child: Center(
            child: OxideIcon(
              'pin',
              size: iconSize,
              color: pinned ? OxideColors.accentPrimary : OxideColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }

  /// Groups the tabs for the grid: a grouped tab is shown once, as its Group Card, at the first member's place.
  List<_GridEntry> _gridEntries(BrowserState browser, List<TabModel> tabs) {
    final members = <String, List<TabModel>>{};
    for (final t in tabs) {
      final gid = t.groupId;
      if (gid != null) (members[gid] ??= []).add(t);
    }
    final entries = <_GridEntry>[];
    final placed = <String>{};
    for (final t in tabs) {
      final gid = t.groupId;
      final group = gid == null ? null : _findGroup(browser.groups, gid);
      if (group == null) {
        entries.add(_GridEntry.tab(t));
      } else if (placed.add(gid!)) {
        entries.add(_GridEntry.group(group, members[gid]!));
      }
    }
    return entries;
  }

  /// Split view from the grid (tablet/foldable only, >= 600dp): pick the
  /// second live pane for the active tab of this mode. This used to open a
  /// dialog that only focused one of the first two tabs and never started
  /// split at all, which is why split "did not work" from here.
  void _openSplitFromGrid(BrowserState browser) {
    if (!splitViewSupported(MediaQuery.sizeOf(context).width)) return;
    final mode = browser.tabSwitcherMode;
    final eligible = [
      for (final t in _tabsForMode(browser, mode))
        if (splitEligible(t)) t,
    ];
    if (eligible.length < 2) {
      OxideToast.show(context, 'Open at least two web tabs for split view.');
      return;
    }
    final activeId = browser.activeTabIdFor(mode);
    final primary = eligible.firstWhere(
      (t) => t.id == activeId,
      orElse: () => eligible.first,
    );
    final candidates = splitCandidates(browser.tabs, primary);
    if (candidates.isEmpty) {
      OxideToast.show(context, 'Open at least two web tabs for split view.');
      return;
    }
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: OxideColors.borderSubtle),
        ),
        title: Text('Split view'.tr, style: OxideTypography.screenHeader),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Pick a tab for the second pane. Both pages stay live.'.tr,
                style: OxideTypography.settingSubtitle,
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (context, index) {
                    final candidate = candidates[index];
                    return ListTile(
                      leading: TabIcon(
                        tab: candidate,
                        size: 18,
                        color: OxideColors.textSecondary,
                      ),
                      title: Text(
                        candidate.title.trim().isEmpty
                            ? candidate.displayHost
                            : candidate.title.trim(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: OxideTypography.settingTitle,
                      ),
                      subtitle: Text(
                        candidate.displayHost,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: OxideTypography.settingSubtitle,
                      ),
                      onTap: () {
                        Navigator.pop(c);
                        ref
                            .read(browserProvider.notifier)
                            .selectTab(primary.id);
                        // A sleeping second pane wakes and reloads.
                        ref
                            .read(browserProvider.notifier)
                            .wakeTab(candidate.id);
                        ref
                            .read(splitViewProvider.notifier)
                            .open(primary.id, candidate.id);
                        widget.onClose();
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(
              'Close'.tr,
              style: TextStyle(color: OxideColors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }

  /// Header: logo and "Tabs (count)" on the left, Search Tabs and ⋮ on the right,
  /// then the 3-way Standard | Private | Tor switcher.
  Widget _buildHeader(BrowserState browser) {
    final count = _tabsForMode(browser, browser.tabSwitcherMode).length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: widget.onClose,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SvgPicture.asset(
                        'assets/icons/ic_oxide_logo.svg',
                        width: 24,
                        height: 24,
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          'Tabs ($count)',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: OxideTypography.screenHeader,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // Split view is tablet/foldable only: no button at all on
              // a phone-width window.
              if (splitViewSupported(MediaQuery.sizeOf(context).width)) ...[
                _headerButton(
                  icon: 'split_view',
                  label: 'Split view'.tr,
                  onTap: () => _openSplitFromGrid(browser),
                ),
                const SizedBox(width: 8),
              ],
              if (browser.tabSwitcherMode == TabKind.standard) ...[
                _headerButton(
                  icon: 'layout_grid',
                  label: 'Inactive items'.tr,
                  onTap: _showInactiveReview,
                ),
                const SizedBox(width: 8),
              ],
              _headerButton(
                icon: 'search',
                label: 'Search tabs'.tr,
                active: _searching,
                onTap: _toggleSearch,
              ),
              const SizedBox(width: 8),
              _headerButton(
                icon: 'more_vert',
                label: 'Tab menu'.tr,
                onTap: _showTabMenu,
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildModeSwitcher(browser),
          // Spaces are a standard-tab concept (groups/containers are
          // standard-only), so the strip never appears in Private/Tor.
          if (browser.tabSwitcherMode == TabKind.standard &&
              _spaces.isNotEmpty) ...[
            const SizedBox(height: 10),
            SpacesStrip(
              spaces: _spaces,
              activeId: _activeSpaceId,
              onSwitch: _switchSpace,
              onOpenSheet: _openSpacesSheet,
            ),
          ],
        ],
      ),
    );
  }

  void _toggleSearch() {
    HapticFeedback.selectionClick();
    setState(() {
      _searching = !_searching;
      if (!_searching) {
        _searchCtrl.clear();
        _query = '';
      }
      _pruneSelection();
    });
  }

  Widget _headerButton({
    required String icon,
    required String label,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return Tooltip(
      message: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: active ? OxideColors.accentTint : OxideColors.surfaceCard,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: active
                  ? OxideColors.accentPrimary
                  : OxideColors.borderSubtle,
            ),
          ),
          child: OxideIcon(
            icon,
            color: active ? OxideColors.accentPrimary : OxideColors.textPrimary,
            size: 20,
          ),
        ),
      ),
    );
  }

  /// Standard | Private | Tor. Each pill shows its icon and live count. Only the active pill shows its label.
  Widget _buildModeSwitcher(BrowserState browser) {
    final mode = browser.tabSwitcherMode;
    final std = browser.visibleStandardTabs.length;
    final priv = browser.tabs.where((t) => t.kind == TabKind.privateTab).length;
    final tor = browser.tabs.where((t) => t.kind == TabKind.onion).length;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _modePill(
          mode: TabKind.standard,
          label: 'Standard'.tr,
          count: std,
          active: mode == TabKind.standard,
          color: OxideColors.accentPrimary,
          icon: (c) => OxideIcon('globe', size: 16, color: c),
        ),
        _modePill(
          mode: TabKind.privateTab,
          label: 'Private'.tr,
          count: priv,
          active: mode == TabKind.privateTab,
          color: OxideColors.textPrimary,
          icon: (c) => OxideIcon('incognito_glasses', size: 16, color: c),
        ),
        _modePill(
          mode: TabKind.onion,
          label: 'Tor'.tr,
          count: tor,
          active: mode == TabKind.onion,
          color: OxideColors.statusOnion,
          icon: (c) => OxideIcon('onion_circuit', size: 16, color: c),
        ),
      ],
    );
  }

  Widget _modePill({
    required TabKind mode,
    required String label,
    required int count,
    required bool active,
    required Color color,
    required Widget Function(Color) icon,
  }) {
    final fg = active ? color : OxideColors.textSecondary;
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        if (ref.read(browserProvider).tabSwitcherMode != mode) {
          // Selection belongs to the mode it was made in; never carry it across modes.
          setState(() => _pruneSelection(mode: mode));
        }
        ref.read(browserProvider.notifier).setTabSwitcherMode(mode);
      },
      child: AnimatedContainer(
        duration: OxideMotion.dIn(context, const Duration(milliseconds: 180)),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.symmetric(
          horizontal: active ? 12 : 10,
          vertical: 8,
        ),
        decoration: BoxDecoration(
          color: active
              ? color.withValues(alpha: 0.16)
              : OxideColors.surfaceCard,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? color : OxideColors.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            icon(fg),
            if (active) ...[
              const SizedBox(width: 6),
              Text(
                label.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
            const SizedBox(width: 6),
            Container(
              constraints: const BoxConstraints(minWidth: 20),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active ? color : OxideColors.surfaceElevated,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: active ? Colors.white : OxideColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchField() {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: OxideColors.surfaceCard,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: OxideColors.borderSubtle),
        ),
        child: Row(
          children: [
            OxideIcon('search', size: 16, color: OxideColors.textSecondary),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                autofocus: true,
                onChanged: (v) => setState(() {
                  _query = v;
                  _pruneSelection(query: v);
                }),
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 14,
                  color: OxideColors.textPrimary,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: 'Search tabs'.tr,
                  hintStyle: TextStyle(
                    color: OxideColors.textSecondary,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
            if (_query.isNotEmpty)
              OxidePressable(
                semanticLabel: 'Clear tab search',
                onTap: () {
                  _searchCtrl.clear();
                  setState(() => _query = '');
                },
                child: SizedBox(
                  width: 36,
                  height: 36,
                  child: Center(
                    child: OxideIcon(
                      'close',
                      size: 16,
                      color: OxideColors.textSecondary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Tab card: favicon and one-line title with ×, a cached thumbnail, and a domain pill.
  /// Swipe left or right closes it with an Undo toast. Standard tabs can be dragged.
  Widget _buildTabCard(TabModel tab, bool isActive) {
    final accent = tab.kind == TabKind.onion
        ? OxideColors.statusOnion
        : OxideColors.accentPrimary;
    final groupColor = _groupColorOf(tab);
    final selected = _selecting && _selectedIds.contains(tab.id);
    final hovered = _hoverId == tab.id;
    final centreHover = hovered && _hoverZone == 'center';
    final edgeHover =
        hovered && (_hoverZone == 'before' || _hoverZone == 'after');
    final borderColor = centreHover
        ? OxideColors.accentPrimary
        : (selected || isActive
              ? accent
              : (groupColor ?? OxideColors.borderSubtle));
    final borderWidth =
        centreHover || selected || isActive || groupColor != null ? 1.5 : 1.0;

    // A dragged tab over this card grows 1.04x with an orange glow
    // a press dips it to 0.97 within 100 ms.
    final pressed = _pressedId == tab.id;
    final card = AnimatedScale(
      scale: centreHover ? 1.04 : (pressed ? 0.97 : 1.0),
      duration: OxideMotion.dIn(
        context,
        Duration(milliseconds: pressed ? 100 : 180),
      ),
      curve: Curves.easeOutCubic,
      child: Container(
        decoration: BoxDecoration(
          color: OxideColors.surfaceCard,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: borderColor, width: borderWidth),
          boxShadow: centreHover
              ? [
                  BoxShadow(
                    color: OxideColors.accentPrimary.withValues(alpha: 0.45),
                    blurRadius: 18,
                    spreadRadius: 1,
                  ),
                ]
              : isActive
              ? [
                  BoxShadow(
                    color: accent.withValues(alpha: 0.18),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ]
              : const [],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(13),
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 6, 6),
                    child: Row(
                      children: [
                        TabIcon(
                          tab: tab,
                          size: 14,
                          color: isActive ? accent : OxideColors.textMuted,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            tab.title.isEmpty ? tab.displayHost : tab.title,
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
                        if (_selecting) ...[
                          if (tab.isPinned)
                            Padding(
                              padding: const EdgeInsetsDirectional.only(end: 4),
                              child: OxideIcon(
                                'pin',
                                size: 14,
                                color: OxideColors.accentPrimary,
                              ),
                            ),
                          _selectDot(selected),
                        ] else ...[
                          _pinButton(tab),
                          OxidePressable(
                            semanticLabel:
                                'Close tab: ${tab.title.isEmpty ? tab.displayHost : tab.title}',
                            onTap: () => _closeWithExit(tab),
                            child: SizedBox(
                              width: 32,
                              height: 32,
                              child: Center(
                                child: OxideIcon(
                                  'close',
                                  size: 16,
                                  color: OxideColors.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          // A sleeping tab's preview is dimmed: the page
                          // itself is gone, only its picture remains.
                          Opacity(
                            opacity: tab.isSleeping ? 0.45 : 1,
                            child: ValueListenableBuilder<int>(
                              valueListenable: ThumbnailStore.revision,
                              builder: (context, _, child) =>
                                  _previewOver(tab, child!),
                              child: _cardPlaceholder(tab),
                            ),
                          ),
                          if (tab.isSleeping) _sleepingBadge(),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                    child: Row(
                      children: [
                        Flexible(flex: 2, child: _domainPill(tab)),
                        if (tab.isPinned) ...[
                          const SizedBox(width: 6),
                          Flexible(child: _pinnedPill()),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              if (centreHover) _hoverBadge('Drop to Group'.tr),
              if (edgeHover) _edgeBar(_hoverZone == 'before'),
            ],
          ),
        ),
      ),
    );

    final tappable = Semantics(
      button: true,
      selected: _selecting ? selected : isActive,
      label:
          '${_selecting ? 'Select tab' : 'Open tab'}: ${tab.title.isEmpty ? tab.displayHost : tab.title}${isActive ? ', current tab' : ''}${tab.isSleeping ? ', ${'Sleeping — tap to reload'.tr}' : ''}',
      customSemanticsActions: tab.kind == TabKind.standard && !_selecting
          ? <CustomSemanticsAction, VoidCallback>{
              CustomSemanticsAction(label: 'Move to group'.tr): () =>
                  _showMoveSheet(tab),
            }
          : null,
      child: GestureDetector(
        onTap: () => _onTabTap(tab),
        onTapDown: (_) => setState(() => _pressedId = tab.id),
        onTapUp: (_) => setState(() => _pressedId = null),
        onTapCancel: () => setState(() => _pressedId = null),
        child: tab.kind == TabKind.standard
            ? _draggableTab(tab, card, accent)
            : card,
      ),
    );
    // Swipe to close uses SwipeDismiss (decided). It is off while a tab is dragged or selected.
    return _exitWrap(
      tab.id,
      SwipeDismiss(
        key: ValueKey('dismiss_${tab.id}'),
        enabled: _dragId == null && !_selecting,
        onDismissed: () => _dismiss(tab),
        background: _dismissBg(Alignment.centerLeft),
        secondaryBackground: _dismissBg(Alignment.centerRight),
        child: tappable,
      ),
    );
  }

  Widget _draggableTab(TabModel tab, Widget card, Color accent) {
    return LongPressDraggable<String>(
      data: tab.id,
      delay: const Duration(milliseconds: 350),
      onDragStarted: () => _setDragging(tab.id),
      onDragUpdate: (d) => _onDragPointer(d.globalPosition),
      onDragEnd: (_) => _setDragging(null),
      onDraggableCanceled: (_, __) => _setDragging(null),
      feedback: _dragFeedback(
        tab.title.isEmpty ? tab.displayHost : tab.title,
        accent,
      ),
      childWhenDragging: _dragPlaceholder(card),
      child: DragTarget<String>(
        onWillAcceptWithDetails: (d) => _canDropOnTab(d.data, tab.id),
        onMove: (d) => _onHover(d.data, d.offset, tab.id, targetIsTab: true),
        onLeave: (_) => _leaveHover(tab.id),
        onAcceptWithDetails: (d) => _dropOnTab(d.data, tab.id),
        builder: (context, candidates, rejected) =>
            KeyedSubtree(key: _keyFor(tab.id), child: card),
      ),
    );
  }

  /// Drag-to-group for the compact list layout: the same long-press drag as
  /// the grid cards, but the whole row is the group target (a list has no
  /// card edges to reorder by, so every drop groups). Dropping on a grouped
  /// row joins that group; dropping on an ungrouped row makes a new group.
  Widget _draggableListRow(TabModel tab, Widget row, Color accent) {
    final centreHover = _hoverId == tab.id && _hoverZone == 'center';
    return LongPressDraggable<String>(
      data: tab.id,
      delay: const Duration(milliseconds: 350),
      onDragStarted: () => _setDragging(tab.id),
      onDragUpdate: (d) => _onDragPointer(d.globalPosition),
      onDragEnd: (_) => _setDragging(null),
      onDraggableCanceled: (_, __) => _setDragging(null),
      feedback: _dragFeedback(
        tab.title.isEmpty ? tab.displayHost : tab.title,
        accent,
      ),
      childWhenDragging: _dragPlaceholder(row),
      child: DragTarget<String>(
        onWillAcceptWithDetails: (d) => _canDropOnTab(d.data, tab.id),
        onMove: (d) => _onHover(d.data, d.offset, tab.id, targetIsTab: false),
        onLeave: (_) => _leaveHover(tab.id),
        onAcceptWithDetails: (d) => _dropOnTab(d.data, tab.id),
        builder: (context, candidates, rejected) => Stack(
          children: [
            KeyedSubtree(key: _keyFor(tab.id), child: row),
            if (centreHover)
              _hoverBadge(
                tab.groupId != null ? 'Add to Group' : 'Drop to Group',
              ),
          ],
        ),
      ),
    );
  }

  /// Group Card, Chrome-style: colour dot + group name + overflow,
  /// then a 2x2 grid of member previews (empty slots stay dark,
  /// "+N" past four). Tap opens the separate group page. A tab or
  /// group dropped on it joins the group.
  Widget _buildGroupCard(TabGroup g, List<TabModel> members) {
    final id = 'group:${g.id}';
    final hovered = _hoverId == id && _hoverZone == 'center';
    final allMembersSelected =
        _selecting &&
        members.isNotEmpty &&
        members.every((t) => _selectedIds.contains(t.id));
    final anyMemberSelected =
        _selecting && members.any((t) => _selectedIds.contains(t.id));
    final card = Container(
      key: ValueKey('group-card-${g.id}'),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          g.color.withValues(alpha: 0.14),
          OxideColors.surfaceCard,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: hovered || anyMemberSelected
              ? OxideColors.accentPrimary
              : g.color.withValues(alpha: 0.45),
          width: hovered || anyMemberSelected ? 2 : 1,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(19),
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: g.color,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.55),
                            width: 2,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          g.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: OxideColors.textPrimary,
                          ),
                        ),
                      ),
                      Text(
                        '${members.length} tab${members.length == 1 ? '' : 's'}',
                        maxLines: 1,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 11,
                          color: OxideColors.textSecondary,
                        ),
                      ),
                      if (_selecting) ...[
                        const SizedBox(width: 6),
                        _selectDot(allMembersSelected),
                      ] else
                        OxideIcon(
                          'more_vert',
                          size: 18,
                          color: OxideColors.textSecondary,
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Expanded(child: _groupPreview(members)),
                  if (members.any((t) => t.isPinned) ||
                      members.any((t) => t.isSleeping)) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        if (members.any((t) => t.isPinned))
                          Flexible(child: _pinnedPill()),
                        if (members.any((t) => t.isPinned) &&
                            members.any((t) => t.isSleeping))
                          const SizedBox(width: 6),
                        if (members.any((t) => t.isSleeping))
                          Flexible(child: _sleepingPill()),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            if (hovered) _hoverBadge('Add to Group'.tr),
          ],
        ),
      ),
    );

    return LongPressDraggable<String>(
      data: id,
      delay: const Duration(milliseconds: 350),
      onDragStarted: () => _setDragging(id),
      onDragUpdate: (d) => _onDragPointer(d.globalPosition),
      onDragEnd: (_) => _setDragging(null),
      onDraggableCanceled: (_, __) => _setDragging(null),
      feedback: _dragFeedback(g.name, g.color),
      childWhenDragging: _dragPlaceholder(card),
      child: DragTarget<String>(
        onWillAcceptWithDetails: (d) => _canDropOnGroup(d.data, g.id),
        onMove: (d) => _onHover(d.data, d.offset, id, targetIsTab: false),
        onLeave: (_) => _leaveHover(id),
        onAcceptWithDetails: (d) => _dropOnGroup(d.data, g.id),
        builder: (context, candidates, rejected) => GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            if (_selecting) {
              // Toggle every member, so grouped tabs can be picked/dropped like any other.
              setState(() {
                if (allMembersSelected) {
                  _selectedIds.removeAll(members.map((t) => t.id));
                } else {
                  _selectedIds.addAll(members.map((t) => t.id));
                }
              });
              return;
            }
            _showGroupPage(g);
          },
          child: Semantics(
            button: true,
            label:
                'Group ${g.name}, ${members.length} tab${members.length == 1 ? '' : 's'}. Tap to open group.',
            child: KeyedSubtree(key: _keyFor(id), child: card),
          ),
        ),
      ),
    );
  }

  /// Chrome 2x2 member previews: up to four tiles, the fourth
  /// becomes "+N" past four members, missing slots stay dark.
  Widget _groupPreview(List<TabModel> members) {
    final overflow = members.length > 4;
    final shown = overflow ? members.take(3).toList() : members;
    Widget tile(int i) {
      if (overflow && i == 3) {
        return Container(
          key: const ValueKey('group-preview-overflow'),
          decoration: BoxDecoration(
            color: OxideColors.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
          ),
          alignment: Alignment.center,
          child: Text(
            '+${members.length - 3}',
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: OxideColors.textPrimary,
            ),
          ),
        );
      }
      if (i >= shown.length) {
        return Container(
          decoration: BoxDecoration(
            color: OxideColors.bgCanvas.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(12),
          ),
        );
      }
      final t = shown[i];
      return Container(
        key: ValueKey('group-preview-${t.id}'),
        decoration: BoxDecoration(
          color: OxideColors.surfaceElevated,
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Opacity(
              opacity: t.isSleeping ? 0.45 : 1,
              child: ValueListenableBuilder<int>(
                valueListenable: ThumbnailStore.revision,
                builder: (context, _, child) => _previewOver(t, child!),
                child: _cardPlaceholder(t),
              ),
            ),
            PositionedDirectional(
              start: 5,
              bottom: 5,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: OxideColors.surfaceElevated.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: TabIcon(
                  tab: t,
                  size: 14,
                  color: OxideColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        Expanded(
          child: Row(
            children: [
              Expanded(child: tile(0)),
              const SizedBox(width: 8),
              Expanded(child: tile(1)),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: Row(
            children: [
              Expanded(child: tile(2)),
              const SizedBox(width: 8),
              Expanded(child: tile(3)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _cardPlaceholder(TabModel tab) {
    if (tab.url == 'oxide://newtab') {
      return Container(
        decoration: BoxDecoration(
          color: OxideColors.surfaceElevated,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SvgPicture.asset(
                'assets/icons/ic_oxide_logo.svg',
                width: 24,
                height: 24,
                colorFilter: ColorFilter.mode(
                  OxideColors.textMuted,
                  BlendMode.srcIn,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'New Tab'.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 11,
                  color: OxideColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        gradient: LinearGradient(
          colors: [tab.thumbColorA, tab.thumbColorB],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
    );
  }

  Widget _domainPill(TabModel tab) {
    final onion = tab.kind == TabKind.onion;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: onion ? OxideColors.statusOnionBg : OxideColors.surfaceElevated,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        _tabHeader(tab),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 10,
          color: onion ? OxideColors.statusOnion : OxideColors.textSecondary,
        ),
      ),
    );
  }

  /// "Pinned" marker next to the domain pill on a pinned tab's card.
  Widget _pinnedPill() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: OxideColors.accentTint,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: OxideColors.accentPrimary),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          OxideIcon('pin', size: 12, color: OxideColors.accentPrimary),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              'Pinned'.tr,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: OxideColors.accentPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Moon badge over a sleeping tab's preview: its native session is
  /// closed, so opening it reloads the address. Says so plainly.
  Widget _sleepingBadge() {
    return PositionedDirectional(
      start: 6,
      end: 6,
      bottom: 6,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Container(
          key: const ValueKey('sleeping-badge'),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0xE61C1C1F),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: OxideColors.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OxideIcon('moon', size: 12, color: OxideColors.accentPrimary),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  'Sleeping — tap to reload'.tr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: OxideColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Compact "Sleeping" pill for group cards and list rows.
  Widget _sleepingPill() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: OxideColors.surfaceElevated,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          OxideIcon('moon', size: 12, color: OxideColors.accentPrimary),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              'Sleeping'.tr,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: OxideColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hoverBadge(String label) {
    return Positioned.fill(
      child: IgnorePointer(
        child: Center(
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: OxideColors.accentPrimary,
              borderRadius: BorderRadius.circular(999),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x66000000),
                  blurRadius: 10,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: Text(
              label.tr,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Insertion mark on the start ([before]) or end edge of a card while a
  /// tab hovers there. Directional, so it mirrors in RTL with the zone.
  Widget _edgeBar(bool before) {
    return PositionedDirectional(
      top: 36,
      bottom: 36,
      start: before ? 0 : null,
      end: before ? null : 0,
      width: 3,
      child: Container(color: OxideColors.accentPrimary),
    );
  }

  Widget _selectDot(bool on) {
    return Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        color: on ? OxideColors.accentPrimary : Colors.transparent,
        shape: BoxShape.circle,
        border: Border.all(
          color: on ? OxideColors.accentPrimary : OxideColors.textMuted,
          width: 1.5,
        ),
      ),
      child: on
          ? const Center(
              child: OxideIcon('check', size: 14, color: Colors.white),
            )
          : null,
    );
  }

  GlobalKey _keyFor(String id) => _cardKeys.putIfAbsent(id, () => GlobalKey());

  // ---- Drag and drop: the card edges reorder, the centre groups, and a group card joins or merges ----

  static const double _feedbackW = 150;
  static const double _feedbackH = 96;

  /// Colour of the group a tab belongs to, or null. Used by the list layout too.
  Color? _groupColorOf(TabModel tab) {
    if (tab.groupId == null) return null;
    return _findGroup(ref.read(browserProvider).groups, tab.groupId!)?.color;
  }

  bool _isStandardTab(String id) => ref
      .read(browserProvider)
      .tabs
      .any((t) => t.id == id && t.kind == TabKind.standard);

  void _setDragging(String? id) {
    if (!mounted) return;
    // Pickup haptic; hover-group and drop have their own below.
    if (id != null) HapticFeedback.mediumImpact();
    if (id == null) _stopAutoScroll();
    setState(() {
      _dragId = id;
      _hoverId = null;
      _hoverZone = null;
      _lastPlaced = null;
    });
  }

  bool _canDropOnTab(String data, String targetId) {
    if (data == targetId) return false;
    return data.startsWith('group:') || _isStandardTab(data);
  }

  bool _canDropOnGroup(String data, String groupId) {
    if (data == 'group:$groupId') return false;
    return data.startsWith('group:') || _isStandardTab(data);
  }

  /// The card left behind while dragging: faded and slightly shrunk, so
  /// the lifted feedback reads as the same card picked up.
  Widget _dragPlaceholder(Widget child) {
    return Opacity(
      opacity: 0.35,
      child: Transform.scale(scale: 0.97, child: child),
    );
  }

  Widget _dragFeedback(String label, Color accent) {
    return _DragLiftFeedback(
      label: label,
      accent: accent,
      width: _feedbackW,
      height: _feedbackH,
    );
  }

  /// Edge auto-scroll: while a drag is held within [_autoScrollEdge] of the
  /// grid viewport's top/bottom, scroll that way, faster nearer the edge.
  /// A timer (not just drag updates) so holding still at the edge keeps
  /// scrolling to tabs that were off-screen.
  static const double _autoScrollEdge = 72;

  void _onDragPointer(Offset globalPosition) {
    _dragPointer = globalPosition;
    _autoScrollTimer ??= Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => _autoScrollTick(),
    );
  }

  void _stopAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _dragPointer = null;
  }

  void _autoScrollTick() {
    final pointer = _dragPointer;
    if (!mounted || _dragId == null || pointer == null) {
      _stopAutoScroll();
      return;
    }
    final box =
        _gridViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final velocity = tabGridAutoScrollVelocity(
      pointerY: pointer.dy,
      viewportTop: top,
      viewportBottom: top + box.size.height,
      edge: _autoScrollEdge,
    );
    if (velocity == 0 || !_gridScroll.hasClients) return;
    final pos = _gridScroll.position;
    if (!pos.hasPixels || !pos.hasContentDimensions) return;
    final target = (pos.pixels + velocity * 0.016).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if (target != pos.pixels) pos.jumpTo(target);
  }

  /// Hover over a target. The dragged card's centre decides the zone: the left or right fifth reorders a single tab
  /// (live, once per position), and the middle highlights the target for grouping. Group cards only group.
  void _onHover(
    String data,
    Offset feedbackTopLeft,
    String targetId, {
    required bool targetIsTab,
  }) {
    final box = _keyFor(targetId).currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final origin = box.localToGlobal(Offset.zero);
    final centre =
        feedbackTopLeft + const Offset(_feedbackW / 2, _feedbackH / 2);
    var fx = (centre.dx - origin.dx) / box.size.width;
    // "Before" is the start edge: the right fifth in RTL, left in LTR.
    if (Directionality.maybeOf(context) == TextDirection.rtl) fx = 1 - fx;
    var zone = fx < 0.22 ? 'before' : (fx > 0.78 ? 'after' : 'center');
    if (!targetIsTab || data.startsWith('group:')) zone = 'center';
    if (_hoverId != targetId || _hoverZone != zone) {
      // Entering the group zone ticks once, so grouping is felt before drop.
      if (zone == 'center') HapticFeedback.selectionClick();
      setState(() {
        _hoverId = targetId;
        _hoverZone = zone;
      });
    }
    if (zone == 'center') return;
    final key = '$data|$targetId|$zone';
    if (_lastPlaced == key) return;
    _lastPlaced = key;
    // Detent: each live reorder placement ticks, like the group zone.
    OxideHaptics.tick();
    ref
        .read(browserProvider.notifier)
        .placeTab(data, targetId, after: zone == 'after');
  }

  void _leaveHover(String targetId) {
    if (_hoverId != targetId) return;
    _clearHover();
  }

  void _clearHover() {
    // A drag callback can arrive after dispose. Never call setState then.
    if (!mounted) return;
    if (_hoverId == null && _lastPlaced == null) return;
    setState(() {
      _hoverId = null;
      _hoverZone = null;
      _lastPlaced = null;
    });
  }

  void _dropOnTab(String data, String targetId) {
    final zone = _hoverId == targetId ? _hoverZone : null;
    _clearHover();
    HapticFeedback.selectionClick();
    if (zone == 'before' || zone == 'after') {
      return; // already placed while hovering the edge
    }
    if (data.startsWith('group:')) {
      _mergeGroupWithTab(data.substring(6), targetId);
      return;
    }
    _groupTabs(data, targetId);
  }

  void _dropOnGroup(String data, String groupId) {
    _clearHover();
    HapticFeedback.selectionClick();
    if (data.startsWith('group:')) {
      _mergeGroups(data.substring(6), groupId);
      return;
    }
    ref.read(browserProvider.notifier).moveTabToGroup(data, groupId);
  }

  /// Two tabs become a new group, or the dragged tab joins the target's group.
  void _groupTabs(String dragId, String targetId) {
    final notifier = ref.read(browserProvider.notifier);
    final browser = ref.read(browserProvider);
    final target = _findTab(browser.tabs, targetId);
    if (target == null) return;
    if (target.groupId != null) {
      notifier.moveTabToGroup(dragId, target.groupId);
      return;
    }
    final colour =
        kTabGroupColors[browser.groups.length % kTabGroupColors.length];
    final gid = notifier.createGroup(
      'Group ${browser.groups.length + 1}',
      colour,
    );
    if (gid == null) {
      OxideToast.show(context, 'You can have up to $kMaxTabGroups groups.');
      return;
    }
    notifier.moveTabToGroup(targetId, gid);
    notifier.moveTabToGroup(dragId, gid);
  }

  /// A group dropped on a tab: the tab joins the group, or the two groups merge when the tab is already in one.
  void _mergeGroupWithTab(String groupId, String tabId) {
    final browser = ref.read(browserProvider);
    final target = _findTab(browser.tabs, tabId);
    final targetGroup = target?.groupId;
    if (targetGroup != null) {
      _mergeGroups(groupId, targetGroup);
      return;
    }
    ref.read(browserProvider.notifier).moveTabToGroup(tabId, groupId);
  }

  /// Moves every open tab of [fromId] into [toId]. The dragged group is removed only when it has no saved addresses.
  void _mergeGroups(String fromId, String toId) {
    if (fromId == toId) return;
    final notifier = ref.read(browserProvider.notifier);
    final browser = ref.read(browserProvider);
    for (final t in browser.tabs.where((t) => t.groupId == fromId).toList()) {
      notifier.moveTabToGroup(t.id, toId);
    }
    final from = _findGroup(browser.groups, fromId);
    if (from != null && from.saved.isEmpty) notifier.deleteGroup(fromId);
  }

  /// Name and colour for a new group ([existing] null) or an existing one. Returns the group id, or null if cancelled.
  Future<String?> _editGroup(TabGroup? existing, {String? moveTabId}) async {
    if (!mounted) return null;
    final result = await showDialog<({String name, int color})>(
      context: context,
      builder: (_) => _GroupEditor(
        initialName: existing?.name ?? '',
        initialColor: existing?.colorValue ?? kTabGroupColors.first,
      ),
    );
    if (result == null || !mounted) return null;
    final notifier = ref.read(browserProvider.notifier);
    if (existing != null) {
      notifier.updateGroup(
        existing.id,
        name: result.name,
        colorValue: result.color,
      );
      return existing.id;
    }
    final id = notifier.createGroup(result.name, result.color);
    if (id == null) {
      OxideToast.show(context, 'You can have up to $kMaxTabGroups groups.');
      return null;
    }
    if (moveTabId != null) notifier.moveTabToGroup(moveTabId, id);
    return id;
  }

  /// Tap on a Group Card: opens the separate Chrome-style group
  /// page (back, colour dot, name/count, +, overflow, member tab
  /// cards) instead of a sheet over the grid.
  void _showGroupPage(TabGroup g) {
    Navigator.of(context).push(
      OxidePageRoute(
        builder: (_) => _TabGroupScreen(
          groupId: g.id,
          onCloseGrid: widget.onClose,
          onEditGroup: (group) => _editGroup(group),
        ),
      ),
    );
  }

  /// Long-press on a standard tab: move it into a group, into a new group, or out of its group.
  void _showMoveSheet(TabModel tab) {
    HapticFeedback.selectionClick();
    final host = context; // stays valid after the sheet closes
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => _draggableSheet(
        child: Consumer(
          builder: (context, sheetRef, _) {
            final browser = sheetRef.watch(browserProvider);
            final currentTab = browser.tabs
                .where((t) => t.id == tab.id)
                .toList();
            if (currentTab.isEmpty) return const SizedBox.shrink();
            final inGroup = currentTab.first.groupId;
            final moveSpaces = [
              for (final s in _spaces)
                if (!s.isDerived &&
                    s.profileId ==
                        (Profiles.cachedActiveId ?? Profiles.defaultId))
                  s,
            ];
            return OxideGlassSheet(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sheetRow(
                    icon: 'pin',
                    label: currentTab.first.isPinned ? 'Unpin tab' : 'Pin tab',
                    color: currentTab.first.isPinned
                        ? OxideColors.accentPrimary
                        : null,
                    onTap: () {
                      Navigator.pop(sheetContext);
                      final pinned = !currentTab.first.isPinned;
                      if (ref
                          .read(browserProvider.notifier)
                          .togglePin(tab.id)) {
                        OxideToast.show(
                          host,
                          pinned
                              ? 'Tab pinned. It will not be auto-closed.'
                              : 'Tab unpinned.',
                        );
                      }
                    },
                  ),
                  if (currentTab.first.isSleeping)
                    _sheetRow(
                      icon: 'sun',
                      label: 'Wake tab',
                      onTap: () {
                        Navigator.pop(sheetContext);
                        if (ref
                            .read(browserProvider.notifier)
                            .wakeTab(tab.id)) {
                          OxideToast.show(
                            host,
                            'Tab awake. It will reload when opened.',
                          );
                        }
                      },
                    )
                  else if (canSleepTab(
                    currentTab.first,
                    isActive:
                        currentTab.first.id == browser.activeStandardTabId,
                  ))
                    _sheetRow(
                      icon: 'moon',
                      label: 'Sleep now',
                      onTap: () {
                        Navigator.pop(sheetContext);
                        if (ref
                            .read(browserProvider.notifier)
                            .sleepTab(tab.id)) {
                          OxideToast.show(
                            host,
                            'Tab sleeping. It will reload when opened.',
                          );
                        }
                      },
                    ),
                  if (isArchivableUrl(currentTab.first.url))
                    _sheetRow(
                      icon: 'archive',
                      label: 'Archive tab'.tr,
                      onTap: () {
                        Navigator.pop(sheetContext);
                        _archiveTabs([currentTab.first]);
                      },
                    ),
                  if (moveSpaces.length > 1) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                      child: Text(
                        'Move to Space'.tr,
                        style: OxideTypography.screenHeader,
                      ),
                    ),
                    for (final s in moveSpaces)
                      InkWell(
                        onTap: () {
                          Navigator.pop(sheetContext);
                          if (ref
                              .read(browserProvider.notifier)
                              .moveTabToSpace(tab.id, s.id)) {
                            OxideToast.show(host, 'Moved to ${s.name}.');
                          }
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: s.color,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  s.name,
                                  style: TextStyle(
                                    fontFamily: OxideTypography.ui,
                                    fontSize: 15,
                                    color: OxideColors.textPrimary,
                                  ),
                                ),
                              ),
                              if (currentTab.first.spaceId == s.id)
                                OxideIcon(
                                  'check',
                                  size: 18,
                                  color: OxideColors.accentPrimary,
                                ),
                            ],
                          ),
                        ),
                      ),
                  ],
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                    child: Text(
                      'Move to group'.tr,
                      style: OxideTypography.screenHeader,
                    ),
                  ),
                  for (final g in browser.groups)
                    InkWell(
                      onTap: () {
                        Navigator.pop(sheetContext);
                        ref
                            .read(browserProvider.notifier)
                            .moveTabToGroup(tab.id, g.id);
                        OxideToast.show(host, 'Moved to ${g.name}.');
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: g.color,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                g.name,
                                style: TextStyle(
                                  fontFamily: OxideTypography.ui,
                                  fontSize: 15,
                                  color: OxideColors.textPrimary,
                                ),
                              ),
                            ),
                            if (inGroup == g.id)
                              OxideIcon(
                                'check',
                                size: 18,
                                color: OxideColors.accentPrimary,
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (browser.groups.length < kMaxTabGroups)
                    _sheetRow(
                      icon: 'plus',
                      label: 'New group'.tr,
                      onTap: () {
                        Navigator.pop(sheetContext);
                        _editGroup(null, moveTabId: tab.id);
                      },
                    ),
                  if (inGroup != null)
                    _sheetRow(
                      icon: 'close',
                      label: 'Remove from group'.tr,
                      onTap: () {
                        Navigator.pop(sheetContext);
                        ref
                            .read(browserProvider.notifier)
                            .moveTabToGroup(tab.id, null);
                      },
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _sheetRow({
    required String icon,
    required String label,
    required VoidCallback onTap,
    Color? color,
  }) {
    final tint = color ?? OxideColors.textSecondary;
    return Semantics(
      button: true,
      label: label.tr,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              OxideIcon(icon, size: 20, color: tint),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 15,
                    color: color ?? OxideColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Closes a tab and offers Undo in an OxideToast. Swipes, the × button and the list rows all use this.
  void _dismiss(TabModel tab) => _closeWithUndo(tab);

  /// Exit animation before a × close: the card shrinks and fades for
  /// 180 ms in its cell, then the tab closes and the grid reflows into
  /// the gap — instead of vanishing while its neighbours glide.
  /// Swipe-dismiss already has its own spring exit and skips this.
  void _closeWithExit(TabModel tab) {
    if (_exitingIds.contains(tab.id)) return;
    if (OxideMotion.reducedIn(context)) {
      _closeWithUndo(tab);
      return;
    }
    setState(() => _exitingIds.add(tab.id));
    final notifier = ref.read(browserProvider.notifier);
    void flush() => notifier.closeTab(tab.id);
    _pendingExitCloses.add(flush);
    _exitTimers[tab.id] = Timer(
      OxideMotion.dIn(context, const Duration(milliseconds: 180)),
      () {
        _exitTimers.remove(tab.id);
        _pendingExitCloses.remove(flush);
        if (!mounted) return;
        setState(() => _exitingIds.remove(tab.id));
        _closeWithUndo(tab);
      },
    );
  }

  /// Wraps a card/row with its exit shrink/fade. Inert at rest.
  Widget _exitWrap(String tabId, Widget child) {
    final exiting = _exitingIds.contains(tabId);
    return IgnorePointer(
      ignoring: exiting,
      child: AnimatedOpacity(
        opacity: exiting ? 0 : 1,
        duration: OxideMotion.dIn(context, const Duration(milliseconds: 180)),
        curve: Curves.easeInCubic,
        child: AnimatedScale(
          scale: exiting ? 0.92 : 1.0,
          duration: OxideMotion.dIn(context, const Duration(milliseconds: 180)),
          curve: Curves.easeInCubic,
          child: child,
        ),
      ),
    );
  }

  void _closeWithUndo(TabModel tab) {
    final notifier = ref.read(browserProvider.notifier);
    final browser = ref.read(browserProvider);
    final index = browser.tabs.indexWhere((t) => t.id == tab.id);
    if (index == -1) return;
    final snapshot = browser.tabs[index];
    notifier.closeTab(tab.id);
    // A private/onion/container session is closed (wiped) at once by
    // design, so Undo could only restore a dead tab. Offer it only for a
    // standard non-container tab; the rest get a plain toast.
    if (snapshot.kind.isPrivate || snapshot.containerSlot != null) {
      OxideToast.show(context, closedTabToastMessage(snapshot));
      return;
    }
    _showUndo(
      closedTabToastMessage(snapshot),
      () => notifier.restoreTab(snapshot, index),
    );
  }

  void _showUndo(String message, VoidCallback onUndo) {
    OxideToast.show(context, message, actionLabel: 'Undo'.tr, onAction: onUndo);
  }

  /// Shows the live preview over [placeholder] when one has been captured.
  Widget _previewOver(TabModel tab, Widget placeholder) {
    // (grid crash fix): Private and onion tiles never show a capture. They show a matte card.
    if (tab.kind.isPrivate) return _privateMatte();
    final bytes = ThumbnailStore.bytesFor(tab.id);
    if (bytes == null) return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox.expand(
        child: Image.memory(
          bytes,
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => placeholder,
        ),
      ),
    );
  }

  /// The matte card that stands in for a Private or onion preview. Plain colour, no blur, no capture.
  Widget _privateMatte() {
    return Container(
      key: const ValueKey('private-matte'),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0xFF0D0D0F),
        borderRadius: BorderRadius.circular(8),
      ),
      child: OxideIcon(
        'incognito_glasses',
        size: 28,
        color: OxideColors.textSecondary,
      ),
    );
  }

  /// Compact Stack List: one row per tab with a small preview, title and address.
  /// The dashed New Tab row is gone; the dock's + creates tabs.
  Widget _buildStackList(
    List<TabModel> tabs,
    String? activeId, {
    List<TabModel> inactive = const [],
  }) {
    final headerAt = inactive.isEmpty ? -1 : tabs.length;
    return ListView.builder(
      controller: _gridScroll,
      padding: const EdgeInsets.only(bottom: 120),
      itemCount: tabs.length + inactive.length + (inactive.isEmpty ? 0 : 1),
      itemBuilder: (context, index) {
        if (index == headerAt) return _buildInactiveHeader(inactive);
        final tab = index < tabs.length
            ? tabs[index]
            : inactive[index - tabs.length - 1];
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _buildStackRow(tab, tab.id == activeId),
        );
      },
    );
  }

  Widget _buildStackRow(TabModel tab, bool isActive) {
    // Simplified Tab List: larger text, a stronger border and a bigger close target.
    final simple = ref.watch(
      settingsProvider.select((s) => s.simplifiedTabList),
    );
    final selected = _selecting && _selectedIds.contains(tab.id);
    final accent = tab.kind == TabKind.onion
        ? OxideColors.statusOnion
        : OxideColors.accentPrimary;
    final placeholder = Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [tab.thumbColorA, tab.thumbColorB],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
    );
    final centreHover = _hoverId == tab.id && _hoverZone == 'center';
    final row = Container(
      padding: EdgeInsets.all(simple ? 14 : 10),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: centreHover
              ? OxideColors.accentPrimary
              : selected
              ? accent
              : simple
              ? OxideColors.textPrimary
              : isActive
              ? accent
              : (_groupColorOf(tab) ?? OxideColors.borderSubtle),
          width: centreHover || selected || simple
              ? 2.0
              : isActive || _groupColorOf(tab) != null
              ? 1.5
              : 1.0,
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 64,
            height: 44,
            child: ValueListenableBuilder<int>(
              valueListenable: ThumbnailStore.revision,
              builder: (context, _, __) => _previewOver(tab, placeholder),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tab.title,
                  maxLines: simple ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: simple ? 20 : 13,
                    fontWeight: FontWeight.w600,
                    color: OxideColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    TabIcon(
                      tab: tab,
                      size: 12,
                      color: isActive ? accent : OxideColors.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _tabHeader(tab),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: simple ? 15 : 10,
                          color: simple
                              ? OxideColors.textPrimary
                              : OxideColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                if (tab.isSleeping) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      OxideIcon(
                        'moon',
                        size: simple ? 16 : 12,
                        color: OxideColors.accentPrimary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Sleeping — tap to reload'.tr,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: simple ? 15 : 10,
                            fontWeight: FontWeight.w600,
                            color: OxideColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (_selecting) ...[
            if (tab.isPinned)
              Padding(
                padding: EdgeInsetsDirectional.only(start: simple ? 12 : 8),
                child: OxideIcon(
                  'pin',
                  size: simple ? 18 : 14,
                  color: OxideColors.accentPrimary,
                ),
              ),
            Padding(
              padding: EdgeInsetsDirectional.only(start: simple ? 12 : 8),
              child: _selectDot(selected),
            ),
          ] else ...[
            _pinButton(tab, iconSize: simple ? 18 : 15),
            OxidePressable(
              semanticLabel:
                  'Close tab: ${tab.title.isEmpty ? tab.displayHost : tab.title}',
              onTap: () {
                OxideHaptics.tick();
                _closeWithExit(tab);
              },
              child: SizedBox(
                width: simple ? 44 : 36,
                height: simple ? 44 : 36,
                child: Center(
                  child: OxideIcon(
                    'close',
                    size: simple ? 22 : 16,
                    color: simple
                        ? OxideColors.textPrimary
                        : OxideColors.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
    // Compact list: long-press drags the row onto another row to group.
    // Simplified list keeps the long-press Move sheet instead (bigger
    // targets, no precision drag), and the sheet stays reachable through
    // the row's semantics action in both layouts.
    final canDrag = !simple && !_selecting && tab.kind == TabKind.standard;
    final tappable = Semantics(
      button: true,
      selected: _selecting ? selected : isActive,
      label:
          '${_selecting ? 'Select tab' : 'Open tab'}: ${tab.title.isEmpty ? tab.displayHost : tab.title}${isActive ? ', current tab' : ''}${tab.isSleeping ? ', ${'Sleeping — tap to reload'.tr}' : ''}',
      customSemanticsActions: tab.kind == TabKind.standard && !_selecting
          ? <CustomSemanticsAction, VoidCallback>{
              CustomSemanticsAction(label: 'Move to group'.tr): () =>
                  _showMoveSheet(tab),
            }
          : null,
      child: GestureDetector(
        // _onTabTap toggles selection while selecting, and opens the tab otherwise.
        onTap: () => _onTabTap(tab),
        onLongPress: simple && !_selecting && tab.kind == TabKind.standard
            ? () => _showMoveSheet(tab)
            : null,
        child: canDrag ? _draggableListRow(tab, row, accent) : row,
      ),
    );
    return _exitWrap(
      tab.id,
      SwipeDismiss(
        key: ValueKey('dismiss_${tab.id}'),
        // In Select Tabs mode a swipe must not close the tab the user meant to pick.
        // While a row is dragged, the swipe must not close it either.
        enabled: !_selecting && _dragId == null,
        onDismissed: () => _dismiss(tab),
        background: _dismissBg(Alignment.centerLeft),
        secondaryBackground: _dismissBg(Alignment.centerRight),
        child: tappable,
      ),
    );
  }

  Widget _dismissBg(Alignment align) {
    return Container(
      alignment: align,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: OxideColors.statusBurn.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: OxideColors.statusBurn.withValues(alpha: 0.3),
        ),
      ),
      child: const OxideIcon('close', color: OxideColors.statusBurn, size: 22),
    );
  }

  Widget _buildBottomDock(int modeCount, TabKind mode) {
    final safeBottom = MediaQuery.of(context).padding.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        28,
        8,
        28,
        (safeBottom > 0 ? safeBottom * 0.4 : 0.0) + 16,
      ),
      child: Container(
        height: 54,
        decoration: BoxDecoration(
          color: OxideColors.surfaceDock,
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: OxideColors.borderSubtle),
          boxShadow: const [
            BoxShadow(
              color: Color(0x88000000),
              blurRadius: 24,
              offset: Offset(0, 10),
            ),
          ],
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _dockIcon(
              label: 'Home'.tr,
              iconName: 'home',
              onTap: () {
                goHomeActiveTab(ref);
                widget.onClose();
              },
            ),
            _dockIcon(
              label: 'Search tabs'.tr,
              iconName: 'search',
              onTap: () {
                if (!_searching) _toggleSearch();
              },
            ),
            GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                FocusManager.instance.primaryFocus?.unfocus();
                // A new tab of the mode on screen (Standard, Private or Tor), made active
                // at once. The switcher closes in the same frame. Tor starts at once, and Private keeps its isolation.
                ref
                    .read(browserProvider.notifier)
                    .createTab(kind: mode, url: 'oxide://newtab');
                if (mode == TabKind.onion) {
                  unawaited(ref.read(torProvider.notifier).ensureRunning());
                }
                widget.onClose();
              },
              child: Container(
                width: 40,
                height: 38,
                decoration: BoxDecoration(
                  color: OxideColors.accentPrimary,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const OxideIcon('plus', color: Colors.white, size: 21),
              ),
            ),
            // Tab count for the mode on screen.
            InkWell(
              onTap: widget.onClose,
              borderRadius: BorderRadius.circular(14),
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Container(
                    width: 20,
                    height: 20,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: OxideColors.accentPrimary,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '$modeCount',
                        style: const TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Fire: quick burn, at the far right (replaces the ⋮ in this slot). The Ember wipe starts
            // from this button, then the grid closes and the burn runs.
            KeyedSubtree(
              key: _fireKey,
              child: _dockIcon(
                label: 'Burn'.tr,
                iconWidget: OxideIcon(
                  'burn_flame',
                  size: 21,
                  color: OxideColors.accentPrimary,
                ),
                onTap: () => EmberWipe.playFromKey(_fireKey, () {
                  widget.onClose();
                  widget.onBurn();
                }),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---- Select Tabs: tap cards to pick them, then Close or Group the picked tabs ----

  void _startSelection() {
    HapticFeedback.selectionClick();
    setState(() {
      _selecting = true;
      _selectedIds.clear();
    });
  }

  void _endSelection() {
    setState(() {
      _selecting = false;
      _selectedIds.clear();
    });
  }

  void _onTabTap(TabModel tab) {
    if (_selecting) {
      setState(() {
        if (!_selectedIds.add(tab.id)) _selectedIds.remove(tab.id);
      });
      return;
    }
    HapticFeedback.selectionClick();
    // No card morph here: the shell's AnimatedSwitcher zoom-fade is the
    // single grid transition, in and out. Morphing the card to
    // fullscreen and then fading the grid out was two animations
    // fighting (animation).
    ref.read(browserProvider.notifier).selectTab(tab.id);
    widget.onClose();
  }

  void _closeSelected() {
    if (OxideMotion.reducedIn(context)) {
      _closeSelectedNow();
      return;
    }
    final browser = ref.read(browserProvider);
    final ids = _visibleSelectedIds(browser);
    if (ids.isEmpty) {
      _closeSelectedNow();
      return;
    }
    setState(() => _exitingIds.addAll(ids));
    final notifier = ref.read(browserProvider.notifier);
    void flush() {
      for (final id in ids) {
        notifier.closeTab(id);
      }
    }

    _pendingExitCloses.add(flush);
    Timer(OxideMotion.dIn(context, const Duration(milliseconds: 180)), () {
      _pendingExitCloses.remove(flush);
      if (!mounted) return;
      setState(() => _exitingIds.removeAll(ids));
      _closeSelectedNow();
    });
  }

  void _closeSelectedNow() {
    final browser = ref.read(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    final visibleSelected = _visibleSelectedIds(browser);
    final closed = <(TabModel, int)>[];
    for (var i = 0; i < browser.tabs.length; i++) {
      final t = browser.tabs[i];
      if (visibleSelected.contains(t.id)) closed.add((t, i));
    }
    for (final e in closed) {
      notifier.closeTab(e.$1.id);
    }
    _endSelection();
    if (closed.isEmpty) return;
    // Undo only for the standard non-container subset (private/onion/
    // container sessions are already wiped). A mixed selection says so.
    final undoable = closed
        .where((e) => !e.$1.kind.isPrivate && e.$1.containerSlot == null)
        .toList();
    final message = closed.length == 1
        ? closedTabToastMessage(closed.single.$1)
        : '${closed.length} tabs closed';
    if (undoable.isEmpty) {
      OxideToast.show(context, message);
      return;
    }
    // Undo puts them back in ascending order, so each index is still right.
    _showUndo(
      undoable.length == closed.length
          ? message
          : '$message. Undo restores ${undoable.length}.',
      () {
        for (final e in undoable) {
          notifier.restoreTab(e.$1, e.$2);
        }
      },
    );
  }

  void _toggleSelectAll() {
    final browser = ref.read(browserProvider);
    final visible = _visibleTabs(browser);
    final visibleIds = visible.map((t) => t.id).toSet();
    final allSelected =
        visibleIds.isNotEmpty && visibleIds.every(_selectedIds.contains);
    setState(() {
      if (allSelected) {
        _selectedIds.removeAll(visibleIds);
      } else {
        _selectedIds.addAll(visibleIds);
      }
    });
  }

  void _bookmarkSelected() {
    final browser = ref.read(browserProvider);
    final notifier = ref.read(browserProvider.notifier);
    final visibleSelected = _visibleSelectedIds(browser);
    var count = 0;
    for (final t in browser.tabs) {
      if (visibleSelected.contains(t.id) &&
          !t.isPrivate &&
          !t.isOnion &&
          !t.isBookmarked &&
          t.url.startsWith('http')) {
        if (notifier.toggleBookmark(t.id)) count++;
      }
    }
    _endSelection();
    OxideToast.show(
      context,
      count == 0
          ? 'Selected standard web tabs are already bookmarked.'
          : 'Bookmarked $count tab${count == 1 ? '' : 's'}.',
    );
  }

  Future<void> _groupSelected() async {
    final visibleSelected = _visibleSelectedIds(ref.read(browserProvider));
    final ids = visibleSelected.where((id) => _isStandardTab(id)).toList();
    if (ids.isEmpty) {
      OxideToast.show(context, 'Only standard tabs can be grouped.');
      return;
    }
    final gid = await _editGroup(null);
    if (gid == null || !mounted) return;
    final notifier = ref.read(browserProvider.notifier);
    for (final id in ids) {
      notifier.moveTabToGroup(id, gid);
    }
    _endSelection();
  }

  Widget _buildSelectionBar() {
    // Count only what is on screen, matching what Close/Save/Group will act on.
    final n = _visibleSelectedIds(ref.watch(browserProvider)).length;
    final safeBottom = MediaQuery.of(context).padding.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        8,
        16,
        (safeBottom > 0 ? safeBottom * 0.4 : 0.0) + 16,
      ),
      child: Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: OxideColors.surfaceDock,
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: OxideColors.borderSubtle),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              TextButton(
                onPressed: _endSelection,
                child: Text(
                  'Cancel'.tr,
                  style: _barText(OxideColors.textSecondary),
                ),
              ),
              TextButton(
                onPressed: _toggleSelectAll,
                child: Text('All'.tr, style: _barText(OxideColors.textPrimary)),
              ),
              const Spacer(),
              TextButton(
                onPressed: n == 0 ? null : _closeSelected,
                child: Text(
                  'Close ($n)',
                  style: _barText(
                    n == 0 ? OxideColors.textMuted : OxideColors.statusBurn,
                  ),
                ),
              ),
              TextButton(
                onPressed: n == 0 ? null : _bookmarkSelected,
                child: Text(
                  'Save'.tr,
                  style: _barText(
                    n == 0 ? OxideColors.textMuted : OxideColors.textPrimary,
                  ),
                ),
              ),
              if (ref.watch(browserProvider).tabSwitcherMode ==
                  TabKind.standard)
                IconButton(
                  tooltip: 'Archive selected tabs'.tr,
                  onPressed: n == 0
                      ? null
                      : () {
                          final browser = ref.read(browserProvider);
                          final ids = _visibleSelectedIds(browser);
                          _archiveTabs([
                            for (final t in browser.tabs)
                              if (ids.contains(t.id)) t,
                          ]);
                        },
                  icon: OxideIcon(
                    'archive',
                    size: 20,
                    color: n == 0
                        ? OxideColors.textMuted
                        : OxideColors.textPrimary,
                  ),
                ),
              TextButton(
                onPressed: n == 0 ? null : _groupSelected,
                child: Text(
                  'Group ($n)',
                  style: _barText(
                    n == 0 ? OxideColors.textMuted : OxideColors.accentPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  TextStyle _barText(Color c) => TextStyle(
    fontFamily: OxideTypography.ui,
    fontSize: 14,
    fontWeight: FontWeight.w600,
    color: c,
  );

  // Fire button in the grid dock: the Ember wipe starts from it.
  final GlobalKey _fireKey = GlobalKey();

  Widget _dockIcon({
    String? iconName,
    Widget? iconWidget,
    required String label,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      child: ExcludeSemantics(
        child: InkWell(
          onTap: () {
            OxideHaptics.tick();
            onTap();
          },
          borderRadius: BorderRadius.circular(14),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child:
                  iconWidget ??
                  OxideIcon(
                    iconName!,
                    color: OxideColors.textPrimary,
                    size: 21,
                  ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Separate tab-group page, Chrome-style: back + colour dot +
/// group name and tab count + new-tab (+) + overflow (edit,
/// bookmark all, close all, delete), then the group's tabs as
/// two-column cards. Tapping a card opens that tab; its X closes
/// it; long-press takes it out of the group. Saved addresses from
/// a previous session reopen from the list under the grid.
class _TabGroupScreen extends ConsumerWidget {
  final String groupId;
  final VoidCallback onCloseGrid;
  final Future<void> Function(TabGroup group) onEditGroup;

  const _TabGroupScreen({
    required this.groupId,
    required this.onCloseGrid,
    required this.onEditGroup,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final browser = ref.watch(browserProvider);
    final groups = browser.groups.where((g) => g.id == groupId).toList();
    if (groups.isEmpty) {
      // Deleted (e.g. from the overflow) — leave the page.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
      });
      return Scaffold(backgroundColor: OxideColors.bgCanvas);
    }
    final group = groups.first;
    // Only this Space's members: a group may also hold tabs in
    // another Space, and their titles must not surface here.
    final members = browser.visibleStandardTabs
        .where((t) => t.groupId == group.id)
        .toList();
    final notifier = ref.read(browserProvider.notifier);

    void openTab(TabModel tab) {
      HapticFeedback.selectionClick();
      notifier.selectTab(tab.id);
      Navigator.of(context).pop();
      onCloseGrid();
    }

    void closeTab(TabModel tab) {
      HapticFeedback.selectionClick();
      final all = ref.read(browserProvider).tabs;
      final index = all.indexWhere((t) => t.id == tab.id);
      if (index == -1) return;
      final snapshot = all[index];
      notifier.closeTab(tab.id);
      if (snapshot.containerSlot != null) {
        OxideToast.show(context, closedTabToastMessage(snapshot));
        return;
      }
      OxideToast.show(
        context,
        closedTabToastMessage(snapshot),
        actionLabel: 'Undo'.tr,
        onAction: () => notifier.restoreTab(snapshot, index),
      );
    }

    Future<void> bookmarkAll() async {
      var added = 0;
      for (final t in members) {
        if (!t.url.startsWith('http')) continue;
        final ok = await DataStore.addBookmark(
          url: t.url,
          title: t.title.isEmpty ? t.displayHost : t.title,
          folder: group.name,
        );
        if (ok) added++;
      }
      if (!context.mounted) return;
      OxideToast.show(
        context,
        added == 0
            ? 'Already bookmarked.'
            : 'Bookmarked $added tab${added == 1 ? '' : 's'} in ${group.name}.',
      );
    }

    void closeAll() {
      final current = ref.read(browserProvider);
      final visibleIds = current.visibleStandardTabs.map((t) => t.id).toSet();
      final snapshots = <(TabModel, int)>[
        for (var i = 0; i < current.tabs.length; i++)
          if (current.tabs[i].groupId == group.id &&
              visibleIds.contains(current.tabs[i].id))
            (current.tabs[i], i),
      ];
      for (final (t, _) in snapshots.reversed) {
        notifier.closeTab(t.id);
      }
      if (snapshots.isEmpty) return;
      OxideToast.show(
        context,
        snapshots.length == 1
            ? closedTabToastMessage(snapshots.single.$1)
            : 'Closed ${snapshots.length} tabs in ${group.name}',
        actionLabel: 'Undo'.tr,
        onAction: () {
          for (final (t, i) in snapshots) {
            notifier.restoreTab(t, i);
          }
        },
      );
    }

    Widget menuRow(String icon, String label, {Color? color}) => Row(
      children: [
        OxideIcon(icon, size: 19, color: color ?? OxideColors.textSecondary),
        const SizedBox(width: 12),
        Text(
          label.tr,
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 15,
            color: color ?? OxideColors.textPrimary,
          ),
        ),
      ],
    );

    return Scaffold(
      backgroundColor: OxideColors.bgCanvas,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back'.tr,
                    icon: OxideIcon(
                      'back',
                      size: 24,
                      color: OxideColors.textPrimary,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: group.color,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.55),
                        width: 2,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          group.name,
                          key: const ValueKey('group-page-title'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 22,
                            fontWeight: FontWeight.w600,
                            color: OxideColors.textPrimary,
                          ),
                        ),
                        Text(
                          '${members.length} tab${members.length == 1 ? '' : 's'}',
                          maxLines: 1,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 12,
                            color: OxideColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'New Tab'.tr,
                    icon: OxideIcon(
                      'plus',
                      size: 26,
                      color: OxideColors.textPrimary,
                    ),
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      final id = notifier.createTab(kind: TabKind.standard);
                      notifier.moveTabToGroup(id, group.id);
                      notifier.selectTab(id);
                      Navigator.of(context).pop();
                      onCloseGrid();
                    },
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'More'.tr,
                    color: OxideColors.surfaceMenu,
                    icon: OxideIcon(
                      'more_vert',
                      size: 24,
                      color: OxideColors.textPrimary,
                    ),
                    onSelected: (value) {
                      switch (value) {
                        case 'edit':
                          onEditGroup(group);
                        case 'bookmark':
                          bookmarkAll();
                        case 'closeAll':
                          closeAll();
                        case 'delete':
                          notifier.deleteGroup(group.id);
                          OxideToast.show(
                            context,
                            'Group deleted. Its open tabs were kept.',
                          );
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'edit',
                        child: menuRow('edit', 'Edit group'),
                      ),
                      if (members.isNotEmpty)
                        PopupMenuItem(
                          value: 'bookmark',
                          child: menuRow(
                            'bookmark',
                            'Bookmark all tabs in group',
                          ),
                        ),
                      if (members.isNotEmpty)
                        PopupMenuItem(
                          value: 'closeAll',
                          child: menuRow('close', 'Close all tabs in group'),
                        ),
                      PopupMenuItem(
                        value: 'delete',
                        child: menuRow(
                          'trash',
                          'Delete group',
                          color: OxideColors.statusBurn,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  if (members.isEmpty && group.saved.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 64),
                      child: Text(
                        'Groups are for standard tabs. Private and Tor tabs never join a group.'
                            .tr,
                        textAlign: TextAlign.center,
                        style: OxideTypography.body,
                      ),
                    )
                  else if (members.isNotEmpty)
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: members.length,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            childAspectRatio: 0.78,
                          ),
                      itemBuilder: (context, index) => _memberCard(
                        context,
                        members[index],
                        group,
                        isActive: members[index].id == browser.activeTabId,
                        onOpen: () => openTab(members[index]),
                        onClose: () => closeTab(members[index]),
                        onRemove: () {
                          HapticFeedback.selectionClick();
                          notifier.moveTabToGroup(members[index].id, null);
                          OxideToast.show(context, 'Remove from group'.tr);
                        },
                      ),
                    ),
                  for (var i = 0; i < group.saved.length; i++)
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      leading: SiteIcon(
                        host: Uri.tryParse(group.saved[i].url)?.host ?? '',
                        size: 20,
                        fetchMissing: true,
                        fallback: SiteLetterFallback(
                          host: Uri.tryParse(group.saved[i].url)?.host ?? '',
                          size: 20,
                        ),
                      ),
                      title: Text(
                        'Reopen: {0}'.trf([
                          group.saved[i].title.isEmpty
                              ? (Uri.tryParse(group.saved[i].url)?.host ??
                                    group.saved[i].url)
                              : group.saved[i].title,
                        ]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 15,
                          color: OxideColors.textPrimary,
                        ),
                      ),
                      onTap: () {
                        notifier.openSavedGroupTab(group.id, i);
                        Navigator.of(context).pop();
                        onCloseGrid();
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _memberCard(
    BuildContext context,
    TabModel tab,
    TabGroup group, {
    required bool isActive,
    required VoidCallback onOpen,
    required VoidCallback onClose,
    required VoidCallback onRemove,
  }) {
    final title = tab.title.isEmpty ? tab.displayHost : tab.title;
    return Material(
      color: OxideColors.surfaceCard,
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        onLongPress: onRemove,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isActive
                  ? OxideColors.accentPrimary
                  : group.color.withValues(alpha: 0.35),
              width: isActive ? 1.5 : 1,
            ),
          ),
          padding: const EdgeInsets.fromLTRB(10, 8, 6, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  TabIcon(tab: tab, size: 16, color: OxideColors.textMuted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: OxideColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close tab: $title',
                    visualDensity: VisualDensity.compact,
                    icon: OxideIcon(
                      'close',
                      size: 17,
                      color: OxideColors.textSecondary,
                    ),
                    onPressed: onClose,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Opacity(
                        opacity: tab.isSleeping ? 0.45 : 1,
                        child: ValueListenableBuilder<int>(
                          valueListenable: ThumbnailStore.revision,
                          builder: (context, _, __) {
                            final bytes = ThumbnailStore.bytesFor(tab.id);
                            final placeholder = tab.url == 'oxide://newtab'
                                ? Container(
                                    color: OxideColors.surfaceElevated,
                                    alignment: Alignment.center,
                                    child: Text(
                                      'New Tab'.tr,
                                      style: TextStyle(
                                        fontFamily: OxideTypography.ui,
                                        fontSize: 12,
                                        color: OxideColors.textMuted,
                                      ),
                                    ),
                                  )
                                : Container(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          tab.thumbColorA,
                                          tab.thumbColorB,
                                        ],
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: TabIcon(
                                      tab: tab,
                                      size: 34,
                                      color: OxideColors.textSecondary,
                                    ),
                                  );
                            if (bytes == null) {
                              return ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: placeholder,
                              );
                            }
                            return ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Image.memory(
                                bytes,
                                fit: BoxFit.cover,
                                alignment: Alignment.topCenter,
                                gaplessPlayback: true,
                                errorBuilder: (_, __, ___) => placeholder,
                              ),
                            );
                          },
                        ),
                      ),
                      if (tab.isSleeping)
                        PositionedDirectional(
                          start: 6,
                          bottom: 6,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xE61C1C1F),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                OxideIcon(
                                  'moon',
                                  size: 12,
                                  color: OxideColors.accentPrimary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'Sleeping — tap to reload'.tr,
                                  style: TextStyle(
                                    fontFamily: OxideTypography.ui,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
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
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: OxideColors.surfaceElevated,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        tab.displayHost == 'oxide://newtab'
                            ? 'New Tab'.tr
                            : tab.displayHost,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 10,
                          color: OxideColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                  if (tab.isPinned) ...[
                    const SizedBox(width: 6),
                    OxideIcon(
                      'pin',
                      size: 13,
                      color: OxideColors.accentPrimary,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Separate Inactive items page, Chrome-style: back + "(n) inactive
/// items" + overflow, a dismissible info card (duplicate/unused
/// rule, settings link), then tab groups as coloured cards and
/// single tabs as cards in a two-column grid, and a full-width
/// Close all pinned at the bottom. Tapping a card opens its first
/// tab; the card's X closes just that group/tab.
class _InactiveItemsScreen extends ConsumerStatefulWidget {
  final VoidCallback onCloseGrid;
  final VoidCallback onOpenSettings;
  final void Function(List<TabModel> items) onCloseAllItems;

  const _InactiveItemsScreen({
    required this.onCloseGrid,
    required this.onOpenSettings,
    required this.onCloseAllItems,
  });

  @override
  ConsumerState<_InactiveItemsScreen> createState() =>
      _InactiveItemsScreenState();
}

class _InactiveItemsScreenState extends ConsumerState<_InactiveItemsScreen> {
  bool _infoDismissed = false;

  @override
  Widget build(BuildContext context) {
    final browser = ref.watch(browserProvider);
    final settings = ref.watch(settingsProvider);
    final threshold = inactiveThresholdFor(settings.inactiveTabsAfter);
    final duplicates = duplicateTabs(
      browser.tabs,
      kind: TabKind.standard,
      activeSpaceId: browser.activeSpaceId,
    );
    final inactive = browser.inactiveTabsFor(threshold);
    final duplicateIds = duplicates.map((t) => t.id).toSet();
    final byId = <String, TabModel>{
      for (final t in [...duplicates, ...inactive]) t.id: t,
    };
    final items = byId.values.toList();
    final now = DateTime.now();

    // Group buckets first (Chrome shows groups as their own cards),
    // then single tabs, oldest-unused first within each kind.
    final groupsById = {for (final g in browser.groups) g.id: g};
    final buckets = <String, List<TabModel>>{};
    final singles = <TabModel>[];
    for (final tab in items) {
      final gid = tab.groupId;
      if (gid != null && groupsById.containsKey(gid)) {
        buckets.putIfAbsent(gid, () => []).add(tab);
      } else {
        singles.add(tab);
      }
    }
    int age(TabModel t) => unusedDays(t, now);
    final groupBuckets = buckets.entries.toList()
      ..sort((a, b) {
        final am = a.value.map(age).fold(0, (m, d) => d > m ? d : m);
        final bm = b.value.map(age).fold(0, (m, d) => d > m ? d : m);
        return bm.compareTo(am);
      });
    singles.sort((a, b) => age(b).compareTo(age(a)));

    void openTab(TabModel tab) {
      HapticFeedback.selectionClick();
      ref.read(browserProvider.notifier).selectTab(tab.id);
      Navigator.of(context).pop();
      widget.onCloseGrid();
    }

    void closeTabs(List<TabModel> tabs) {
      HapticFeedback.selectionClick();
      final notifier = ref.read(browserProvider.notifier);
      for (final tab in tabs) {
        notifier.closeTab(tab.id);
      }
    }

    final days = threshold?.inDays ?? kInactiveTabThreshold.inDays;
    return Scaffold(
      backgroundColor: OxideColors.bgCanvas,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back'.tr,
                    icon: OxideIcon(
                      'back',
                      size: 24,
                      color: OxideColors.textPrimary,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Text(
                      '${items.length} ${'Inactive items'.tr.toLowerCase()}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 24,
                        fontWeight: FontWeight.w600,
                        color: OxideColors.textPrimary,
                      ),
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'More'.tr,
                    color: OxideColors.surfaceMenu,
                    icon: OxideIcon(
                      'more_vert',
                      size: 24,
                      color: OxideColors.textPrimary,
                    ),
                    onSelected: (value) {
                      if (value == 'duplicates') {
                        closeTabs(duplicates);
                      } else if (value == 'settings') {
                        Navigator.of(context).pop();
                        widget.onOpenSettings();
                      }
                    },
                    itemBuilder: (_) => [
                      if (duplicates.isNotEmpty)
                        PopupMenuItem(
                          value: 'duplicates',
                          child: Text(
                            'Close duplicates'.tr,
                            style: TextStyle(color: OxideColors.textPrimary),
                          ),
                        ),
                      PopupMenuItem(
                        value: 'settings',
                        child: Text(
                          'Settings'.tr,
                          style: TextStyle(color: OxideColors.textPrimary),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                children: [
                  if (!_infoDismissed) ...[
                    OxideGlassBox(
                      radius: 24,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(18, 16, 8, 16),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: OxideIcon(
                                'copy',
                                size: 28,
                                color: OxideColors.textSecondary,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Text.rich(
                                TextSpan(
                                  style: TextStyle(
                                    fontFamily: OxideTypography.ui,
                                    fontSize: 16,
                                    height: 1.35,
                                    color: OxideColors.textPrimary,
                                  ),
                                  children: [
                                    TextSpan(
                                      text:
                                          '${'Duplicate tabs and groups or those unused for {0} days are moved here.'.trf([days])}'
                                          '${settings.autoCloseTabs == AutoCloseTabs.after90Days ? ' ${'Inactive tabs close automatically after 3 months.'.tr}' : ''} '
                                          '${'You can change this anytime in '.tr}',
                                    ),
                                    WidgetSpan(
                                      alignment: PlaceholderAlignment.baseline,
                                      baseline: TextBaseline.alphabetic,
                                      child: GestureDetector(
                                        onTap: () {
                                          Navigator.of(context).pop();
                                          widget.onOpenSettings();
                                        },
                                        child: Text(
                                          'Settings'.tr.toLowerCase(),
                                          style: TextStyle(
                                            fontFamily: OxideTypography.ui,
                                            fontSize: 16,
                                            height: 1.35,
                                            color: OxideColors.accentPrimary,
                                            decoration:
                                                TextDecoration.underline,
                                            decorationColor:
                                                OxideColors.accentPrimary,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const TextSpan(text: '.'),
                                  ],
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Close'.tr,
                              icon: OxideIcon(
                                'close',
                                size: 22,
                                color: OxideColors.textPrimary,
                              ),
                              onPressed: () =>
                                  setState(() => _infoDismissed = true),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 48),
                      child: Text(
                        'Nothing inactive or duplicated. All tidy.'.tr,
                        textAlign: TextAlign.center,
                        style: OxideTypography.body,
                      ),
                    )
                  else
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: groupBuckets.length + singles.length,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 2,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            childAspectRatio: 0.92,
                          ),
                      itemBuilder: (context, index) {
                        if (index < groupBuckets.length) {
                          final entry = groupBuckets[index];
                          final group = groupsById[entry.key]!;
                          return _inactiveCard(
                            tabs: entry.value,
                            title: '${entry.value.length} tabs',
                            dotColor: group.color,
                            cardColor: group.color.withValues(alpha: 0.30),
                            duplicateIds: duplicateIds,
                            now: now,
                            onOpen: () => openTab(entry.value.first),
                            onClose: () => closeTabs(entry.value),
                          );
                        }
                        final tab = singles[index - groupBuckets.length];
                        return _inactiveCard(
                          tabs: [tab],
                          title: tab.displayHost,
                          dotColor: null,
                          cardColor: OxideColors.surfaceCard,
                          duplicateIds: duplicateIds,
                          now: now,
                          onOpen: () => openTab(tab),
                          onClose: () => closeTabs([tab]),
                        );
                      },
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                width: double.infinity,
                height: 56,
                child: FilledButton(
                  key: const ValueKey('inactive-close-all'),
                  onPressed: items.isEmpty
                      ? null
                      : () => widget.onCloseAllItems(items),
                  style: FilledButton.styleFrom(
                    backgroundColor: OxideColors.accentPrimary,
                    foregroundColor: OxideColors.onAccent,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(28),
                    ),
                  ),
                  child: Text(
                    'Close all'.tr,
                    style: const TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One Chrome-style card: colour dot + title + X header, then a
  /// 2x2 cached-thumbnail previews of the group's tabs (3 + "+N"
  /// past four), or one large preview for a single tab.
  Widget _inactiveCard({
    required List<TabModel> tabs,
    required String title,
    required Color? dotColor,
    required Color cardColor,
    required Set<String> duplicateIds,
    required DateTime now,
    required VoidCallback onOpen,
    required VoidCallback onClose,
  }) {
    // Cached website preview, Chrome-style: the tab's cached
    // thumbnail fills the tile, with the site's cached favicon and
    // title over a bottom scrim. No thumbnail yet (e.g. after a
    // restart — previews are memory-only) falls back to the tab's
    // gradient with its favicon large in the middle, never a globe
    // when a cached favicon exists.
    Widget preview(TabModel tab, {bool compact = false}) {
      final subtitle = duplicateIds.contains(tab.id)
          ? '1 duplicate tab'.tr
          : 'Not used for {0} days'.trf([unusedDays(tab, now)]);
      final pad = compact ? 7.0 : 10.0;
      Widget placeholder() => Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [tab.thumbColorA, tab.thumbColorB],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        alignment: Alignment.center,
        padding: EdgeInsets.only(bottom: compact ? 22 : 34),
        child: TabIcon(
          tab: tab,
          size: compact ? 26 : 40,
          color: OxideColors.textSecondary,
        ),
      );
      Widget faviconChip() => Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: OxideColors.surfaceElevated.withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(6),
        ),
        child: TabIcon(
          tab: tab,
          size: compact ? 15 : 19,
          color: OxideColors.textSecondary,
        ),
      );
      Widget titleText() => Text(
        tab.title.isEmpty ? tab.displayHost : tab.title,
        maxLines: compact ? 1 : 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 11,
          height: 1.25,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      );
      return ClipRRect(
        key: ValueKey('inactive-preview-${tab.id}'),
        borderRadius: BorderRadius.circular(12),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ValueListenableBuilder<int>(
              valueListenable: ThumbnailStore.revision,
              builder: (context, _, __) {
                final bytes = ThumbnailStore.bytesFor(tab.id);
                if (bytes == null) return placeholder();
                return Image.memory(
                  bytes,
                  key: ValueKey('inactive-thumbnail-${tab.id}'),
                  fit: BoxFit.cover,
                  alignment: Alignment.topCenter,
                  gaplessPlayback: true,
                  errorBuilder: (_, __, ___) => placeholder(),
                );
              },
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: compact ? 58 : 80,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0),
                      Colors.black.withValues(alpha: 0.82),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: pad,
              right: pad,
              bottom: pad,
              child: compact
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        faviconChip(),
                        const SizedBox(height: 4),
                        titleText(),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            faviconChip(),
                            const SizedBox(width: 6),
                            Expanded(child: titleText()),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 10,
                            color: Colors.white.withValues(alpha: 0.72),
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      );
    }

    final shown = tabs.length > 4 ? tabs.take(3).toList() : tabs;
    return Material(
      color: cardColor,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 6, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (dotColor != null)
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.55),
                          width: 2,
                        ),
                      ),
                    ),
                  if (dotColor != null) const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: OxideColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close tab'.tr,
                    visualDensity: VisualDensity.compact,
                    icon: OxideIcon(
                      'close',
                      size: 20,
                      color: OxideColors.textPrimary,
                    ),
                    onPressed: onClose,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: tabs.length == 1
                      ? preview(tabs.first)
                      : GridView.count(
                          crossAxisCount: 2,
                          mainAxisSpacing: 8,
                          crossAxisSpacing: 8,
                          childAspectRatio: 1.18,
                          physics: const NeverScrollableScrollPhysics(),
                          children: [
                            for (final tab in shown)
                              preview(tab, compact: true),
                            if (tabs.length > 4)
                              Container(
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.32),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Text(
                                  '+${tabs.length - 3}',
                                  style: TextStyle(
                                    fontFamily: OxideTypography.ui,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w600,
                                    color: OxideColors.textPrimary,
                                  ),
                                ),
                              ),
                          ],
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

class _GroupEditor extends StatefulWidget {
  final String initialName;
  final int initialColor;
  const _GroupEditor({required this.initialName, required this.initialColor});

  @override
  State<_GroupEditor> createState() => _GroupEditorState();
}

class _GroupEditorState extends State<_GroupEditor> {
  late final TextEditingController _name = TextEditingController(
    text: widget.initialName,
  );
  late int _color = widget.initialColor;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() => Navigator.pop(context, (
    name: sanitizeGroupName(_name.text),
    color: _color,
  ));

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: OxideColors.borderSubtle),
      ),
      title: Text(
        widget.initialName.isEmpty ? 'New group'.tr : 'Edit group'.tr,
        style: OxideTypography.screenHeader,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            maxLength: kMaxGroupNameLength,
            style: TextStyle(
              color: OxideColors.textPrimary,
              fontFamily: OxideTypography.ui,
            ),
            decoration: InputDecoration(
              hintText: 'Group name'.tr,
              counterText: '',
              hintStyle: TextStyle(color: OxideColors.textSecondary),
            ),
            onSubmitted: (_) => _save(),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              for (final c in kTabGroupColors)
                GestureDetector(
                  onTap: () => setState(() => _color = c),
                  child: Container(
                    width: 28,
                    height: 28,
                    margin: const EdgeInsetsDirectional.only(end: 10),
                    decoration: BoxDecoration(
                      color: Color(c),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _color == c
                            ? OxideColors.textPrimary
                            : Colors.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            'Cancel'.tr,
            style: TextStyle(color: OxideColors.textSecondary),
          ),
        ),
        TextButton(
          onPressed: _save,
          child: Text(
            'Save'.tr,
            style: TextStyle(
              color: OxideColors.accentPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

/// Auto-scroll velocity (px/s, signed) for a drag pointer at [pointerY]
/// over a viewport spanning [viewportTop].[viewportBottom]. Zero outside
/// the [edge] bands; ramps to [maxSpeed] at the very edge.
double tabGridAutoScrollVelocity({
  required double pointerY,
  required double viewportTop,
  required double viewportBottom,
  double edge = 72,
  double maxSpeed = 900,
}) {
  if (edge <= 0 || viewportBottom <= viewportTop) return 0;
  final fromTop = pointerY - viewportTop;
  final fromBottom = viewportBottom - pointerY;
  if (fromTop < edge) {
    final depth = ((edge - fromTop) / edge).clamp(0.0, 1.0);
    return -maxSpeed * depth;
  }
  if (fromBottom < edge) {
    final depth = ((edge - fromBottom) / edge).clamp(0.0, 1.0);
    return maxSpeed * depth;
  }
  return 0;
}

/// Drag feedback that lifts: scales up a touch and gains a deep shadow as
/// it is picked up, like the card leaving the grid surface. Under reduced
/// motion it appears already lifted, with no animation.
class _DragLiftFeedback extends StatelessWidget {
  final String label;
  final Color accent;
  final double width;
  final double height;

  const _DragLiftFeedback({
    required this.label,
    required this.accent,
    required this.width,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    final reduced = OxideMotion.reducedIn(context);
    return Material(
      color: Colors.transparent,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: reduced ? 1 : 0, end: 1),
        duration: OxideMotion.dIn(context, const Duration(milliseconds: 160)),
        curve: Curves.easeOutCubic,
        builder: (context, t, child) {
          return Transform.scale(
            scale: 0.97 + 0.08 * t,
            child: Opacity(opacity: 0.92 + 0.08 * t, child: child),
          );
        },
        child: Container(
          width: width,
          height: height,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: OxideColors.surfaceElevated,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: accent, width: 1.5),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.45),
                blurRadius: 24,
                offset: const Offset(0, 12),
              ),
              BoxShadow(
                color: accent.withValues(alpha: 0.35),
                blurRadius: 18,
                spreadRadius: 1,
              ),
            ],
          ),
          child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: OxideColors.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

/// One card in the tab grid: a single tab, or a Group Card that stands for its member tabs.
class _GridEntry {
  const _GridEntry._(this.tab, this.group, this.members);
  factory _GridEntry.tab(TabModel t) => _GridEntry._(t, null, const []);
  factory _GridEntry.group(TabGroup g, List<TabModel> m) =>
      _GridEntry._(null, g, m);

  final TabModel? tab;
  final TabGroup? group;
  final List<TabModel> members;
}

TabGroup? _findGroup(List<TabGroup> groups, String id) {
  for (final g in groups) {
    if (g.id == id) return g;
  }
  return null;
}

TabModel? _findTab(List<TabModel> tabs, String id) {
  for (final t in tabs) {
    if (t.id == id) return t;
  }
  return null;
}
