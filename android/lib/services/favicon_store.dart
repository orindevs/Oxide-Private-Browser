import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'profiles.dart';

/// Site icons for speed dials, history and the tab switcher.
/// Only standard tabs write here. Private and onion tabs never do. Each icon is the page's own
/// small PNG (at most 64 px, and at most 16 KB is kept). At most 200 hosts are kept, and the oldest
/// goes first. Cleared by Clear Browsing Data and by clearing history.
class FaviconStore {
  FaviconStore._();

  static String get _kPref =>
      Profiles.keyFor('favicon_cache_v1', profileId: Profiles.cachedActiveId);
  static const int maxEntries = 200;
  static const int maxBytes = 16 * 1024;

  /// Insertion order is age: the first key is the oldest.
  static final Map<String, Uint8List> _icons = <String, Uint8List>{};

  /// Bumps on every change, so widgets that show icons can rebuild.
  static final ValueNotifier<int> version = ValueNotifier<int>(0);

  static bool _loaded = false;

  /// Every load/put/clear runs on this one chain, in call order, so a clear cannot be undone by an
  /// in-flight load or save, and a put cannot be overwritten by a stale load.
  static Future<void>? _queue;

  /// Bumped by [resetForTest] so work queued before a reset cannot resurrect icons after it.
  static int _generation = 0;

  static Future<bool> _enqueue(Future<bool> Function() action) {
    final generation = _generation;
    final previous = _queue;
    final run =
        (previous == null ? Future<void>.value() : previous.catchError((_) {}))
            .then(
              (_) => generation == _generation
                  ? action()
                  : Future<bool>.value(false),
            );
    late final Future<void> tail;
    tail = run.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_queue, tail)) _queue = null;
    });
    _queue = tail;
    return run;
  }

  /// Host key: lower case, without a leading "www.".
  static String keyFor(String host) {
    var h = host.trim().toLowerCase();
    // Callers may pass a trailing-dot host or host:port;
    // the icon is per host, so both spellings must hit the same entry.
    if (h.startsWith('[')) {
      final end = h.indexOf(']');
      if (end > 0) h = h.substring(1, end);
    } else {
      final colon = h.indexOf(':');
      if (colon > 0) h = h.substring(0, colon);
    }
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    return h.startsWith('www.') ? h.substring(4) : h;
  }

  static Uint8List? forHost(String host) {
    final k = keyFor(host);
    if (k.isEmpty) return null;
    return _icons[k];
  }

  /// Reads the saved icons once. Safe to call more than once. Reports whether the cache was read.
  static Future<bool> load() {
    final key = _kPref;
    return _enqueue(() => _loadUnlocked(key));
  }

  /// Drops the in-memory icons and reads the newly active profile's.
  static Future<bool> reloadForProfile() {
    final key = _kPref;
    return _enqueue(() async {
      _icons.clear();
      _loaded = false;
      version.value++;
      return _loadUnlocked(key);
    });
  }

  /// Call only on the queue. A damaged entry is skipped; a damaged cache is dropped. Icons come back as the
  /// sites are visited again.
  static Future<bool> _loadUnlocked([String? key]) async {
    key ??= _kPref;
    if (_loaded) return true;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return true;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException('favicon cache is not a map');
      }
      for (final e in decoded.entries) {
        if (e.value is! String) continue;
        try {
          final png = base64Decode(e.value as String);
          if (png.isNotEmpty && png.length <= maxBytes) {
            _icons['${e.key}'] = png;
          }
        } catch (_) {
          // Skip the one damaged icon, keep the rest.
        }
      }
      while (_icons.length > maxEntries) {
        _icons.remove(_icons.keys.first);
      }
      version.value++;
      return true;
    } catch (_) {
      _icons.clear();
      version.value++;
      await _removeUnlocked(key);
      return false;
    }
  }

  /// Stores [png] for [host] and reports whether it persisted. Empty or oversized icons are not
  /// stored and report false. Loads the saved cache first, so an early put cannot wipe it.
  static Future<bool> put(String host, Uint8List png) {
    final k = keyFor(host);
    if (k.isEmpty || png.isEmpty || png.length > maxBytes) {
      return Future<bool>.value(false);
    }
    final key = _kPref;
    return _enqueue(() async {
      await _loadUnlocked(key);
      _icons.remove(k);
      _icons[k] = png;
      while (_icons.length > maxEntries) {
        _icons.remove(_icons.keys.first);
      }
      version.value++;
      return _saveUnlocked(key);
    });
  }

  /// Removes one host, or everything when [host] is null. Reports whether the removal persisted.
  /// Queued behind any in-flight load/put, and later loads see the cleared cache.
  static Future<bool> clear({String? host}) {
    final key = _kPref;
    return _enqueue(() async {
      if (host == null) {
        _icons.clear();
        _loaded = true; // a later load must not bring cleared icons back
      } else {
        await _loadUnlocked(
          key,
        ); // load first, or clearing one host would wipe the rest
        _icons.remove(keyFor(host));
      }
      version.value++;
      return _icons.isEmpty ? _removeUnlocked(key) : _saveUnlocked(key);
    });
  }

  static Future<bool> _saveUnlocked([String? key]) async {
    key ??= _kPref;
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = <String, String>{
        for (final e in _icons.entries) e.key: base64Encode(e.value),
      };
      return await prefs.setString(key, jsonEncode(encoded));
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _removeUnlocked([String? key]) async {
    key ??= _kPref;
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.remove(key);
    } catch (_) {
      return false;
    }
  }

  /// Test helper: forgets the in-memory icons only.
  @visibleForTesting
  static void resetForTest() {
    _generation++;
    _icons.clear();
    _loaded = false;
    version.value = 0;
  }
}
