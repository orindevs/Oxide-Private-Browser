// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/tab_model.dart';
import '../services/data_store.dart';
import '../services/favicon_store.dart';
import '../services/gecko_engine.dart';
import '../services/network_insights.dart';
import '../services/platform_service.dart';
import '../services/sync_service.dart';
import '../services/profiles.dart';
import '../services/thumbnail_store.dart';
import '../services/tracker_report.dart';
import 'browser_provider.dart';
import 'login_provider.dart';
import 'settings_provider.dart';
import 'site_shield_provider.dart';
import 'split_view.dart';
import 'webview_provider.dart';

/// The active profile id, for UI that must rebuild on a switch (Home).
final activeProfileIdProvider = StateProvider<String>(
  (ref) => Profiles.cachedActiveId ?? Profiles.defaultId,
);

/// True while a profile switch is running; switch UI disables itself.
final profileSwitchingProvider = StateProvider<bool>((ref) => false);

final profileSwitcherProvider = Provider<ProfileSwitcher>(
  (ref) => ProfileSwitcher(ref),
);

/// One quiesced profile-switch transaction.
///
/// Storage routing follows the global active profile, so the switch
/// flushes the outgoing profile first, closes its standard tab
/// sessions, flips routing, then loads the incoming profile's
/// settings, tabs, groups, speed dials, shield exceptions and site
/// icons. Private and onion tabs stay open. The outgoing tabs
/// restore from their saved session on switch-back.
class ProfileSwitcher {
  ProfileSwitcher(this._ref);

  final Ref _ref;
  bool _busy = false;

  bool get busy => _busy;

  Future<bool> switchTo(String targetId) async {
    if (_busy) return false;
    final currentId = Profiles.cachedActiveId ?? Profiles.defaultId;
    if (targetId == currentId) return true;
    _busy = true;
    var flipped = false;
    var keepFrozen = false;
    Profiles.switchInFlight = true;
    _ref.read(profileSwitchingProvider.notifier).state = true;
    try {
      final browser = _ref.read(browserProvider.notifier);
      final settings = _ref.read(settingsProvider.notifier);
      final outgoingSettings = _ref.read(settingsProvider);
      final outgoingStandardIds = _ref
          .read(browserProvider)
          .tabs
          .where((t) => t.kind == TabKind.standard)
          .map((t) => t.id)
          .toList();

      // Flush everything that writes under the outgoing namespace.
      await browser.flushForProfileSwitch();
      await settings.flushWrites();
      await FaviconStore.load();
      await TrackerReport.flush();
      await NetworkInsights.flush();

      // Split view and per-tab UI state belong to outgoing tabs.
      _ref.read(splitViewProvider.notifier).close();
      await GeckoPageChannel.clearSecondary();
      _ref.read(articleTabsProvider.notifier).state = const {};
      _ref.read(loginSaveRequestProvider.notifier).state = null;

      // Close the outgoing standard sessions. Their tabs are saved;
      // background audio from them stops, like an app restart.
      final pages = _ref.read(webViewManagerProvider);
      await Future.wait([
        for (final id in outgoingStandardIds) pages.disposeTabNow(id),
      ]);
      for (final id in outgoingStandardIds) {
        ThumbnailStore.remove(id);
      }

      final ok = await Profiles.switchTo(targetId);
      flipped = ok;
      if (!ok) {
        // Routing never flipped: outgoing state is still in memory and
        // its tabs reload from their addresses when shown again.
        return false;
      }

      await settings.reloadForProfile(seedIfAbsent: outgoingSettings);
      // Phase-1 encrypted local store: the incoming profile's legacy
      // history/bookmarks migrate now that it is active (settings
      // migrated inside the reload above). Failure is non-fatal and
      // retries on the next launch/switch.
      // Not awaited: migration must never hold a profile switch hostage
      // to the platform channel; DataStore's per-key locks serialise it
      // against the incoming profile's writes.
      unawaited(DataStore.migrateProtectedStores());
      await browser.replaceStandardSessionForProfile();

      final hosts = await DataStore.siteShieldOff();
      _ref.read(siteShieldOffProvider.notifier).state = Set<String>.of(hosts);
      pages.setShieldOffHosts(Set<String>.of(hosts));
      await PlatformService.instance.replaceSiteShield(hosts);

      // Synced/received tab lists belong to the profile that synced.
      _ref.read(syncedTabsProvider.notifier).state = const [];
      final inboxKey = SyncService.inboxKey;
      try {
        final prefs = await SharedPreferences.getInstance();
        _ref.read(sentTabsInboxProvider.notifier).state =
            await SyncService.decodeInbox(prefs, inboxKey);
      } catch (_) {
        _ref.read(sentTabsInboxProvider.notifier).state = const [];
      }

      await FaviconStore.reloadForProfile();
      await NetworkInsights.reloadForProfile();
      _ref.read(activeProfileIdProvider.notifier).state = targetId;
      return true;
    } catch (_) {
      // A failure after routing flipped must not leave the outgoing
      // profile's in-memory data writing into the new profile: switch
      // routing back and reload the outgoing profile. If even that
      // fails, keep switchInFlight set so sync/backup stay stopped
      // until the app restarts into a consistent profile.
      if (flipped) {
        try {
          final back = await Profiles.switchTo(currentId);
          if (!back) throw StateError('rollback switch failed');
          await _ref.read(settingsProvider.notifier).reloadForProfile();
          await _ref
              .read(browserProvider.notifier)
              .replaceStandardSessionForProfile();
          _ref.read(activeProfileIdProvider.notifier).state = currentId;
        } catch (_) {
          keepFrozen = true;
          return false;
        }
      }
      return false;
    } finally {
      _busy = false;
      if (!keepFrozen) Profiles.switchInFlight = false;
      _ref.read(profileSwitchingProvider.notifier).state = false;
    }
  }
}
