import 'package:flutter/material.dart';

import 'batch_b_models.dart';
import 'tab_model.dart';

/// Local tab groups. Groups never sync. Only standard tabs can join one.

const int kMaxTabGroups = 10;
const int kMaxSavedPerGroup = 50;
const int kMaxGroupNameLength = 24;

/// Colours a group can use (ARGB). Chosen for contrast on the dark theme; not part of the design spec.
const List<int> kTabGroupColors = [
  0xFFFF6B2B,
  0xFF22C55E,
  0xFF3B82F6,
  0xFFEAB308,
  0xFFEC4899,
];

/// Trims, collapses spaces, removes control characters, and limits the length. Empty becomes "Group".
String sanitizeGroupName(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'[\u0000-\u001F\u007F]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned.isEmpty) return 'Group';
  return cleaned.length > kMaxGroupNameLength
      ? cleaned.substring(0, kMaxGroupNameLength).trim()
      : cleaned;
}

/// The address of a tab from a group, kept on disk so it can be reopened after a restart.
class SavedGroupTab {
  final String url;
  final String title;
  final DateTime savedAt;
  const SavedGroupTab({
    required this.url,
    required this.title,
    required this.savedAt,
  });

  Map<String, dynamic> toJson() => {
    'url': url,
    'title': title,
    'at': savedAt.millisecondsSinceEpoch,
  };

  /// Null for anything that is not a usable http(s) address.
  static SavedGroupTab? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final url = raw['url'];
    if (url is! String) return null;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty ||
        isOnionHost(uri.host))
      return null;
    final title = raw['title'];
    final at = raw['at'];
    return SavedGroupTab(
      url: url,
      title: title is String ? title : '',
      savedAt: DateTime.fromMillisecondsSinceEpoch(at is num ? at.toInt() : 0),
    );
  }
}

class TabGroup {
  final String id;
  final String name;
  final int colorValue;
  final bool collapsed;

  /// Addresses not reopened since the last save. Open tabs of the group are in the tab list, not here.
  final List<SavedGroupTab> saved;

  const TabGroup({
    required this.id,
    required this.name,
    required this.colorValue,
    this.collapsed = false,
    this.saved = const [],
  });

  Color get color => Color(colorValue);

  TabGroup copyWith({
    String? name,
    int? colorValue,
    bool? collapsed,
    List<SavedGroupTab>? saved,
  }) {
    return TabGroup(
      id: id,
      name: name ?? this.name,
      colorValue: colorValue ?? this.colorValue,
      collapsed: collapsed ?? this.collapsed,
      saved: saved ?? this.saved,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'color': colorValue,
    'collapsed': collapsed,
    'saved': saved.map((s) => s.toJson()).toList(),
  };

  /// Null when the id is missing. An unknown colour falls back to the first one.
  static TabGroup? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String || id.isEmpty) return null;
    final name = raw['name'];
    final color = raw['color'];
    final collapsed = raw['collapsed'];
    final savedRaw = raw['saved'];
    final saved = savedRaw is List
        ? savedRaw
              .map(SavedGroupTab.tryFromJson)
              .whereType<SavedGroupTab>()
              .take(kMaxSavedPerGroup)
              .toList()
        : <SavedGroupTab>[];
    return TabGroup(
      id: id,
      name: sanitizeGroupName(name is String ? name : ''),
      colorValue: color is int && kTabGroupColors.contains(color)
          ? color
          : kTabGroupColors.first,
      collapsed: collapsed == true,
      saved: saved,
    );
  }
}

/// Tabs to show in the switcher. Members of a collapsed group are hidden.
List<TabModel> visibleTabs(List<TabModel> tabs, List<TabGroup> groups) {
  final collapsed = {
    for (final g in groups)
      if (g.collapsed) g.id,
  };
  return tabs
      .where((t) => t.groupId == null || !collapsed.contains(t.groupId))
      .toList();
}
