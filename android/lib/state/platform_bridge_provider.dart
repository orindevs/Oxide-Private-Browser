import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/platform_service.dart';
import '../models/tab_model.dart';
import '../services/gecko_engine.dart';
import '../services/network_insights.dart';
import '../services/tracker_report.dart';
import 'browser_provider.dart';
import 'private_session.dart';
import 'settings_provider.dart';

/// Until this time, blocked domains are not recorded in standard-scope state
/// even if no private/onion tab is open any more. Native shield events are
/// delivered asynchronously, so an event from a just-closed or just-burned
/// private/onion tab can arrive after the tab is gone; without the grace
/// window it would be recorded as if it came from standard browsing.
DateTime? _suppressBlockedDomainsUntil;

/// Called when private/onion tabs close or burn, so late shield events from
/// them cannot leak their blocked domains into standard Home / shield stats.
void suppressBlockedDomainsBriefly() {
  _suppressBlockedDomainsUntil = DateTime.now().add(const Duration(seconds: 5));
}

bool get _blockedDomainsSuppressed {
  final until = _suppressBlockedDomainsUntil;
  return until != null && DateTime.now().isBefore(until);
}

/// Connects native shield events to browser stats.
/// Watched once by BrowserShell so the subscription lives for the app session.
final platformBridgeProvider = Provider<bool>((ref) {
  // While the Biometric Tab Lock holds, site-permission
  // prompts are refused at the service layer (PlatformService drops and
  // denies them) instead of being created under the lock and reappearing
  // after unlock. The widget gate remains as a second layer for prompts
  // queued before the lock engaged.
  PlatformService.instance.setPermissionPromptsHeld(
    ref.read(privateLockedProvider),
  );
  ref.listen<bool>(privateLockedProvider, (_, next) {
    PlatformService.instance.setPermissionPromptsHeld(next);
  });
  // A private/onion tab leaving the state arms the late-event grace window.
  ref.listen<BrowserState>(browserProvider, (previous, next) {
    final before = previous?.tabs.where((t) => t.kind.isPrivate).length ?? 0;
    final after = next.tabs.where((t) => t.kind.isPrivate).length;
    if (after < before) suppressBlockedDomainsBriefly();
  });
  final sub = PlatformService.instance.shieldEvents.listen((e) {
    if (e['type'] == 'blocked') {
      final host = '${e['host'] ?? ''}';
      final reason = '${e['reason'] ?? ''}';
      // The event names no tab, so while any private or onion tab is
      // open (or just closed) the domain may come from private browsing. It
      // is then not retained in global state at all — no recent-blocked list
      // entry, no standard-scope total — matching the daily report rule
      // below. Standard stats simply do not move during private browsing.
      final anyPrivate = ref
          .read(browserProvider)
          .tabs
          .any((t) => t.kind.isPrivate);
      final keepDomain = !anyPrivate && !_blockedDomainsSuppressed;
      if (keepDomain) {
        ref
            .read(browserProvider.notifier)
            .recordBlockedRequest(host: host, reason: reason);
      }
      // Domain names are kept for the daily report only while no private or onion tab is open.
      unawaited(
        TrackerReport.record(
          isTracker: reason == 'domain',
          host: host,
          keepDomain: keepDomain,
        ),
      );
    }
  }, onError: (_) {});
  ref.onDispose(sub.cancel);

  // Local network log + data meter + permission auto-revoke.
  // Host rows are recorded only for a standard, non-container tab that can
  // be named; private, onion, container and unknown tabs contribute at
  // most an anonymous meter count (blocked), never a host. A page load is
  // paired start->stop/error inside NetworkInsights, so a tab that was
  // refused at start records nothing when it ends.
  bool isRecordableTab(String tabId) {
    final tabs = ref.read(browserProvider).tabs.where((t) => t.id == tabId);
    if (tabs.isEmpty) return false;
    final tab = tabs.first;
    return !tab.isPrivate && tab.containerSlot == null;
  }

  final netSub = GeckoPageChannel.networkEvents.listen((e) {
    switch (e.type) {
      case 'start':
        if (e.url != null && isRecordableTab(e.tabId)) {
          NetworkInsights.notePageStart(e.tabId, e.url!);
        }
      case 'stop':
        unawaited(NetworkInsights.notePageEnd(e.tabId, ok: e.ok ?? false));
      case 'error':
        unawaited(
          NetworkInsights.notePageEnd(
            e.tabId,
            ok: false,
            errorCategory: e.category,
            url: e.url,
          ),
        );
      case 'https_only':
        if (e.url != null) {
          unawaited(
            NetworkInsights.noteHttpsOnlyBlock(
              e.url!,
              recordHost: isRecordableTab(e.tabId),
            ),
          );
        }
      case 'blocked':
        // Native names the owning tab kind when it can. Only an explicitly
        // standard tab (or a named standard tab, with no private tab open
        // or just closed) may contribute a host row.
        final kind = e.tabKind;
        final anyPrivate = ref
            .read(browserProvider)
            .tabs
            .any((t) => t.kind.isPrivate);
        final recordHost =
            !_blockedDomainsSuppressed &&
            (kind == 'standard' || kind == 'normal'
                ? e.tabId.isEmpty || isRecordableTab(e.tabId)
                : kind == null && !anyPrivate && isRecordableTab(e.tabId));
        unawaited(
          NetworkInsights.noteBlocked(
            blockedHost: e.blockedHost ?? '',
            recordHost: recordHost,
          ),
        );
    }
  }, onError: (_) {});
  ref.onDispose(netSub.cancel);

  // Auto-revoke sweep: on start-up and whenever the overrides change (a
  // new grant gets stamped; an expired one is removed through the settings
  // notifier so the native policy push follows). The write-back re-fires
  // this listener once, and the second sweep is a no-op. Guarded so a
  // burst of settings writes cannot queue overlapping sweeps.
  var sweeping = false;
  Future<void> sweep(String overridesJson) async {
    if (sweeping) return;
    sweeping = true;
    try {
      final next = await NetworkInsights.runRevokeSweep(overridesJson);
      if (next != null &&
          next != ref.read(settingsProvider).siteOverridesJson) {
        ref.read(settingsProvider.notifier).setSiteOverridesJson(next);
      }
    } catch (_) {
      // Revocation must never break browsing; the next change retries.
    } finally {
      sweeping = false;
    }
  }

  unawaited(sweep(ref.read(settingsProvider).siteOverridesJson));
  ref.listen<String>(
    settingsProvider.select((s) => s.siteOverridesJson),
    (_, next) => unawaited(sweep(next)),
  );
  return true;
});
