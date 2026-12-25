import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/tab_model.dart';
import 'host_classification.dart';
import 'local_store_crypto.dart';
import 'profiles.dart';

/// Local notes & clippings (notes/clippings + profiles batch).
/// Notes live only on this device, inside the active profile's namespace
/// (see profiles.dart): the default profile uses `notes_v1`, other
/// profiles `profile_<id>__notes_v1`.
/// Standard tabs only, enforced here and not just in the UI: a clipping
/// from a private/onion tab is refused, and a source URL that is not
/// plain http(s) on a non-onion host is refused, so a private or onion
/// visit can never be persisted as a note's source. A note with no
/// source (typed by hand) is fine.
class OxideNote {
  const OxideNote({
    required this.id,
    required this.title,
    required this.body,
    this.sourceUrl,
    this.sourceTitle,
    this.pinned = false,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final String body;

  /// Page the clipping came from, or null for a hand-written note.
  final String? sourceUrl;
  final String? sourceTitle;
  final bool pinned;
  final int createdAt;
  final int updatedAt;

  String get host =>
      sourceUrl == null ? '' : (Uri.tryParse(sourceUrl!)?.host ?? '');

  /// Display title: the note's own, else the source page, else the
  /// first line of the body.
  String get displayTitle {
    if (title.trim().isNotEmpty) return title.trim();
    if ((sourceTitle ?? '').trim().isNotEmpty) return sourceTitle!.trim();
    final first = body.trim().split('\n').first.trim();
    return first.isEmpty ? 'Untitled note' : first;
  }

  /// Tokenised search over title, body, source title and host: every
  /// whitespace-separated token must match (case-insensitive).
  bool matches(String query) {
    final tokens = query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty);
    final haystack =
        '${title.toLowerCase()}\n${body.toLowerCase()}\n'
        '${(sourceTitle ?? '').toLowerCase()}\n${host.toLowerCase()}';
    return tokens.every(haystack.contains);
  }

  OxideNote copyWith({
    String? title,
    String? body,
    bool? pinned,
    int? updatedAt,
  }) => OxideNote(
    id: id,
    title: title ?? this.title,
    body: body ?? this.body,
    sourceUrl: sourceUrl,
    sourceTitle: sourceTitle,
    pinned: pinned ?? this.pinned,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'body': body,
    if (sourceUrl != null) 'sourceUrl': sourceUrl,
    if (sourceTitle != null) 'sourceTitle': sourceTitle,
    if (pinned) 'pinned': true,
    'at': createdAt,
    'updatedAt': updatedAt,
  };

  static OxideNote? tryFromJson(Map<String, dynamic> e) {
    final id = '${e['id'] ?? ''}'.trim();
    if (id.isEmpty) return null;
    final title = _cap('${e['title'] ?? ''}', NotesStore.maxTitleChars);
    final body = _cap('${e['body'] ?? ''}', NotesStore.maxBodyChars);
    if (title.trim().isEmpty && body.trim().isEmpty) return null;
    final rawSource = e['sourceUrl'];
    String? sourceUrl;
    if (rawSource is String && rawSource.trim().isNotEmpty) {
      // A stored source that is no longer acceptable (onion, non-web
      // scheme, oversized) drops the source, not the user's note text.
      sourceUrl = NotesStore.isClippableUrl(rawSource)
          ? rawSource.trim()
          : null;
    }
    int atOf(Object? v) =>
        v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? 0 : 0);
    final created = atOf(e['at']);
    return OxideNote(
      id: id,
      title: title,
      body: body,
      sourceUrl: sourceUrl,
      sourceTitle: sourceUrl == null
          ? null
          : _cap('${e['sourceTitle'] ?? ''}', NotesStore.maxSourceTitleChars),
      pinned: e['pinned'] == true,
      createdAt: created,
      updatedAt: e['updatedAt'] == null ? created : atOf(e['updatedAt']),
    );
  }

  static String _cap(String s, int max) =>
      s.length <= max ? s : s.substring(0, max);
}

class NotesStore {
  NotesStore._();

  static const String baseKey = 'notes_v1';
  static const int maxNotes = 500;
  static const int maxTitleChars = 200;
  static const int maxBodyChars = 20000;
  static const int maxSourceTitleChars = 300;
  static const int maxSourceUrlChars = 2048;

  /// True when [url] may be stored as a note's source: http(s), a real
  /// host, never `.onion`. Mirrors ReadingItem.isSaveableUrl.
  static bool isClippableUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty || trimmed.length > maxSourceUrlChars) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    if (uri.host.isEmpty || isOnionHost(uri.host)) return false;
    // Embedded credentials are never persisted as a note source.
    if (uri.userInfo.isNotEmpty) return false;
    return true;
  }

  // Storage follows DataStore's patterns: one lock queue per key,
  // backup-key recovery for a corrupt main value, and ordinary writes
  // refused after an unreadable read so a bad read never overwrites
  // stored notes. An erasing write deletes the backup too.
  static final Set<String> _badKeys = <String>{};
  static final Map<String, Future<void>> _locks = <String, Future<void>>{};
  static int _counter = 0;

  static Future<String> _key(String? profileId) async => Profiles.keyFor(
    baseKey,
    profileId: profileId ?? await Profiles.activeId(),
  );

  static Future<T> _locked<T>(String key, Future<T> Function() action) {
    final previous = _locks[key];
    final run =
        (previous == null ? Future<void>.value() : previous.catchError((_) {}))
            .then((_) => action());
    late final Future<void> tail;
    tail = run.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_locks[key], tail)) _locks.remove(key);
    });
    _locks[key] = tail;
    return run;
  }

  static List<Map<String, dynamic>>? _tryDecode(String? raw) {
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return [
        for (final e in decoded)
          if (e is Map) e.cast<String, dynamic>(),
      ];
    } catch (_) {
      return null;
    }
  }

  static Future<({List<Map<String, dynamic>> items, bool ok})> _readChecked(
    String key,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      String? raw;
      try {
        raw = prefs.getString(key);
      } catch (_) {
        raw = ''; // wrong type stored: corrupt
      }
      if (raw == null) {
        _badKeys.remove(key);
        return (items: <Map<String, dynamic>>[], ok: true);
      }
      final plain = await LocalStoreCrypto.decodeStored(prefs, key, raw);
      final items = plain == null ? null : _tryDecode(plain);
      if (items != null) {
        _badKeys.remove(key);
        return (items: items, ok: true);
      }
      String? backupRaw;
      try {
        backupRaw = prefs.getString('${key}_bak');
      } catch (_) {
        backupRaw = null;
      }
      final backupPlain = backupRaw == null
          ? null
          : await LocalStoreCrypto.decodeStored(
              prefs,
              '${key}_bak',
              backupRaw,
            );
      final recovered = backupPlain == null ? null : _tryDecode(backupPlain);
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

  /// Call only under the key's lock. Stored as a Keystore envelope
  /// (see LocalStoreCrypto); the backup copy is encrypted too, and a
  /// failed encryption never downgrades an encrypted key to plaintext
  /// except for an erasing empty write.
  static Future<bool> _writeUnlocked(
    String key,
    List<Map<String, dynamic>> items, {
    bool force = false,
    bool erase = false,
  }) async {
    if (!force && _badKeys.contains(key)) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      var wipeBackup = force || erase || items.isEmpty;
      if (!wipeBackup) {
        String? current;
        try {
          current = prefs.getString(key);
        } catch (_) {
          current = '';
        }
        if (current == null) {
          wipeBackup = true;
        } else {
          final plain = await LocalStoreCrypto.decodeStored(
            prefs,
            key,
            current,
          );
          if (plain != null && _tryDecode(plain) != null) {
            // Backup copy encrypted under the backup key's own AAD.
            if (!await LocalStoreCrypto.writePlain(
              prefs,
              '${key}_bak',
              plain,
            )) {
              return false;
            }
          } else {
            String? backupRaw;
            try {
              backupRaw = prefs.getString('${key}_bak');
            } catch (_) {
              backupRaw = null;
            }
            final backupPlain = backupRaw == null
                ? null
                : await LocalStoreCrypto.decodeStored(
                    prefs,
                    '${key}_bak',
                    backupRaw,
                  );
            if (backupPlain == null || _tryDecode(backupPlain) == null) {
              _badKeys.add(key);
              return false;
            }
          }
        }
      }
      if (!await LocalStoreCrypto.writePlain(
        prefs,
        key,
        jsonEncode(items),
      )) {
        return false;
      }
      _badKeys.remove(key);
      if (wipeBackup) {
        await prefs.remove('${key}_bak');
        await prefs.remove(LocalStoreCrypto.markerKey('${key}_bak'));
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> _update(
    String key,
    bool Function(List<Map<String, dynamic>> items) change, {
    bool erase = false,
  }) => _locked(key, () async {
    final read = await _readChecked(key);
    if (!read.ok) {
      if (erase) {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove('${key}_bak');
        } catch (_) {}
      }
      return false;
    }
    if (!change(read.items)) return true;
    return _writeUnlocked(key, read.items, erase: erase);
  });

  static List<OxideNote> _sorted(Iterable<OxideNote> notes) {
    final list = notes.toList()
      ..sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        return b.updatedAt.compareTo(a.updatedAt);
      });
    return list;
  }

  /// Pure search/filter over an already-loaded list (UI search field).
  static List<OxideNote> search(List<OxideNote> notes, String query) =>
      query.trim().isEmpty
      ? notes
      : [
          for (final n in notes)
            if (n.matches(query)) n,
        ];

  /// Notes in [profileId] (default: the active profile), pinned first,
  /// then most recently updated. [query] filters as in [search].
  static Future<List<OxideNote>> list({
    String? profileId,
    String query = '',
  }) async {
    final key = await _key(profileId);
    final read = await _readChecked(key);
    final notes = _sorted([
      for (final e in read.items)
        if (OxideNote.tryFromJson(e) case final n?) n,
    ]);
    return search(notes, query);
  }

  static String _newId() =>
      'n${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${(_counter++).toRadixString(36)}';

  static String _cap(String s, int max) =>
      s.length <= max ? s : s.substring(0, max);

  /// Creates a note. Returns null when refused or the write did not
  /// persist. Refusals: empty title and body; [sourceKind] given and
  /// not standard (private/onion clippings are never stored); a
  /// [sourceUrl] that fails [isClippableUrl]. Oversized text is
  /// truncated to the caps rather than losing the note. When the cap
  /// of [maxNotes] is reached the oldest unpinned note is dropped;
  /// if every note is pinned the create is refused.
  static Future<OxideNote?> create({
    String title = '',
    String body = '',
    String? sourceUrl,
    String? sourceTitle,
    TabKind? sourceKind,
    bool pinned = false,
    String? profileId,
  }) async {
    if (sourceKind != null && sourceKind != TabKind.standard) return null;
    if (title.trim().isEmpty && body.trim().isEmpty) return null;
    String? url;
    if (sourceUrl != null && sourceUrl.trim().isNotEmpty) {
      if (!isClippableUrl(sourceUrl)) return null;
      url = sourceUrl.trim();
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final note = OxideNote(
      id: _newId(),
      title: _cap(title.trim(), maxTitleChars),
      body: _cap(body.trim(), maxBodyChars),
      sourceUrl: url,
      sourceTitle: url == null
          ? null
          : _cap((sourceTitle ?? '').trim(), maxSourceTitleChars),
      pinned: pinned,
      createdAt: now,
      updatedAt: now,
    );
    final key = await _key(profileId);
    var added = false;
    final ok = await _update(key, (items) {
      final notes = [
        for (final e in items)
          if (OxideNote.tryFromJson(e) case final n?) n,
      ];
      if (notes.length >= maxNotes) {
        final droppable = _sorted(notes).reversed.where((n) => !n.pinned);
        if (droppable.isEmpty) return false;
        final dropId = droppable.first.id;
        items.removeWhere((e) => '${e['id']}' == dropId);
      }
      items.insert(0, note.toJson());
      added = true;
      return true;
    });
    return ok && added ? note : null;
  }

  /// Saves selected page text as a clipping. [sourceKind] is required
  /// so the standard-tab rule cannot be forgotten at a call site:
  /// private/onion tabs return null and store nothing.
  static Future<OxideNote?> clip({
    required String text,
    required String sourceUrl,
    required String sourceTitle,
    required TabKind sourceKind,
    String? profileId,
  }) => create(
    body: text,
    sourceUrl: sourceUrl,
    sourceTitle: sourceTitle,
    sourceKind: sourceKind,
    profileId: profileId,
  );

  /// Edits title/body and/or pin state. The source is immutable: a
  /// clipping keeps pointing at the page it came from.
  static Future<bool> update(
    String id, {
    String? title,
    String? body,
    bool? pinned,
    String? profileId,
  }) async {
    if (title != null &&
        body != null &&
        title.trim().isEmpty &&
        body.trim().isEmpty) {
      return false;
    }
    final key = await _key(profileId);
    var changed = false;
    final ok = await _update(key, (items) {
      for (var i = 0; i < items.length; i++) {
        if ('${items[i]['id']}' != id) continue;
        final existing = OxideNote.tryFromJson(items[i]);
        if (existing == null) return false;
        final next = existing.copyWith(
          title: title == null ? null : _cap(title.trim(), maxTitleChars),
          body: body == null ? null : _cap(body.trim(), maxBodyChars),
          pinned: pinned,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        if (next.title.trim().isEmpty && next.body.trim().isEmpty) {
          return false;
        }
        items[i] = next.toJson();
        changed = true;
        return true;
      }
      return false;
    });
    return ok && changed;
  }

  static Future<bool> setPinned(String id, bool pinned, {String? profileId}) =>
      update(id, pinned: pinned, profileId: profileId);

  static Future<bool> delete(String id, {String? profileId}) async {
    final key = await _key(profileId);
    var removed = false;
    final ok = await _update(key, (items) {
      final before = items.length;
      items.removeWhere((e) => '${e['id']}' == id);
      removed = items.length != before;
      return removed;
    }, erase: true);
    return ok && removed;
  }

  /// Erases every note in the profile, backup copy included.
  static Future<bool> clear({String? profileId}) async {
    final key = await _key(profileId);
    return _locked(key, () => _writeUnlocked(key, [], force: true));
  }
}
