// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'local_store_crypto.dart';

/// Local multiple profiles.
///
/// A profile is a *local data namespace*, not an account: nothing leaves
/// the device, there is no sign-in and no sync of the profile list.
///
/// Isolation model:
/// - The default profile uses the original, unprefixed preference keys
///   (`bookmarks_v1`, `history_v1`, `notes_v1`, …), so existing installs
///   keep every byte of their data untouched.
/// - Every other profile stores the same data under prefixed keys
///   (`profile_<id>__bookmarks_v1`, …) via [Profiles.keyFor]: tabs,
///   tab groups, history, bookmarks, reading list, speed dials, notes,
///   downloads, settings, shield exceptions and site icons.
/// - Website data is separated too: a non-default profile's standard
///   tabs (including its containers) run in their own Gecko session
///   contexts, so cookies and site logins do not carry across profiles.
///   The default profile keeps its original contexts untouched.
/// - Switching closes the outgoing profile's standard tab sessions;
///   its tabs restore from the saved session when you switch back,
///   like an app restart. Private and onion tabs stay open.
/// - Still shared: the password vault, extensions and their storage,
///   filter lists and the Tor connection. Sync and backup act on the
///   active profile only.
class OxideProfile {
  const OxideProfile({
    required this.id,
    required this.name,
    required this.createdAt,
  });

  final String id;
  final String name;
  final int createdAt;

  bool get isDefault => id == Profiles.defaultId;

  OxideProfile copyWith({String? name}) =>
      OxideProfile(id: id, name: name ?? this.name, createdAt: createdAt);

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'at': createdAt};

  static OxideProfile? tryFromJson(Map<String, dynamic> e) {
    final id = '${e['id'] ?? ''}'.trim();
    final name = '${e['name'] ?? ''}'.trim();
    if (!Profiles.isValidId(id) || name.isEmpty) return null;
    final at = e['at'];
    return OxideProfile(
      id: id,
      name: name.length > Profiles.maxNameChars
          ? name.substring(0, Profiles.maxNameChars)
          : name,
      createdAt: at is num
          ? at.toInt()
          : (at is String ? int.tryParse(at) ?? 0 : 0),
    );
  }
}

class Profiles {
  Profiles._();

  static const String defaultId = 'default';
  static const String defaultName = 'Default';
  static const int maxProfiles = 8;
  static const int maxNameChars = 40;

  static const String _kProfiles = 'profiles_v1';
  static const String _kActive = 'profiles_active_v1';

  /// Base preference keys that live inside a profile namespace. The
  /// default profile uses them verbatim; other profiles prefix them.
  /// Deleting a profile erases every one of these (plus `_bak` copies)
  /// under its prefix, including keys not routed yet (settings, session),
  /// so no orphaned namespace data survives a delete.
  static const List<String> namespacedBaseKeys = [
    'notes_v1',
    'bookmarks_v1',
    'history_v1',
    'reading_list_v1',
    'speed_dials_v1',
    'page_archives_v1',
    'archived_tabs_v1',
    'tab_groups_v1',
    'session_tabs_v1',
    'site_shield_off_v1',
    'downloads_library_v1',
    'downloads_live_v1',
    settingsBaseKey,
    'settings_changed_at',
    'default_engine',
    'shield_level',
    'burn_on_exit',
    'speed_dials_initialized_v1',
    'favicon_cache_v1',
    'media_playlist_v1',
    'rss_feeds_v1',
    'tracker_report_v1',
    'network_insights_v1',
    'sync_types_v1',
    'sent_tabs_pending_v1',
    'sent_tabs_inbox_v1',
    'sync_send_to_device_defaulted_v1',
  ];

  /// Per-profile settings key.
  static const String settingsBaseKey = 'settings_v1';

  /// User-facing honesty copy, shared by the profiles screen and docs.
  static const String isolationNote =
      'Each profile keeps its own tabs, tab groups, history, '
      'bookmarks, reading list, speed dials, notes, downloads, '
      'settings and website cookies and logins on this device. '
      'Switching closes the other profile\'s standard tabs; they '
      'come back when you switch back. Private and onion tabs stay '
      'open. Saved passwords and extensions are shared across '
      'profiles. Sync and backup use the active profile only.';

  static String? _cachedActiveId;
  static bool _listBad = false;

  /// True while a profile switch transaction is running. Writers that
  /// could land in the wrong namespace (auto-shred, sync rounds) check
  /// this and stand down until the switch settles.
  static bool switchInFlight = false;

  /// Set when start-up timed out waiting for the saved active profile:
  /// the app runs as the default profile and a late load must not flip
  /// routing under already-loaded state. A manual switch clears it.
  static bool _startupPinnedToDefault = false;

  static void pinStartupToDefault() {
    _startupPinnedToDefault = true;
    _cachedActiveId = defaultId;
  }

  static Future<void>? _tail;
  static int _counter = 0;

  /// Active profile id as last loaded/switched, or null before the first
  /// [load]/[active] call. Synchronous readers (DataStore key getters)
  /// use this; null means the default profile's unprefixed keys, which
  /// is exactly the pre-profiles behaviour. Integration: call
  /// `await Profiles.load()` before runApp / settings load so a persisted
  /// non-default profile routes DataStore from the first read.
  static String? get cachedActiveId => _cachedActiveId;

  static bool isValidId(String id) => RegExp(r'^[a-z0-9_]{1,64}$').hasMatch(id);

  /// The storage key for [baseKey] inside [profileId]'s namespace.
  /// Default (or null/unknown-format) ids return [baseKey] unchanged, so
  /// existing data is never moved or renamed.
  static String keyFor(String baseKey, {String? profileId}) {
    if (profileId == null || profileId == defaultId || !isValidId(profileId)) {
      return baseKey;
    }
    return 'profile_${profileId}__$baseKey';
  }

  /// [keyFor] against the persisted active profile (fresh read).
  static Future<String> activeKey(String baseKey) async =>
      keyFor(baseKey, profileId: await activeId());

  static Future<T> _locked<T>(Future<T> Function() action) {
    final previous = _tail;
    final run =
        (previous == null ? Future<void>.value() : previous.catchError((_) {}))
            .then((_) => action());
    // Self-cleaning tail, like DataStore's locks: a finished future is
    // never chained onto again (its callbacks belong to whatever zone
    // it ran in, which hangs fake-async widget tests).
    late final Future<void> tail;
    tail = run.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_tail, tail)) _tail = null;
    });
    _tail = tail;
    return run;
  }

  /// All profiles, default first. The default profile always exists,
  /// even with nothing stored yet (it is implicit, never written until
  /// renamed or another profile is created).
  static Future<List<OxideProfile>> list() async {
    final stored = await _readStored();
    final rest = [
      for (final p in stored)
        if (!p.isDefault) p,
    ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final renamedDefault = stored.where((p) => p.isDefault).firstOrNull;
    return [
      renamedDefault ??
          const OxideProfile(id: defaultId, name: defaultName, createdAt: 0),
      ...rest,
    ];
  }

  static Future<List<OxideProfile>> _readStored() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      String? raw;
      try {
        raw = await LocalStoreCrypto.readPlain(prefs, _kProfiles);
      } catch (_) {
        raw = ''; // wrong type stored: corrupt
      }
      if (raw == null) {
        _listBad = false;
        return const [];
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List) throw const FormatException('not a list');
      _listBad = false;
      final seen = <String>{};
      return [
        for (final e in decoded)
          if (e is Map)
            if (OxideProfile.tryFromJson(e.cast<String, dynamic>())
                case final p?)
              if (seen.add(p.id)) p,
      ];
    } catch (_) {
      // Corrupt profile list: report only the default and refuse writes
      // (see _writeStored) rather than overwriting recoverable data.
      _listBad = true;
      return const [];
    }
  }

  static Future<bool> _writeStored(List<OxideProfile> profiles) async {
    if (_listBad) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      return LocalStoreCrypto.writePlain(
        prefs,
        _kProfiles,
        jsonEncode([for (final p in profiles) p.toJson()]),
      );
    } catch (_) {
      return false;
    }
  }

  /// Loads and caches the active profile id. Call once at start-up.
  static Future<OxideProfile> load() => active();

  static Future<String> activeId() async {
    if (_startupPinnedToDefault) return defaultId;
    try {
      final prefs = await SharedPreferences.getInstance();
      String? raw;
      try {
        raw = prefs.getString(_kActive);
      } catch (_) {
        raw = null;
      }
      final id = raw?.trim() ?? '';
      if (id.isEmpty || id == defaultId) {
        _cachedActiveId = defaultId;
        return defaultId;
      }
      // A persisted id whose profile was deleted (or never existed)
      // falls back to default instead of routing data into a ghost
      // namespace.
      final known = (await list()).any((p) => p.id == id);
      _cachedActiveId = known ? id : defaultId;
      return _cachedActiveId!;
    } catch (_) {
      _cachedActiveId = defaultId;
      return defaultId;
    }
  }

  static Future<OxideProfile> active() async {
    final id = await activeId();
    final all = await list();
    return all.firstWhere((p) => p.id == id, orElse: () => all.first);
  }

  /// Why [name] cannot be used, or null when it can. [excludingId] lets
  /// a rename keep its own current name.
  static String? nameError(
    String name,
    Iterable<OxideProfile> existing, {
    String? excludingId,
  }) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'Give the profile a name.';
    if (trimmed.length > maxNameChars) {
      return 'Keep the name under $maxNameChars characters.';
    }
    final clash = existing.any(
      (p) =>
          p.id != excludingId && p.name.toLowerCase() == trimmed.toLowerCase(),
    );
    if (clash) return 'A profile with that name already exists.';
    return null;
  }

  /// Creates a profile (not switched to). Null when the name is invalid,
  /// taken, the cap is reached, or the write did not persist.
  static Future<OxideProfile?> create(String name) => _locked(() async {
    final all = await list();
    if (all.length >= maxProfiles) return null;
    if (nameError(name, all) != null) return null;
    final now = DateTime.now();
    var id =
        'p${now.microsecondsSinceEpoch.toRadixString(36)}'
        '${(_counter++).toRadixString(36)}';
    while (all.any((p) => p.id == id)) {
      id = '${id}x';
    }
    final profile = OxideProfile(
      id: id,
      name: name.trim(),
      createdAt: now.millisecondsSinceEpoch,
    );
    final stored = await _readStored();
    if (!await _writeStored([...stored, profile])) return null;
    return profile;
  });

  static Future<bool> rename(String id, String name) => _locked(() async {
    final all = await list();
    if (!all.any((p) => p.id == id)) return false;
    if (nameError(name, all, excludingId: id) != null) return false;
    final stored = await _readStored();
    final next = [
      for (final p in stored)
        if (p.id == id) p.copyWith(name: name.trim()) else p,
    ];
    if (!next.any((p) => p.id == id)) {
      // Renaming the implicit default materialises its row.
      final base = all.firstWhere((p) => p.id == id);
      next.add(base.copyWith(name: name.trim()));
    }
    return _writeStored(next);
  });

  /// Persists [id] as the active profile and updates the cache, so
  /// DataStore key getters route to the new namespace immediately.
  /// Callers should reload any in-memory lists (history/bookmarks UI,
  /// home speed dials) after switching; notes screens read fresh.
  static Future<bool> switchTo(String id) => _locked(() async {
    final all = await list();
    if (!all.any((p) => p.id == id)) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final ok = id == defaultId
          ? await prefs.remove(_kActive)
          : await prefs.setString(_kActive, id);
      if (ok) {
        _cachedActiveId = id;
        _startupPinnedToDefault = false;
      }
      return ok;
    } catch (_) {
      return false;
    }
  });

  /// Deletes a non-default profile and erases its whole namespace
  /// (every [namespacedBaseKeys] entry plus backup copies). The default
  /// profile can never be deleted: its keys are the original install
  /// data. Deleting the active profile switches back to default first.
  static Future<bool> delete(String id) => _locked(() async {
    if (id == defaultId || !isValidId(id)) return false;
    final all = await list();
    if (!all.any((p) => p.id == id)) return false;
    if (await activeId() == id) {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (!await prefs.remove(_kActive)) return false;
        _cachedActiveId = defaultId;
      } catch (_) {
        return false;
      }
    }
    final stored = await _readStored();
    if (!await _writeStored([
      for (final p in stored)
        if (p.id != id) p,
    ])) {
      return false;
    }
    var ok = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final base in namespacedBaseKeys) {
        final key = keyFor(base, profileId: id);
        ok = await prefs.remove(key) && ok;
        ok = await prefs.remove('${key}_bak') && ok;
        // Phase-1 encryption migration markers (LocalStoreCrypto).
        ok = await prefs.remove('oxe_migrated__$key') && ok;
        ok = await prefs.remove('oxe_migrated__${key}_bak') && ok;
      }
    } catch (_) {
      ok = false;
    }
    return ok;
  });

  /// Test seam: forget the cached active id (mock prefs were reset).
  static void debugResetCache() {
    _cachedActiveId = null;
    _listBad = false;
    _startupPinnedToDefault = false;
    switchInFlight = false;
  }
}
