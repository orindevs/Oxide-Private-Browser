import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/settings_json.dart';
import '../state/browser_provider.dart';
import '../state/settings_provider.dart';
import 'data_store.dart';
import 'local_store_crypto.dart';
import 'host_classification.dart';
import 'platform_service.dart';
import 'profiles.dart';
import 'sync_engine.dart';

/// Open tabs reported by other devices. Shown in Settings only; never merged into local tabs.
final syncedTabsProvider = StateProvider<List<Map<String, dynamic>>>(
  (ref) => const [],
);

/// Tabs other devices sent to this one (send-to-device), newest first.
/// Persisted in SharedPreferences (`sent_tabs_inbox_v1`, cap 50) and
/// hydrated by [SyncService.refreshSentTabsInbox] / each sync round.
final sentTabsInboxProvider = StateProvider<List<Map<String, dynamic>>>(
  (ref) => const [],
);

/// Result of one Sync now round, for the status line in Settings.
class SyncOutcome {
  final bool ok;
  final int peers;
  final int bookmarksAdded;
  final int speedDialsAdded;
  final int readingAdded;
  final int shieldExceptionsAdded;
  final int historyAdded;

  /// Send-to-device tabs newly received this round (after id dedupe).
  final int sentReceived;
  final bool settingsApplied;
  final String? reason;

  /// Devices that answered but could not be authenticated (another phrase). They were skipped.
  final int peersRejected;

  /// False when nearby discovery could not start on this device.
  final bool discoveryOk;

  /// True when a failure happened after some merges had been applied
  /// (rollback was attempted; counts describe what was applied before it).
  final bool partial;

  const SyncOutcome({
    required this.ok,
    this.peers = 0,
    this.bookmarksAdded = 0,
    this.speedDialsAdded = 0,
    this.readingAdded = 0,
    this.shieldExceptionsAdded = 0,
    this.historyAdded = 0,
    this.sentReceived = 0,
    this.settingsApplied = false,
    this.reason,
    this.peersRejected = 0,
    this.discoveryOk = true,
    this.partial = false,
  });

  factory SyncOutcome.failed(String reason) =>
      SyncOutcome(ok: false, reason: reason);
}

/// Runs one Sync now round: sends this device's chosen data, receives the other devices'
/// data over Wi-Fi, and merges it. Only the switches that are on are used.
class SyncService {
  SyncService._();

  /// Rounds are serialised, so two Sync now taps (or a tap while
  /// a round is still merging) can never interleave read-modify-writes.
  static Future<void> _tail = Future<void>.value();

  // Sync acts on the active profile only: its switches, queued sent
  // tabs and received inbox live in that profile's namespace. The seen
  // ids stay global so a tab received in one profile is never
  // re-delivered into another.
  static String get pendingKey => Profiles.keyFor(
    'sent_tabs_pending_v1',
    profileId: Profiles.cachedActiveId,
  );
  static const String seenKey = 'sent_tabs_seen_v1';
  static String get inboxKey =>
      Profiles.keyFor('sent_tabs_inbox_v1', profileId: Profiles.cachedActiveId);
  static String get typesKey =>
      Profiles.keyFor('sync_types_v1', profileId: Profiles.cachedActiveId);
  static const int maxInbox = 50;
  static const int maxSeen = 200;
  static String get _sendDefaultedKey => Profiles.keyFor(
    'sync_send_to_device_defaulted_v1',
    profileId: Profiles.cachedActiveId,
  );

  /// The sync types in force. Send-to-device is default-on, so an install
  /// whose stored type list predates it (non-empty, no marker yet) gets it
  /// switched on once; after that the stored list is authoritative, so
  /// turning it off in Settings sticks. An all-off list is left alone.
  static Future<Set<String>> effectiveTypes(SharedPreferences prefs) async {
    final stored = prefs.getStringList(typesKey);
    final types = SyncTypes.fromPrefs(stored);
    if (stored != null && !prefs.containsKey(_sendDefaultedKey)) {
      // Mark on first sight of any stored list (even one already
      // containing send-to-device), so a later deliberate switch-off
      // is never mistaken for a pre-feature list and switched back on.
      await prefs.setBool(_sendDefaultedKey, true);
      if (stored.isNotEmpty && !types.contains(SyncTypes.sendToDevice)) {
        return {...types, SyncTypes.sendToDevice};
      }
    }
    return types;
  }

  static Future<List<Map<String, dynamic>>> _decodeRows(
    SharedPreferences prefs,
    String key,
    int cap,
  ) async {
    try {
      final raw = await LocalStoreCrypto.readPlain(prefs, key);
      if (raw == null) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return SyncEngine.sanitiseSentTabs(
        decoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList(),
        DateTime.now().millisecondsSinceEpoch,
        cap: cap,
      );
    } catch (_) {
      return [];
    }
  }

  static Future<List<String>> _decodeSeen(SharedPreferences prefs) async {
    try {
      final raw = await LocalStoreCrypto.readPlain(prefs, seenKey);
      if (raw == null) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<String>()
          .where((id) => id.isNotEmpty && id.length <= 64)
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Queues this tab for the next successful sync round. Returns false
  /// when the URL can never be sent (non-web.onion, embedded
  /// credentials) — callers only offer it on standard web tabs, so this
  /// is a backstop. The queue holds [SyncEngine.maxSentTabs]; queueing
  /// past that drops the oldest unsent tab.
  static Future<bool> queueSentTab(
    String url,
    String title, {
    String from = 'Oxide Android',
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final rng = Random.secure();
    final id =
        '${now.toRadixString(36)}-'
        '${List.generate(4, (_) => rng.nextInt(1 << 30).toRadixString(36)).join()}';
    final rows = SyncEngine.sanitiseSentTabs([
      {'id': id, 'url': url, 'title': title, 'at': now, 'from': from},
    ], now);
    if (rows.isEmpty) return false;
    final key = pendingKey;
    final prefs = await SharedPreferences.getInstance();
    final pending = await _decodeRows(prefs, key, SyncEngine.maxSentTabs)
      ..add(rows.single);
    final trimmed = pending.length > SyncEngine.maxSentTabs
        ? pending.sublist(pending.length - SyncEngine.maxSentTabs)
        : pending;
    return LocalStoreCrypto.writePlain(prefs, key, jsonEncode(trimmed));
  }

  /// Decodes the received-tabs inbox stored under [key].
  static Future<List<Map<String, dynamic>>> decodeInbox(
    SharedPreferences prefs,
    String key,
  ) => _decodeRows(prefs, key, maxInbox);

  /// Loads the persisted received-tabs inbox into [sentTabsInboxProvider].
  static Future<void> refreshSentTabsInbox(WidgetRef ref) async {
    final notifier = ref.read(sentTabsInboxProvider.notifier);
    final key = inboxKey;
    try {
      final prefs = await SharedPreferences.getInstance();
      notifier.state = await _decodeRows(prefs, key, maxInbox);
    } catch (_) {
      // Keep whatever is shown; the next sync round re-reads storage.
    }
  }

  static Future<SyncOutcome> run(WidgetRef ref) {
    try {
      return _enqueue(ref);
    } catch (_) {
      // Even a disposed ref at call time becomes an outcome, not a throw.
      return Future<SyncOutcome>.value(SyncOutcome.failed('failed'));
    }
  }

  static Future<SyncOutcome> _enqueue(WidgetRef ref) {
    // Capture the notifiers and snapshots synchronously, before any
    // await. The widget (and its WidgetRef) may be disposed during the long
    // native round; the notifiers belong to the provider container and stay
    // valid, so nothing below touches `ref` again.
    final settingsNotifier = ref.read(settingsProvider.notifier);
    final browserNotifier = ref.read(browserProvider.notifier);
    final syncedTabsNotifier = ref.read(syncedTabsProvider.notifier);
    final sentInboxNotifier = ref.read(sentTabsInboxProvider.notifier);
    final settingsJson = ref.read(settingsProvider).toJson();
    // Pin the round to the profile it started in: a switch mid-round
    // aborts instead of sending/merging the other profile's data.
    final profileId = Profiles.cachedActiveId ?? Profiles.defaultId;
    // Private and onion tabs never leave the device.
    final tabs = ref
        .read(browserProvider)
        .tabs
        .where((t) => !t.isPrivate && !isOnionUrlString(t.url))
        .map((t) => <String, dynamic>{'url': t.url, 'title': t.title})
        .toList();

    final result = _tail.then(
      (_) => _run(
        settingsNotifier: settingsNotifier,
        browserNotifier: browserNotifier,
        syncedTabsNotifier: syncedTabsNotifier,
        sentInboxNotifier: sentInboxNotifier,
        settingsJson: settingsJson,
        tabs: tabs,
        profileId: profileId,
      ),
    );
    // Keep the queue alive whatever this round does; errors become outcomes.
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  static Future<SyncOutcome> _run({
    required SettingsNotifier settingsNotifier,
    required BrowserNotifier browserNotifier,
    required StateController<List<Map<String, dynamic>>> syncedTabsNotifier,
    required StateController<List<Map<String, dynamic>>> sentInboxNotifier,
    required Map<String, dynamic> settingsJson,
    required List<Map<String, dynamic>> tabs,
    required String profileId,
  }) async {
    bool profileChanged() =>
        Profiles.switchInFlight ||
        (Profiles.cachedActiveId ?? Profiles.defaultId) != profileId;
    var bookmarksAdded = 0;
    var dialsAdded = 0;
    var readingAdded = 0;
    var shieldAdded = 0;
    var historyAdded = 0;
    var sentReceived = 0;
    var settingsApplied = false;
    // Rollback bookkeeping.
    final addedBookmarkUrls = <String>[];
    final addedDialIds = <String>[];
    final addedReadingUrls = <String>[];
    final addedHistoryUrls = <String>[];
    Set<String>? shieldBefore;
    List<Map<String, dynamic>>? previousSyncedTabs;
    List<Map<String, dynamic>>? previousSentInbox;
    String? sentInboxBefore;
    String? sentSeenBefore;
    Map<String, dynamic>? settingsBefore;
    var settingsAtBefore = 0;

    try {
      if (profileChanged()) return SyncOutcome.failed('profile_switched');
      final prefs = await SharedPreferences.getInstance();
      final types = await effectiveTypes(prefs);
      if (types.isEmpty) return SyncOutcome.failed('no_types');

      // Queued send-to-device tabs ride this payload (the engine gates
      // them on the type switch); they are cleared below only after a
      // successful round with at least one peer.
      final pendingSent = await _decodeRows(
        prefs,
        pendingKey,
        SyncEngine.maxSentTabs,
      );
      final payload = SyncEngine.buildPayload(
        types: types,
        bookmarks: await DataStore.bookmarks(),
        speedDials: await DataStore.speedDials(),
        readingList: [
          for (final r in await DataStore.readingList())
            {...r.toJson()}..remove('article'),
        ],
        shieldExceptions: (await DataStore.siteShieldOff()).toList(),
        history: await DataStore.history(),
        settings: settingsJson,
        settingsAt: await settingsNotifier.localChangedAt(),
        tabs: tabs,
        sentTabs: pendingSent,
        now: DateTime.now().millisecondsSinceEpoch,
        profile: (await Profiles.active()).name,
      );
      if (profileChanged()) return SyncOutcome.failed('profile_switched');

      final res = await PlatformService.instance.syncNow(payload);
      if (res['ok'] != true) {
        return SyncOutcome.failed((res['reason'] ?? 'failed').toString());
      }

      final rawPayloads = res['payloads'];
      final raws =
          (rawPayloads is List
                  ? rawPayloads.whereType<String>().toList()
                  : const <String>[])
              .take(32)
              .toList();

      // (no writes): parse and plan every peer against an evolving
      // in-memory copy, so multi-peer merges dedupe across peers, only the
      // newest settings are applied once, and a bad peer cannot leave a
      // half-applied round behind.
      var localBookmarks = await DataStore.bookmarks();
      var localDials = await DataStore.speedDials();
      var localReading = [
        for (final r in await DataStore.readingList()) r.toJson(),
      ];
      var localShield = await DataStore.siteShieldOff();
      var localHistory = await DataStore.history();
      var localSettingsAt = await settingsNotifier.localChangedAt();
      settingsAtBefore = localSettingsAt;
      final bookmarksToAdd = <Map<String, dynamic>>[];
      final dialsToAdd = <Map<String, dynamic>>[];
      final readingToAdd = <Map<String, dynamic>>[];
      final shieldToAdd = <String>[];
      final historyToAdd = <Map<String, dynamic>>[];
      Map<String, dynamic>? settingsToApply;
      var settingsAtToApply = localSettingsAt;
      final sentToAdd = <Map<String, dynamic>>[];
      final sentIdsThisRound = <String>{};
      final allTabs = <Map<String, dynamic>>[];
      final seenTabUrls = <Object?>{};
      var sawTabs = false;

      // Aggregate per-round caps: the per-peer caps in SyncEngine do
      // not bound 32 peers merging into one store (32k shield
      // exceptions, ~160k bookmarks). One peer's worth per round is
      // the ceiling; excess from later peers is truncated.
      List<T> capped<T>(List<T> rows, int already, int cap) =>
          rows.take(cap - already < 0 ? 0 : cap - already).toList();

      for (final raw in raws) {
        final peer = SyncEngine.parse(raw);
        if (peer == null) continue;
        final rawPlan = SyncEngine.plan(
          peer: peer,
          localTypes: types,
          localBookmarks: localBookmarks,
          localSpeedDials: localDials,
          localSettingsAt: localSettingsAt,
          localReadingList: localReading,
          localShieldExceptions: localShield,
          localHistory: localHistory,
        );
        final plan = SyncPlan(
          bookmarks: capped(
            rawPlan.bookmarks,
            bookmarksToAdd.length,
            SyncEngine.maxItems,
          ),
          speedDials: capped(
            rawPlan.speedDials,
            dialsToAdd.length,
            SyncEngine.maxItems,
          ),
          settings: rawPlan.settings,
          settingsAt: rawPlan.settingsAt,
          tabs: rawPlan.tabs,
          readingList: capped(
            rawPlan.readingList,
            readingToAdd.length,
            SyncEngine.maxReadingSync,
          ),
          shieldExceptions: capped(
            rawPlan.shieldExceptions,
            shieldToAdd.length,
            SyncEngine.maxShieldHosts,
          ),
          history: capped(
            rawPlan.history,
            historyToAdd.length,
            SyncEngine.maxHistorySync,
          ),
          sentTabs: capped(rawPlan.sentTabs, sentToAdd.length, maxInbox),
        );
        if (plan.bookmarks.isNotEmpty) {
          bookmarksToAdd.addAll(plan.bookmarks);
          localBookmarks = [...localBookmarks, ...plan.bookmarks];
        }
        if (plan.speedDials.isNotEmpty) {
          dialsToAdd.addAll(plan.speedDials);
          localDials = [...localDials, ...plan.speedDials];
        }
        if (plan.settings != null) {
          settingsToApply = plan.settings;
          settingsAtToApply = plan.settingsAt;
          localSettingsAt = plan.settingsAt;
        }
        if (plan.readingList.isNotEmpty) {
          readingToAdd.addAll(plan.readingList);
          localReading = [...localReading, ...plan.readingList];
        }
        if (plan.shieldExceptions.isNotEmpty) {
          shieldToAdd.addAll(plan.shieldExceptions);
          localShield = {...localShield, ...plan.shieldExceptions};
        }
        if (plan.history.isNotEmpty) {
          historyToAdd.addAll(plan.history);
          localHistory = [...localHistory, ...plan.history];
        }
        for (final s in plan.sentTabs) {
          if (sentIdsThisRound.add(s['id'] as String)) sentToAdd.add(s);
        }
        if (plan.tabs != null) {
          // Accumulate tabs from every peer (deduped by URL), instead
          // of the last peer overwriting the rest.
          sawTabs = true;
          for (final t in plan.tabs!) {
            if (allTabs.length >= 200) break;
            if (seenTabUrls.add(t['url'])) allTabs.add(t);
          }
        }
      }

      if (profileChanged()) return SyncOutcome.failed('profile_switched');
      // Re-check before every apply write: DataStore keys follow the
      // active profile at call time, so a switch completing mid-apply
      // must abort (and roll back) instead of merging peer data into
      // the new profile. Each write captures its key synchronously
      // once started, so checking immediately before the call is
      // enough to pin that write to this round's profile.
      void ensureProfile() {
        if (profileChanged()) throw StateError('profile_switched');
      }

      // (apply): bookmarks (atomic in DataStore), then dials, then the
      // synced-tabs list, settings last. Any throw lands in the catch below,
      // which rolls back what it can and reports a partial outcome.
      ensureProfile();
      if (bookmarksToAdd.isNotEmpty) {
        bookmarksAdded = await DataStore.mergeBookmarks(bookmarksToAdd);
        // Only roll back URLs this round provably added: if fewer were added
        // than planned, some already existed (e.g. added by the user meanwhile)
        // and must not be deleted.
        if (bookmarksAdded == bookmarksToAdd.length) {
          addedBookmarkUrls.addAll(
            bookmarksToAdd.map((b) => b['url']).whereType<String>(),
          );
        }
      }
      ensureProfile();
      if (dialsToAdd.isNotEmpty) {
        // The merge itself (URL dedupe + id re-key against the
        // freshest list) runs inside DataStore's lock, so a dial edited
        // since phase 1 is never clobbered by a stale snapshot.
        final merged = await DataStore.mergeSpeedDials(dialsToAdd);
        dialsAdded = merged.added;
        addedDialIds.addAll(merged.addedIds);
        if (merged.added > 0) await browserNotifier.reloadSpeedDials();
      }
      ensureProfile();
      if (readingToAdd.isNotEmpty) {
        final merged = await DataStore.mergeReadingBackup(readingToAdd);
        readingAdded = merged.added;
        if (merged.added == readingToAdd.length) {
          addedReadingUrls.addAll(
            readingToAdd.map((r) => r['url']).whereType<String>(),
          );
        }
      }
      ensureProfile();
      if (historyToAdd.isNotEmpty) {
        final merged = await DataStore.mergeHistoryBackup(historyToAdd);
        historyAdded = merged.added;
        if (merged.added == historyToAdd.length) {
          addedHistoryUrls.addAll(
            historyToAdd.map((h) => h['url']).whereType<String>(),
          );
        }
      }
      ensureProfile();
      if (shieldToAdd.isNotEmpty) {
        shieldBefore = await DataStore.siteShieldOff();
        final union = {...shieldBefore, ...shieldToAdd};
        if (await DataStore.saveSiteShieldOff(union)) {
          shieldAdded = union.length - shieldBefore.length;
          await PlatformService.instance.replaceSiteShield(union);
        } else {
          shieldBefore = null;
        }
      }
      ensureProfile();
      if (sawTabs) {
        previousSyncedTabs = syncedTabsNotifier.state;
        syncedTabsNotifier.state = allTabs;
      }
      ensureProfile();
      if (settingsToApply != null) {
        settingsBefore = settingsJson;
        // Mark before applying: applySynced can throw after changing state.
        settingsApplied = true;
        await settingsNotifier.applySynced(settingsToApply, settingsAtToApply);
      }

      ensureProfile();
      if (sentToAdd.isNotEmpty) {
        // Dedupe by id against every round before this one, persist the
        // inbox (newest first, cap 50) and the seen ids (cap 200).
        sentInboxBefore = prefs.getString(inboxKey);
        sentSeenBefore = prefs.getString(seenKey);
        final seen = await _decodeSeen(prefs);
        final fresh = sentToAdd.where((s) => !seen.contains(s['id'])).toList();
        if (fresh.isNotEmpty) {
          final inbox = [
            ...fresh,
            ...await _decodeRows(prefs, inboxKey, maxInbox),
          ]
            ..sort((a, b) => (b['at'] as int).compareTo(a['at'] as int));
          final trimmedInbox = inbox.take(maxInbox).toList();
          final newSeen = [...seen, ...fresh.map((s) => s['id'] as String)];
          await LocalStoreCrypto.writePlain(
            prefs,
            inboxKey,
            jsonEncode(trimmedInbox),
          );
          await LocalStoreCrypto.writePlain(
            prefs,
            seenKey,
            jsonEncode(
              newSeen.length > maxSeen
                  ? newSeen.sublist(newSeen.length - maxSeen)
                  : newSeen,
            ),
          );
          previousSentInbox = sentInboxNotifier.state;
          sentInboxNotifier.state = trimmedInbox;
          sentReceived = fresh.length;
        }
      } else {
        ensureProfile();
        // Keep the provider honest even when nothing new arrived.
        sentInboxNotifier.state = await _decodeRows(prefs, inboxKey, maxInbox);
      }

      final peersRaw = res['peers'];
      final peers = peersRaw is num && peersRaw.isFinite && peersRaw > 0
          ? peersRaw.toInt()
          : 0;
      if (peers >= 1 &&
          pendingSent.isNotEmpty &&
          types.contains(SyncTypes.sendToDevice) &&
          !profileChanged()) {
        // Delivered: drop exactly the ids this payload carried (a tab
        // queued during the round stays queued). Best-effort — if this
        // write fails the tabs resend next round and receivers dedupe.
        try {
          final sentIds = pendingSent.map((s) => s['id']).toSet();
          final remaining = (await _decodeRows(
            prefs,
            pendingKey,
            SyncEngine.maxSentTabs,
          )).where((s) => !sentIds.contains(s['id'])).toList();
          await LocalStoreCrypto.writePlain(
            prefs,
            pendingKey,
            jsonEncode(remaining),
          );
        } catch (_) {}
      }
      final rejectedRaw = res['peersRejected'];
      return SyncOutcome(
        ok: true,
        peers: peers,
        bookmarksAdded: bookmarksAdded,
        speedDialsAdded: dialsAdded,
        readingAdded: readingAdded,
        shieldExceptionsAdded: shieldAdded,
        historyAdded: historyAdded,
        sentReceived: sentReceived,
        settingsApplied: settingsApplied,
        peersRejected:
            rejectedRaw is num && rejectedRaw.isFinite && rejectedRaw > 0
            ? rejectedRaw.toInt()
            : 0,
        discoveryOk: res['discovery'] != 'failed',
      );
    } catch (_) {
      // Never throw to the caller (which would wedge its Sync button);
      // roll back best-effort and say plainly whether anything was applied.
      final appliedAnything =
          bookmarksAdded > 0 ||
          dialsAdded > 0 ||
          readingAdded > 0 ||
          shieldAdded > 0 ||
          historyAdded > 0 ||
          sentReceived > 0 ||
          settingsApplied ||
          previousSyncedTabs != null;
      // If the profile changed mid-round, DataStore/settings writes
      // would now land in the new profile: skip rollback writes rather
      // than corrupt it. The round reports partial, and what was
      // applied stays in the profile that synced.
      final rollbackSafe = !profileChanged();
      if (rollbackSafe && settingsApplied && settingsBefore != null) {
        try {
          // Dedicated restore path: applySynced now filters to the sync
          // allowlist, so rollback restores through its own entry point.
          await settingsNotifier.restoreSyncedSettings(
            settingsBefore,
            settingsAtBefore,
          );
        } catch (_) {}
      }
      if (rollbackSafe && addedDialIds.isNotEmpty) {
        try {
          // Locked removal, so a dial edited during rollback is not
          // clobbered by a stale whole-list snapshot.
          await DataStore.updateSpeedDials((items) {
            final before = items.length;
            items.removeWhere((d) => addedDialIds.contains(d['id']));
            return items.length != before;
          });
          await browserNotifier.reloadSpeedDials();
        } catch (_) {}
      }
      for (final url in (rollbackSafe ? addedReadingUrls : const <String>[])) {
        try {
          await DataStore.removeReadingItem(url);
        } catch (_) {}
      }
      if (rollbackSafe && addedHistoryUrls.isNotEmpty) {
        try {
          final rows = await DataStore.history();
          await DataStore.replaceBackupSection(
            'history',
            rows.where((h) => !addedHistoryUrls.contains(h['url'])).toList(),
          );
        } catch (_) {}
      }
      if (rollbackSafe && shieldBefore != null) {
        try {
          await DataStore.saveSiteShieldOff(shieldBefore);
          // Push the restored set to the live shield engine too, or
          // peer-added exceptions stay lowered until the next replace.
          await PlatformService.instance.replaceSiteShield(shieldBefore);
        } catch (_) {}
      }
      for (final url in (rollbackSafe ? addedBookmarkUrls : const <String>[])) {
        try {
          await DataStore.removeBookmark(url);
        } catch (_) {}
      }
      if (rollbackSafe && previousSyncedTabs != null) {
        try {
          syncedTabsNotifier.state = previousSyncedTabs;
        } catch (_) {}
      }
      if (rollbackSafe && previousSentInbox != null) {
        try {
          final prefs = await SharedPreferences.getInstance();
          if (sentInboxBefore == null) {
            await prefs.remove(inboxKey);
          } else {
            await prefs.setString(inboxKey, sentInboxBefore);
          }
          if (sentSeenBefore == null) {
            await prefs.remove(seenKey);
          } else {
            await prefs.setString(seenKey, sentSeenBefore);
          }
          sentInboxNotifier.state = previousSentInbox;
        } catch (_) {}
      }
      return SyncOutcome(
        ok: false,
        bookmarksAdded: bookmarksAdded,
        speedDialsAdded: dialsAdded,
        readingAdded: readingAdded,
        shieldExceptionsAdded: shieldAdded,
        historyAdded: historyAdded,
        sentReceived: sentReceived,
        settingsApplied: settingsApplied,
        reason: appliedAnything ? 'partial' : 'failed',
        partial: appliedAnything,
      );
    }
  }
}
