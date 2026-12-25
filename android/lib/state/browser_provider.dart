import 'dart:async';

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/boot_log.dart'; // BOOT_DEBUG (temporary)

import '../models/batch_b_models.dart';
import '../models/tab_model.dart';
import '../models/tab_group.dart';
import '../models/settings_model.dart';
import '../models/url_display.dart';
import 'settings_provider.dart';
import '../services/data_store.dart';
import '../services/thumbnail_store.dart';
import '../services/omnibox_resolver.dart';
import '../services/container_rules.dart';
import '../services/favicon_store.dart';
import '../services/profiles.dart';
import '../services/spaces.dart';
import '../services/tab_hygiene.dart';

class BlockedEvent {
  final String domain;
  final String category; // Tracker / Ad / Script
  final int bytesSaved;
  final DateTime time;
  const BlockedEvent({
    required this.domain,
    required this.category,
    required this.bytesSaved,
    required this.time,
  });
}

class SpeedDial {
  final String id;
  final String title;
  final String url;
  final String initial;
  final Color color;
  final bool pinned;
  const SpeedDial({
    required this.id,
    required this.title,
    required this.url,
    required this.initial,
    required this.color,
    this.pinned = false,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'url': url,
    'initial': initial,
    'color': color.toARGB32(),
    'pinned': pinned,
  };

  static SpeedDial fromJson(Map<String, dynamic> j) {
    final id = j['id'];
    final title = j['title'];
    final url = j['url'];
    final initial = j['initial'];
    final color = j['color'];
    if (id is! String ||
        id.isEmpty ||
        id.length > 128 ||
        title is! String ||
        title.length > 200 ||
        url is! String ||
        url.isEmpty ||
        url.length > 2048 ||
        initial is! String ||
        initial.length > 8 ||
        color is! num) {
      throw const FormatException('bad speed dial entry');
    }
    // Stored dials are untrusted (sync/backup): only plain web
    // addresses, never internal pages, commands or onion names.
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        isOnionHost(uri.host)) {
      throw const FormatException('bad speed dial entry');
    }
    return SpeedDial(
      id: id,
      title: title,
      url: url.trim(),
      initial: initial,
      color: Color(color.toInt()),
      pinned: j['pinned'] == true,
    );
  }

  SpeedDial copyWith({
    String? id,
    String? title,
    String? url,
    String? initial,
    Color? color,
    bool? pinned,
  }) {
    return SpeedDial(
      id: id ?? this.id,
      title: title ?? this.title,
      url: url ?? this.url,
      initial: initial ?? this.initial,
      color: color ?? this.color,
      pinned: pinned ?? this.pinned,
    );
  }
}

/// A standard tab the user closed, kept in memory so it can be reopened.
/// Private and onion tabs are never recorded. The list is lost when the app restarts.
class ClosedTab {
  final String url;
  final String title;
  final DateTime closedAt;
  const ClosedTab({
    required this.url,
    required this.title,
    required this.closedAt,
  });
}

/// How many closed tabs are remembered.
const int kRecentlyClosedLimit = 10;

/// Hard cap on open tabs. Popup/intent flooding must not create
/// unbounded tabs and native sessions.
const int kMaxTabs = 100;

class BrowserState {
  final List<TabModel> tabs;
  final String? activeStandardTabId;
  // One active pointer per kind. Private and onion tabs used to share
  // activePrivateTabId, so the switcher mode could name one kind while the
  // active tab was the other, and Burn/Close-all/Home acted on the wrong scope.
  final String? activePrivateTabId;
  final String? activeOnionTabId;
  final TabKind tabSwitcherMode; // the kind the switcher shows; activeTab is always this kind (or null)
  final bool isBurning;

  /// The user-created Space currently shown, or null when no Space
  /// filters the standard tabs (none created yet — derived per-profile
  /// Spaces keep the old behaviour — or the last Space on this profile
  /// was deleted and its tabs fell back to unassigned-visible).
  /// When set, only standard tabs carrying this id are visible:
  /// [visibleStandardTabs] is what the grid, counts, tab swipe and
  /// search-in-tabs show, and new standard tabs are assigned to it.
  final String? activeSpaceId;

  final int totalTrackersBlocked;
  final int totalAdsBlocked;
  final int totalHttpsUpgraded;
  final double dataSavedMb;
  final int timeSavedMin;
  final List<BlockedEvent> recentBlockedEvents;
  final List<SpeedDial> speedDials;
  final List<ClosedTab> recentlyClosed;
  final List<TabGroup> groups; // 13.1

  const BrowserState({
    this.tabs = const [],
    this.activeStandardTabId,
    this.activePrivateTabId,
    this.activeOnionTabId,
    this.tabSwitcherMode = TabKind.standard,
    this.isBurning = false,
    this.activeSpaceId,
    this.totalTrackersBlocked = 0,
    this.totalAdsBlocked = 0,
    this.totalHttpsUpgraded = 0,
    this.dataSavedMb = 0, // MB
    this.timeSavedMin = 0,
    this.recentBlockedEvents = const [],
    this.speedDials = const [],
    this.recentlyClosed = const [],
    this.groups = const [],
  });

  /// Every open standard tab in this profile, across all Spaces.
  /// Session saving, Burn and profile switching work on this list;
  /// anything the user sees or lands on uses [visibleStandardTabs].
  List<TabModel> get standardTabs =>
      tabs.where((t) => t.kind == TabKind.standard).toList();
  List<TabModel> get privateTabs =>
      tabs.where((t) => t.kind.isPrivate).toList();

  /// The standard tabs of the active Space — the only ones shown in
  /// the grid, counted, swiped between or searched while that Space
  /// is active. With no active Space (none created yet) every
  /// standard tab is visible, as before Spaces owned tabs.
  List<TabModel> get visibleStandardTabs {
    final spaceId = activeSpaceId;
    if (spaceId == null) return standardTabs;
    return standardTabs.where((t) => t.spaceId == spaceId).toList();
  }

  /// Tabs a surface for [kind] may show: the active Space's standard
  /// tabs, or that private kind's tabs (never Space-filtered).
  List<TabModel> visibleTabsForKind(TabKind kind) => kind == TabKind.standard
      ? visibleStandardTabs
      : tabs.where((t) => t.kind == kind).toList();

  /// Pinned standard tabs of the active Space, in tab order.
  List<TabModel> get pinnedTabs =>
      visibleStandardTabs.where((t) => t.isPinned).toList();

  /// Sleeping standard tabs of the active Space, in tab order. Their
  /// native sessions are closed; opening one reloads its address.
  List<TabModel> get sleepingTabs =>
      visibleStandardTabs.where((t) => t.isSleeping).toList();

  /// Tabs for the grid's Inactive section: standard, not in front, not
  /// pinned, last in front at least [kInactiveTabThreshold] ago. [now] is
  /// injectable for tests.
  /// [threshold] defaults to 21 days; Settings-aware callers use
  /// [inactiveTabsFor], where null turns the section off.
  List<TabModel> inactiveTabs({DateTime? now, Duration? threshold}) {
    final clock = now ?? DateTime.now();
    return visibleStandardTabs
        .where(
          (t) => t.isInactive(
            now: clock,
            isActive: t.id == activeStandardTabId,
            threshold: threshold ?? kInactiveTabThreshold,
          ),
        )
        .toList();
  }

  /// Settings-aware inactive list: null [threshold] means the user
  /// turned the Inactive section off.
  List<TabModel> inactiveTabsFor(Duration? threshold, {DateTime? now}) =>
      threshold == null
      ? const []
      : inactiveTabs(now: now, threshold: threshold);

  /// The active pointer for [kind]. Each kind remembers its own tab,
  /// so switching the switcher mode never re-points another kind's tab.
  String? activeTabIdFor(TabKind kind) => switch (kind) {
    TabKind.standard => activeStandardTabId,
    TabKind.privateTab => activePrivateTabId,
    TabKind.onion => activeOnionTabId,
  };

  TabModel? _tabForPointer(String? id, TabKind kind) {
    if (id == null) return null;
    for (final t in tabs) {
      // A pointer that names a missing tab or a tab of another kind is no
      // active tab at all, never a tab of the wrong kind.
      if (t.id == id) return t.kind == kind ? t : null;
    }
    return null;
  }

  /// The active tab of the current switcher mode. Its kind always matches
  /// [tabSwitcherMode], or it is null when that kind has no active tab.
  TabModel? get activeTab =>
      _tabForPointer(activeTabIdFor(tabSwitcherMode), tabSwitcherMode);

  String? get activeTabId => activeTab?.id;

  TabModel? get activeStandardTab =>
      _tabForPointer(activeStandardTabId, TabKind.standard);
  TabModel? get activePrivateTab =>
      _tabForPointer(activePrivateTabId, TabKind.privateTab);
  TabModel? get activeOnionTab =>
      _tabForPointer(activeOnionTabId, TabKind.onion);

  BrowserState copyWith({
    List<TabModel>? tabs,
    String? activeStandardTabId,
    String? activePrivateTabId,
    String? activeOnionTabId,
    bool clearActiveStandard = false,
    bool clearActivePrivate = false,
    bool clearActiveOnion = false,
    TabKind? tabSwitcherMode,
    bool? isBurning,
    String? activeSpaceId,
    bool clearActiveSpace = false,
    int? totalTrackersBlocked,
    int? totalAdsBlocked,
    int? totalHttpsUpgraded,
    double? dataSavedMb,
    int? timeSavedMin,
    List<BlockedEvent>? recentBlockedEvents,
    List<SpeedDial>? speedDials,
    List<ClosedTab>? recentlyClosed,
    List<TabGroup>? groups,
  }) {
    return BrowserState(
      tabs: tabs ?? this.tabs,
      activeStandardTabId: clearActiveStandard
          ? null
          : (activeStandardTabId ?? this.activeStandardTabId),
      activePrivateTabId: clearActivePrivate
          ? null
          : (activePrivateTabId ?? this.activePrivateTabId),
      activeOnionTabId: clearActiveOnion
          ? null
          : (activeOnionTabId ?? this.activeOnionTabId),
      tabSwitcherMode: tabSwitcherMode ?? this.tabSwitcherMode,
      isBurning: isBurning ?? this.isBurning,
      activeSpaceId: clearActiveSpace
          ? null
          : (activeSpaceId ?? this.activeSpaceId),
      totalTrackersBlocked: totalTrackersBlocked ?? this.totalTrackersBlocked,
      totalAdsBlocked: totalAdsBlocked ?? this.totalAdsBlocked,
      totalHttpsUpgraded: totalHttpsUpgraded ?? this.totalHttpsUpgraded,
      dataSavedMb: dataSavedMb ?? this.dataSavedMb,
      timeSavedMin: timeSavedMin ?? this.timeSavedMin,
      recentBlockedEvents: recentBlockedEvents ?? this.recentBlockedEvents,
      speedDials: speedDials ?? this.speedDials,
      recentlyClosed: recentlyClosed ?? this.recentlyClosed,
      groups: groups ?? this.groups,
    );
  }
}

final browserProvider = StateNotifierProvider<BrowserNotifier, BrowserState>((
  ref,
) {
  // Read the "New Tab Opens" choice when a bare new tab is made.
  return BrowserNotifier()
    ..newTabOpens = (() => ref.read(settingsProvider).newTabOpens)
    // Auto-assign domains. Read at each navigation, so a rule change applies at once.
    ..containerSlotForUrl = ((url) => ContainerRules.slotForUrl(
      url,
      ContainerRules.routeMap(ref.read(settingsProvider).containerDomainsJson),
    ));
});

/// How long a standard tab may stay unused before it closes. Null = never.
Duration? autoCloseWindow(AutoCloseTabs v) => switch (v) {
  AutoCloseTabs.never => null,
  AutoCloseTabs.after1Day => const Duration(days: 1),
  AutoCloseTabs.after7Days => const Duration(days: 7),
  AutoCloseTabs.after30Days => const Duration(days: 30),
  AutoCloseTabs.after90Days => const Duration(days: 90),
};

class BrowserNotifier extends StateNotifier<BrowserState> {
  BrowserNotifier() : super(_initialState()) {
    // BOOT_DEBUG (temporary): start and end of the startup restore (speed dials and tab groups). Both loads still run together.
    bootLog('tab restore start', tag: 'tabs');
    Future.wait<void>([
      _loadSpeedDials(),
      _loadGroups(),
      _loadSessionTabs(),
      _loadSpaces(),
    ]).whenComplete(() => bootLog('tab restore end', tag: 'tabs'));
    // Checked once a minute. Only standard tabs are auto-closed or put
    // to sleep; private tabs end with the session.
    _autoCloseTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      closeInactiveTabs();
      sleepDueTabsNow();
    });
  }

  Timer? _autoCloseTimer;

  // Startup loads are fire-and-forget, so the user can edit groups,
  // speed dials and standard tabs before a load finishes. Each load therefore
  // merges with (never silently discards or overwrites) edits made meanwhile,
  // and saves for a not-yet-loaded collection are deferred until its load has
  // settled, so a partial in-memory list cannot overwrite the stored one.
  bool _groupsLoaded = false;
  bool _groupsSavePending = false;
  bool _groupsSaveIncludeOpen = true;
  bool _forgetSavedQueued = false;
  DateTime? _forgetSavedSince;
  bool _dialsLoaded = false;
  final Set<String> _dialRemovedBeforeLoad = <String>{};
  final Map<String, SpeedDial> _dialUpsertsBeforeLoad = <String, SpeedDial>{};
  final Map<String, bool> _dialPinsBeforeLoad = <String, bool>{};
  bool _sessionLoaded = false;
  bool _sessionSavePending = false;
  bool _tabsEditedBeforeSessionLoad = false;
  // Bumped by burnSession so a load that started before the burn cannot
  // resurrect the groups/session it read from before the wipe.
  int _burnGeneration = 0;

  // Bumped on a profile switch so a load that started for the outgoing
  // profile cannot merge its tabs/groups/dials into the new one.
  int _profileGeneration = 0;

  // User-created Spaces as last loaded from the store (all profiles;
  // the ones bound to the active profile own its standard tabs).
  // [_spacesLoaded] gates the fresh-tab guarantee in
  // [_applySpaceResolution]: before both the session and the Spaces
  // have loaded, an apparently empty Space may just be unrestored.
  List<OxideSpace> _userSpaces = const [];
  bool _spacesLoaded = false;
  String? _persistedSpaceId;

  /// Each Space's last active standard tab this run, so switching back
  /// lands where the user left that Space.
  final Map<String, String> _lastActiveTabBySpace = {};

  /// No timer ends a load. GeckoView decides when a load ends (stop, error, or a navigation
  /// that replaces it). A slow page keeps its loading state; the slow flag only says so. Dart never sets
  /// isLoading false or progress 1.0 by itself.
  TabModel? _tabById(String tabId) {
    for (final t in state.tabs) {
      if (t.id == tabId) return t;
    }
    return null;
  }

  /// Shows or clears the slow flag of a tab (a native `slow` event, or the load moving again).
  void setTabSlow(String tabId, bool slow) {
    final tab = _tabById(tabId);
    if (tab == null || tab.isSlow == slow) return;
    state = state.copyWith(
      tabs: state.tabs
          .map((t) => t.id == tabId ? t.copyWith(isSlow: slow) : t)
          .toList(),
    );
  }

  /// Mirrors Settings > Auto-Close Inactive Tabs (pushed by BrowserShell).
  AutoCloseTabs autoCloseTabs = AutoCloseTabs.after90Days;

  /// Mirrors Settings > Sleep Unused Tabs (pushed by BrowserShell).
  /// Default off: no tab sleeps until the user picks a timer.
  SleepTabsAfter sleepTabsAfter = SleepTabsAfter.never;

  /// Tabs on screen besides the active one (the split-view secondary
  /// pane), pushed by the browser screen. They are never put to sleep.
  Set<String> alsoVisibleTabIds = const {};

  @override
  void dispose() {
    _autoCloseTimer?.cancel();
    super.dispose();
  }

  /// Stamps [at] on the given tabs. Used when a tab is left or opened.
  static List<TabModel> _touch(
    List<TabModel> tabs,
    Iterable<String?> ids,
    DateTime at,
  ) {
    final set = ids.whereType<String>().toSet();
    return tabs
        .map((t) => set.contains(t.id) ? t.copyWith(lastActiveAt: at) : t)
        .toList();
  }

  // ---- Spaces: each user-created Space owns its standard tabs. ----
  // The grid, counts, swipe and search show [BrowserState.visibleStandardTabs];
  // new standard tabs are assigned to the active Space here, centrally,
  // so link/intent/popup tabs that funnel through createTab/adoptPopupTab
  // land in the Space the user is looking at. Private/onion tabs are
  // never assigned. With no user Space bound to this profile nothing is
  // filtered (derived per-profile Spaces keep the old behaviour).

  /// User Spaces bound to the active profile, in creation order.
  List<OxideSpace> get _spacesForActiveProfile {
    final profileId = Profiles.cachedActiveId ?? Profiles.defaultId;
    return [
      for (final s in _userSpaces)
        if (s.profileId == profileId) s,
    ];
  }

  /// User Spaces bound to the active profile (for move-to-Space menus).
  List<OxideSpace> get spacesForActiveProfile => _spacesForActiveProfile;

  void _rememberActiveSpaceTab() {
    final spaceId = state.activeSpaceId;
    final tabId = state.activeStandardTabId;
    if (spaceId != null && tabId != null) {
      _lastActiveTabBySpace[spaceId] = tabId;
    }
  }

  Future<void> _loadSpaces() async {
    final profileGeneration = _profileGeneration;
    final burnGeneration = _burnGeneration;
    final spaces = await Spaces.list();
    final persisted = await Spaces.activeId();
    if (!mounted ||
        profileGeneration != _profileGeneration ||
        burnGeneration != _burnGeneration) {
      return;
    }
    _userSpaces = spaces;
    _persistedSpaceId = persisted;
    _spacesLoaded = true;
    _applySpaceResolution();
  }

  /// Re-reads the Spaces store after a create/delete and re-applies
  /// ownership: a first Space claims the profile's unassigned tabs, a
  /// deleted Space's tabs move to the first remaining Space on the
  /// profile (or back to unassigned-visible when none remains), and
  /// the active Space falls back cleanly. Tabs are never deleted here.
  Future<void> refreshSpaces() => _loadSpaces();

  /// Claims unassigned/orphaned standard tabs for the first Space
  /// bound to this profile, resolves which Space is active, and (once
  /// the session has loaded) makes sure the active standard tab
  /// belongs to it — opening a fresh Home tab in an empty Space.
  /// [preferActiveId] is an explicit switch target; [ensureActiveTab]
  /// false leaves focusing/creating to [activateSpace], which knows
  /// the Space's group/container binding.
  void _applySpaceResolution({
    String? preferActiveId,
    bool ensureActiveTab = true,
  }) {
    if (!_spacesLoaded) return;
    final bound = _spacesForActiveProfile;
    if (bound.isEmpty) {
      // No Space owns this profile's tabs: they are all visible.
      // Clear stale Space ids (their Space was deleted) so no tab
      // stays hidden behind a Space that no longer exists here.
      var changed = state.activeSpaceId != null;
      final tabs = state.tabs.map((t) {
        if (t.kind == TabKind.standard && t.spaceId != null) {
          changed = true;
          return t.copyWith(clearSpace: true);
        }
        return t;
      }).toList();
      if (changed) {
        state = state.copyWith(tabs: tabs, clearActiveSpace: true);
        if (_sessionLoaded) _saveSessionTabs();
      }
      return;
    }
    final first = bound.first;
    final validIds = bound.map((s) => s.id).toSet();
    var tabsChanged = false;
    final tabs = state.tabs.map((t) {
      if (t.kind != TabKind.standard) {
        // Private/onion tabs never join a Space; strip any stray id.
        if (t.spaceId != null) {
          tabsChanged = true;
          return t.copyWith(clearSpace: true);
        }
        return t;
      }
      if (t.spaceId == null || !validIds.contains(t.spaceId)) {
        // Migration/orphan claim: pre-Spaces tabs (and a deleted
        // Space's tabs) belong to the first Space for this profile,
        // so creating that first Space claims the current tabs and a
        // second Space starts empty.
        tabsChanged = true;
        return t.copyWith(spaceId: first.id);
      }
      return t;
    }).toList();
    var activeId = preferActiveId;
    if (activeId == null || !validIds.contains(activeId)) {
      activeId = state.activeSpaceId;
    }
    if (activeId == null || !validIds.contains(activeId)) {
      activeId = validIds.contains(_persistedSpaceId)
          ? _persistedSpaceId
          : first.id;
    }
    final visible = tabs
        .where((t) => t.kind == TabKind.standard && t.spaceId == activeId)
        .toList();
    var activeTabId = state.activeStandardTabId;
    if (ensureActiveTab &&
        _sessionLoaded &&
        !visible.any((t) => t.id == activeTabId)) {
      final remembered = _lastActiveTabBySpace[activeId];
      activeTabId = visible.any((t) => t.id == remembered)
          ? remembered
          : Spaces.focusTabFor(
              bound.firstWhere((s) => s.id == activeId),
              tabs,
            )?.id;
    }
    final activeChanged = activeId != state.activeSpaceId;
    state = state.copyWith(
      // The tab landing in front wakes if it was asleep.
      tabs: [
        for (final t in tabs)
          t.id == activeTabId && t.isSleeping
              ? t.copyWith(isSleeping: false)
              : t,
      ],
      activeSpaceId: activeId,
      activeStandardTabId: activeTabId,
      clearActiveStandard:
          ensureActiveTab && _sessionLoaded && activeTabId == null,
    );
    if ((tabsChanged || activeChanged) && _sessionLoaded) {
      _saveSessionTabs();
    }
    if (ensureActiveTab && _sessionLoaded && visible.isEmpty) {
      // Switching (or starting) in a Space with no tabs opens a fresh
      // Home tab that belongs to that Space.
      createTab(kind: TabKind.standard);
    }
  }

  /// Switches the shown Space (the caller switches profile first when
  /// the Space is bound elsewhere). Focuses the Space's group/container
  /// tab, else where the user left it, else its most recent tab; an
  /// empty Space gets a fresh Home tab (in its container/group when
  /// bound). Returns the focused/created tab id. Derived Spaces clear
  /// the filter: every standard tab shows, as before.
  String? activateSpace(OxideSpace space) {
    _rememberActiveSpaceTab();
    _persistedSpaceId = space.id;
    unawaited(Spaces.setActive(space.id));
    if (space.isDerived) {
      state = state.copyWith(clearActiveSpace: true);
      return state.activeStandardTabId;
    }
    if (!_userSpaces.any((s) => s.id == space.id)) {
      _userSpaces = [..._userSpaces, space];
    }
    _spacesLoaded = true;
    _applySpaceResolution(preferActiveId: space.id, ensureActiveTab: false);
    final own = state.visibleStandardTabs;
    TabModel? target;
    if (space.groupId != null || space.containerSlot != null) {
      // Group/container binding wins, but only among this Space's tabs.
      final match = Spaces.focusTabFor(space, state.tabs);
      if (match != null &&
          ((space.groupId != null && match.groupId == space.groupId) ||
              (space.containerSlot != null &&
                  match.containerSlot == space.containerSlot))) {
        target = match;
      }
    }
    final remembered = _lastActiveTabBySpace[space.id];
    target ??= own.where((t) => t.id == remembered).firstOrNull;
    target ??= Spaces.focusTabFor(space, state.tabs);
    if (target == null) {
      final id = createTab(
        kind: TabKind.standard,
        containerSlot: space.containerSlot,
      );
      if (space.groupId != null &&
          state.groups.any((g) => g.id == space.groupId)) {
        moveTabToGroup(id, space.groupId);
      }
      return id;
    }
    selectTab(target.id);
    return target.id;
  }

  /// Moves a standard tab to another Space on this profile. Moving
  /// the tab in front out of the active Space lands on a remaining
  /// tab of that Space (or a fresh Home tab when it was the last).
  /// Private/onion tabs and Spaces on other profiles refuse.
  bool moveTabToSpace(String tabId, String spaceId) {
    final tab = _tabById(tabId);
    if (tab == null || tab.kind != TabKind.standard) return false;
    if (!_spacesForActiveProfile.any((s) => s.id == spaceId)) return false;
    if (tab.spaceId == spaceId) return true;
    final wasActive = state.activeStandardTabId == tabId;
    final leavesActiveSpace =
        wasActive &&
        state.activeSpaceId != null &&
        spaceId != state.activeSpaceId;
    state = state.copyWith(
      tabs: state.tabs
          .map((t) => t.id == tabId ? t.copyWith(spaceId: spaceId) : t)
          .toList(),
    );
    if (wasActive) _lastActiveTabBySpace[spaceId] = tabId;
    if (leavesActiveSpace) {
      final remaining = state.visibleStandardTabs;
      if (remaining.isEmpty) {
        createTab(kind: TabKind.standard);
      } else {
        selectTab(
          Spaces.focusTabFor(
                _spacesForActiveProfile.firstWhere(
                  (s) => s.id == state.activeSpaceId,
                ),
                state.tabs,
              )?.id ??
              remaining.first.id,
        );
      }
    }
    _saveSessionTabs();
    return true;
  }

  /// The switcher mode to show after the last tab of the shown kind closed: a kind
  /// that still has tabs (standard first), else standard. Only call this when
  /// the shown mode itself emptied; closing a background kind never moves the
  /// mode.
  TabKind _modeAfterKindEmptied(List<TabModel> tabs) {
    if (tabs.any((t) => t.kind == TabKind.standard)) return TabKind.standard;
    if (tabs.any((t) => t.kind == TabKind.privateTab)) {
      return TabKind.privateTab;
    }
    if (tabs.any((t) => t.kind == TabKind.onion)) return TabKind.onion;
    return TabKind.standard;
  }

  /// Closes standard tabs that have not been in front for the configured window. The tab in front
  /// and pinned tabs are never closed. [now] is injectable for tests.
  void closeInactiveTabs({DateTime? now}) {
    final window = autoCloseWindow(autoCloseTabs);
    if (window == null) return;
    final clock = now ?? DateTime.now();
    final activeId = state.activeStandardTabId;
    // Auto-close is background housekeeping across every Space (the
    // grid's Inactive section, by contrast, shows only this Space's).
    final stale = state.standardTabs
        .where(
          (t) =>
              t.id != activeId &&
              !t.isPinned &&
              t.lastActiveAt != null &&
              clock.difference(t.lastActiveAt!) >= window,
        )
        .map((t) => t.id)
        .toList();
    for (final id in stale) {
      closeTab(id, remember: false);
    }
  }

  /// Pins or unpins a standard tab. A pinned tab is exempt from auto-close
  /// and from the Inactive section, and the pin is saved with the session.
  /// Returns false for an unknown tab and for private/onion tabs, which
  /// are never pinned (and never persisted).
  bool togglePin(String tabId) {
    final tab = _tabById(tabId);
    if (tab == null || tab.kind != TabKind.standard) return false;
    state = state.copyWith(
      tabs: state.tabs
          .map(
            (t) => t.id == tabId
                ? t.copyWith(
                    isPinned: !t.isPinned,
                    // A pinned tab never sleeps: pinning wakes it (the
                    // address reloads when it is next opened).
                    isSleeping: !t.isPinned ? false : t.isSleeping,
                  )
                : t,
          )
          .toList(),
    );
    _saveSessionTabs();
    return true;
  }

  /// Puts one background standard tab to sleep now ("Sleep now" in the
  /// tab grid), whatever the timer setting: the model is flagged
  /// sleeping and the native session is closed by the webview
  /// provider's listener, freeing its memory. Opening the tab wakes it
  /// and reloads its address. Returns false for the tab in front, a
  /// split-view pane, pinned/Private/Tor/loading/new-tab pages and
  /// tabs already asleep (see canSleepTab in tab_hygiene.dart).
  bool sleepTab(String tabId) {
    final tab = _tabById(tabId);
    if (tab == null ||
        !canSleepTab(
          tab,
          isActive:
              tabId == state.activeStandardTabId ||
              alsoVisibleTabIds.contains(tabId),
        )) {
      return false;
    }
    state = state.copyWith(
      tabs: state.tabs
          .map((t) => t.id == tabId ? t.copyWith(isSleeping: true) : t)
          .toList(),
    );
    _saveSessionTabs();
    return true;
  }

  /// Wakes a sleeping tab without opening it: the flag clears and the
  /// address reloads next time the tab is shown (its native session is
  /// already gone, so nothing loads in the background). Opening a
  /// sleeping tab wakes it the same way via [selectTab]. Returns false
  /// when the tab is unknown or not asleep.
  bool wakeTab(String tabId) {
    final tab = _tabById(tabId);
    if (tab == null || !tab.isSleeping) return false;
    state = state.copyWith(
      tabs: state.tabs
          .map((t) => t.id == tabId ? t.copyWith(isSleeping: false) : t)
          .toList(),
    );
    _saveSessionTabs();
    return true;
  }

  /// Timer pass (once a minute, like auto-close): sleeps every standard
  /// tab unused for the configured window, across every Space. No-op
  /// while the setting is off. Returns how many tabs went to sleep.
  /// [now] is injectable for tests.
  int sleepDueTabsNow({DateTime? now}) {
    final after = sleepAfterFor(sleepTabsAfter);
    if (after == null) return 0;
    final due = sleepDueTabs(
      state.standardTabs,
      activeId: state.activeStandardTabId,
      now: now ?? DateTime.now(),
      after: after,
      alsoVisibleIds: alsoVisibleTabIds,
    );
    if (due.isEmpty) return 0;
    final ids = due.map((t) => t.id).toSet();
    state = state.copyWith(
      tabs: state.tabs
          .map((t) => ids.contains(t.id) ? t.copyWith(isSleeping: true) : t)
          .toList(),
    );
    _saveSessionTabs();
    return ids.length;
  }

  /// Closes every Inactive-section tab (see [BrowserState.inactiveTabs]).
  /// With [onlyIds], only those of them are closed, so the grid's
  /// "Close all inactive" never closes a tab its search filter is hiding.
  /// Bulk-closed tabs are not added to Recently Closed (the grid offers
  /// Undo instead). Returns the closed tab ids. [now] is injectable.
  List<String> closeAllInactiveTabs({
    DateTime? now,
    Iterable<String>? onlyIds,
    Duration? threshold,
  }) {
    final only = onlyIds?.toSet();
    final ids = [
      for (final t in state.inactiveTabs(now: now, threshold: threshold))
        if (only == null || only.contains(t.id)) t.id,
    ];
    for (final id in ids) {
      closeTab(id, remember: false);
    }
    return ids;
  }

  static int _counter = 0;
  static String _newId() =>
      'tab_${DateTime.now().microsecondsSinceEpoch}_${_counter++}';

  static BrowserState _initialState() {
    // Start with one real new tab and zero statistics. No sample tabs, fake block counts,
    // or invented totals: every number shown must come from actual browsing.
    final t1 = TabModel.newTab(id: _newId(), kind: TabKind.standard);

    return BrowserState(
      tabs: [t1],
      activeStandardTabId: t1.id,
      activePrivateTabId: null,
      activeOnionTabId: null,
      tabSwitcherMode: TabKind.standard,
      recentBlockedEvents: const [],
      speedDials: _defaultSpeedDials,
    );
  }

  /// Built-in dials, shown only until the user has a stored list of their own
  /// (including an intentionally empty one; see [_loadSpeedDials]).
  // Concept Home defaults: the eight shortcuts from the
  // owner's home-screen concept, in concept order. A stored user list
  // (including an empty one) always wins over these.
  static const List<SpeedDial> _defaultSpeedDials = [
    SpeedDial(
      id: 'youtube',
      title: 'YouTube',
      url: 'https://youtube.com',
      initial: 'Y',
      color: Color(0xFFFF0000),
    ),
    SpeedDial(
      id: 'gh',
      title: 'GitHub',
      url: 'https://github.com',
      initial: 'G',
      color: Color(0xFFF4F4F6),
    ),
    SpeedDial(
      id: 'x',
      title: 'X',
      url: 'https://x.com',
      initial: 'X',
      color: Color(0xFFF4F4F6),
    ),
    SpeedDial(
      id: 'figma',
      title: 'Figma',
      url: 'https://figma.com',
      initial: 'F',
      color: Color(0xFFA259FF),
    ),
    SpeedDial(
      id: 'reddit',
      title: 'Reddit',
      url: 'https://reddit.com',
      initial: 'R',
      color: Color(0xFFFF4500),
    ),
    SpeedDial(
      id: 'twitch',
      title: 'Twitch',
      url: 'https://twitch.tv',
      initial: 'T',
      color: Color(0xFF9146FF),
    ),
    SpeedDial(
      id: 'notion',
      title: 'Notion',
      url: 'https://notion.so',
      initial: 'N',
      color: Color(0xFFF4F4F6),
    ),
    SpeedDial(
      id: 'linear',
      title: 'Linear',
      url: 'https://linear.app',
      initial: 'L',
      color: Color(0xFF5E6AD2),
    ),
  ];

  /// DataStore.speedDials() returns both for "never stored" and
  /// for "the user deleted every dial", so a separate persisted flag records
  /// that a list (possibly empty) has been stored. Written by
  /// [_persistSpeedDials] and on first load; speed dials are user content
  /// and are not cleared by Clear Browsing Data, so the flag lives as long
  /// as the list does. (DataStore has no generic key API; this file owns
  /// the flag until it grows one.)
  static String get _kSpeedDialsInitialized => Profiles.keyFor(
    'speed_dials_initialized_v1',
    profileId: Profiles.cachedActiveId,
  );

  void setTabSwitcherMode(TabKind mode) {
    // Only the mode changes. Each kind keeps its own active pointer,
    // so the active tab becomes that kind's remembered tab (or null), never a
    // tab of another kind.
    state = state.copyWith(tabSwitcherMode: mode);
  }

  void selectTab(String id) {
    final tab = state.tabs
        .where((t) => t.id == id)
        .cast<TabModel?>()
        .firstWhere((_) => true, orElse: () => null);
    if (tab == null) return;
    final now = DateTime.now();
    // Opening a sleeping tab wakes it: its native session was closed,
    // so the page widget recreates it and reloads the address.
    final tabs =
        _touch(state.tabs, [
              state.activeStandardTabId,
              state.activePrivateTabId,
              state.activeOnionTabId,
              id,
            ], now)
            .map(
              (t) => t.id == id && t.isSleeping
                  ? t.copyWith(isSleeping: false)
                  : t,
            )
            .toList();
    switch (tab.kind) {
      case TabKind.standard:
        // Landing on a standard tab of another Space (Now Playing, a
        // notification, …) brings that Space with it, so the tab in
        // front is always one the active Space shows.
        final spaceId = tab.spaceId;
        if (spaceId != null && spaceId != state.activeSpaceId) {
          _rememberActiveSpaceTab();
          _persistedSpaceId = spaceId;
          unawaited(Spaces.setActive(spaceId));
        }
        state = state.copyWith(
          tabs: tabs,
          activeStandardTabId: id,
          tabSwitcherMode: TabKind.standard,
          activeSpaceId: spaceId ?? state.activeSpaceId,
        );
        if (spaceId != null) _lastActiveTabBySpace[spaceId] = id;
        _saveSessionTabs();
      case TabKind.privateTab:
        state = state.copyWith(
          tabs: tabs,
          activePrivateTabId: id,
          tabSwitcherMode: TabKind.privateTab,
        );
      case TabKind.onion:
        state = state.copyWith(
          tabs: tabs,
          activeOnionTabId: id,
          tabSwitcherMode: TabKind.onion,
        );
    }
  }

  /// Un-parks a playing tab from Home: going Home replaced its model
  /// with a new-tab model while its Gecko session kept playing under
  /// the cover. Restoring the live URL/title on the model reveals that
  /// same session — no navigation, no reload, playback untouched.
  void restoreParkedMediaTab(String id, String url, String title) {
    if (!url.startsWith('http://') && !url.startsWith('https://')) return;
    if (url.contains('oxide://')) return;
    // A standard tab redirected to an onion address is never
    // restored as a standard tab model from Now Playing.
    if (isOnionAddress(url)) return;
    var changed = false;
    final tabs = state.tabs.map((t) {
      if (t.id != id || t.kind != TabKind.standard) return t;
      if (t.url != 'oxide://newtab' && !t.url.contains('oxide://')) {
        return t;
      }
      changed = true;
      final parts = urlDisplayParts(url);
      return t.copyWith(
        url: url,
        title: title.isNotEmpty ? title : t.title,
        displayHost: parts.host,
        displayPath: parts.path,
        faviconHost: parts.host,
      );
    }).toList();
    if (!changed) return;
    state = state.copyWith(tabs: tabs);
    _saveSessionTabs();
  }

  /// Opens a tab. [containerSlot] only applies to standard tabs: private and onion tabs never join a container.
  /// The "New Tab Opens" choice, read at the moment a bare new tab is made.
  NewTabOpens Function() newTabOpens = () => NewTabOpens.speedDialHome;

  /// Container slot an address belongs to by auto-assign rule, or null. Set by the provider factory.
  int? Function(String url) containerSlotForUrl = (_) => null;

  /// [activate] false adds the tab without switching to it (Open Long-Pressed Links in Background).
  String createTab({
    TabKind kind = TabKind.standard,
    String? url,
    int? containerSlot,
    bool activate = true,
  }) {
    if (state.tabs.length >= kMaxTabs) {
      // Refuse the new tab and show an existing one of this kind
      // instead of growing without bound.
      final existing = state.tabs.where((t) => t.kind == kind);
      final fallback = existing.isNotEmpty
          ? existing.first.id
          : state.tabs.first.id;
      if (activate) selectTab(fallback);
      return fallback;
    }
    final id = _newId();
    final slot = kind == TabKind.standard ? containerSlot : null;
    // Central Space assignment: a standard tab created while a Space
    // is active belongs to that Space, whoever asked for it (new-tab
    // button, link, intent, container routing, …). Private/onion
    // tabs never join a Space.
    final spaceId = kind == TabKind.standard ? state.activeSpaceId : null;
    final isBareNewTab = url == null || url.isEmpty || url == 'oxide://newtab';
    final blankNew = isBareNewTab && newTabOpens() == NewTabOpens.blankPage;
    final tab = isBareNewTab && !blankNew
        ? TabModel.newTab(
            id: id,
            kind: kind,
            containerSlot: slot,
            spaceId: spaceId,
          )
        : _tabFromUrl(
            id: id,
            url: blankNew ? 'about:blank' : url!,
            kind: kind,
          ).copyWith(containerSlot: slot, spaceId: spaceId);
    final now = DateTime.now();
    final tabs = [
      ..._touch(state.tabs, [
        state.activeStandardTabId,
        state.activePrivateTabId,
        state.activeOnionTabId,
      ], now),
      tab,
    ];
    if (!activate) {
      state = state.copyWith(tabs: tabs);
      // A background standard tab is part of the session too.
      if (kind == TabKind.standard) _saveSessionTabs();
      return id;
    }
    switch (kind) {
      case TabKind.standard:
        state = state.copyWith(
          tabs: tabs,
          activeStandardTabId: id,
          tabSwitcherMode: TabKind.standard,
        );
        // Creating a standard tab persists the session at once, so it
        // survives process death before any navigation/switch/close.
        _saveSessionTabs();
      case TabKind.privateTab:
        state = state.copyWith(
          tabs: tabs,
          activePrivateTabId: id,
          tabSwitcherMode: TabKind.privateTab,
        );
      case TabKind.onion:
        state = state.copyWith(
          tabs: tabs,
          activeOnionTabId: id,
          tabSwitcherMode: TabKind.onion,
        );
    }
    return id;
  }

  /// Adopts a popup tab native already created (`popupTab` event):
  /// the tab model is created under the native [tabId] with the opener's
  /// [kind]/[containerSlot] and shown. The caller must not call the native
  /// openTab for it (the native tab exists; openTab returns false) — the
  /// page widget's own open attempt is a harmless no-op and its activate
  /// shows the popup session. Closing uses the normal [closeTab].
  /// Private/onion popups follow the usual kind rules: they are never
  /// persisted in the session, grouped, or remembered as closed.
  /// Returns false for an empty id or an id that is already open with a
  /// different kind (a duplicate event for the same tab just shows it).
  bool adoptPopupTab({
    required String tabId,
    required TabKind kind,
    int? containerSlot,
    required String url,
  }) {
    if (tabId.isEmpty) return false;
    if (state.tabs.length >= kMaxTabs && _tabById(tabId) == null) {
      return false;
    }
    final existing = _tabById(tabId);
    if (existing != null) {
      if (existing.kind != kind) return false;
      selectTab(tabId);
      return true;
    }
    final slot =
        kind == TabKind.standard &&
            containerSlot != null &&
            containerSlot >= 0 &&
            containerSlot < kContainerSlots
        ? containerSlot
        : null;
    // An empty/about:blank popup (window.open() then document.write) keeps
    // its blank address so its page is built and later navigations land;
    // it is not turned into a Home new-tab page.
    final tab =
        _tabFromUrl(
          id: tabId,
          url: url.isEmpty ? 'about:blank' : url,
          kind: kind,
        ).copyWith(
          containerSlot: slot,
          // A standard popup joins the Space in front, like any new tab.
          spaceId: kind == TabKind.standard ? state.activeSpaceId : null,
          isLoading: true,
          progress: 0.15,
        );
    final now = DateTime.now();
    final tabs = [
      ..._touch(state.tabs, [
        state.activeStandardTabId,
        state.activePrivateTabId,
        state.activeOnionTabId,
      ], now),
      tab,
    ];
    switch (kind) {
      case TabKind.standard:
        state = state.copyWith(
          tabs: tabs,
          activeStandardTabId: tabId,
          tabSwitcherMode: TabKind.standard,
        );
        _saveSessionTabs();
      case TabKind.privateTab:
        state = state.copyWith(
          tabs: tabs,
          activePrivateTabId: tabId,
          tabSwitcherMode: TabKind.privateTab,
        );
      case TabKind.onion:
        state = state.copyWith(
          tabs: tabs,
          activeOnionTabId: tabId,
          tabSwitcherMode: TabKind.onion,
        );
    }
    return true;
  }

  /// Closes every open tab in a container. Used before the container's data is deleted.
  void closeContainerTabs(int slot) {
    final ids = [
      for (final t in state.tabs)
        if (t.containerSlot == slot) t.id,
    ];
    for (final id in ids) {
      closeTab(id, remember: false);
    }
  }

  void closeTab(String id, {bool remember = true}) {
    final idx = state.tabs.indexWhere((t) => t.id == id);
    if (idx == -1) return;
    final tab = state.tabs[idx];
    final tabs = [...state.tabs]..removeAt(idx);

    // Remember standard tabs the user closed. Auto-close and private tabs are not remembered.
    var closed = state.recentlyClosed;
    final isRealPage = tab.url.isNotEmpty && !tab.url.startsWith('oxide://');
    if (remember &&
        tab.kind == TabKind.standard &&
        isRealPage &&
        !isOnionAddress(tab.url)) {
      closed = [
        ClosedTab(url: tab.url, title: tab.title, closedAt: DateTime.now()),
        ...closed,
      ];
      if (closed.length > kRecentlyClosedLimit) {
        closed = closed.sublist(0, kRecentlyClosedLimit);
      }
    }

    String? nextStandard = state.activeStandardTabId;
    String? nextPrivate = state.activePrivateTabId;
    String? nextOnion = state.activeOnionTabId;

    // The neighbour in the same kind is selected: the tab
    // to the right, else to the left. private and onion tabs are
    // different kinds here, so closing the active onion tab can never select
    // a private tab (or the reverse) while the mode still says Tor/Private.
    // Standard neighbours must also be in the same Space, so closing
    // the last tab of a Space never lands on another Space's tab.
    final sameKind = state.tabs
        .where(
          (t) =>
              t.kind == tab.kind &&
              (tab.kind != TabKind.standard || t.spaceId == tab.spaceId),
        )
        .toList();
    final at = sameKind.indexWhere((t) => t.id == id);
    String? neighbourId() {
      if (at == -1) return null;
      final rest = sameKind.where((t) => t.id != id).toList();
      if (rest.isEmpty) return null;
      final rightIndex = at; // after removal, the tab that was on the right now sits at this index
      return rightIndex < rest.length ? rest[rightIndex].id : rest.last.id;
    }

    switch (tab.kind) {
      case TabKind.standard:
        if (state.activeStandardTabId == id) nextStandard = neighbourId();
      case TabKind.privateTab:
        if (state.activePrivateTabId == id) nextPrivate = neighbourId();
      case TabKind.onion:
        if (state.activeOnionTabId == id) nextOnion = neighbourId();
    }

    // Narrowed by: only when the last tab of the
    // shown kind closes does the switcher move to a kind that still has tabs.
    // Closing a background tab never moves the mode. An emptied Space
    // stays in Standard mode (its grid is simply empty) rather than
    // jumping to Private/Tor while other Spaces still hold tabs.
    var mode = state.tabSwitcherMode;
    if (mode == tab.kind &&
        !tabs.any((t) => t.kind == mode) &&
        !(mode == TabKind.standard && state.activeSpaceId != null)) {
      mode = _modeAfterKindEmptied(tabs);
    }

    state = state.copyWith(
      // The neighbour landing in front wakes if it was asleep: it is
      // about to be shown and reload.
      tabs: [
        for (final t in tabs)
          t.id == nextStandard && t.isSleeping
              ? t.copyWith(isSleeping: false)
              : t,
      ],
      activeStandardTabId: nextStandard,
      clearActiveStandard: nextStandard == null,
      activePrivateTabId: nextPrivate,
      clearActivePrivate: nextPrivate == null,
      activeOnionTabId: nextOnion,
      clearActiveOnion: nextOnion == null,
      recentlyClosed: closed,
      tabSwitcherMode: mode,
    );
    _tabBlockedHosts.remove(id);
    if (tab.groupId != null) _saveGroups();
    if (tab.kind == TabKind.standard) _saveSessionTabs();
  }

  /// Puts back a tab closed from the switcher (Undo): same id, address and group, at its old index.
  void restoreTab(TabModel tab, int index) {
    if (state.tabs.any((t) => t.id == tab.id)) return;
    // Undo puts the tab back in its own Space. If that Space was
    // deleted meanwhile, the tab falls back like a deleted Space's
    // tabs do — first Space on this profile, or unassigned-visible —
    // never hidden behind a Space that no longer exists.
    var restored = tab;
    if (tab.kind == TabKind.standard && _spacesLoaded) {
      final bound = _spacesForActiveProfile;
      if (bound.isEmpty) {
        if (tab.spaceId != null) restored = tab.copyWith(clearSpace: true);
      } else if (tab.spaceId == null ||
          !bound.any((s) => s.id == tab.spaceId)) {
        restored = tab.copyWith(spaceId: bound.first.id);
      }
    }
    final tabs = [...state.tabs]
      ..insert(index.clamp(0, state.tabs.length), restored);
    tab = restored;
    state = state.copyWith(tabs: tabs);
    _dropSavedDuplicateOf(tab);
    if (tab.groupId != null) _saveGroups();
    // An undone close is part of the session again at once.
    if (tab.kind == TabKind.standard) _saveSessionTabs();
  }

  /// Moves a tab just before or after another tab card (edge drop in the switcher).
  /// Standard tabs only. Returns false when either tab is missing or not a standard tab.
  bool placeTab(String fromId, String toId, {required bool after}) {
    if (fromId == toId) return false;
    final from = state.tabs.indexWhere((t) => t.id == fromId);
    final to = state.tabs.indexWhere((t) => t.id == toId);
    if (from == -1 || to == -1) return false;
    if (state.tabs[from].kind != TabKind.standard ||
        state.tabs[to].kind != TabKind.standard) {
      return false;
    }
    final tabs = [...state.tabs];
    final moved = tabs.removeAt(from);
    final target = tabs.indexWhere((t) => t.id == toId);
    tabs.insert(after ? target + 1 : target, moved);
    state = state.copyWith(tabs: tabs);
    _saveSessionTabs();
    return true;
  }

  /// Reopens a remembered tab as a standard tab and removes it from the list.
  void reopenClosedTab(ClosedTab item) {
    final remaining = state.recentlyClosed
        .where((c) => !identical(c, item))
        .toList();
    state = state.copyWith(recentlyClosed: remaining);
    createTab(kind: TabKind.standard, url: item.url);
  }

  /// Forgets remembered tabs. With [since], only tabs closed at or after that time are forgotten.
  void forgetClosedTabs({DateTime? since}) {
    final kept = since == null
        ? <ClosedTab>[]
        : state.recentlyClosed
              .where((c) => c.closedAt.isBefore(since))
              .toList();
    state = state.copyWith(recentlyClosed: kept);
  }

  // ---- Tab groups. Standard tabs only; private and onion tabs cannot join a group. ----

  /// Re-reads stored groups (backup restore). Merge semantics in
  /// [_loadGroups] keep in-memory edits winning by id.
  Future<void> reloadTabGroups() => _loadGroups();

  Future<void> _loadGroups() async {
    final generation = _burnGeneration;
    final profileGeneration = _profileGeneration;
    var stored = <TabGroup>[];
    var readOk = true;
    try {
      final items = await DataStore.tabGroups();
      // One corrupt entry (e.g. an out-of-range saved-tab timestamp
      // throwing inside tryFromJson) skips only that group, never the rest.
      final seenIds = <String>{};
      for (final item in items) {
        try {
          final group = TabGroup.tryFromJson(item);
          if (group != null && seenIds.add(group.id)) stored.add(group);
        } catch (_) {
          // Skipped: the other groups still restore.
        }
      }
    } catch (_) {
      // No groups when storage is unavailable. Edits made meanwhile are kept
      // in memory; the deferred save is dropped rather than overwriting a
      // store that could not be read.
      readOk = false;
    }
    if (!mounted ||
        generation != _burnGeneration ||
        profileGeneration != _profileGeneration) {
      return;
    }
    _groupsLoaded = true;
    // Merge, never discard. Groups created/edited before the load
    // finished win over a stored group with the same id; every other stored
    // group is kept, in stored order, with new groups appended. The merged
    // list may briefly exceed kMaxTabGroups; creating more stays blocked
    // until it is back under the limit, so nothing stored is dropped.
    final currentById = {for (final g in state.groups) g.id: g};
    var merged = <TabGroup>[
      for (final g in stored) currentById.remove(g.id) ?? g,
      ...currentById.values,
    ];
    if (_forgetSavedQueued) {
      // Clear Browsing Data ran before the stored groups arrived: apply its
      // intent to them now instead of resurrecting the saved addresses.
      final since = _forgetSavedSince;
      merged = merged
          .map(
            (g) => g.copyWith(
              saved: since == null
                  ? <SavedGroupTab>[]
                  : g.saved.where((e) => e.savedAt.isBefore(since)).toList(),
            ),
          )
          .toList();
      _forgetSavedQueued = false;
      _forgetSavedSince = null;
    }
    state = state.copyWith(groups: merged);
    final reconciled = _reconcileGroupsWithOpenTabs(persist: false);
    if (readOk && (_groupsSavePending || reconciled)) {
      _saveGroups(
        includeOpen: _groupsSavePending ? _groupsSaveIncludeOpen : true,
      );
    }
    _groupsSavePending = false;
    _groupsSaveIncludeOpen = true;
  }

  /// In-memory `saved` holds only addresses that are not open. Drops
  /// saved entries that duplicate an open tab of the same group (the on-disk
  /// list keeps open addresses as a restart backup; see [_saveGroups]), drops
  /// duplicate saved addresses, and clears group ids that name no loaded
  /// group. Returns whether anything changed. Only runs once groups have
  /// loaded, so a session restored first keeps its group ids until then.
  bool _reconcileGroupsWithOpenTabs({bool persist = true}) {
    if (!_groupsLoaded) return false;
    final groupIds = state.groups.map((g) => g.id).toSet();
    var tabsChanged = false;
    final tabs = state.tabs.map((t) {
      if (t.groupId != null &&
          (t.kind != TabKind.standard || !groupIds.contains(t.groupId))) {
        tabsChanged = true;
        return t.copyWith(clearGroup: true);
      }
      return t;
    }).toList();
    var groupsChanged = false;
    final groups = state.groups.map((g) {
      final openUrls = tabs
          .where((t) => t.groupId == g.id && t.kind == TabKind.standard)
          .map((t) => t.url)
          .toSet();
      final seen = <String>{};
      final saved = g.saved
          .where((e) => !openUrls.contains(e.url) && seen.add(e.url))
          .toList();
      if (saved.length != g.saved.length) groupsChanged = true;
      return saved.length == g.saved.length ? g : g.copyWith(saved: saved);
    }).toList();
    if (!tabsChanged && !groupsChanged) return false;
    state = state.copyWith(tabs: tabs, groups: groups);
    if (persist) {
      if (groupsChanged) _saveGroups();
      if (tabsChanged) _saveSessionTabs();
    }
    return true;
  }

  /// Removes a saved entry that duplicates the now-open [tab] in its group
  /// so the same address is not shown open and saved at once.
  void _dropSavedDuplicateOf(TabModel tab) {
    if (tab.kind != TabKind.standard || tab.groupId == null) return;
    var changed = false;
    final groups = state.groups.map((g) {
      if (g.id != tab.groupId || !g.saved.any((e) => e.url == tab.url)) {
        return g;
      }
      changed = true;
      return g.copyWith(saved: g.saved.where((e) => e.url != tab.url).toList());
    }).toList();
    if (changed) state = state.copyWith(groups: groups);
  }

  /// Writes every group to disk. A group keeps the addresses of its open standard tabs plus the saved ones
  /// not yet reopened. With [includeOpen] false only the saved ones are written (used by Clear Browsing Data).
  Future<bool> _saveGroups({bool includeOpen = true}) async {
    // Before the initial load settles, state may hold only groups
    // created meanwhile. Defer the write; _loadGroups merges and then flushes.
    if (!_groupsLoaded) {
      _groupsSavePending = true;
      _groupsSaveIncludeOpen = includeOpen;
      return false;
    }
    final now = DateTime.now();
    final out = state.groups.map((g) {
      final open = includeOpen
          ? state.tabs
                .where(
                  (t) =>
                      t.groupId == g.id &&
                      t.kind == TabKind.standard &&
                      t.url.isNotEmpty &&
                      !t.url.startsWith('oxide://') &&
                      !isOnionAddress(t.url),
                )
                .map(
                  (t) =>
                      SavedGroupTab(url: t.url, title: t.title, savedAt: now),
                )
                .toList()
          : const <SavedGroupTab>[];
      // One entry per address. Open tabs are written as a restart
      // backup (membership itself is restored from the session's groupId),
      // but an address already saved is updated in place, never duplicated,
      // so restarts cannot accumulate copies or evict older saved addresses.
      final byUrl = <String, SavedGroupTab>{};
      for (final e in g.saved) {
        if (isOnionAddress(e.url)) continue;
        byUrl.putIfAbsent(e.url, () => e);
      }
      final openUrls = <String>{};
      for (final e in open) {
        byUrl[e.url] = e;
        openUrls.add(e.url);
      }
      final all = byUrl.values.toList();
      // Over the cap, the oldest saved-only addresses go first; open tabs stay.
      while (all.length > kMaxSavedPerGroup) {
        final drop = all.indexWhere((e) => !openUrls.contains(e.url));
        all.removeAt(drop == -1 ? 0 : drop);
      }
      return g.copyWith(saved: all).toJson();
    }).toList();
    return DataStore.saveTabGroups(out);
  }

  List<TabGroup> _withGroup(TabGroup next) =>
      state.groups.map((g) => g.id == next.id ? next : g).toList();

  /// Creates a group. Returns its id, or null when the group limit is reached.
  String? createGroup(String name, int colorValue) {
    if (state.groups.length >= kMaxTabGroups) return null;
    final group = TabGroup(
      id: _newId(),
      name: sanitizeGroupName(name),
      colorValue: kTabGroupColors.contains(colorValue)
          ? colorValue
          : kTabGroupColors.first,
    );
    state = state.copyWith(groups: [...state.groups, group]);
    _saveGroups();
    return group.id;
  }

  void updateGroup(String id, {String? name, int? colorValue}) {
    final idx = state.groups.indexWhere((g) => g.id == id);
    if (idx == -1) return;
    final next = state.groups[idx].copyWith(
      name: name == null ? null : sanitizeGroupName(name),
      colorValue: colorValue != null && kTabGroupColors.contains(colorValue)
          ? colorValue
          : null,
    );
    state = state.copyWith(groups: _withGroup(next));
    _saveGroups();
  }

  void toggleGroupCollapsed(String id) {
    final idx = state.groups.indexWhere((g) => g.id == id);
    if (idx == -1) return;
    final g = state.groups[idx];
    state = state.copyWith(
      groups: _withGroup(g.copyWith(collapsed: !g.collapsed)),
    );
    _saveGroups();
  }

  /// Deletes a group. Its open tabs stay open, just without a group. Its saved addresses are dropped.
  void deleteGroup(String id) {
    final tabs = state.tabs
        .map((t) => t.groupId == id ? t.copyWith(clearGroup: true) : t)
        .toList();
    state = state.copyWith(
      tabs: tabs,
      groups: state.groups.where((g) => g.id != id).toList(),
    );
    _saveGroups();
    _saveSessionTabs(); // the tabs' groupId changed
  }

  /// Puts a standard tab into [groupId], or takes it out when [groupId] is null.
  /// Returns false for private and onion tabs, unknown tabs, and unknown groups.
  /// Moves a standard tab to the slot of another standard tab (tab-grid drag).
  /// The new order is part of the saved session.
  bool reorderTab(String fromId, String toId) {
    if (fromId == toId) return false;
    final from = state.tabs.indexWhere((t) => t.id == fromId);
    final to = state.tabs.indexWhere((t) => t.id == toId);
    if (from == -1 || to == -1) return false;
    if (state.tabs[from].kind != TabKind.standard ||
        state.tabs[to].kind != TabKind.standard) {
      return false;
    }
    final tabs = [...state.tabs];
    final moved = tabs.removeAt(from);
    final target = tabs.indexWhere((t) => t.id == toId);
    // Dragging forward lands after the target; dragging back lands before it.
    tabs.insert(from < to ? target + 1 : target, moved);
    state = state.copyWith(tabs: tabs);
    _saveSessionTabs();
    return true;
  }

  bool moveTabToGroup(String tabId, String? groupId) {
    final idx = state.tabs.indexWhere((t) => t.id == tabId);
    if (idx == -1) return false;
    if (state.tabs[idx].kind != TabKind.standard) return false;
    if (groupId != null && !state.groups.any((g) => g.id == groupId)) {
      return false;
    }
    final tabs = state.tabs
        .map(
          (t) => t.id != tabId
              ? t
              : (groupId == null
                    ? t.copyWith(clearGroup: true)
                    : t.copyWith(groupId: groupId)),
        )
        .toList();
    state = state.copyWith(tabs: tabs);
    if (groupId != null) {
      final moved = state.tabs.where((t) => t.id == tabId).toList();
      if (moved.isNotEmpty) _dropSavedDuplicateOf(moved.first);
    }
    _saveGroups();
    _saveSessionTabs(); // membership is persisted with the session
    return true;
  }

  /// Reopens one saved address of a group as a live standard tab in that group.
  void openSavedGroupTab(String groupId, int index) {
    final idx = state.groups.indexWhere((g) => g.id == groupId);
    if (idx == -1) return;
    final group = state.groups[idx];
    if (index < 0 || index >= group.saved.length) return;
    final item = group.saved[index];
    final remaining = [...group.saved]..removeAt(index);
    state = state.copyWith(
      groups: _withGroup(group.copyWith(saved: remaining)),
    );
    // A saved onion address (older/hostile store) opens in a Tor tab,
    // never in a standard tab, and does not join the group.
    if (isOnionAddress(item.url)) {
      createTab(kind: TabKind.onion, url: item.url);
      _saveGroups();
      return;
    }
    final tabId = createTab(kind: TabKind.standard, url: item.url);
    state = state.copyWith(
      tabs: state.tabs
          .map((t) => t.id == tabId ? t.copyWith(groupId: groupId) : t)
          .toList(),
    );
    final opened = state.tabs.where((t) => t.id == tabId).toList();
    if (opened.isNotEmpty) _dropSavedDuplicateOf(opened.first);
    _saveGroups();
    _saveSessionTabs(); // createTab saved before the group was assigned
  }

  /// Forgets saved group addresses. With [since], only those saved at or after that time are forgotten (Clear Browsing Data).
  /// Open tabs are not closed. Their addresses are written again the next time their group is saved.
  void forgetSavedGroupTabs({DateTime? since}) {
    if (!_groupsLoaded) {
      // Remember the intent; _loadGroups applies it to stored groups.
      if (!_forgetSavedQueued || since == null) {
        _forgetSavedSince = since;
      } else if (_forgetSavedSince != null &&
          since.isBefore(_forgetSavedSince!)) {
        _forgetSavedSince = since;
      }
      _forgetSavedQueued = true;
    }
    final groups = state.groups.map((g) {
      final kept = since == null
          ? <SavedGroupTab>[]
          : g.saved.where((s) => s.savedAt.isBefore(since)).toList();
      return g.copyWith(saved: kept);
    }).toList();
    state = state.copyWith(groups: groups);
    _saveGroups(includeOpen: false);
  }

  /// Close All Tabs for one mode (scoped). [privateOnly] true closes the PRIVATE tabs
  /// (privateTab only). False closes the STANDARD tabs. Onion tabs are never closed here (use closeTabsOfKind).
  void closeAllTabs({bool privateOnly = false}) {
    closeTabsOfKind(privateOnly ? TabKind.privateTab : TabKind.standard);
  }

  /// Closes every tab of [kind] in state only. Tabs of the other kinds stay as they are, so the
  /// PRIVATE, TOR (onion) and STANDARD modes never close each other. For
  /// standard tabs only the active Space's tabs close, so Close All in
  /// the grid cannot wipe another Space's tabs unseen; [allSpaces] is
  /// for Burn, which closes every standard tab as before. Returns the
  /// closed ids, so the caller can release their pages
  /// (WebViewManager.disposeTab, which also wipes the session context natively).
  List<String> closeTabsOfKind(TabKind kind, {bool allSpaces = false}) {
    final ids = [
      for (final t in state.tabs)
        if (t.kind == kind &&
            (allSpaces ||
                kind != TabKind.standard ||
                state.activeSpaceId == null ||
                t.spaceId == state.activeSpaceId))
          t.id,
    ];
    if (ids.isEmpty) return ids;
    for (final id in ids) {
      _tabBlockedHosts.remove(id);
    }
    final closed = ids.toSet();
    final tabs = state.tabs.where((t) => !closed.contains(t.id)).toList();

    // Only the closed kind's own pointer is cleared. The other
    // kinds keep their remembered active tabs, and the mode moves only when
    // the shown kind itself was emptied.
    String? nextStandard = state.activeStandardTabId;
    String? nextPrivate = state.activePrivateTabId;
    String? nextOnion = state.activeOnionTabId;
    switch (kind) {
      case TabKind.standard:
        if (ids.contains(nextStandard)) nextStandard = null;
      case TabKind.privateTab:
        if (ids.contains(nextPrivate)) nextPrivate = null;
      case TabKind.onion:
        if (ids.contains(nextOnion)) nextOnion = null;
    }

    var mode = state.tabSwitcherMode;
    // Closing one Space's tabs stays in Standard mode; the mode only
    // moves when the shown kind has no tabs left anywhere it shows.
    if (mode == kind &&
        !tabs.any(
          (t) =>
              t.kind == mode &&
              (mode != TabKind.standard ||
                  allSpaces ||
                  state.activeSpaceId == null ||
                  t.spaceId == state.activeSpaceId),
        ) &&
        !(mode == TabKind.standard &&
            !allSpaces &&
            state.activeSpaceId != null)) {
      mode = _modeAfterKindEmptied(tabs);
    }

    state = state.copyWith(
      tabs: tabs,
      activeStandardTabId: nextStandard,
      clearActiveStandard: nextStandard == null,
      activePrivateTabId: nextPrivate,
      clearActivePrivate: nextPrivate == null,
      activeOnionTabId: nextOnion,
      clearActiveOnion: nextOnion == null,
      tabSwitcherMode: mode,
    );
    _saveGroups();
    if (kind == TabKind.standard) _saveSessionTabs();
    return ids;
  }

  /// Closes duplicate tabs (same address, kind and container; new-tab
  /// pages never count). With [kind], only that kind is deduplicated
  /// (for the tab grid's per-mode action); without it, every kind
  /// is, as before.
  void closeDuplicateTabs({TabKind? kind}) {
    _closeDuplicateTabsNow(kind: kind);
    _saveGroups();
    _saveSessionTabs();
  }

  void _closeDuplicateTabsNow({TabKind? kind}) {
    final seen = <String>{};
    final toRemove = <String>{};
    for (final t in state.tabs) {
      if (kind != null && t.kind != kind) continue;
      // Another Space's standard tabs are not duplicates of this
      // Space's, and are never closed unseen from here.
      if (t.kind == TabKind.standard &&
          state.activeSpaceId != null &&
          t.spaceId != state.activeSpaceId) {
        continue;
      }
      // A duplicate is the same address in the same kind and container. New-tab pages are never duplicates.
      if (t.url == 'oxide://newtab') continue;
      final key =
          '${t.kind.name}|${t.containerSlot ?? -1}|${t.spaceId ?? ''}|${t.url}';
      if (seen.contains(key)) {
        toRemove.add(t.id);
      } else {
        seen.add(key);
      }
    }
    if (toRemove.isEmpty) return;
    // Blocked-host state dies with the tab.
    for (final id in toRemove) {
      _tabBlockedHosts.remove(id);
    }
    final tabs = state.tabs.where((t) => !toRemove.contains(t.id)).toList();
    // A removed active tab is replaced within its own kind only —
    // and, for standard tabs, within the active Space only.
    String? replacement(String? current, TabKind kind) {
      if (current == null) return null; // never invent an active tab
      if (tabs.any((t) => t.id == current && t.kind == kind)) return current;
      final rem = tabs
          .where(
            (t) =>
                t.kind == kind &&
                (kind != TabKind.standard ||
                    state.activeSpaceId == null ||
                    t.spaceId == state.activeSpaceId),
          )
          .toList();
      return rem.isEmpty ? null : rem.last.id;
    }

    final nextStandard = replacement(
      state.activeStandardTabId,
      TabKind.standard,
    );
    final nextPrivate = replacement(
      state.activePrivateTabId,
      TabKind.privateTab,
    );
    final nextOnion = replacement(state.activeOnionTabId, TabKind.onion);
    var mode = state.tabSwitcherMode;
    if (!tabs.any((t) => t.kind == mode) &&
        state.tabs.any((t) => t.kind == mode)) {
      mode = _modeAfterKindEmptied(tabs);
    }
    state = state.copyWith(
      tabs: tabs,
      activeStandardTabId: nextStandard,
      clearActiveStandard: nextStandard == null,
      activePrivateTabId: nextPrivate,
      clearActivePrivate: nextPrivate == null,
      activeOnionTabId: nextOnion,
      clearActiveOnion: nextOnion == null,
      tabSwitcherMode: mode,
    );
  }

  void navigateActive(String input, {SearchEngine? engine}) {
    final tab = state.activeTab;
    if (tab == null) return;
    final resolved = _resolveInput(input, engine: engine, onion: tab.isOnion);
    if (_routeToContainer(tab, resolved)) return;
    _navigateTab(tab.id, resolved);
  }

  /// Returns true when container routing opened the address in another tab. The caller then does not load it again.
  bool navigateTab(String tabId, String input, {SearchEngine? engine}) {
    // The onion flag comes from the tab itself. Without it a Tor tab's .onion engine
    // would fall back to clearnet DuckDuckGo.
    final onion = state.tabs.any((t) => t.id == tabId && t.isOnion);
    final resolved = _resolveInput(input, engine: engine, onion: onion);
    TabModel? tab;
    for (final t in state.tabs) {
      if (t.id == tabId) {
        tab = t;
        break;
      }
    }
    if (tab != null && _routeToContainer(tab, resolved)) return true;
    _navigateTab(tabId, resolved);
    return false;
  }

  /// Sets the bookmark flag of a tab from the stored bookmarks, when the tab still shows [url].
  Future<void> _refreshBookmarked(String tabId, String url) async {
    final items = await DataStore.bookmarks();
    if (!mounted) return; // the notifier can be disposed while the list is read
    final on = items.any((e) => e['url'] == url);
    final current = state.tabs.where((t) => t.id == tabId).toList();
    if (current.isEmpty ||
        current.first.url != url ||
        current.first.isBookmarked == on) {
      return;
    }
    state = state.copyWith(
      tabs: state.tabs
          .map((t) => t.id == tabId ? t.copyWith(isBookmarked: on) : t)
          .toList(),
    );
  }

  /// Auto-assign: an address for another container's domain opens in that container instead.
  /// Only standard tabs route. Private and onion tabs never join a container. A blank tab is closed after the hand-over.
  bool _routeToContainer(TabModel tab, String url) {
    if (tab.kind != TabKind.standard) return false;
    final slot = containerSlotForUrl(url);
    if (slot == null || slot == tab.containerSlot) return false;
    final blank =
        tab.url.isEmpty ||
        tab.url == 'oxide://newtab' ||
        tab.url == 'about:blank';
    createTab(kind: TabKind.standard, containerSlot: slot, url: url);
    if (blank) closeTab(tab.id, remember: false);
    return true;
  }

  String _resolveInput(
    String input, {
    SearchEngine? engine,
    bool onion = false,
  }) {
    return OmniboxResolver.resolve(
      input,
      engine: engine,
      bangsEnabled: searchBangsEnabled,
      onion: onion,
    ).url;
  }

  /// Mirrors settings: Burn Session on Exit disables history persistence.
  /// Starts true (fail closed) until the shell pushes the setting or the
  /// startup session load reads the stored preference ( an
  /// early session save must not clear a stored session just because the
  /// setting had not been pushed yet).
  bool _burnOnExit = true;
  bool _burnOnExitPushed = false;
  bool get burnOnExit => _burnOnExit;
  set burnOnExit(bool value) {
    _burnOnExit = value;
    _burnOnExitPushed = true;
  }

  bool searchBangsEnabled = true;

  final Map<String, List<String>> _tabBlockedHosts = {};

  /// Recent blocked third-party hosts observed on [tabId].
  List<String> blockedHostsForTab(String tabId) =>
      List.unmodifiable(_tabBlockedHosts[tabId] ?? const <String>[]);

  /// Native shield events flow in here to update the home and browser stats.
  /// Per-tab shield counter, fed by native 'blocked' events for that page.
  void recordTabBlocked(String tabId, {String? blockedHost}) {
    // Late events for closed/unknown tabs must not mint state.
    if (!state.tabs.any((t) => t.id == tabId)) return;
    if (blockedHost != null && blockedHost.isNotEmpty) {
      final list = _tabBlockedHosts.putIfAbsent(tabId, () => <String>[]);
      list.remove(blockedHost);
      list.insert(0, blockedHost);
      if (list.length > 8) list.removeRange(8, list.length);
    }
    state = state.copyWith(
      tabs: state.tabs
          .map(
            (t) => t.id == tabId
                ? t.copyWith(blockedCount: t.blockedCount + 1)
                : t,
          )
          .toList(),
    );
  }

  /// HTTPS-only upgrade applied by the request policy.
  /// Drops the global recent-blocked list ( called on Private/Tor
  /// burn so domains from those scopes cannot linger in standard state).
  void clearRecentBlockedEvents() {
    if (state.recentBlockedEvents.isEmpty) return;
    state = state.copyWith(recentBlockedEvents: const []);
  }

  /// Standard Burn: session shield counters reset so Home visibly reflects
  /// the burned session instead of showing pre-burn totals.
  void resetShieldTotals() {
    state = state.copyWith(
      totalTrackersBlocked: 0,
      totalAdsBlocked: 0,
      dataSavedMb: 0,
      recentBlockedEvents: const [],
    );
  }

  void recordHttpsUpgrade() {
    state = state.copyWith(totalHttpsUpgraded: state.totalHttpsUpgraded + 1);
  }

  /// Estimated bytes per blocked request. Matches ShieldFilterEngine.bytesSavedEstimate on the native side.
  static const int shieldBytesPerBlockEstimate = 2048;

  void recordBlockedRequest({required String host, required String reason}) {
    final isTracker = reason == 'domain';
    final ev = BlockedEvent(
      domain: host.isEmpty ? 'unknown' : host,
      category: isTracker ? 'Tracker' : 'Ad',
      bytesSaved: shieldBytesPerBlockEstimate,
      time: DateTime.now(),
    );
    final events = [ev, ...state.recentBlockedEvents];
    if (events.length > 20) events.removeRange(20, events.length);
    state = state.copyWith(
      totalTrackersBlocked: state.totalTrackersBlocked + (isTracker ? 1 : 0),
      totalAdsBlocked: state.totalAdsBlocked + (isTracker ? 0 : 1),
      dataSavedMb: state.dataSavedMb + shieldBytesPerBlockEstimate / 1048576,
      recentBlockedEvents: events,
    );
  }

  void _navigateTab(String tabId, String url) {
    ThumbnailStore.noteAddress(
      tabId,
      url,
    ); // A new address drops captures still running for it
    _tabBlockedHosts.remove(tabId);
    final tabs = state.tabs.map((t) {
      if (t.id != tabId) return t;
      final updated = _tabFromUrl(id: t.id, url: url, kind: t.kind, base: t);
      return updated.copyWith(
        isLoading: true,
        isSlow: false,
        progress: 0.15,
        canGoBack: t.url != 'oxide://newtab' || t.canGoBack,
      );
    }).toList();
    state = state.copyWith(tabs: tabs);
    // A grouped tab's group is saved again, because its address changed.
    final moved = state.tabs.where((t) => t.id == tabId).toList();
    if (moved.isNotEmpty && moved.first.groupId != null) _saveGroups();
    // The bookmark flag is checked for the new address. Private and Tor tabs never store bookmarks.
    if (moved.isNotEmpty && !moved.first.isPrivate) {
      unawaited(_refreshBookmarked(tabId, url));
      _saveSessionTabs();
    }

    // Load progress and completion come from the native WebView (updateTabFromWebView).
    // Shield counts come from native 'blocked' events. Nothing is simulated here.
  }

  void setTabLoadingProgress(String tabId, double progress) {
    state = state.copyWith(
      tabs: state.tabs
          .map(
            (t) => t.id == tabId
                ? t.copyWith(
                    progress: progress,
                    isLoading: progress < 1.0,
                    isSlow: false,
                  )
                : t,
          )
          .toList(),
    );
  }

  /// Stores the site icon for a tab. The icon only shows while the
  /// tab is still on that host: the widget compares faviconHost with
  /// displayHost, which may carry a non-default port or IPv6 brackets
  /// (`example.com:8443`, `[::1]:8443`), while [pageHost] is the
  /// bare host. So when they name the same host, the display form is
  /// stored and the comparison holds on any port.
  void setTabFavicon(
    String tabId, {
    required String pageHost,
    required Uint8List png,
  }) {
    state = state.copyWith(
      tabs: state.tabs
          .map(
            (t) => t.id == tabId
                ? t.copyWith(
                    favicon: png,
                    faviconHost: _faviconHostFor(t.displayHost, pageHost),
                  )
                : t,
          )
          .toList(),
    );
  }

  /// The faviconHost to store for a tab showing [displayHost] when the
  /// icon belongs to [pageHost]: the display form when both name the same
  /// host (port/brackets/trailing dot/www. ignored), else [pageHost]
  /// unchanged (the icon then does not show, as before).
  static String _faviconHostFor(String displayHost, String pageHost) {
    final displayKey = FaviconStore.keyFor(displayHost);
    if (displayKey.isNotEmpty && displayKey == FaviconStore.keyFor(pageHost)) {
      return displayHost;
    }
    return pageHost;
  }

  void updateTabFromWebView(
    String tabId, {
    String? url,
    String? title,
    bool? isLoading,
    double? progress,
    bool? canGoBack,
    bool? canGoForward,
  }) {
    // About:blank is not an address. It changes neither the URL nor the address bar.
    // Internal new-tab addresses (incl. the mangled https://oxide://
    // form a parked session can report) are not page addresses.
    final String? addressUrl =
        (url != null && !isBlankPageUrl(url) && !url.contains('oxide://'))
        ? url
        : null;
    final addressChanged =
        addressUrl != null &&
        state.tabs.any((t) => t.id == tabId && t.url != addressUrl);
    state = state.copyWith(
      tabs: state.tabs.map((t) {
        if (t.id != tabId) return t;
        final nextUrl = addressUrl ?? t.url;
        // Host and path are replaced together from the new URL (never joined to the old ones).
        final parts = addressUrl == null ? null : urlDisplayParts(addressUrl);
        return t.copyWith(
          url: nextUrl,
          // The bookmark flag belongs to an address: an in-page
          // navigation to a new address clears it until the stored
          // bookmarks are re-checked below, so the star never claims
          // the new page is bookmarked because the old one was.
          isBookmarked: addressUrl != null && addressUrl != t.url
              ? false
              : t.isBookmarked,
          title: title ?? t.title,
          displayHost: parts?.host ?? t.displayHost,
          // Same host on a new port (or bracket form) keeps its
          // icon; a different host leaves faviconHost stale so it hides.
          faviconHost: parts == null
              ? t.faviconHost
              : _faviconHostFor(parts.host, t.faviconHost),
          displayPath: parts?.path ?? t.displayPath,
          isLoading: isLoading ?? t.isLoading,
          // A live page reporting activity is not asleep (a late event
          // racing the sleep close must not leave a stale badge).
          isSleeping: (isLoading == true || addressUrl != null)
              ? false
              : t.isSleeping,
          // Real activity (a URL, progress, or load state) ends the slow flag. Nothing ends it on a timer.
          isSlow: (isLoading != null || progress != null || addressUrl != null)
              ? false
              : t.isSlow,
          progress: progress ?? t.progress,
          canGoBack: canGoBack ?? t.canGoBack,
          canGoForward: canGoForward ?? t.canGoForward,
        );
      }).toList(),
    );
    if (isLoading == false) {
      final idx = state.tabs.indexWhere((x) => x.id == tabId);
      if (idx >= 0) {
        final t = state.tabs[idx];
        // An onion address reached in a standard tab is never written
        // to history, however it got there.
        if (!isOnionAddress(t.url)) {
          DataStore.addHistory(
            url: t.url,
            title: t.title,
            isPrivate: t.isPrivate,
            burnOnExit: burnOnExit,
          );
        }
        if (t.groupId != null) _saveGroups();
        if (t.kind == TabKind.standard) _saveSessionTabs();
      }
    }
    if (addressChanged) {
      final moved = state.tabs.where((x) => x.id == tabId).toList();
      if (moved.isNotEmpty && !moved.first.isPrivate) {
        unawaited(_refreshBookmarked(tabId, addressUrl));
      }
    }
  }

  /// Flips the bookmark flag and persists it. Returns false (and
  /// changes nothing) for a private/onion tab or a non-web page:
  /// those are never bookmarked to disk, so the star must not flip
  /// and callers must not toast "saved" for a bookmark that does
  /// not exist.
  bool toggleBookmark(String tabId) {
    TabModel? target;
    for (final t in state.tabs) {
      if (t.id == tabId) target = t;
    }
    if (target == null || target.isPrivate) return false;
    final url = target.url;
    if (!(url.startsWith('http://') || url.startsWith('https://')) ||
        isOnionAddress(url)) {
      return false;
    }
    state = state.copyWith(
      tabs: state.tabs
          .map(
            (t) =>
                t.id == tabId ? t.copyWith(isBookmarked: !t.isBookmarked) : t,
          )
          .toList(),
    );
    if (target.isBookmarked) {
      DataStore.removeBookmark(url);
    } else {
      DataStore.addBookmark(url: url, title: target.title);
    }
    return true;
  }

  void goHomeActive() {
    final tab = state.activeTab;
    if (tab == null) {
      // Home with no active tab opens a new tab of the current mode. The mode is standard
      // when no tabs are left at all. The new tab becomes tab #1 and is the active tab. No ghost Home with 0 tabs.
      createTab(
        kind: state.tabs.isEmpty ? TabKind.standard : state.tabSwitcherMode,
        url: 'oxide://newtab',
      );
      return;
    }
    final tabs = state.tabs.map((t) {
      if (t.id != tab.id) return t;
      // Going home keeps the tab in its container. It also keeps
      // its group, so Home does not silently ungroup the tab.
      return TabModel.newTab(
        id: t.id,
        kind: t.kind,
        containerSlot: t.containerSlot,
        spaceId: t.spaceId,
      ).copyWith(groupId: t.groupId, isPinned: t.isPinned);
    }).toList();
    state = state.copyWith(tabs: tabs);
    if (tab.groupId != null) _saveGroups();
    if (tab.kind == TabKind.standard) _saveSessionTabs();
    // Home does not load about:blank. the native page is released instead, so the old
    // content cannot stay visible under the next address (Home -> new URL -> old page).
  }

  Future<void> burnSession() async {
    state = state.copyWith(isBurning: true);
    await Future.delayed(const Duration(milliseconds: 900));
    // A startup load still in flight must not resurrect what this
    // burn wipes, and saves after the burn must not stay deferred behind it.
    _burnGeneration++;
    _groupsLoaded = true;
    _groupsSavePending = false;
    _forgetSavedQueued = false;
    _forgetSavedSince = null;
    _sessionLoaded = true;
    _sessionSavePending = false;
    _tabsEditedBeforeSessionLoad = false;
    // Wipe tabs and reset to a fresh standard new tab. Tab groups are wiped too.
    // The fresh tab lands in the Space the user is in, so Burn does
    // not silently drop Space filtering.
    unawaited(DataStore.saveTabGroups([]));
    final spaceId = state.activeSpaceId;
    _lastActiveTabBySpace.clear();
    final fresh = TabModel.newTab(
      id: _newId(),
      kind: TabKind.standard,
      spaceId: spaceId,
    );
    state = BrowserState(
      tabs: [fresh],
      activeStandardTabId: fresh.id,
      activePrivateTabId: null,
      activeOnionTabId: null,
      tabSwitcherMode: TabKind.standard,
      activeSpaceId: spaceId,
      isBurning: false,
      totalTrackersBlocked: 0,
      totalAdsBlocked: 0,
      totalHttpsUpgraded: 0,
      dataSavedMb: 0,
      timeSavedMin: 0,
      recentBlockedEvents: const [],
      speedDials: state.speedDials,
    );
    _tabBlockedHosts.clear();
    unawaited(DataStore.clearSessionTabs());
  }

  Future<void> _loadSessionTabs() async {
    final generation = _burnGeneration;
    final profileGeneration = _profileGeneration;
    ({bool burnOnExit, List<Map<String, dynamic>> tabs}) res;
    try {
      res = await DataStore.sessionTabs();
    } catch (_) {
      // Storage unavailable: fail closed. Deferred saves are dropped rather
      // than overwriting a session that could not be read.
      if (mounted &&
          generation == _burnGeneration &&
          profileGeneration == _profileGeneration) {
        _sessionLoaded = true;
        _sessionSavePending = false;
        _applySpaceResolution();
      }
      return;
    }
    if (!mounted ||
        generation != _burnGeneration ||
        profileGeneration != _profileGeneration) {
      return;
    }
    _sessionLoaded = true;
    if (!_burnOnExitPushed) {
      // The stored preference DataStore just used is the startup truth until
      // the shell pushes the setting (see [burnOnExit]).
      _burnOnExit = res.burnOnExit;
    }
    if (res.burnOnExit) {
      unawaited(DataStore.clearSessionTabs());
      _sessionSavePending = false;
      _applySpaceResolution();
      return;
    }
    // Validate each entry on its own. One corrupt record (wrong
    // types, an out-of-range container slot, a non-web address) skips only
    // that tab; the rest of the session still restores.
    final restored = <TabModel>[];
    String? restoredActiveId;
    for (final item in res.tabs) {
      if (restored.length >= 50) break;
      try {
        final url = item['url'];
        if (url is! String || url.isEmpty) continue;
        final isNewTab = url == 'oxide://newtab';
        if (!isNewTab) {
          final uri = Uri.tryParse(url);
          if (uri == null ||
              (uri.scheme != 'http' && uri.scheme != 'https') ||
              uri.host.isEmpty) {
            continue;
          }
        }
        final rawSlot = item['containerSlot'];
        final slot =
            rawSlot is num &&
                rawSlot.toInt() >= 0 &&
                rawSlot.toInt() < kContainerSlots
            ? rawSlot.toInt()
            : null;
        final rawTitle = item['title'];
        final title = rawTitle is String ? rawTitle : '';
        // Group membership is part of the session.
        final rawGroup = item['groupId'];
        final groupId = rawGroup is String && rawGroup.isNotEmpty
            ? rawGroup
            : null;
        // Space ownership is part of the session too, so two Spaces
        // on this profile stay separate across a restart. A malformed
        // id is treated as unassigned (claimed on resolution).
        final rawSpace = item['spaceId'];
        final spaceId = rawSpace is String && Spaces.isValidId(rawSpace)
            ? rawSpace
            : null;
        final pinned = item['pinned'] == true;
        // Sleeping restores only for a real web page that is not
        // pinned (pinned tabs never sleep); anything else is ignored.
        final sleeping = item['sleeping'] == true && !pinned && !isNewTab;
        // A corrupt or implausible timestamp is ignored (the tab then
        // counts as just used) rather than skipping the whole tab.
        final rawLastActive = item['lastActiveAt'];
        DateTime? lastActiveAt;
        if (rawLastActive is num) {
          final ms = rawLastActive.toInt();
          final earliest = DateTime(2000).millisecondsSinceEpoch;
          final latest = DateTime.now()
              .add(const Duration(days: 1))
              .millisecondsSinceEpoch;
          if (ms >= earliest && ms <= latest) {
            lastActiveAt = DateTime.fromMillisecondsSinceEpoch(ms);
          }
        }
        final id = _newId();
        final base = isNewTab
            ? TabModel.newTab(
                id: id,
                kind: TabKind.standard,
                containerSlot: slot,
              )
            : _tabFromUrl(id: id, url: url, kind: TabKind.standard).copyWith(
                title: title.isNotEmpty ? title : null,
                containerSlot: slot,
              );
        restored.add(
          base.copyWith(
            groupId: groupId,
            spaceId: spaceId,
            isPinned: pinned,
            isSleeping: sleeping,
            lastActiveAt: lastActiveAt,
          ),
        );
        if (item['active'] == true) restoredActiveId = id;
      } catch (_) {
        // Skipped: the other tabs still restore.
      }
    }
    if (restored.isEmpty) {
      if (_sessionSavePending) _saveSessionTabs();
      _sessionSavePending = false;
      _applySpaceResolution();
      return;
    }
    final untouched =
        !_tabsEditedBeforeSessionLoad &&
        state.tabs.length == 1 &&
        state.tabs.first.kind == TabKind.standard &&
        state.tabs.first.url == 'oxide://newtab';
    if (untouched) {
      state = state.copyWith(
        tabs: restored,
        activeStandardTabId: restoredActiveId ?? restored.first.id,
      );
    } else if (!_tabsEditedBeforeSessionLoad) {
      // Only private/onion tabs (or a mode change) happened meanwhile: the
      // initial blank standard tab gives way to the restored session, and
      // the private/onion tabs and mode are untouched.
      final kept = state.tabs
          .where(
            (t) =>
                !(t.kind == TabKind.standard &&
                    t.url == 'oxide://newtab' &&
                    t.id == state.activeStandardTabId),
          )
          .toList();
      state = state.copyWith(
        tabs: [...kept, ...restored],
        activeStandardTabId: restoredActiveId ?? restored.first.id,
      );
    } else {
      // Standard tabs were created/navigated/closed before the load
      // finished. Keep them (and their active tab) and merge the restored
      // tabs in, skipping a restored tab the user has already reopened
      // (same address, container and group, counted once each) instead of
      // discarding the whole stored session as the old guard did.
      // The pin is part of the signature: a restored pinned tab is never
      // silently merged into an unpinned copy reopened during startup.
      String signature(TabModel t) =>
          '${t.url}|${t.containerSlot ?? -1}|${t.groupId ?? ''}|${t.isPinned}|${t.isSleeping}|${t.spaceId ?? ''}';
      final alreadyOpen = state.standardTabs.map(signature).toList();
      final merged = [...state.tabs];
      String? firstAppendedId;
      for (final tab in restored) {
        final at = alreadyOpen.indexOf(signature(tab));
        if (at != -1) {
          alreadyOpen.removeAt(at);
          continue;
        }
        merged.add(tab);
        firstAppendedId ??= tab.id;
      }
      final activeStillOpen =
          state.activeStandardTabId != null &&
          merged.any((t) => t.id == state.activeStandardTabId);
      state = state.copyWith(
        tabs: merged,
        activeStandardTabId: activeStillOpen
            ? state.activeStandardTabId
            : (restoredActiveId != null &&
                      merged.any((t) => t.id == restoredActiveId)
                  ? restoredActiveId
                  : firstAppendedId),
        clearActiveStandard: !activeStillOpen && firstAppendedId == null,
      );
    }
    // Whichever restored tab landed in front is shown at startup, so
    // it wakes (and loads); the rest keep their sleeping flag.
    final frontId = state.activeStandardTabId;
    if (frontId != null &&
        state.tabs.any((t) => t.id == frontId && t.isSleeping)) {
      state = state.copyWith(
        tabs: [
          for (final t in state.tabs)
            t.id == frontId && t.isSleeping ? t.copyWith(isSleeping: false) : t,
        ],
      );
    }
    _tabsEditedBeforeSessionLoad = false;
    _sessionSavePending = false;
    // Drop saved-group duplicates of the tabs just restored; a
    // no-op until groups have loaded, in which case _loadGroups does it.
    _reconcileGroupsWithOpenTabs(persist: false);
    // Claim pre-Spaces tabs and land in the active Space (a no-op
    // until the Spaces load settles; that load re-applies it).
    _applySpaceResolution();
    _saveSessionTabs();
  }

  Future<bool> _saveSessionTabs() async {
    // Before the initial load settles, writing now could overwrite
    // the stored session before it is read (and burnOnExit may not have been
    // pushed yet). Defer; _loadSessionTabs merges and then flushes.
    if (!_sessionLoaded) {
      _sessionSavePending = true;
      _tabsEditedBeforeSessionLoad = true;
      return false;
    }
    if (burnOnExit) {
      return DataStore.clearSessionTabs();
    }
    final activeId = state.activeStandardTabId;
    final items = <Map<String, dynamic>>[
      for (final t
          in state.standardTabs.where((t) => !isOnionAddress(t.url)).take(50))
        {
          'url': t.url,
          'title': t.title,
          if (t.containerSlot != null) 'containerSlot': t.containerSlot,
          // Membership survives restart with the tab itself.
          if (t.groupId != null) 'groupId': t.groupId,
          // Space ownership survives restart with the tab itself.
          if (t.spaceId != null) 'spaceId': t.spaceId,
          if (t.isPinned) 'pinned': true,
          // A sleeping tab restores asleep, not loading at startup.
          if (t.isSleeping) 'sleeping': true,
          // Kept so the Inactive section (and auto-close) still know how
          // long a restored tab has gone unused.
          if (t.lastActiveAt != null)
            'lastActiveAt': t.lastActiveAt!.millisecondsSinceEpoch,
          if (t.id == activeId) 'active': true,
        },
    ];
    return DataStore.saveSessionTabs(items, burnOnExit: false);
  }

  /// Re-reads speed dials after a sync merge.
  Future<void> reloadSpeedDials() => _loadSpeedDials();

  Future<void> _loadSpeedDials() async {
    final profileGeneration = _profileGeneration;
    final dialsInitializedKey = _kSpeedDialsInitialized;
    final wasLoaded = _dialsLoaded;
    List<Map<String, dynamic>> items;
    bool initialized;
    try {
      items = await DataStore.speedDials();
      final prefs = await SharedPreferences.getInstance();
      initialized = prefs.getBool(dialsInitializedKey) ?? false;
    } catch (_) {
      // Keep the current dials when storage is unavailable. The load stays
      // unsettled, so edits keep being recorded for a later retry
      // (reloadSpeedDials) instead of overwriting an unread store.
      return;
    }
    if (!mounted || profileGeneration != _profileGeneration) return;
    // An entry that does not parse is skipped.
    // It does not discard the other dials. duplicate stored ids
    // (dials synced before the id fix may share `sync-<host>`) are re-keyed
    // deterministically instead of dropped: the first keeps the id, later
    // ones get `<id>-2`, `<id>-3`, …, skipping any id already in the list,
    // and the repaired list is persisted below.
    final dials = <SpeedDial>[];
    final seenIds = <String>{};
    final storedIds = <String>{
      for (final item in items)
        if (item['id'] is String) item['id'] as String,
    };
    var rekeyed = false;
    for (final item in items) {
      if (dials.length >= 100) break;
      try {
        var dial = SpeedDial.fromJson(item);
        if (!seenIds.add(dial.id)) {
          var n = 2;
          var candidate = '${dial.id}-$n';
          while (seenIds.contains(candidate) || storedIds.contains(candidate)) {
            candidate = '${dial.id}-${++n}';
          }
          dial = dial.copyWith(id: candidate);
          seenIds.add(candidate);
          rekeyed = true;
        }
        dials.add(dial);
      } catch (_) {
        // skipped
      }
    }
    _dialsLoaded = true;
    // A stored empty list is a real, empty grid once the flag says a
    // list was stored. Only a never-stored list gets the built-in defaults,
    // and they are persisted (with the flag) so deleting them all later
    // stays deleted. A stored list whose entries are all corrupt is treated
    // as initialized-but-empty, not silently replaced by defaults.
    var base = dials;
    var mustPersist = rekeyed; // Store the re-keyed ids
    if (items.isEmpty && !initialized) {
      base = [..._defaultSpeedDials];
      mustPersist = true;
    } else if (!initialized) {
      // Record the flag for a pre-existing stored list without rewriting it
      // (in particular, a list whose entries are all corrupt stays on disk).
      _markSpeedDialsInitialized();
    }
    if (!wasLoaded &&
        (_dialRemovedBeforeLoad.isNotEmpty ||
            _dialUpsertsBeforeLoad.isNotEmpty ||
            _dialPinsBeforeLoad.isNotEmpty)) {
      // Edits made before the load finished are applied on top of
      // the stored list instead of being overwritten by it (or overwriting
      // it, since their saves were deferred).
      base = base.where((d) => !_dialRemovedBeforeLoad.contains(d.id)).toList();
      for (final entry in _dialPinsBeforeLoad.entries) {
        base = base
            .map((d) => d.id == entry.key ? d.copyWith(pinned: entry.value) : d)
            .toList();
      }
      for (final dial in _dialUpsertsBeforeLoad.values) {
        final at = base.indexWhere((d) => d.id == dial.id);
        if (at == -1) {
          base.add(dial);
        } else {
          base[at] = dial;
        }
      }
      _dialRemovedBeforeLoad.clear();
      _dialUpsertsBeforeLoad.clear();
      _dialPinsBeforeLoad.clear();
      mustPersist = true;
    }
    state = state.copyWith(speedDials: _sortedDials(base));
    if (mustPersist) _persistSpeedDials();
  }

  /// Pinned dials come first. Relative order is kept inside each group.
  static List<SpeedDial> _sortedDials(List<SpeedDial> list) {
    return [...list.where((d) => d.pinned), ...list.where((d) => !d.pinned)];
  }

  Future<bool> _markSpeedDialsInitialized() {
    final key = _kSpeedDialsInitialized;
    return SharedPreferences.getInstance()
        .then((prefs) => prefs.setBool(key, true))
        .catchError((_) => false);
  }

  Future<bool> _persistSpeedDials() async {
    // Before the initial load settles, state may hold only the
    // built-in defaults plus early edits. The mutators record those edits;
    // _loadSpeedDials merges them and then persists the result.
    if (!_dialsLoaded) return false;
    final dials = state.speedDials.map((d) => d.toJson()).toList();
    // The flag goes first, so an empty list written after it is
    // never mistaken for "never stored" on the next launch.
    await _markSpeedDialsInitialized();
    return DataStore.saveSpeedDials(dials);
  }

  /// Persists the outgoing profile's session, groups and speed dials
  /// before a profile switch flips storage routing.
  Future<void> flushForProfileSwitch() async {
    await Future.wait<bool>([
      _saveSessionTabs(),
      _saveGroups(),
      _persistSpeedDials(),
    ]);
  }

  /// Swaps the in-memory standard session for the newly active
  /// profile's stored one. Private and onion tabs stay open; the
  /// outgoing standard tabs were already saved and their native
  /// sessions disposed by the switcher. Shield totals and recently
  /// closed start fresh for the new profile.
  Future<void> replaceStandardSessionForProfile() async {
    _profileGeneration++;
    _groupsLoaded = false;
    _groupsSavePending = false;
    _forgetSavedQueued = false;
    _forgetSavedSince = null;
    _dialsLoaded = false;
    _dialRemovedBeforeLoad.clear();
    _dialUpsertsBeforeLoad.clear();
    _dialPinsBeforeLoad.clear();
    _sessionLoaded = false;
    _sessionSavePending = false;
    _tabsEditedBeforeSessionLoad = false;
    _rememberActiveSpaceTab();
    // The incoming profile's active Space: the persisted choice when
    // it is bound here, else its first Space, else none (unfiltered).
    // The placeholder already belongs to it, so it cannot leak into
    // another Space while the session restores.
    final bound = _spacesForActiveProfile;
    final spaceId = bound.any((s) => s.id == _persistedSpaceId)
        ? _persistedSpaceId
        : bound.firstOrNull?.id;
    final kept = state.tabs.where((t) => t.kind != TabKind.standard).toList();
    final placeholder = TabModel.newTab(
      id: _newId(),
      kind: TabKind.standard,
      spaceId: spaceId,
    );
    state = BrowserState(
      tabs: [...kept, placeholder],
      activeStandardTabId: placeholder.id,
      activePrivateTabId: state.activePrivateTabId,
      activeOnionTabId: state.activeOnionTabId,
      tabSwitcherMode: TabKind.standard,
      activeSpaceId: spaceId,
      speedDials: _defaultSpeedDials,
    );
    _tabBlockedHosts.clear();
    await Future.wait<void>([
      _loadSpeedDials(),
      _loadGroups(),
      _loadSessionTabs(),
      _loadSpaces(),
    ]);
  }

  void addOrUpdateSpeedDial(SpeedDial dial) {
    if (!_dialsLoaded) {
      _dialUpsertsBeforeLoad[dial.id] = dial;
      _dialRemovedBeforeLoad.remove(dial.id);
      _dialPinsBeforeLoad.remove(dial.id);
    }
    final exists = state.speedDials.any((d) => d.id == dial.id);
    final next = exists
        ? state.speedDials.map((d) => d.id == dial.id ? dial : d).toList()
        : [...state.speedDials, dial];
    state = state.copyWith(speedDials: _sortedDials(next));
    _persistSpeedDials();
  }

  void removeSpeedDial(String id) {
    if (!_dialsLoaded) {
      _dialRemovedBeforeLoad.add(id);
      _dialUpsertsBeforeLoad.remove(id);
      _dialPinsBeforeLoad.remove(id);
    }
    state = state.copyWith(
      speedDials: state.speedDials.where((d) => d.id != id).toList(),
    );
    _persistSpeedDials();
  }

  /// Pin/Unpin: a pinned dial moves to the front of the grid.
  void togglePinSpeedDial(String id) {
    final next = state.speedDials
        .map((d) => d.id == id ? d.copyWith(pinned: !d.pinned) : d)
        .toList();
    if (!_dialsLoaded) {
      final toggled = next.where((d) => d.id == id).toList();
      if (toggled.isNotEmpty) {
        final upsert = _dialUpsertsBeforeLoad[id];
        if (upsert != null) {
          _dialUpsertsBeforeLoad[id] = upsert.copyWith(
            pinned: toggled.first.pinned,
          );
        } else {
          _dialPinsBeforeLoad[id] = toggled.first.pinned;
        }
      }
    }
    state = state.copyWith(speedDials: _sortedDials(next));
    _persistSpeedDials();
  }

  static TabModel _tabFromUrl({
    required String id,
    required String url,
    required TabKind kind,
    TabModel? base,
  }) {
    final parts = urlDisplayParts(url);
    final host = parts.host;
    final path = parts.path;
    final title = _titleForHost(host, url);
    final colors = _colorsForHost(host);
    // Per-page shield counter starts at zero; native 'blocked' events fill it.
    return TabModel(
      id: id,
      title: title,
      url: url,
      displayHost: host,
      displayPath: (host == 'oxide://newtab' || isBlankPageUrl(url))
          ? ''
          : (path == '' ? '/' : path),
      kind: kind,
      isLoading: false,
      progress: 1.0,
      canGoBack: base?.canGoBack ?? (url != 'oxide://newtab'),
      lastActiveAt: DateTime.now(),
      canGoForward: false,
      // The bookmark flag belongs to an address. A new address starts unbookmarked until checked.
      isBookmarked: base != null && base.url == url ? base.isBookmarked : false,
      containerSlot: kind == TabKind.standard ? base?.containerSlot : null,
      // A Space belongs to the tab, not the address: navigation keeps it.
      spaceId: kind == TabKind.standard ? base?.spaceId : null,
      // A pin belongs to the tab, not the address: navigation keeps it.
      isPinned: kind == TabKind.standard && (base?.isPinned ?? false),
      // The group, icon and counter of the tab are kept across navigation.
      groupId: base?.groupId,
      favicon: base?.favicon,
      faviconHost: _faviconHostFor(host, base?.faviconHost ?? ''),
      blockedCount: base?.blockedCount ?? 0,
      thumbColorA: colors.$1,
      thumbColorB: colors.$2,
    );
  }

  static String _titleForHost(String host, String url) {
    if (url.startsWith('oxide://newtab') ||
        host == 'oxide://newtab' ||
        isBlankPageUrl(url)) {
      return 'New Tab';
    }
    switch (host.replaceFirst('www.', '')) {
      case 'duckduckgo.com':
        return 'DuckDuckGo — Privacy, simplified.';
      case 'github.com':
        return 'GitHub: Let’s build from here';
      case 'wikipedia.org':
      case 'en.wikipedia.org':
        return 'Wikipedia, the free encyclopedia';
      case 'reddit.com':
        return 'Reddit — Dive into anything';
      case 'oxidebrowser.org':
        return 'Oxide Browser — Pure Privacy';
      case 'startpage.com':
        return 'Startpage — Private Search';
      case 'qwant.com':
        return 'Qwant — The search engine that respects your privacy';
      default:
        final name = host.replaceFirst('www.', '').split('.').first;
        if (name.isEmpty) return host;
        return '${name[0].toUpperCase()}${name.substring(1)}';
    }
  }

  static (Color, Color) _colorsForHost(String host) {
    final h = host.replaceFirst('www.', '');
    switch (h) {
      case 'duckduckgo.com':
        return (const Color(0xFF3A231B), const Color(0xFF1C1C1F));
      case 'github.com':
        return (const Color(0xFF1E232B), const Color(0xFF16181D));
      case 'wikipedia.org':
      case 'en.wikipedia.org':
        return (const Color(0xFF2A2A2A), const Color(0xFF1A1A1A));
      case 'reddit.com':
        return (const Color(0xFF3A1E14), const Color(0xFF1C1C1F));
      case 'oxidebrowser.org':
        return (const Color(0xFF3A1F14), const Color(0xFF1C1C1F));
      default:
        // Deterministic muted color from hash.
        final hash = h.hashCode.abs();
        final hue = (hash % 40) + 10.0; // warm-ish range
        final c = HSLColor.fromAHSL(1, hue, 0.25, 0.18).toColor();
        return (c, const Color(0xFF1C1C1F));
    }
  }
}
