import '../models/settings_model.dart';
import '../models/tab_group.dart';
import '../models/tab_model.dart';

/// Tab hygiene: duplicate detection and tab-tidy suggestions. Pure
/// logic over the tab list so it is unit-tested without the provider.
///
/// Duplicate rule mirrors `BrowserNotifier.closeDuplicateTabs` exactly
/// (same address, kind, container and Space; new-tab pages never
/// count; another Space's standard tabs are not duplicates of this
/// Space's) so a count shown in the UI is the count that will close.
/// The first tab of each set is kept; the rest are the duplicates.
List<TabModel> duplicateTabs(
  List<TabModel> tabs, {
  TabKind? kind,
  String? activeSpaceId,
}) {
  final seen = <String>{};
  final duplicates = <TabModel>[];
  for (final t in tabs) {
    if (kind != null && t.kind != kind) continue;
    if (t.kind == TabKind.standard &&
        activeSpaceId != null &&
        t.spaceId != activeSpaceId) {
      continue;
    }
    if (t.url == 'oxide://newtab') continue;
    final key =
        '${t.kind.name}|${t.containerSlot ?? -1}|${t.spaceId ?? ''}|${t.url}';
    if (!seen.add(key)) duplicates.add(t);
  }
  return duplicates;
}

/// One tidy suggestion: [tabs] (ungrouped standard web tabs) that
/// share a site and could become one group named [host].
class TidySuggestion {
  final String host;
  final List<TabModel> tabs;
  const TidySuggestion({required this.host, required this.tabs});

  /// Group name for this suggestion (group names cap at 24 chars).
  String get groupName => sanitizeGroupName(host);
}

/// Sites with at least [minTabs] ungrouped standard tabs in the active
/// Space, largest first. Private/Tor tabs, pinned tabs, grouped tabs,
/// new-tab pages and non-web addresses are never suggested: grouping
/// is a standard-tab concept and pinned tabs stay in front.
List<TidySuggestion> tidySuggestions(
  List<TabModel> tabs, {
  String? activeSpaceId,
  int minTabs = 3,
}) {
  final byHost = <String, List<TabModel>>{};
  for (final t in tabs) {
    if (t.kind != TabKind.standard || t.groupId != null || t.isPinned) {
      continue;
    }
    if (activeSpaceId != null && t.spaceId != activeSpaceId) continue;
    final uri = Uri.tryParse(t.url);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.host.toLowerCase().endsWith('.onion')) {
      continue;
    }
    var host = uri.host.toLowerCase();
    if (host.startsWith('www.')) host = host.substring(4);
    byHost.putIfAbsent(host, () => []).add(t);
  }
  final suggestions = [
    for (final entry in byHost.entries)
      if (entry.value.length >= minTabs)
        TidySuggestion(host: entry.key, tabs: entry.value),
  ];
  suggestions.sort((a, b) {
    final byCount = b.tabs.length.compareTo(a.tabs.length);
    return byCount != 0 ? byCount : a.host.compareTo(b.host);
  });
  return suggestions;
}

/// Inactive-section threshold for a Settings choice; null = off.
Duration? inactiveThresholdFor(InactiveTabsAfter v) => switch (v) {
  InactiveTabsAfter.never => null,
  InactiveTabsAfter.after7Days => const Duration(days: 7),
  InactiveTabsAfter.after21Days => const Duration(days: 21),
  InactiveTabsAfter.after30Days => const Duration(days: 30),
};

/// Days a tab has been unused, for the Inactive items review list.
int unusedDays(TabModel tab, DateTime now) {
  final last = tab.lastActiveAt;
  if (last == null) return 0;
  final days = now.difference(last).inDays;
  return days < 0 ? 0 : days;
}

/// How long a standard tab may go unused before it sleeps, for a
/// Settings choice; null = sleeping tabs off (the default).
Duration? sleepAfterFor(SleepTabsAfter v) => switch (v) {
  SleepTabsAfter.never => null,
  SleepTabsAfter.after30Minutes => const Duration(minutes: 30),
  SleepTabsAfter.after1Hour => const Duration(hours: 1),
  SleepTabsAfter.after6Hours => const Duration(hours: 6),
  SleepTabsAfter.after24Hours => const Duration(hours: 24),
};

/// Whether [tab] may sleep right now, ignoring how long it has been
/// unused (the manual "Sleep now" rule; the timer adds the age check in
/// [sleepDueTabs]). Conservative by design: only a background standard
/// tab showing a real web page. The tab in front, pinned, Private and
/// Tor tabs never sleep; neither does a tab still loading (its load
/// would be thrown away), a new-tab/internal page (nothing to free),
/// an onion address in a standard tab, or a tab already asleep.
/// There is no media/download/form signal on the Dart side yet, so a
/// background tab playing audio or holding unsent form text can still
/// be slept by the timer — that is why the feature is opt-in and the
/// shortest timer is 30 minutes.
bool canSleepTab(TabModel tab, {required bool isActive}) {
  if (tab.kind != TabKind.standard || isActive) return false;
  if (tab.isPinned || tab.isLoading || tab.isSleeping) return false;
  final uri = Uri.tryParse(tab.url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.host.toLowerCase().endsWith('.onion')) {
    return false;
  }
  return true;
}

/// Tabs due to sleep under [after]: sleepable (see [canSleepTab]) and
/// last in front at least [after] ago. A tab with no recorded
/// [TabModel.lastActiveAt] is never due — unknown age is not old age.
/// [activeId] is the standard tab in front; [alsoVisibleIds] covers
/// any other tab on screen (the split-view secondary pane).
List<TabModel> sleepDueTabs(
  List<TabModel> tabs, {
  required String? activeId,
  required DateTime now,
  required Duration after,
  Set<String> alsoVisibleIds = const {},
}) => [
  for (final t in tabs)
    if (canSleepTab(
          t,
          isActive: t.id == activeId || alsoVisibleIds.contains(t.id),
        ) &&
        t.lastActiveAt != null &&
        now.difference(t.lastActiveAt!) >= after)
      t,
];
