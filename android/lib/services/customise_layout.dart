import 'dart:convert';

/// Customisable toolbar + overflow-menu layout (Appearance > Customise).
/// Stored as one JSON document in SettingsState.customiseLayoutJson:
/// `{toolbarOrder, toolbarHidden, menuOrder, menuHidden}` (lists of ids).
/// Unknown ids are dropped, missing ids fall back to their default slot, and
/// protected ids can never be hidden (the menu button opens the menu, and
/// Settings must stay reachable from it).

/// Bottom-dock buttons, in default order. `shortcut` is the optional
/// toolbar-shortcut button; it only renders when one is configured.
const List<String> kToolbarItemIds = [
  'search',
  'newTab',
  'burn',
  'tabs',
  'shortcut',
  'menu',
];

const Map<String, String> kToolbarItemLabels = {
  'search': 'Search',
  'newTab': 'New tab',
  'burn': 'Burn',
  'tabs': 'Tabs',
  'shortcut': 'Toolbar shortcut',
  'menu': 'Menu',
};

/// Hiding the menu button would strand every menu row, so it stays.
const Set<String> kToolbarProtectedIds = {'menu'};

/// Overflow-menu rows, in default order. Conditional rows (split view,
/// container tabs…) only render when the caller provides them; their slot in
/// the order is still honoured when they appear.
const List<String> kMenuItemIds = [
  'settings',
  'newTab',
  'containerTabs',
  'privateTab',
  'onionTab',
  'recentlyClosed',
  'find',
  'downloadMedia',
  'reader',
  'splitView',
  'readingList',
  'sendToDevice',
  'translate',
  'screenshot',
  'archivePage',
  'clipping',
  'addToHome',
  'desktop',
  'fillPassword',
  'siteControls',
  'pageArchives',
  'extensions',
  'bookmarks',
  'history',
  'downloads',
];

const Map<String, String> kMenuItemLabels = {
  'settings': 'Settings',
  'newTab': 'New tab',
  'containerTabs': 'New tab in container',
  'privateTab': 'New private tab',
  'onionTab': 'New onion tab',
  'recentlyClosed': 'Recently closed',
  'find': 'Find in page',
  'reader': 'Reader Mode',
  'splitView': 'Split view',
  'readingList': 'Save to Reading List',
  'sendToDevice': 'Send this tab to device',
  'translate': 'Translate page',
  'screenshot': 'Full-page screenshot',
  'archivePage': 'Archive page (local)',
  'downloadMedia': 'Download media',
  'clipping': 'Save clipping to Notes',
  'addToHome': 'Add to Home screen',
  'desktop': 'Desktop site',
  'fillPassword': 'Fill password',
  'siteControls': 'Site controls',
  'pageArchives': 'Page archives',
  'extensions': 'Extensions',
  'bookmarks': 'Bookmarks',
  'history': 'History',
  'downloads': 'Downloads',
};

/// Settings stays reachable even if everything else is hidden, and
/// Download media is compulsory on standard web pages (owner,
/// 2026): it must never be customised away and then look missing on
/// media sites. It still only renders on a standard web page.
const Set<String> kMenuProtectedIds = {'settings', 'downloadMedia'};

class CustomiseLayout {
  final List<String> toolbarOrder;
  final Set<String> toolbarHidden;
  final List<String> menuOrder;
  final Set<String> menuHidden;

  const CustomiseLayout({
    this.toolbarOrder = kToolbarItemIds,
    this.toolbarHidden = const {},
    this.menuOrder = kMenuItemIds,
    this.menuHidden = const {},
  });

  bool get isDefault =>
      toolbarHidden.isEmpty &&
      menuHidden.isEmpty &&
      _listEq(toolbarOrder, kToolbarItemIds) &&
      _listEq(menuOrder, kMenuItemIds);

  CustomiseLayout copyWith({
    List<String>? toolbarOrder,
    Set<String>? toolbarHidden,
    List<String>? menuOrder,
    Set<String>? menuHidden,
  }) => CustomiseLayout(
    toolbarOrder: toolbarOrder ?? this.toolbarOrder,
    toolbarHidden: toolbarHidden ?? this.toolbarHidden,
    menuOrder: menuOrder ?? this.menuOrder,
    menuHidden: menuHidden ?? this.menuHidden,
  );

  /// Visible toolbar ids in the user's order.
  List<String> get visibleToolbar => [
    for (final id in toolbarOrder)
      if (!toolbarHidden.contains(id)) id,
  ];

  bool menuVisible(String id) =>
      kMenuProtectedIds.contains(id) || !menuHidden.contains(id);

  String encode() => jsonEncode({
    'toolbarOrder': toolbarOrder,
    'toolbarHidden': toolbarHidden.toList(),
    'menuOrder': menuOrder,
    'menuHidden': menuHidden.toList(),
  });
}

bool _listEq(List<String> a, List<String> b) =>
    a.length == b.length &&
    List.generate(a.length, (i) => a[i] == b[i]).every((e) => e);

List<String> _cleanOrder(Object? raw, List<String> defaults) {
  final out = <String>[];
  if (raw is List) {
    for (final e in raw) {
      if (e is String && defaults.contains(e) && !out.contains(e)) out.add(e);
    }
  }
  // New rows from an app update slot in at their default position.
  for (var i = 0; i < defaults.length; i++) {
    if (!out.contains(defaults[i])) {
      out.insert(i.clamp(0, out.length), defaults[i]);
    }
  }
  return out;
}

Set<String> _cleanHidden(
  Object? raw,
  List<String> defaults,
  Set<String> protected,
) {
  final out = <String>{};
  if (raw is List) {
    for (final e in raw) {
      if (e is String && defaults.contains(e) && !protected.contains(e)) {
        out.add(e);
      }
    }
  }
  return out;
}

/// Parses the stored layout. Anything malformed falls back to defaults.
CustomiseLayout parseCustomiseLayout(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const CustomiseLayout();
    return CustomiseLayout(
      toolbarOrder: _cleanOrder(decoded['toolbarOrder'], kToolbarItemIds),
      toolbarHidden: _cleanHidden(
        decoded['toolbarHidden'],
        kToolbarItemIds,
        kToolbarProtectedIds,
      ),
      menuOrder: _cleanOrder(decoded['menuOrder'], kMenuItemIds),
      menuHidden: _cleanHidden(
        decoded['menuHidden'],
        kMenuItemIds,
        kMenuProtectedIds,
      ),
    );
  } catch (_) {
    return const CustomiseLayout();
  }
}

/// Reorder helper for ReorderableListView (newIndex already adjusted by caller
/// convention: this applies the standard `if (newIndex > oldIndex) newIndex--`).
List<String> movedOrder(List<String> order, int oldIndex, int newIndex) {
  final out = [...order];
  if (oldIndex < 0 || oldIndex >= out.length) return out;
  var target = newIndex;
  if (target > oldIndex) target--;
  target = target.clamp(0, out.length - 1);
  out.insert(target, out.removeAt(oldIndex));
  return out;
}
