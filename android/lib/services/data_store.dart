// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/batch_b_models.dart';
import '../models/reading_item.dart';
import 'favicon_store.dart';
import 'host_classification.dart';
import 'local_store_crypto.dart';
import 'opensearch_discovery.dart';
import 'profiles.dart';
import 'sync_engine.dart';

/// Local-only persistence for history and bookmarks.
/// Nothing is written for private/onion tabs or when Burn Session on Exit is enabled.
/// History and bookmarks (and their `_bak` copies) are stored as
/// Keystore-encrypted envelopes; see LocalStoreCrypto for the
/// migration and fail-closed rules. Other lists here are phase-2.
class DataStore {
  DataStore._();

  // Profile-namespaced keys: the default profile keeps the original
  // unprefixed keys, so existing data is untouched; other profiles
  // read/write `profile_<id>__…` keys. Routing follows
  // Profiles.cachedActiveId, loaded at start-up before the first read.
  // Async methods capture their key first, so a profile switch landing
  // mid-call cannot redirect the write into the other namespace.
  static String get _kHistory =>
      Profiles.keyFor('history_v1', profileId: Profiles.cachedActiveId);
  static String get _kBookmarks =>
      Profiles.keyFor('bookmarks_v1', profileId: Profiles.cachedActiveId);
  static String get _kReadingList =>
      Profiles.keyFor('reading_list_v1', profileId: Profiles.cachedActiveId);
  static const int readingListLimit = 500;
  static String get _kSpeedDials =>
      Profiles.keyFor('speed_dials_v1', profileId: Profiles.cachedActiveId);
  static String get _kShieldOff =>
      Profiles.keyFor('site_shield_off_v1', profileId: Profiles.cachedActiveId);
  static String get _kTabGroups =>
      Profiles.keyFor('tab_groups_v1', profileId: Profiles.cachedActiveId);
  static String get _kSessionTabs =>
      Profiles.keyFor('session_tabs_v1', profileId: Profiles.cachedActiveId);
  static String get _kDownloadLibrary => Profiles.keyFor(
    'downloads_library_v1',
    profileId: Profiles.cachedActiveId,
  );
  static String get _kDownloadLive =>
      Profiles.keyFor('downloads_live_v1', profileId: Profiles.cachedActiveId);
  static String get _kArchivedTabs =>
      Profiles.keyFor('archived_tabs_v1', profileId: Profiles.cachedActiveId);
  static const int archivedTabsLimit = 500;
  static String get _kPageArchives =>
      Profiles.keyFor('page_archives_v1', profileId: Profiles.cachedActiveId);
  static const int pageArchivesLimit = 50;
  // Same key as SettingsNotifier (settings_provider.dart). Read here so groups never depend on load order.
  static String get _kBurnOnExitPref =>
      Profiles.keyFor('burn_on_exit', profileId: Profiles.cachedActiveId);
  static const int _historyLimit = 2000;

  /// Keys whose last read failed (storage error, or bad JSON with no usable backup). Ordinary
  /// writes to them are refused, so a failed read never leads to an overwrite. A full clear is the only exception
  /// (see [_write] force). A corrupt main value with a decodable backup is recovered from the backup instead
  /// so it never lands here.
  static final Set<String> _badKeys = <String>{};

  /// One queue per key. Each read-modify-write runs after the previous one for the same key.
  static final Map<String, Future<void>> _locks = <String, Future<void>>{};

  static String _backupKey(String key) => '${key}_bak';

  /// Number of keys with a write or read still queued. Zero when nothing is pending (used by tests).
  static int get pendingLockCount => _locks.length;

  static Future<T> _locked<T>(String key, Future<T> Function() action) {
    final previous = _locks[key];
    final run =
        (previous == null ? Future<void>.value() : previous.catchError((_) {}))
            .then((_) => action());
    // When the last queued action for this key finishes, its entry is removed, so the map holds only pending work.
    // A finished future is never chained onto again (its callbacks belong to whatever zone it ran in).
    late final Future<void> tail;
    tail = run.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_locks[key], tail)) _locks.remove(key);
    });
    _locks[key] = tail;
    return run;
  }

  /// Decodes a stored list, skipping individual non-map entries so one
  /// corrupt row cannot abort the whole restore. A non-list top
  /// level still throws, so the backup-recovery path applies.
  static List<Map<String, dynamic>> _decode(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      throw const FormatException('stored value is not a list');
    }
    return [
      for (final e in decoded)
        if (e is Map) e.cast<String, dynamic>(),
    ];
  }

  /// Decodes [raw], or returns null when it is missing or undecodable.
  static List<Map<String, dynamic>>? _tryDecode(String? raw) {
    if (raw == null) return null;
    try {
      return _decode(raw);
    } catch (_) {
      return null;
    }
  }

  /// Decodes a stored value for [key], decrypting a phase-1 envelope
  /// (history/bookmarks) first. Null when missing, undecodable, an
  /// envelope that does not decrypt, or plaintext under a migrated key.
  static Future<List<Map<String, dynamic>>?> _tryDecodeStored(
    SharedPreferences prefs,
    String key,
    String? raw,
  ) async {
    if (raw == null) return null;
    if (!LocalStoreCrypto.isProtectedKey(key)) return _tryDecode(raw);
    final plain = await LocalStoreCrypto.decodeStored(prefs, key, raw);
    return plain == null ? null : _tryDecode(plain);
  }

  /// Reads a key. [ok] is false on a storage error, or when the stored value is corrupt and the backup is too;
  /// then the key is marked bad (no ordinary write). When only the main value is corrupt, the backup's items are
  /// returned: the next write repairs the main key from them. Nothing is written back here, because
  /// this read may run outside the key's lock. A missing main value is simply empty: the backup is never used
  /// then, so a removed/cleared key cannot be resurrected from a leftover backup.
  static Future<({List<Map<String, dynamic>> items, bool ok})> _readChecked(
    String key,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      String? raw;
      try {
        raw = prefs.getString(key);
      } catch (_) {
        raw = ''; // stored under the wrong type: corrupt, same as undecodable JSON
      }
      if (raw == null) {
        _badKeys.remove(key);
        return (items: <Map<String, dynamic>>[], ok: true);
      }
      final items = await _tryDecodeStored(prefs, key, raw);
      if (items != null) {
        _badKeys.remove(key);
        return (items: items, ok: true);
      }
      String? backupRaw;
      try {
        backupRaw = prefs.getString(_backupKey(key));
      } catch (_) {
        backupRaw = null;
      }
      final recovered = await _tryDecodeStored(
        prefs,
        _backupKey(key),
        backupRaw,
      );
      if (recovered != null) {
        _badKeys.remove(key);
        return (items: recovered, ok: true);
      }
      _badKeys.add(key);
      return (items: <Map<String, dynamic>>[], ok: false);
    } catch (_) {
      _badKeys.add(key);
      return (items: <Map<String, dynamic>>[], ok: false);
    }
  }

  /// A stored `at` as milliseconds. Accepts numbers and numeric strings (untrusted import/sync rows);
  /// anything else is [fallback].
  static int _atOf(Map<String, dynamic> e, {int fallback = 0}) {
    final v = e['at'];
    if (v is num) return v.toInt();
    if (v is String) {
      return int.tryParse(v) ?? double.tryParse(v)?.toInt() ?? fallback;
    }
    return fallback;
  }

  static Future<List<Map<String, dynamic>>> _read(String key) async =>
      (await _readChecked(key)).items;

  /// Writes [items] to [key] and reports whether it persisted. Before an ordinary change, the current
  /// value is copied to the backup key, but only when the current value decodes (so a corrupt value never
  /// replaces a good backup). An erasing write ([force], [erase], or an empty [items]) never makes that copy:
  /// the backup key is deleted instead, so cleared data is not retained under it. Refused for a bad
  /// key unless [force] is set.
  static Future<bool> _write(
    String key,
    List<Map<String, dynamic>> items, {
    bool force = false,
    bool erase = false,
  }) => _locked(
    key,
    () => _writeUnlocked(key, items, force: force, erase: erase),
  );

  /// Deletes the backup key (and its migration marker). Call only under the key's lock.
  static Future<bool> _deleteBackupUnlocked(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final removed = await prefs.remove(_backupKey(key));
      final marker = await prefs.remove(
        LocalStoreCrypto.markerKey(_backupKey(key)),
      );
      return removed && marker;
    } catch (_) {
      return false;
    }
  }

  /// The write itself. Call only under the key's lock (see [_locked]); [_update] does this.
  ///
  /// Phase-1 protected keys (history/bookmarks) are written as
  /// Keystore envelopes. The envelope is produced and verified before
  /// anything in prefs is touched. When encryption is unavailable the
  /// write falls back to plaintext only while the key is still legacy
  /// (never migrated); once a key holds an envelope, a failed
  /// encryption refuses the write rather than downgrading it. An
  /// erasing write is the one exception: writing `[]` removes the data
  /// either way, so it proceeds and clears the migration marker. The
  /// backup copy is encrypted too, so migrating never leaves the
  /// previous value behind as plaintext under `_bak`.
  static Future<bool> _writeUnlocked(
    String key,
    List<Map<String, dynamic>> items, {
    bool force = false,
    bool erase = false,
  }) async {
    if (!force && _badKeys.contains(key)) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final protected = LocalStoreCrypto.isProtectedKey(key);
      String? current;
      try {
        current = prefs.getString(key);
      } catch (_) {
        current = ''; // wrong type stored: corrupt
      }
      final wasEncrypted =
          protected &&
          (LocalStoreCrypto.isEnvelope(current) ||
              await LocalStoreCrypto.isMigrated(prefs, key));

      // Decide the exact stored form before mutating prefs.
      var stored = jsonEncode(items);
      var clearMarker = false;
      if (protected) {
        final envelope = await LocalStoreCrypto.encryptVerified(key, stored);
        if (envelope != null) {
          stored = envelope;
        } else if (wasEncrypted && items.isNotEmpty) {
          return false; // never downgrade an encrypted key to plaintext
        } else if (wasEncrypted) {
          clearMarker = true; // erasing write: `[]` holds no data
        }
        // Otherwise legacy fallback: plaintext as before, migration
        // retries on a later write/launch.
      }

      var wipeBackup = force || erase || items.isEmpty;
      if (!wipeBackup) {
        if (current == null) {
          // No main value: any backup is a legacy orphan (e.g. left by an old clear) and must not linger.
          wipeBackup = true;
        } else if (await _tryDecodeStored(prefs, key, current) != null) {
          // No fresh backup, no write: the previous value must stay recoverable.
          var backupStored = current;
          if (protected && !LocalStoreCrypto.isEnvelope(current)) {
            final backupEnvelope = await LocalStoreCrypto.encryptVerified(
              _backupKey(key),
              current,
            );
            if (backupEnvelope != null) {
              backupStored = backupEnvelope;
            } else if (LocalStoreCrypto.isEnvelope(stored)) {
              // Main would migrate but the backup copy would stay
              // plaintext: refuse and retry whole on a later write.
              return false;
            }
          }
          if (!await prefs.setString(_backupKey(key), backupStored)) {
            return false;
          }
          if (LocalStoreCrypto.isEnvelope(backupStored)) {
            await prefs.setBool(
              LocalStoreCrypto.markerKey(_backupKey(key)),
              true,
            );
          }
        } else {
          // The main value is corrupt. Overwriting it is allowed only as a recovery from a decodable
          // backup, which is left untouched; with no usable backup the write is refused.
          String? backupRaw;
          try {
            backupRaw = prefs.getString(_backupKey(key));
          } catch (_) {
            backupRaw = null;
          }
          if (await _tryDecodeStored(prefs, _backupKey(key), backupRaw) ==
              null) {
            _badKeys.add(key);
            return false;
          }
        }
      }
      if (!await prefs.setString(key, stored)) return false;
      _badKeys.remove(key);
      if (wipeBackup && !await _deleteBackupUnlocked(key)) return false;
      if (protected && LocalStoreCrypto.isEnvelope(stored)) {
        if (!await prefs.setBool(LocalStoreCrypto.markerKey(key), true)) {
          return false;
        }
      } else if (clearMarker) {
        if (!await prefs.remove(LocalStoreCrypto.markerKey(key))) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// A read-modify-write under the key's lock. [change] returns true to write. Nothing is written when
  /// the read failed, so a bad read never overwrites stored data. With [erase], the backup key is deleted even
  /// when [change] removes nothing, so rows the user asked to erase cannot linger in a legacy backup.
  /// Reports whether the result persisted.
  static Future<bool> _update(
    String key,
    bool Function(List<Map<String, dynamic>> items) change, {
    bool erase = false,
  }) => _locked(key, () async {
    final read = await _readChecked(key);
    if (!read.ok) {
      if (erase) await _deleteBackupUnlocked(key);
      return false;
    }
    if (!change(read.items)) {
      return erase ? _deleteBackupUnlocked(key) : true;
    }
    // Already under the lock: do not take it again.
    return _writeUnlocked(key, read.items, erase: erase);
  });

  /// Persisted standard-tab session (never private/onion, and cleared when Burn on Exit is on).
  static Future<({bool burnOnExit, List<Map<String, dynamic>> tabs})>
  sessionTabs() async {
    final sessionKey = _kSessionTabs;
    final burnKey = _kBurnOnExitPref;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Audit fix: a missing key means the settings default (Burn on Exit off), as in the other reader below.
      final burn = prefs.getBool(burnKey) ?? false;
      if (burn) {
        await _write(
          sessionKey,
          [],
          force: true,
        ); // burn means erase what is stored, backup key included
        return (burnOnExit: true, tabs: <Map<String, dynamic>>[]);
      }
      final tabs = await _read(sessionKey);
      return (burnOnExit: false, tabs: tabs);
    } catch (_) {
      return (burnOnExit: true, tabs: <Map<String, dynamic>>[]);
    }
  }

  static Future<bool> saveSessionTabs(
    List<Map<String, dynamic>> tabs, {
    required bool burnOnExit,
  }) {
    if (burnOnExit) return clearSessionTabs();
    // Session restore is for standard tabs: an onion address a standard
    // tab was redirected to must not persist here either.
    final kept = [
      for (final t in tabs)
        if (!isOnionUrlString('${t['url'] ?? ''}')) t,
    ];
    return _write(_kSessionTabs, kept);
  }

  static Future<bool> clearSessionTabs() =>
      _write(_kSessionTabs, [], force: true);

  /// Completed downloads, kept across restarts (the native job list is memory only).
  static Future<List<Map<String, dynamic>>> downloadLibrary() =>
      _read(_kDownloadLibrary);
  static Future<bool> saveDownloadLibrary(List<Map<String, dynamic>> items) =>
      _write(_kDownloadLibrary, items);

  /// Locked read-modify-write of the download library, like
  /// [updateDownloadLive]: a finished media-playlist download recorded
  /// from the playlist screen cannot be lost to (or resurrect entries
  /// over) a concurrent downloads-screen save.
  static Future<bool> updateDownloadLibrary(
    bool Function(List<Map<String, dynamic>> items) change, {
    String? profileId,
  }) => _update(
    profileId == null
        ? _kDownloadLibrary
        : Profiles.keyFor('downloads_library_v1', profileId: profileId),
    change,
  );

  /// Downloads the app started and has not seen finish. Used to show interrupted downloads after a restart.
  static Future<List<Map<String, dynamic>>> downloadLive() =>
      _read(_kDownloadLive);
  static Future<bool> saveDownloadLive(List<Map<String, dynamic>> items) =>
      _write(_kDownloadLive, items);

  /// Locked read-modify-write of the live-download list: [change]
  /// mutates the current items in place and returns whether to persist.
  /// Concurrent starters/screens can no longer overwrite each other.
  static Future<bool> updateDownloadLive(
    bool Function(List<Map<String, dynamic>> items) change, {
    String? profileId,
  }) => _update(
    profileId == null
        ? _kDownloadLive
        : Profiles.keyFor('downloads_live_v1', profileId: profileId),
    change,
  );

  // ---- Per-site shield exceptions ----
  static Future<Set<String>> siteShieldOff() async {
    final key = _kShieldOff;
    try {
      final prefs = await SharedPreferences.getInstance();
      return (await LocalStoreCrypto.readStringList(prefs, key) ??
              const <String>[])
          .toSet();
    } catch (_) {
      return <String>{};
    }
  }

  /// Reports whether the exceptions persisted, so a revoked exception is not silently kept.
  static Future<bool> saveSiteShieldOff(Set<String> hosts) {
    final key = _kShieldOff;
    return _locked(key, () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        return LocalStoreCrypto.writeStringList(
          prefs,
          key,
          hosts.toList()..sort(),
        );
      } catch (_) {
        return false;
      }
    });
  }

  // ---- History ----
  static Future<List<Map<String, dynamic>>> history() => _read(_kHistory);

  /// How many recent rows are checked for a repeat of the same address.
  static const int _historyDedupeWindow = 50;

  static Future<bool> addHistory({
    required String url,
    required String title,
    required bool isPrivate,
    required bool burnOnExit,
  }) async {
    if (isPrivate ||
        burnOnExit ||
        url.isEmpty ||
        url.startsWith('oxide://') ||
        // A standard tab redirected to an onion address writes no
        // history: onion visits are never retained (see class doc).
        isOnionUrlString(url)) {
      return true;
    }
    return _update(_kHistory, (items) {
      // A repeat of a recent address updates its title in place. It is not added again.
      // Its timestamp is refreshed too, or a time-ranged clear would miss the just-visited page.
      final window = items.length < _historyDedupeWindow
          ? items.length
          : _historyDedupeWindow;
      for (var i = 0; i < window; i++) {
        if (items[i]['url'] == url) {
          final now = DateTime.now().millisecondsSinceEpoch;
          var changed = false;
          if (title.isNotEmpty && items[i]['title'] != title) {
            items[i]['title'] = title;
            changed = true;
          }
          if (_atOf(items[i]) != now) {
            items[i]['at'] = now;
            changed = true;
          }
          return changed;
        }
      }
      items.insert(0, {
        'url': url,
        'title': title,
        'at': DateTime.now().millisecondsSinceEpoch,
      });
      if (items.length > _historyLimit) {
        items.removeRange(_historyLimit, items.length);
      }
      return true;
    });
  }

  /// Removes a single history row, identified by its timestamp and URL.
  static Future<bool> removeHistoryEntry({
    required String url,
    required int at,
  }) => _update(_kHistory, (items) {
    final before = items.length;
    items.removeWhere((e) => e['url'] == url && _atOf(e) == at);
    return items.length != before;
  }, erase: true);

  /// Removes one host's history (domain-wide wipe) or everything when [host] is null.
  /// With [since], only rows visited at or after that time are removed.
  static Future<bool> clearHistory({String? host, DateTime? since}) async {
    // Capture the profile-namespaced key (and start the favicon clear,
    // which captures its own key) synchronously at entry: a profile
    // switch landing during an await must not redirect this clear into
    // the newly active profile.
    final historyKey = _kHistory;
    var ok = true;
    if (host != null && since == null) {
      final faviconClear = FaviconStore.clear(host: host);
      OpenSearchDiscovery.forget(host);
      ok = await faviconClear && ok; // 15.1
    }
    if (host == null && since == null) {
      final faviconClear = FaviconStore.clear();
      OpenSearchDiscovery.clear(); // OpenSearch sites are history too
      // A clear always goes through, even after a bad read, and deletes the backup key.
      ok = await _write(historyKey, [], force: true) && ok;
      ok = await faviconClear && ok; // Site icons are history too
      return ok;
    }
    final cutoff = since?.millisecondsSinceEpoch;
    final cleared = await _update(historyKey, (items) {
      final before = items.length;
      items.removeWhere((e) {
        final hostOk =
            host == null || (Uri.tryParse('${e['url']}')?.host ?? '') == host;
        final timeOk = cutoff == null || _atOf(e) >= cutoff;
        return hostOk && timeOk;
      });
      return items.length != before;
    }, erase: true);
    return cleared && ok;
  }

  // ---- Tab groups ----
  /// True when Burn Session on Exit is on. Unknown counts as on, so nothing is kept by mistake.
  static Future<bool> _burnOnExitOn() async {
    final key = _kBurnOnExitPref;
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(key) ?? false;
    } catch (_) {
      return true;
    }
  }

  /// Groups from the last session. Nothing is returned, and nothing is kept, when Burn Session on Exit is on.
  static Future<List<Map<String, dynamic>>> tabGroups() async {
    final key = _kTabGroups;
    if (await _burnOnExitOn()) {
      await _remove(key);
      return [];
    }
    return _read(key);
  }

  static Future<bool> saveTabGroups(List<Map<String, dynamic>> items) async {
    final key = _kTabGroups;
    if (items.isEmpty || await _burnOnExitOn()) {
      return _remove(key); // no groups, or burn on: leave nothing on disk
    }
    return _write(key, items);
  }

  /// Removes [key] and its backup under the key's lock, so a queued write cannot resurrect either.
  static Future<bool> _remove(String key) => _locked(key, () async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final main = await prefs.remove(key);
      final backup = await prefs.remove(_backupKey(key));
      final marker = await prefs.remove(LocalStoreCrypto.markerKey(key));
      final backupMarker = await prefs.remove(
        LocalStoreCrypto.markerKey(_backupKey(key)),
      );
      if (main && backup) _badKeys.remove(key);
      return main && backup && marker && backupMarker;
    } catch (_) {
      return false;
    }
  });

  // ---- Bookmarks ----
  static Future<List<Map<String, dynamic>>> bookmarks() => _read(_kBookmarks);

  /// Speed dials. Not cleared by Clear Browsing Data: they are user content, not history.
  static Future<List<Map<String, dynamic>>> speedDials() => _read(_kSpeedDials);

  static Future<bool> saveSpeedDials(List<Map<String, dynamic>> items) =>
      _write(_kSpeedDials, items);

  /// Locked read-modify-write of the speed dials: the merge runs
  /// against the freshest stored list under the key lock, so a sync merge
  /// cannot clobber a dial edited in the app at the same moment.
  static Future<bool> updateSpeedDials(
    bool Function(List<Map<String, dynamic>> items) change,
  ) => _update(_kSpeedDials, change);

  /// Merges incoming speed dials under the key lock: URL dedupe
  /// and id re-keying (via [SyncEngine.plan]) run against the
  /// freshest stored list inside the lock, mirroring [mergeBookmarks],
  /// so a simultaneous in-app dial edit is never clobbered by a stale
  /// snapshot. Returns how many dials were added, their (possibly
  /// re-keyed) ids for rollback, and whether the result persisted. On a
  /// failed write nothing counts as added.
  static Future<({int added, List<String> addedIds, bool persisted})>
  mergeSpeedDials(List<Map<String, dynamic>> incoming) async {
    var addedIds = <String>[];
    final persisted = await _update(_kSpeedDials, (items) {
      final plan = SyncEngine.plan(
        peer: SyncPeer(
          types: const {SyncTypes.speedDial},
          bookmarks: const [],
          speedDials: incoming,
          settings: null,
          settingsAt: 0,
          tabs: const [],
        ),
        localTypes: const {SyncTypes.speedDial},
        localBookmarks: const [],
        localSpeedDials: items,
        localSettingsAt: 0,
      );
      if (plan.speedDials.isEmpty) return false;
      addedIds = [
        for (final d in plan.speedDials)
          if (d['id'] is String) d['id'] as String,
      ];
      items.addAll(plan.speedDials);
      return true;
    });
    if (!persisted) {
      return (added: 0, addedIds: const <String>[], persisted: false);
    }
    return (added: addedIds.length, addedIds: addedIds, persisted: true);
  }

  static Future<bool> addBookmark({
    required String url,
    required String title,
    String folder = '',
    List<String> tags = const [],
  }) {
    // Onion addresses are never bookmarked into standard storage.
    if (isOnionUrlString(url)) return Future<bool>.value(false);
    return _update(_kBookmarks, (items) {
      if (items.any((e) => e['url'] == url)) return false;
      items.insert(0, {
        'url': url,
        'title': title,
        'at': DateTime.now().millisecondsSinceEpoch,
        'folder': folder,
        'tags': tags,
      });
      return true;
    });
  }

  /// Folder and tags for one bookmark. Empty folder means Unsorted.
  static Future<bool> updateBookmarkMeta(
    String url, {
    required String folder,
    required List<String> tags,
  }) => _update(_kBookmarks, (items) {
    var changed = false;
    for (final e in items) {
      if (e['url'] == url) {
        e['folder'] = folder.trim();
        e['tags'] = tags;
        changed = true;
      }
    }
    return changed;
  });

  /// Merges imported bookmarks. Existing URLs keep their title, folder and tags. Returns how many were added,
  /// or 0 when nothing was added or the write did not persist. Untrusted rows are coerced, never
  /// hard-cast, so a string `at` cannot crash the import.
  static Future<int> mergeBookmarks(List<Map<String, dynamic>> incoming) async {
    var added = 0;
    final ok = await _update(_kBookmarks, (items) {
      final known = items.map((e) => '${e['url'] ?? ''}').toSet();
      for (final b in incoming) {
        final url = '${b['url'] ?? ''}';
        if (url.isEmpty || isOnionUrlString(url) || !known.add(url)) {
          continue;
        }
        items.add({
          'url': url,
          'title': '${b['title'] ?? ''}',
          'at': _atOf(b, fallback: DateTime.now().millisecondsSinceEpoch),
          'folder': '${b['folder'] ?? ''}',
          'tags': b['tags'] is List
              ? (b['tags'] as List).map((t) => '$t').toList()
              : const <String>[],
        });
        added++;
      }
      return added > 0;
    });
    return ok ? added : 0;
  }

  // ---- Archived tabs ----
  // Session-like: standard tabs only, and nothing is kept while Burn
  // Session on Exit is on (same rule as tab groups). Archiving a tab
  // closes it; restoring opens a fresh standard tab at the same address
  // (and container). Private/onion URLs are refused by the model.
  static Future<List<ArchivedTab>> archivedTabs() async {
    final key = _kArchivedTabs;
    if (await _burnOnExitOn()) {
      await _remove(key);
      return [];
    }
    final rows = await _read(key);
    return [
      for (final e in rows)
        if (ArchivedTab.tryFromJson(e) case final item?) item,
    ];
  }

  /// Archives one tab. Re-archiving the same URL moves it to the top.
  /// Returns false when refused (private/onion-style URL, Burn on Exit)
  /// or the write did not persist — callers must not close the tab then.
  static Future<bool> addArchivedTab(ArchivedTab tab) async {
    final key = _kArchivedTabs;
    if (!isArchivableUrl(tab.url) || await _burnOnExitOn()) return false;
    return _update(key, (items) {
      items.removeWhere((e) => e['url'] == tab.url);
      items.insert(0, tab.toJson());
      if (items.length > archivedTabsLimit) {
        items.removeRange(archivedTabsLimit, items.length);
      }
      return true;
    });
  }

  static Future<bool> removeArchivedTab(String url) =>
      _update(_kArchivedTabs, (items) {
        final before = items.length;
        items.removeWhere((e) => e['url'] == url);
        return items.length != before;
      }, erase: true);

  static Future<bool> clearArchivedTabs() =>
      _write(_kArchivedTabs, [], force: true);

  // ---- Local page archives ----
  // Explicit user saves (text + sanitised HTML), like bookmarks: kept
  // across Burn on Exit, removed by Clear Browsing Data's clear-all.
  // Standard tabs only; the model refuses private/onion URLs.
  static Future<List<PageArchive>> pageArchives() async {
    final rows = await _read(_kPageArchives);
    return [
      for (final e in rows)
        if (PageArchive.tryFromJson(e) case final item?) item,
    ];
  }

  /// Saves a page archive. A re-save of the same URL replaces the older
  /// copy. Returns false when refused or the write did not persist.
  static Future<bool> addPageArchive(PageArchive archive) async {
    if (!isArchivableUrl(archive.url)) return false;
    if (archive.text.isEmpty && archive.html.isEmpty) return false;
    return _update(_kPageArchives, (items) {
      items.removeWhere((e) => e['url'] == archive.url);
      items.insert(0, archive.toJson());
      if (items.length > pageArchivesLimit) {
        items.removeRange(pageArchivesLimit, items.length);
      }
      return true;
    });
  }

  static Future<bool> removePageArchive(String id) =>
      _update(_kPageArchives, (items) {
        final before = items.length;
        items.removeWhere((e) => '${e['id']}' == id);
        return items.length != before;
      }, erase: true);

  static Future<bool> clearPageArchives() =>
      _write(_kPageArchives, [], force: true);

  // ---- Reading List (URL+title; article text optional) ----
  static Future<List<ReadingItem>> readingList() async {
    final rows = await _read(_kReadingList);
    return [
      for (final e in rows)
        if (ReadingItem.tryFromJson(e) case final item?) item,
    ];
  }

  /// Saves [url] for later. Returns false for private/onion-style URLs,
  /// duplicates already unread, or a failed write. Re-saving a read item
  /// marks it unread again and moves it to the top. An [articleJson]
  /// offline copy attaches to a new item, refreshes an existing item's
  /// copy (even a duplicate unread one, which then returns true), and
  /// is preserved across a re-save that brings no new copy. Oversized
  /// article text is dropped, never the save itself.
  static Future<bool> addReadingItem({
    required String url,
    required String title,
    String? articleJson,
  }) async {
    if (!ReadingItem.isSaveableUrl(url)) return false;
    final article =
        articleJson != null &&
            articleJson.isNotEmpty &&
            articleJson.length <= ReadingItem.maxArticleChars
        ? articleJson
        : null;
    var added = false;
    final ok = await _update(_kReadingList, (items) {
      final existing = items.indexWhere((e) => e['url'] == url);
      if (existing >= 0 && items[existing]['readAt'] == null) {
        if (article == null || items[existing]['article'] == article) {
          return false;
        }
        items[existing]['article'] = article;
        if (title.trim().isNotEmpty) items[existing]['title'] = title.trim();
        added = true;
        return true;
      }
      final keptArticle =
          article ??
          (existing >= 0 && items[existing]['article'] is String
              ? items[existing]['article'] as String
              : null);
      if (existing >= 0) items.removeAt(existing);
      items.insert(
        0,
        ReadingItem(
          url: url,
          title: title.trim(),
          savedAt: DateTime.now().millisecondsSinceEpoch,
          articleJson: keptArticle,
        ).toJson(),
      );
      if (items.length > readingListLimit) {
        items.removeRange(readingListLimit, items.length);
      }
      added = true;
      return true;
    });
    return ok && added;
  }

  /// Attaches (or refreshes) the extracted offline article on an
  /// already-saved item, e.g. when Reader extraction finishes after the
  /// save. Returns false when the item is gone, the URL is not
  /// saveable, the article is oversized/empty, or nothing changed.
  static Future<bool> attachReadingArticle(
    String url,
    String articleJson,
  ) async {
    if (!ReadingItem.isSaveableUrl(url)) return false;
    if (articleJson.isEmpty ||
        articleJson.length > ReadingItem.maxArticleChars) {
      return false;
    }
    var changed = false;
    final ok = await _update(_kReadingList, (items) {
      for (final e in items) {
        if (e['url'] == url && e['article'] != articleJson) {
          e['article'] = articleJson;
          changed = true;
        }
      }
      return changed;
    });
    return ok && changed;
  }

  static Future<bool> removeReadingItem(String url) =>
      _update(_kReadingList, (items) {
        final before = items.length;
        items.removeWhere((e) => e['url'] == url);
        return items.length != before;
      }, erase: true);

  static Future<bool> markReadingItemRead(String url) =>
      _update(_kReadingList, (items) {
        var changed = false;
        for (final e in items) {
          if (e['url'] == url && e['readAt'] == null) {
            e['readAt'] = DateTime.now().millisecondsSinceEpoch;
            changed = true;
          }
        }
        return changed;
      });

  static Future<bool> removeBookmark(String url) =>
      _update(_kBookmarks, (items) {
        final before = items.length;
        items.removeWhere((e) => e['url'] == url);
        return items.length != before;
      }, erase: true);

  // ---- Encrypted backup/restore ----
  // Section names match BackupService envelope keys. Restore merges
  // under each key's lock (never a stale whole-list overwrite), and
  // rollback replaces a section with its exact pre-restore snapshot.
  // A section whose current value cannot be read reports ok:false so
  // the caller aborts before applying anything (no overwrite of
  // corrupt-but-maybe-recoverable data).

  static String? _backupKeyFor(String section) => switch (section) {
    'bookmarks' => _kBookmarks,
    'history' => _kHistory,
    'speedDials' => _kSpeedDials,
    'tabGroups' => _kTabGroups,
    'readingList' => _kReadingList,
    'archivedTabs' => _kArchivedTabs,
    'pageArchives' => _kPageArchives,
    _ => null,
  };

  /// Checked raw rows for a backup section, for snapshot/preview.
  static Future<({List<Map<String, dynamic>> items, bool ok})> backupSection(
    String section,
  ) async {
    final key = _backupKeyFor(section);
    if (key == null) return (items: <Map<String, dynamic>>[], ok: false);
    return _readChecked(key);
  }

  /// Exact replace, used for history-replace restore and for rollback
  /// to a snapshot. Empty snapshot clears main+backup keys.
  static Future<bool> replaceBackupSection(
    String section,
    List<Map<String, dynamic>> items,
  ) async {
    final key = _backupKeyFor(section);
    if (key == null) return false;
    if ((section == 'tabGroups' || section == 'archivedTabs') &&
        (items.isEmpty || await _burnOnExitOn())) {
      return _remove(key);
    }
    return _write(key, items, force: items.isEmpty);
  }

  /// Union by URL under the history lock; newer visit wins title/time.
  /// Returns rows added and whether the result persisted.
  static Future<({int added, bool persisted})> mergeHistoryBackup(
    List<Map<String, dynamic>> incoming,
  ) async {
    var added = 0;
    final persisted = await _update(_kHistory, (items) {
      final byUrl = {for (final e in items) '${e['url']}': e};
      var changed = false;
      for (final h in incoming) {
        final url = '${h['url'] ?? ''}';
        if (url.isEmpty || isOnionUrlString(url)) continue;
        final existing = byUrl[url];
        if (existing == null) {
          final row = {
            'url': url,
            'title': '${h['title'] ?? ''}',
            'at': _atOf(h),
          };
          items.add(row);
          byUrl[url] = row;
          added++;
          changed = true;
        } else if (_atOf(h) > _atOf(existing)) {
          existing['at'] = _atOf(h);
          if ('${h['title'] ?? ''}'.isNotEmpty) {
            existing['title'] = '${h['title']}';
          }
          changed = true;
        }
      }
      if (changed) {
        items.sort((a, b) => _atOf(b).compareTo(_atOf(a)));
        if (items.length > _historyLimit) {
          items.removeRange(_historyLimit, items.length);
        }
      }
      return changed;
    });
    return (added: persisted ? added : 0, persisted: persisted);
  }

  /// Union by URL under the reading-list lock. Existing rows keep
  /// their article body when the backup has none; read state is kept
  /// if either side has read it.
  static Future<({int added, bool persisted})> mergeReadingBackup(
    List<Map<String, dynamic>> incoming,
  ) async {
    var added = 0;
    final persisted = await _update(_kReadingList, (items) {
      final byUrl = {for (final e in items) '${e['url']}': e};
      var changed = false;
      for (final r in incoming) {
        final item = ReadingItem.tryFromJson(r);
        if (item == null || isOnionUrlString(item.url)) continue;
        final existing = byUrl[item.url];
        if (existing == null) {
          final row = item.toJson();
          items.add(row);
          byUrl[item.url] = row;
          added++;
          changed = true;
        } else {
          if (existing['article'] == null && item.articleJson != null) {
            existing['article'] = item.articleJson;
            changed = true;
          }
          if (existing['readAt'] == null && item.readAt != null) {
            existing['readAt'] = item.readAt;
            changed = true;
          }
        }
      }
      if (items.length > readingListLimit) {
        items.removeRange(readingListLimit, items.length);
        changed = true;
      }
      return changed;
    });
    return (added: persisted ? added : 0, persisted: persisted);
  }

  /// Union by group id under the tab-groups lock; existing groups win.
  /// Burn on Exit keeps groups off disk, so restore is refused then.
  static Future<({int added, bool persisted})> mergeTabGroupsBackup(
    List<Map<String, dynamic>> incoming,
  ) async {
    final key = _kTabGroups;
    if (await _burnOnExitOn()) return (added: 0, persisted: false);
    var added = 0;
    final persisted = await _update(key, (items) {
      final known = items.map((e) => '${e['id'] ?? ''}').toSet();
      for (final g in incoming) {
        if (items.length >= 10) break;
        final id = '${g['id'] ?? ''}';
        if (id.isEmpty || !known.add(id)) continue;
        items.add(Map<String, dynamic>.from(g));
        added++;
      }
      return added > 0;
    });
    return (added: persisted ? added : 0, persisted: persisted);
  }

  /// Clears history, bookmarks and session tabs, backup keys included. Every part is attempted;
  /// the result is false when any part did not persist.
  static Future<bool> clearAll() async {
    final keys = [
      _kHistory,
      _kBookmarks,
      _kSessionTabs,
      _kArchivedTabs,
      _kPageArchives,
    ];
    var ok = true;
    for (final key in keys) {
      ok = await _write(key, [], force: true) && ok;
    }
    ok = await FaviconStore.clear() && ok;
    OpenSearchDiscovery.clear();
    return ok;
  }

  /// Migrates the active profile's history and bookmarks (and their
  /// `_bak` copies) from legacy plaintext to Keystore envelopes.
  /// Idempotent and safe to call on every launch / profile switch:
  /// each key migrates under its own lock, the envelope is verified
  /// by decrypting it back before the plaintext is replaced, and any
  /// failure leaves the stored value exactly as it was (counted as
  /// [pending], retried next time). A corrupt plaintext main value is
  /// left for the existing bad-key handling, never overwritten here;
  /// a backup copy is encrypted verbatim so recovery semantics are
  /// unchanged. Settings migrate inside SettingsNotifier's load, which
  /// owns that document's write queue.
  static Future<({int migrated, int pending})> migrateProtectedStores() async {
    final keys = [
      _kHistory,
      _kBookmarks,
      _kReadingList,
      _kSpeedDials,
      _kSessionTabs,
      _kArchivedTabs,
      _kPageArchives,
      _kTabGroups,
      _kDownloadLibrary,
      _kDownloadLive,
    ];
    var migrated = 0;
    var pending = 0;
    for (final key in keys) {
      final result = await _locked(key, () async {
        var m = 0;
        var pend = 0;
        try {
          final prefs = await SharedPreferences.getInstance();
          for (final target in [key, _backupKey(key)]) {
            String? raw;
            try {
              raw = prefs.getString(target);
            } catch (_) {
              pend++; // wrong type stored: leave it, bad-key path owns it
              continue;
            }
            if (raw == null) continue;
            if (LocalStoreCrypto.isEnvelope(raw)) {
              await prefs.setBool(LocalStoreCrypto.markerKey(target), true);
              continue;
            }
            if (await LocalStoreCrypto.isMigrated(prefs, target)) {
              pend++; // plaintext under a migrated key: tripwire, leave it
              continue;
            }
            if (target == key && _tryDecode(raw) == null) {
              pend++; // corrupt plaintext: never overwrite here
              continue;
            }
            final envelope = await LocalStoreCrypto.encryptVerified(
              target,
              raw,
            );
            if (envelope == null ||
                !await prefs.setString(target, envelope) ||
                !await prefs.setBool(
                  LocalStoreCrypto.markerKey(target),
                  true,
                )) {
              pend++;
              continue;
            }
            m++;
          }
        } catch (_) {
          pend++;
        }
        return (migrated: m, pending: pend);
      });
      migrated += result.migrated;
      pending += result.pending;
    }
    // Stores outside DataStore's list shape: encrypt legacy values in
    // place. Each migrates on its next write too; doing it at launch
    // means plaintext does not sit around waiting for a write.
    try {
      final prefs = await SharedPreferences.getInstance();
      final extraKeys = <String>[
        _kShieldOff,
        'private_speed_dials_v1',
        'notes_v1',
        'userscripts_v1',
        'spaces_v1',
        'profiles_v1',
        Profiles.keyFor('notes_v1', profileId: Profiles.cachedActiveId),
        Profiles.keyFor(
          'favicon_cache_v1',
          profileId: Profiles.cachedActiveId,
        ),
        Profiles.keyFor('rss_feeds_v1', profileId: Profiles.cachedActiveId),
        Profiles.keyFor(
          'media_playlist_v1',
          profileId: Profiles.cachedActiveId,
        ),
        Profiles.keyFor(
          'tracker_report_v1',
          profileId: Profiles.cachedActiveId,
        ),
        Profiles.keyFor(
          'network_insights_v1',
          profileId: Profiles.cachedActiveId,
        ),
        Profiles.keyFor(
          'sent_tabs_inbox_v1',
          profileId: Profiles.cachedActiveId,
        ),
        Profiles.keyFor(
          'sent_tabs_pending_v1',
          profileId: Profiles.cachedActiveId,
        ),
        'sent_tabs_seen_v1',
      ];
      for (final key in extraKeys.toSet()) {
        final r = await LocalStoreCrypto.migrateKey(prefs, key);
        if (r > 0) migrated++;
        if (r < 0) pending++;
        // Notes keep a _bak copy like history/bookmarks.
        if (key.endsWith('notes_v1')) {
          final rb = await LocalStoreCrypto.migrateKey(prefs, '${key}_bak');
          if (rb > 0) migrated++;
          if (rb < 0) pending++;
        }
      }
    } catch (_) {
      pending++;
    }
    return (migrated: migrated, pending: pending);
  }
}
