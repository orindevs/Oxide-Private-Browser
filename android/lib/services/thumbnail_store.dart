import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/tab_model.dart';
import 'webview_manager.dart';

/// Live tab previews for the tab switcher.
/// Previews are kept in memory only, for every tab kind. They are never written to disk
/// (resolved Q3 in MOTION_SPEC). A preview is dropped when its tab leaves the state, and
/// all of them are dropped on Burn.
/// Tab cards listen to [revision] and rebuild when a preview changes.
/// (deduplication): at most one capture runs per tab at a time. A request that
/// arrives while one is running does not start a second; it asks for one more pass after the
/// running one. Each extra pass needs a fresh request during the pass before it, so the final
/// request is never dropped. A result is written only if its tab was not removed or
/// cleared while the capture ran, and a burst never re-mints a token for a removed tab, so a
/// closed tab's preview is never re-added.
class ThumbnailStore {
  ThumbnailStore._();

  static final ValueNotifier<int> revision = ValueNotifier<int>(0);
  static final Map<String, Uint8List> _memory = {};

  /// The capture running for each tab, if any.
  static final Map<String, Future<void>> _running = {};

  /// Address the running burst for each tab is capturing.
  static final Map<String, String> _runningUrl = {};

  /// Tabs that asked for another pass while their capture was running.
  static final Set<String> _again = {};

  /// Bumped for a tab by [remove]/[clearAll]. A queued extra pass runs only when it was asked for in the
  /// tab's current epoch, i.e. after the last removal; a request from before a removal is dead.
  /// A request after a removal (the tab came back, e.g. undo-close) is in the new epoch and runs.
  static final Map<String, int> _epoch = {};
  static final Map<String, int> _againEpoch = {};

  static int _epochOf(String tabId) => _epoch[tabId] ?? 0;

  /// One identity per tab. [remove] and [clearAll] replace it, so a capture that started before them
  /// finds a different identity and writes nothing.
  static final Map<String, Object> _tokens = {};

  /// The address each tab's preview belongs to. A change of address drops the captures still running for that tab
  /// so a page that has since changed is never stored under the new address.
  static final Map<String, String> _addressOf = {};

  /// When each preview was captured, for freshness checks.
  /// A preview is only ever shown for the address it was captured at:
  /// [noteAddress] drops the bytes themselves on navigation, not just
  /// in-flight captures, so the grid/swipe/home cover can never show the
  /// previous page under the new title while a recapture is pending
  /// (or forever, when that recapture fails).
  static final Map<String, DateTime> _capturedAt = {};

  static bool has(String tabId) => _memory.containsKey(tabId);

  /// Test helper: seeds a cached preview without a live capture.
  @visibleForTesting
  static void seedForTest(String tabId, Uint8List bytes) {
    _memory[tabId] = bytes;
    _capturedAt[tabId] = DateTime.now();
    revision.value++;
  }

  static Uint8List? bytesFor(String tabId) => _memory[tabId];

  /// When [tabId]'s preview was captured, or null if there is none.
  static DateTime? capturedAt(String tabId) => _capturedAt[tabId];

  /// True when a preview exists and is younger than [maxAge]. Callers
  /// that crossfade into a live page (tab swipe, predictive back) use
  /// this to avoid presenting a long-stale frame as the current page;
  /// the tab grid still shows older previews rather than blank cards.
  static bool isFresh(
    String tabId, {
    Duration maxAge = const Duration(minutes: 10),
    DateTime? now,
  }) {
    final at = _capturedAt[tabId];
    if (at == null || !_memory.containsKey(tabId)) return false;
    return (now ?? DateTime.now()).difference(at) <= maxAge;
  }

  /// Captures the current viewport of [tab]. The new-tab page and unlaid-out views are skipped.
  static Future<void> capture(WebViewManager manager, TabModel tab) {
    if (tab.url == 'oxide://newtab') return Future<void>.value();
    // (grid crash fix): Private and onion pages are never captured. Their session is FLAG_SECURE
    // while the setting is on, and capturing a secured or detached session is the path that crashed the grid.
    // Their tiles show a matte card instead (tab_grid_screen.dart).
    if (tab.kind.isPrivate) return Future<void>.value();
    // A stale TabModel (the tab has since navigated) must not capture
    // whatever page is live now and file it under the old address/kind.
    final known = _addressOf[tab.id];
    if (known != null && known != tab.url) return Future<void>.value();
    _addressOf[tab.id] = tab.url;
    final running = _running[tab.id];
    if (running != null) {
      if (_runningUrl[tab.id] != tab.url) {
        // The running burst is for the previous page and will stop
        // without capturing this one; chain a fresh capture after it
        // instead of queueing an extra pass on the stale burst.
        return running.then((_) => capture(manager, tab));
      }
      _again.add(tab.id);
      _againEpoch[tab.id] = _epochOf(tab.id);
      return running;
    }
    final run = _burst(manager, tab);
    _running[tab.id] = run;
    _runningUrl[tab.id] = tab.url;
    return run;
  }

  static Future<void> _burst(WebViewManager manager, TabModel tab) async {
    try {
      while (true) {
        // Navigated since this burst was asked: the live page is no
        // longer the one [tab] describes (it may even be private now),
        // so no further pass may snapshot it under this tab model.
        if (_addressOf[tab.id] != tab.url) break;
        _again.remove(tab.id);
        _againEpoch.remove(tab.id);
        // The token is minted for this pass only, before the snapshot. If the tab is removed or cleared
        // while it runs, the token is gone and the result is discarded; the loop then stops, because
        // remove/clearAll also cancel any queued extra pass from before them (epoch check below).
        await _once(manager, tab, _tokenFor(tab.id));
        if (!_again.contains(tab.id)) break;
        if (_againEpoch[tab.id] != _epochOf(tab.id)) break;
      }
    } finally {
      _running.remove(tab.id);
      _runningUrl.remove(tab.id);
      _again.remove(tab.id);
      _againEpoch.remove(tab.id);
      _epoch.remove(tab.id);
    }
  }

  static Future<void> _once(
    WebViewManager manager,
    TabModel tab,
    Object token,
  ) async {
    final Map<String, dynamic>? r;
    try {
      r = await manager.snapshot(tab.id);
    } catch (e) {
      // A failed capture keeps the last preview. Only the error type is logged, never the page or its address.
      debugPrint('thumbnail capture failed: ${e.runtimeType}');
      return;
    }
    // The tab was removed, or the store was cleared, or its address changed, while the capture ran: keep nothing.
    if (!identical(_tokens[tab.id], token)) return;
    if (r == null || r['ok'] != true) return;
    // The native reply names the tab it was taken for. Any other tab's picture is refused.
    if (r['tabId'] != tab.id) return;
    final bytes = r['bytes'];
    if (bytes is! Uint8List) return;
    _memory[tab.id] = bytes;
    _capturedAt[tab.id] = DateTime.now();
    revision.value++;
  }

  static Object _tokenFor(String tabId) =>
      _tokens.putIfAbsent(tabId, () => Object());

  /// Called when a tab shows an address. A different address from the last one seen drops the
  /// captures still running for that tab. The same address keeps them.
  static void noteAddress(String tabId, String url) {
    if (_addressOf[tabId] == url) return;
    final had = _addressOf.containsKey(tabId);
    _addressOf[tabId] = url;
    if (had) {
      _tokens.remove(tabId);
      // The stored preview belongs to the previous page: drop it now,
      // not when the next capture lands.
      _capturedAt.remove(tabId);
      if (_memory.remove(tabId) != null) revision.value++;
    }
  }

  /// Forgets a tab's preview. Called when the tab leaves the state. Also cancels any extra capture pass
  /// queued before the removal, so the running burst cannot re-add the preview.
  static void remove(String tabId) {
    if (_running.containsKey(tabId)) _epoch[tabId] = _epochOf(tabId) + 1;
    _again.remove(tabId);
    _againEpoch.remove(tabId);
    _tokens.remove(tabId);
    _addressOf.remove(tabId);
    _capturedAt.remove(tabId);
    if (_memory.remove(tabId) != null) revision.value++;
  }

  /// Drops every preview (Burn). Captures still running write nothing, and queued extra passes are cancelled.
  static void clearAll() {
    for (final tabId in _running.keys) {
      _epoch[tabId] = _epochOf(tabId) + 1;
    }
    _again.clear();
    _againEpoch.clear();
    _tokens.clear();
    _addressOf.clear();
    _capturedAt.clear();
    if (_memory.isEmpty) return;
    _memory.clear();
    revision.value++;
  }
}
