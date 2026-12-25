import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_store_crypto.dart';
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

  /// Largest icon dimension accepted, in pixels. Icons are shown at
  /// most 64 px; a tiny compressed file declaring huge dimensions is a
  /// decompression bomb when Flutter decodes it at intrinsic size, so
  /// the header dimensions are checked before storing or loading.
  static const int maxDimension = 256;

  /// True when [bytes] is a PNG/ICO/GIF/JPEG/WebP/BMP whose declared
  /// dimensions are within [maxDimension]. Anything unrecognised or
  /// malformed is refused (the fetchers already only accept these
  /// formats by magic bytes).
  static bool dimensionsOk(Uint8List b) {
    final dims = imageDimensions(b);
    return dims != null &&
        dims.$1 > 0 &&
        dims.$2 > 0 &&
        dims.$1 <= maxDimension &&
        dims.$2 <= maxDimension;
  }

  /// Declared (width, height) from an image header, or null when the
  /// format is unknown or the header is truncated/malformed. For ICO
  /// the largest entry wins. Header-only: no pixel data is decoded.
  static (int, int)? imageDimensions(Uint8List b) {
    int u16le(int o) => b[o] | (b[o + 1] << 8);
    int u16be(int o) => (b[o] << 8) | b[o + 1];
    int u32be(int o) =>
        (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];
    int u32le(int o) =>
        b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24);
    try {
      // PNG: IHDR width/height are big-endian at 16/20.
      if (b.length >= 24 &&
          b[0] == 0x89 &&
          b[1] == 0x50 &&
          b[2] == 0x4E &&
          b[3] == 0x47) {
        return (u32be(16), u32be(20));
      }
      // GIF: logical screen size, little-endian at 6/8.
      if (b.length >= 10 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
        return (u16le(6), u16le(8));
      }
      // ICO: count at 4, each 16-byte entry from 6 holds width/height
      // bytes (0 means 256).
      if (b.length >= 6 && b[0] == 0 && b[1] == 0 && b[2] == 1 && b[3] == 0) {
        final count = u16le(4);
        if (count == 0 || b.length < 6 + count * 16) return null;
        var w = 0, h = 0;
        for (var i = 0; i < count; i++) {
          final ew = b[6 + i * 16] == 0 ? 256 : b[6 + i * 16];
          final eh = b[7 + i * 16] == 0 ? 256 : b[7 + i * 16];
          if (ew > w) w = ew;
          if (eh > h) h = eh;
        }
        return (w, h);
      }
      // BMP: DIB header size at 14; BITMAPINFOHEADER width/height are
      // signed little-endian at 18/22 (height may be negative, top-down).
      if (b.length >= 26 && b[0] == 0x42 && b[1] == 0x4D) {
        if (u32le(14) >= 40) {
          return (u32le(18).toSigned(32).abs(), u32le(22).toSigned(32).abs());
        }
        return (u16le(18), u16le(20)); // BITMAPCOREHEADER
      }
      // WebP: RIFF/WEBP, then VP8X (canvas-1, 24-bit LE at 24/27),
      // VP8L (14-bit fields after the 0x2F signature at 20), or VP8
      // lossy (14-bit fields at 26/28 after the frame tag).
      if (b.length >= 30 &&
          b[0] == 0x52 &&
          b[1] == 0x49 &&
          b[2] == 0x46 &&
          b[3] == 0x46 &&
          b[8] == 0x57 &&
          b[9] == 0x45 &&
          b[10] == 0x42 &&
          b[11] == 0x50) {
        final chunk = String.fromCharCodes(b.sublist(12, 16));
        if (chunk == 'VP8X') {
          final w = 1 + b[24] + (b[25] << 8) + (b[26] << 16);
          final h = 1 + b[27] + (b[28] << 8) + (b[29] << 16);
          return (w, h);
        }
        if (chunk == 'VP8L' && b[20] == 0x2F) {
          final bits = u32le(21);
          return (1 + (bits & 0x3FFF), 1 + ((bits >> 14) & 0x3FFF));
        }
        if (chunk == 'VP8 ') {
          return (u16le(26) & 0x3FFF, u16le(28) & 0x3FFF);
        }
        return null;
      }
      // JPEG: walk segments to a start-of-frame marker; its payload is
      // precision(1), height(2 BE), width(2 BE).
      if (b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8) {
        var o = 2;
        while (o + 4 <= b.length) {
          if (b[o] != 0xFF) return null;
          var marker = b[o + 1];
          while (marker == 0xFF && o + 2 < b.length) {
            o++;
            marker = b[o + 1];
          }
          // Standalone markers carry no length.
          if (marker == 0xD8 ||
              marker == 0x01 ||
              (marker >= 0xD0 && marker <= 0xD7)) {
            o += 2;
            continue;
          }
          final len = u16be(o + 2);
          if (len < 2 || o + 2 + len > b.length) return null;
          final isSof =
              marker >= 0xC0 &&
              marker <= 0xCF &&
              marker != 0xC4 &&
              marker != 0xC8 &&
              marker != 0xCC;
          if (isSof) {
            if (len < 7) return null;
            return (u16be(o + 7), u16be(o + 5));
          }
          if (marker == 0xDA) return null; // scan data, no SOF seen
          o += 2 + len;
        }
        return null;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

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
      final raw = await LocalStoreCrypto.readPlain(prefs, key);
      if (raw == null || raw.isEmpty) return true;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw const FormatException('favicon cache is not a map');
      }
      for (final e in decoded.entries) {
        if (e.value is! String) continue;
        try {
          final png = base64Decode(e.value as String);
          if (png.isNotEmpty && png.length <= maxBytes && dimensionsOk(png)) {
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
    if (k.isEmpty ||
        png.isEmpty ||
        png.length > maxBytes ||
        !dimensionsOk(png)) {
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
      return LocalStoreCrypto.writePlain(prefs, key, jsonEncode(encoded));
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
