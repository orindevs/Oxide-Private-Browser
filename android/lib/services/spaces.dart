import 'dart:convert';
import 'dart:ui' show Color;

import 'package:shared_preferences/shared_preferences.dart';

import '../models/settings_model.dart' show AccentColorSetting, kContainerSlots;
import '../models/tab_model.dart';
import 'local_store_crypto.dart';
import 'profiles.dart';

/// Spaces: one local switch that ties together the pieces Oxide already
/// has — a profile (local data namespace), an optional tab group, an
/// optional container slot and a theme colour. Each user-created Space
/// also owns its standard tabs ([TabModel.spaceId]): switching a Space
/// switches the profile, applies its accent colour and shows only that
/// Space's tabs, even when two Spaces share the same profile. A Space
/// with no tabs yet opens a fresh Home tab of its own.
/// Local and AI-free: a Space is a handful of ids, a name and a colour in
/// `spaces_v1` on this device. It stores no addresses, no history and
/// nothing leaves the device; there is no account and no sync.
/// Isolation, honestly:
/// - The profile part separates Oxide's local lists only (see
/// [Profiles.isolationNote]). Gecko site data — cookies, logins, site
/// storage — is shared across profiles and therefore across Spaces,
/// *unless* the tab is container-bound: a container tab's site data is
/// kept apart from other containers and from uncontained tabs.
/// - Standard tabs carry their Space id in the per-profile saved
/// session, so separation survives a restart. Tabs that predate Spaces
/// (or whose Space was deleted) are claimed by the first Space bound
/// to their profile; creating a second Space starts it empty. Tab
/// groups themselves are per-profile, so a group can hold tabs from
/// more than one Space on that profile — the grid only shows the
/// active Space's members.
/// - Settings are shared too; a Space's theme colour is applied by
/// setting the shared accent, so it recolours the whole app until
/// another Space (or Settings > Appearance) changes it.
/// - Private and onion tabs never join a Space, a group or a container.
/// Spaces only ever focus or open standard tabs.
class OxideSpace {
  const OxideSpace({
    required this.id,
    required this.name,
    required this.profileId,
    this.groupId,
    this.containerSlot,
    required this.colorValue,
    required this.createdAt,
    this.isDerived = false,
  });

  final String id;
  final String name;

  /// The profile this Space switches to ([Profiles.defaultId] or a
  /// created profile id).
  final String profileId;

  /// Optional tab group to focus, or null for no group binding.
  final String? groupId;

  /// Optional container slot (0.[kContainerSlots]-1) to focus/open in,
  /// or null for no container binding.
  final int? containerSlot;

  /// Theme colour (ARGB), one of [Spaces.colors].
  final int colorValue;
  final int createdAt;

  /// True for the implicit one-per-profile Spaces shown before the user
  /// creates any of their own. Derived Spaces are never persisted and
  /// cannot be deleted; they simply mirror the profile list.
  final bool isDerived;

  Color get color => Color(colorValue);

  /// The shared accent this Space's colour applies on switch.
  AccentColorSetting get accent => Spaces.accentForColor(colorValue);

  OxideSpace copyWith({
    String? name,
    String? profileId,
    String? groupId,
    bool clearGroup = false,
    int? containerSlot,
    bool clearContainer = false,
    int? colorValue,
  }) => OxideSpace(
    id: id,
    name: name ?? this.name,
    profileId: profileId ?? this.profileId,
    groupId: clearGroup ? null : (groupId ?? this.groupId),
    containerSlot: clearContainer
        ? null
        : (containerSlot ?? this.containerSlot),
    colorValue: colorValue ?? this.colorValue,
    createdAt: createdAt,
    isDerived: isDerived,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'profile': profileId,
    if (groupId != null) 'group': groupId,
    if (containerSlot != null) 'container': containerSlot,
    'color': colorValue,
    'at': createdAt,
  };

  static OxideSpace? tryFromJson(Map<String, dynamic> e) {
    final id = '${e['id'] ?? ''}'.trim();
    final name = Spaces.sanitizeName('${e['name'] ?? ''}');
    final profileId = '${e['profile'] ?? ''}'.trim();
    if (!Spaces.isValidId(id) || name.isEmpty) return null;
    if (profileId != Profiles.defaultId && !Profiles.isValidId(profileId)) {
      return null;
    }
    final groupRaw = e['group'];
    final groupId = groupRaw is String && groupRaw.trim().isNotEmpty
        ? groupRaw.trim()
        : null;
    final slotRaw = e['container'];
    final slot = slotRaw is num ? slotRaw.toInt() : null;
    final colorRaw = e['color'];
    final at = e['at'];
    return OxideSpace(
      id: id,
      name: name,
      profileId: profileId,
      groupId: groupId,
      containerSlot: slot != null && slot >= 0 && slot < kContainerSlots
          ? slot
          : null,
      colorValue: colorRaw is int && Spaces.colors.contains(colorRaw)
          ? colorRaw
          : Spaces.colors.first,
      createdAt: at is num ? at.toInt() : 0,
    );
  }
}

class Spaces {
  Spaces._();

  static const int maxSpaces = 12;
  static const int maxNameChars = 32;

  static const String _kSpaces = 'spaces_v1';
  static const String _kActive = 'spaces_active_v1';

  /// Space theme colours (ARGB). Each maps to one shared accent setting,
  /// so a Space's colour is a real app theme, not just a chip tint.
  /// Ember first: the default OLED/ember look.
  static const List<int> colors = [
    0xFFFF6B2B, // Oxide Ember
    0xFFA855F7, // Tor Violet
    0xFF3B82F6, // Cobalt Blue
    0xFF22C55E, // Emerald
    0xFFD4D4D8, // Monochrome
  ];

  static AccentColorSetting accentForColor(int colorValue) =>
      switch (colorValue) {
        0xFFA855F7 => AccentColorSetting.torViolet,
        0xFF3B82F6 => AccentColorSetting.cobaltBlue,
        0xFF22C55E => AccentColorSetting.emerald,
        0xFFD4D4D8 => AccentColorSetting.monochrome,
        _ => AccentColorSetting.oxideEmber,
      };

  /// User-facing honesty copy, shared by the Spaces sheet and docs.
  static const String isolationNote =
      'Each Space has its own tabs and colour, all on this device. '
      'Switching Space shows only that Space\'s tabs and opens its '
      'profile, with its history, bookmarks and settings. Tabs you '
      'already had stay in the first Space for that profile, so a '
      'new Space starts fresh. A Space with a container also keeps '
      'website cookies and logins apart; without one, Spaces on '
      'the same profile share them. Deleting a Space keeps its '
      'tabs. Private and Tor tabs never join a Space and stay '
      'separate.';

  static bool _listBad = false;
  static Future<void>? _tail;
  static int _counter = 0;

  static bool isValidId(String id) => RegExp(r'^[a-z0-9_]{1,64}$').hasMatch(id);

  /// Trims, collapses whitespace, drops control characters, caps length.
  /// Empty stays empty (callers decide whether that is an error).
  static String sanitizeName(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'[\u0000-\u001F\u007F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.length > maxNameChars
        ? cleaned.substring(0, maxNameChars).trim()
        : cleaned;
  }

  /// Why [name] cannot be used, or null when it can.
  static String? nameError(
    String name,
    Iterable<OxideSpace> existing, {
    String? excludingId,
  }) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'Give the Space a name.';
    if (trimmed.length > maxNameChars) {
      return 'Keep the name under $maxNameChars characters.';
    }
    final clash = existing.any(
      (s) =>
          s.id != excludingId && s.name.toLowerCase() == trimmed.toLowerCase(),
    );
    if (clash) return 'A Space with that name already exists.';
    return null;
  }

  static Future<T> _locked<T>(Future<T> Function() action) {
    final previous = _tail;
    final run =
        (previous == null ? Future<void>.value() : previous.catchError((_) {}))
            .then((_) => action());
    late final Future<void> tail;
    tail = run.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_tail, tail)) _tail = null;
    });
    _tail = tail;
    return run;
  }

  /// Stored Spaces in creation order. Empty before the user creates one
  /// (see [effective] for the derived per-profile fallback).
  static Future<List<OxideSpace>> list() async {
    final stored = await _readStored();
    return [...stored]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  static Future<List<OxideSpace>> _readStored() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      String? raw;
      try {
        raw = await LocalStoreCrypto.readPlain(prefs, _kSpaces);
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
            if (OxideSpace.tryFromJson(e.cast<String, dynamic>()) case final s?)
              if (seen.add(s.id)) s,
      ];
    } catch (_) {
      // Corrupt list: report none and refuse writes rather than
      // overwriting recoverable data.
      _listBad = true;
      return const [];
    }
  }

  static Future<bool> _writeStored(List<OxideSpace> spaces) async {
    if (_listBad) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      return LocalStoreCrypto.writePlain(
        prefs,
        _kSpaces,
        jsonEncode([for (final s in spaces) s.toJson()]),
      );
    } catch (_) {
      return false;
    }
  }

  /// The Spaces to show: the user's own when any exist, otherwise one
  /// derived Space per profile so the switcher still unifies profiles
  /// (and their colours) before anything is created.
  static List<OxideSpace> effective(
    List<OxideSpace> stored,
    List<OxideProfile> profiles,
  ) {
    if (stored.isNotEmpty) return stored;
    return [
      for (var i = 0; i < profiles.length; i++)
        OxideSpace(
          id: 'profile_${profiles[i].id}',
          name: profiles[i].name,
          profileId: profiles[i].id,
          colorValue: colors[i % colors.length],
          createdAt: profiles[i].createdAt,
          isDerived: true,
        ),
    ];
  }

  /// The persisted active Space id, or null when none was chosen yet.
  static Future<String?> activeId() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kActive)?.trim() ?? '';
      return raw.isEmpty ? null : raw;
    } catch (_) {
      return null;
    }
  }

  /// Which of [spaces] is active: the persisted choice when it still
  /// exists, else the first Space bound to [activeProfileId], else the
  /// first Space. Null only when there are no Spaces at all.
  static OxideSpace? resolveActive(
    List<OxideSpace> spaces, {
    String? persistedId,
    required String activeProfileId,
  }) {
    if (spaces.isEmpty) return null;
    for (final s in spaces) {
      if (s.id == persistedId) return s;
    }
    for (final s in spaces) {
      if (s.profileId == activeProfileId) return s;
    }
    return spaces.first;
  }

  static Future<bool> setActive(String id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setString(_kActive, id);
    } catch (_) {
      return false;
    }
  }

  /// Creates a Space (not switched to). Null when the name is invalid or
  /// taken, the cap is reached, a binding is out of range, or the write
  /// did not persist. The profile must exist.
  static Future<OxideSpace?> create({
    required String name,
    required String profileId,
    String? groupId,
    int? containerSlot,
    int colorValue = 0xFFFF6B2B,
  }) => _locked(() async {
    final all = await list();
    if (all.length >= maxSpaces) return null;
    if (nameError(name, all) != null) return null;
    if (containerSlot != null &&
        (containerSlot < 0 || containerSlot >= kContainerSlots)) {
      return null;
    }
    final profiles = await Profiles.list();
    if (!profiles.any((p) => p.id == profileId)) return null;
    final now = DateTime.now();
    var id =
        's${now.microsecondsSinceEpoch.toRadixString(36)}'
        '${(_counter++).toRadixString(36)}';
    while (all.any((s) => s.id == id)) {
      id = '${id}x';
    }
    final space = OxideSpace(
      id: id,
      name: sanitizeName(name),
      profileId: profileId,
      groupId: groupId != null && groupId.trim().isNotEmpty
          ? groupId.trim()
          : null,
      containerSlot: containerSlot,
      colorValue: colors.contains(colorValue) ? colorValue : colors.first,
      createdAt: now.millisecondsSinceEpoch,
    );
    final stored = await _readStored();
    if (!await _writeStored([...stored, space])) return null;
    return space;
  });

  /// Deletes a stored Space. Derived Spaces and unknown ids refuse.
  /// Deleting the active Space clears the persisted choice; the caller
  /// falls back via [resolveActive] and must reassign the Space's tabs
  /// (see BrowserNotifier) — deleting a Space never deletes its tabs.
  /// Profile/group/container data is untouched.
  static Future<bool> delete(String id) => _locked(() async {
    if (!isValidId(id)) return false;
    final stored = await _readStored();
    if (!stored.any((s) => s.id == id)) return false;
    if (!await _writeStored([
      for (final s in stored)
        if (s.id != id) s,
    ])) {
      return false;
    }
    if (await activeId() == id) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_kActive);
      } catch (_) {}
    }
    return true;
  });

  /// Removes stored Spaces bound to a deleted profile, so a switch
  /// can never aim at a profile that no longer exists.
  static Future<void> deleteForProfile(String profileId) => _locked(() async {
    final stored = await _readStored();
    final kept = [
      for (final s in stored)
        if (s.profileId != profileId) s,
    ];
    if (kept.length == stored.length) return;
    await _writeStored(kept);
    final active = await activeId();
    if (active != null && !kept.any((s) => s.id == active)) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_kActive);
      } catch (_) {}
    }
  });

  /// The next/previous Space for a swipe, wrapping around. Null when
  /// there is nowhere to go (fewer than two Spaces).
  static OxideSpace? neighbour(
    List<OxideSpace> spaces,
    String? currentId, {
    required bool forward,
  }) {
    if (spaces.length < 2) return null;
    final idx = spaces.indexWhere((s) => s.id == currentId);
    if (idx < 0) return forward ? spaces.first : spaces.last;
    final next = forward
        ? (idx + 1) % spaces.length
        : (idx - 1 + spaces.length) % spaces.length;
    return spaces[next];
  }

  /// Whether [tab] belongs to [space]: a standard tab carrying the
  /// Space's id. Derived (per-profile) Spaces own no tabs of their
  /// own — unassigned tabs are theirs by fallback, so the pre-Spaces
  /// behaviour is unchanged until the user creates a Space.
  /// Private/onion tabs never belong to a Space.
  static bool ownsTab(OxideSpace space, TabModel tab) {
    if (tab.kind != TabKind.standard) return false;
    if (space.isDerived) return tab.spaceId == null;
    return tab.spaceId == space.id;
  }

  /// The open standard tab a switch to [space] should focus, or null
  /// when the caller should open a fresh one in that Space. Only the
  /// Space's own tabs are candidates, so a switch can never land on
  /// another Space's tab. A tab matching both the group and the
  /// container wins, then group-only, then container-only, then the
  /// Space's most recently used tab.
  static TabModel? focusTabFor(OxideSpace space, List<TabModel> tabs) {
    TabModel? groupOnly;
    TabModel? containerOnly;
    TabModel? mostRecent;
    for (final t in tabs) {
      if (!ownsTab(space, t)) continue;
      final groupMatch = space.groupId != null && t.groupId == space.groupId;
      final containerMatch =
          space.containerSlot != null && t.containerSlot == space.containerSlot;
      if (groupMatch && containerMatch) return t;
      if (groupMatch) groupOnly ??= t;
      if (containerMatch) containerOnly ??= t;
      if (mostRecent == null ||
          (t.lastActiveAt ?? DateTime(0)).isAfter(
            mostRecent.lastActiveAt ?? DateTime(0),
          )) {
        mostRecent = t;
      }
    }
    return groupOnly ?? containerOnly ?? mostRecent;
  }

  /// Test seam: forget corrupt-list state (mock prefs were reset).
  static void debugReset() {
    _listBad = false;
  }
}
