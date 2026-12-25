// Mode-scoped Burn. The active tab decides the scope:
// PRIVATE tab -> closes only privateTab tabs, wipes PRIVATE session data.
// TOR (onion) -> closes only onion tabs, then asks Tor for a new circuit (NEWNYM).
// STANDARD -> closes only standard tabs, clears the default web storage and the standard history,
// then opens a fresh standard Home.
// No scope touches another scope's tabs, in BrowserProvider or in TabManager (native).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/settings_model.dart';
import '../models/tab_model.dart';
import '../services/app_language.dart';
import '../services/data_store.dart';
import '../services/network_insights.dart';
import '../services/platform_service.dart';
import '../services/tracker_report.dart';
import '../services/thumbnail_store.dart';
import '../state/browser_provider.dart';
import '../state/notice_provider.dart';
import '../state/platform_bridge_provider.dart';
import '../state/private_session.dart';
import '../state/tor_provider.dart';
import '../state/webview_provider.dart';

enum BurnScope { standard, private, tor }

/// Real stages of a Burn, reported as each step actually runs (never faked
/// ahead of the work) so the progress sheet can show honest progress.
enum BurnStage {
  closingTabs,
  clearingSiteData,
  clearingHistory,
  rotatingCircuit,
  done,
  failed,
}

/// Progress snapshot for the burn sheet / feedback toast.
class BurnProgress {
  const BurnProgress(
    this.stage, {
    this.tabsClosed = 0,
    this.historyEntries = 0,
    this.errors = const [],
    this.range = BurnRange.everything,
  });
  final BurnStage stage;
  final int tabsClosed;
  final int historyEntries;

  /// History range this Burn removes (standard scope only).
  final BurnRange range;

  /// Native error tags on failure (e.g. `legacy_timeout`), surfaced in the
  /// sheet and notice instead of being discarded.
  final List<String> errors;

  /// Determinate fraction for the progress bar, by stage.
  double get fraction => switch (stage) {
    BurnStage.closingTabs => 0.25,
    BurnStage.clearingSiteData => 0.55,
    BurnStage.clearingHistory => 0.8,
    BurnStage.rotatingCircuit => 0.8,
    BurnStage.done => 1.0,
    BurnStage.failed => 1.0,
  };

  String get label => switch (stage) {
    BurnStage.closingTabs => 'Closing tabs…',
    BurnStage.clearingSiteData => 'Clearing cookies, cache & site data…',
    BurnStage.clearingHistory => 'Clearing history & traces…',
    BurnStage.rotatingCircuit => 'Rotating Tor circuit…',
    BurnStage.done => 'Burned.',
    BurnStage.failed => 'Burn did not finish.',
  };
}

/// Summary toast with real counts, so Burn visibly did something even from
/// Home with a single tab (where the screen otherwise looks unchanged).
String burnSummaryFor(BurnScope scope, BurnProgress p) {
  final tabs = p.tabsClosed == 1 ? '1 tab'.tr : '{0} tabs'.trf([p.tabsClosed]);
  return switch (scope) {
    BurnScope.standard =>
      p.range.isEverything
          ? (p.historyEntries == 1
                ? 'Burned {0} · {1} history entry, cookies & cache cleared.'
                      .trf([tabs, p.historyEntries])
                : 'Burned {0} · {1} history entries, cookies & cache cleared.'
                      .trf([tabs, p.historyEntries]))
          : (p.historyEntries == 1
                ? 'Burned {0} · {1} history entry ({2}), cookies & cache cleared.'
                      .trf([tabs, p.historyEntries, p.range.label.tr])
                : 'Burned {0} · {1} history entries ({2}), cookies & cache cleared.'
                      .trf([tabs, p.historyEntries, p.range.label.tr])),
    BurnScope.private => 'Burned {0} · private data wiped.'.trf([tabs]),
    BurnScope.tor => 'Burned {0} · Tor data wiped, new circuit.'.trf([tabs]),
  };
}

/// How many stored history rows [range] removes at [now]. Rows carry an
/// 'at' epoch-ms stamp; a row with no readable stamp reads as 0 and so
/// stays outside every limited range, matching
/// DataStore.clearHistory(since:) which removes rows at or after the
/// cutoff. Everything counts every row.
int burnHistoryInRangeCount(
  List<Map<String, dynamic>> rows,
  BurnRange range,
  DateTime now,
) {
  final cutoff = range.since(now)?.millisecondsSinceEpoch;
  if (cutoff == null) return rows.length;
  var n = 0;
  for (final e in rows) {
    final at = e['at'];
    final ms = at is num ? at.toInt() : int.tryParse('${at ?? ''}') ?? 0;
    if (ms >= cutoff) n++;
  }
  return n;
}

/// Confirmation body for a Burn, shared by the Shield popover and the
/// launcher shortcut so both state the same scope and range. The range
/// limits standard history only; cookies/cache/site data are always
/// cleared whole (Gecko cannot age them) and the copy says so.
String burnConfirmBody(BurnScope scope, BurnRange range) => switch (scope) {
  BurnScope.private =>
    'This closes all Private tabs and wipes their private storage. It cannot be undone.'
        .tr,
  BurnScope.tor =>
    'This closes all Tor tabs, wipes their Tor storage and asks Tor for a new circuit. It cannot be undone.'
        .tr,
  BurnScope.standard =>
    range.isEverything
        ? 'This closes all standard tabs and wipes all history, cookies, cache and site data. It cannot be undone.'
              .tr
        : 'This closes all standard tabs and wipes history from {0}, plus all cookies, cache and site data. Older history stays. It cannot be undone.'
              .trf([range.label.tr.toLowerCase()]),
};

/// The scope for a tab kind.
BurnScope burnScopeFor(TabKind kind) => switch (kind) {
  TabKind.standard => BurnScope.standard,
  TabKind.privateTab => BurnScope.private,
  TabKind.onion => BurnScope.tor,
};

/// The tab kind a scope closes (one kind only).
TabKind burnTabKindFor(BurnScope scope) => switch (scope) {
  BurnScope.standard => TabKind.standard,
  BurnScope.private => TabKind.privateTab,
  BurnScope.tor => TabKind.onion,
};

/// The toast after a scoped Burn. The strings are fixed by the spec.
String burnToastFor(BurnScope scope) => switch (scope) {
  BurnScope.private => 'Burned all Private tabs.',
  BurnScope.tor => 'Burned all Tor tabs & circuit.',
  BurnScope.standard => 'Burned standard browsing session.',
};

/// Sanitized native error tags from a burn reply's `errors` list. Only
/// tag-shaped strings survive (they are class names / fixed tags native
/// side, never addresses), capped so a notice stays readable.
List<String> burnErrorTags(Object? raw) {
  if (raw is! List) return const [];
  final tags = <String>[];
  for (final e in raw) {
    if (e is String &&
        RegExp(r'^[a-z0-9_]+(:[A-Za-z0-9_]+)?$').hasMatch(e) &&
        !tags.contains(e)) {
      tags.add(e);
      if (tags.length >= 4) break;
    }
  }
  return tags;
}

/// Failure notice for [scope], with the native error tags appended when
/// known so a stuck Burn says why instead of only that it failed.
String burnFailureNotice(BurnScope scope, List<String> errors) {
  final base = switch (scope) {
    BurnScope.private => 'Burn did not finish. Private data may not be wiped.',
    BurnScope.tor =>
      'Burn did not finish. Tor data or circuit may not be wiped.',
    BurnScope.standard =>
      'Burn did not finish. Browsing data may not be wiped.',
  };
  return errors.isEmpty ? base : '$base (${errors.join(', ')})';
}

/// The scope from the browser state. The active tab decides. With no active tab, the switcher mode decides.
BurnScope burnScopeForState(BrowserState state) {
  final active = state.activeTab;
  if (active != null) return burnScopeFor(active.kind);
  // The fallback follows the switcher mode exactly — Tor mode with
  // no onion tab burns Tor scope, never Private.
  return burnScopeFor(state.tabSwitcherMode);
}

/// Runs one scoped Burn. Only the tabs of [scope] are closed and only their pages are released.
/// The close of a PRIVATE or TOR tab wipes its own session context natively (TabManager.close).
/// Returns true only when every native step reported success. On
/// failure a notice is shown here and false is returned, so callers must not
/// show the success toast ([burnToastFor]) — they should check the result.
/// For the standard scope, history is cleared only after the storage wipe
/// succeeds, so a failed wipe never leaves the visible trace removed while
/// web storage survives.
/// New Tor identity without stop/start churn: open the fresh onion tab
/// FIRST, then burn only the old onion tabs and rotate circuits. Closing
/// the last onion tab first made the shell stop Tor, and the fresh tab
/// then raced a Tor restart that could stick at Connecting 100%.
Future<bool> runNewTorIdentity(WidgetRef ref) async {
  final browser = ref.read(browserProvider.notifier);
  final oldIds = [
    for (final t in ref.read(browserProvider).tabs)
      if (t.kind == TabKind.onion) t.id,
  ];
  browser.createTab(kind: TabKind.onion);
  suppressBlockedDomainsBriefly();
  browser.clearRecentBlockedEvents();
  for (final id in oldIds) {
    browser.closeTab(id, remember: false);
  }
  final pages = ref.read(webViewManagerProvider);
  final closes = await Future.wait([
    for (final id in oldIds) pages.disposeTabNow(id),
  ]);
  for (final id in oldIds) {
    ThumbnailStore.remove(id);
  }
  var ok = closes.every((c) => c);
  // Diagnostic logs are a browsing trace too (mixed-scope buffer,
  // redacted but retained): a new identity clears them.
  try {
    final r = await PlatformService.instance.clearDebugLogs();
    if (r['ok'] != true) ok = false;
  } catch (_) {
    ok = false;
  }
  ok = await ref.read(torProvider.notifier).newCircuit() && ok;
  if (!ref
      .read(browserProvider)
      .tabs
      .any((t) => t.kind == TabKind.privateTab)) {
    ref.read(privateLockedProvider.notifier).state = false;
  }
  if (!ok) {
    ref.read(noticeProvider.notifier).state =
        'New identity did not finish. Tor data or circuit may not be wiped.';
  }
  return ok;
}

/// [range] limits standard history (and recently-closed tabs) only;
/// private/Tor session data and standard cookies/cache/site data are
/// always wiped whole. The cutoff is taken once, at Burn start, so the
/// count, the history clear and the recently-closed clear all agree.
Future<bool> runBurnScope(
  WidgetRef ref,
  BurnScope scope, {
  void Function(BurnProgress)? onProgress,
  BurnRange range = BurnRange.everything,
}) async {
  final browser = ref.read(browserProvider.notifier);
  final pages = ref.read(webViewManagerProvider);
  final burnNow = DateTime.now();
  final since = scope == BurnScope.standard ? range.since(burnNow) : null;
  var historyEntries = 0;
  if (scope == BurnScope.standard) {
    try {
      historyEntries = burnHistoryInRangeCount(
        await DataStore.history(),
        range,
        burnNow,
      );
    } catch (_) {}
  }
  var closedCount = 0;
  var burnErrors = const <String>[];
  void report(BurnStage stage) => onProgress?.call(
    BurnProgress(
      stage,
      tabsClosed: closedCount,
      historyEntries: historyEntries,
      errors: burnErrors,
      range: range,
    ),
  );
  // Burn is unchanged by Spaces: a standard Burn closes every
  // standard tab in the profile, across all Spaces.
  final closed = browser.closeTabsOfKind(
    burnTabKindFor(scope),
    allSpaces: true,
  );
  closedCount = closed.length;
  report(BurnStage.closingTabs);
  if (scope != BurnScope.standard) {
    // Late shield events from the burned tabs must not record their blocked
    // domains in standard-scope state.
    suppressBlockedDomainsBriefly();
    // Events recorded before suppression may include this scope's domains.
    browser.clearRecentBlockedEvents();
  }
  // Sessions are dead before any scope wipe runs, so nothing can write data
  // back after the wipe reports success.
  final closes = await Future.wait([
    for (final id in closed) pages.disposeTabNow(id),
  ]);
  for (final id in closed) {
    ThumbnailStore.remove(id);
  }
  var ok = closes.every((c) => c);
  switch (scope) {
    case BurnScope.private:
      // Private shortcuts are stored on disk; burning private tabs
      // removes them too instead of leaving them for the next session.
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('private_speed_dials_v1');
      } catch (_) {
        ok = false;
      }
      // The lock covers onion tabs too. Burning only the private
      // tabs must not unlock onion tabs that remain open.
      if (!ref.read(browserProvider).tabs.any((t) => t.kind == TabKind.onion)) {
        ref.read(privateLockedProvider.notifier).state = false;
      }
      break;
    case BurnScope.tor:
      report(BurnStage.rotatingCircuit);
      ok = await ref.read(torProvider.notifier).newCircuit() && ok;
      // Symmetric to: clear the lock only when no private tabs
      // remain for it to protect.
      if (!ref
          .read(browserProvider)
          .tabs
          .any((t) => t.kind == TabKind.privateTab)) {
        ref.read(privateLockedProvider.notifier).state = false;
      }
      break;
    case BurnScope.standard:
      // Storage first, then history. Bookmarks, settings and other scopes are not touched.
      report(BurnStage.clearingSiteData);
      Map<String, dynamic> r;
      try {
        // Native bounds itself at 15 s; 20 s here only fires when the
        // channel reply is lost, so the sheet fails instead of hanging.
        r = await PlatformService.instance.burnStandard().timeout(
          const Duration(seconds: 20),
        );
      } catch (_) {
        r = const {
          'ok': false,
          'errors': ['timeout'],
        };
      }
      burnErrors = burnErrorTags(r['errors']);
      if (r['ok'] == true) {
        report(BurnStage.clearingHistory);
        // Every result is checked: a failed clear must not report success.
        // Recently-closed and archived tabs are session traces too — they
        // survived Burn before, which made it look like nothing burned.
        // History and recently-closed follow the chosen range; archived
        // tabs, tracker/network traces and shield totals have no ranged
        // clear, so they are always cleared whole (Settings and the
        // Shield confirmation say so).
        ok = await DataStore.clearHistory(since: since) && ok;
        browser.forgetClosedTabs(since: since);
        ok = await DataStore.clearArchivedTabs() && ok;
        browser.resetShieldTotals();
        // Tracker-report domains and the network-insights host log are
        // browsing traces too; a standard Burn clears them as well.
        ok = await TrackerReport.clear() && ok;
        try {
          await NetworkInsights.clearLog();
          await NetworkInsights.clearMeter();
        } catch (_) {
          ok = false;
        }
      } else {
        ok = false;
      }
      if (ref.read(browserProvider).standardTabs.isEmpty) {
        browser.createTab(kind: TabKind.standard);
      }
      break;
  }
  // Diagnostic logs are a browsing trace too: the buffer mixes
  // scopes (private/Tor lines are memory-only, standard lines are
  // persisted), so every Burn clears it rather than leaving the
  // burned scope's lines behind. A failed clear fails the Burn.
  try {
    final r = await PlatformService.instance.clearDebugLogs();
    if (r['ok'] != true) ok = false;
  } catch (_) {
    ok = false;
  }
  report(ok ? BurnStage.done : BurnStage.failed);
  if (!ok) {
    ref.read(noticeProvider.notifier).state = burnFailureNotice(
      scope,
      burnErrors,
    );
  }
  return ok;
}
