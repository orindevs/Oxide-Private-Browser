import 'dart:typed_data';

import 'package:flutter/material.dart';

enum TabKind { standard, privateTab, onion }

/// How long a standard tab may go unused before the tab grid files it under
/// "Inactive". Pinned and active tabs are never inactive, however old.
const Duration kInactiveTabThreshold = Duration(days: 21);

/// (Private isolation): the only rule that lets Tor run. Only an onion tab counts.
/// A regular Private tab (TabKind.privateTab) never starts Tor, never shows Tor UI, and never routes through Tor.
bool torNeededFor(Iterable<TabKind> kinds) =>
    kinds.any((k) => k == TabKind.onion);

/// Whether Tor should be running at all: an onion tab always needs it;
/// the opt-in prewarm setting also keeps the daemon warm
/// from app launch so the first onion tab opens without the bootstrap
/// wait. Prewarm never routes standard/private tabs through Tor — it
/// only starts the daemon — and it stays off until onboarding is done,
/// so Tor never connects before the user has seen the app. Default off:
/// connecting reveals Tor use to the network and costs battery/data.
bool torWantedFor(
  Iterable<TabKind> kinds, {
  required bool prewarmOnLaunch,
  required bool onboardingComplete,
}) => torNeededFor(kinds) || (prewarmOnLaunch && onboardingComplete);

extension TabKindX on TabKind {
  bool get isPrivate => this == TabKind.privateTab || this == TabKind.onion;
  bool get isOnion => this == TabKind.onion;

  String get label {
    switch (this) {
      case TabKind.standard:
        return 'Standard';
      case TabKind.privateTab:
        return 'Private';
      case TabKind.onion:
        return 'Onion';
    }
  }
}

class TabModel {
  final String id;
  final String title;
  final String url; // full url
  final String displayHost;
  final String displayPath;
  final TabKind kind;
  final bool isLoading;

  /// GeckoView reported no activity for a while. The load is still running; nothing is completed.
  final bool isSlow;
  final double progress; // 0.1
  final bool canGoBack;
  final bool canGoForward;
  final bool isBookmarked;
  final int blockedCount;
  final Color thumbColorA;
  final Color thumbColorB;

  /// When the user last had this tab in front (auto-close). Null means never recorded.
  final DateTime? lastActiveAt;

  /// Site icon, memory only. Shown only when [faviconHost] matches
  /// [displayHost]; the provider stores it in display form (port/IPv6
  /// brackets included) so that comparison holds on any port.
  final Uint8List? favicon;
  final String faviconHost;

  /// The local tab group this standard tab belongs to, or null.
  final String? groupId;

  /// Container slot, 0-based, or null for a tab with no container. Standard tabs only.
  final int? containerSlot;

  /// The user-created Space this standard tab belongs to, or null when
  /// no Space owns it yet (no Spaces created, or its Space was deleted
  /// with no same-profile Space to move to). Private and onion tabs
  /// never carry a Space. Two Spaces on the same profile hold disjoint
  /// sets of standard tabs through this id.
  final String? spaceId;

  /// Pinned by the user. Standard tabs only: a pinned tab is exempt from
  /// auto-close and from the Inactive section, and the pin is kept in the
  /// saved session so it survives a restart.
  final bool isPinned;

  /// Sleeping (standard tabs only): the native Gecko session was closed
  /// to free memory and only this model (title/address) is kept. Opening
  /// the tab recreates the session and reloads the address from scratch
  /// — scroll position, form state and in-page history are not kept.
  /// Cookies/storage are untouched. Kept in the saved session so a
  /// restored tab starts asleep instead of loading at startup.
  final bool isSleeping;

  const TabModel({
    required this.id,
    required this.title,
    required this.url,
    required this.displayHost,
    this.displayPath = '',
    this.kind = TabKind.standard,
    this.isLoading = false,
    this.isSlow = false,
    this.progress = 1.0,
    this.canGoBack = false,
    this.canGoForward = false,
    this.isBookmarked = false,
    this.blockedCount = 0,
    this.thumbColorA = const Color(0xFF2A2A30),
    this.thumbColorB = const Color(0xFF1C1C1F),
    this.lastActiveAt,
    this.favicon,
    this.faviconHost = '',
    this.groupId,
    this.containerSlot,
    this.spaceId,
    this.isPinned = false,
    this.isSleeping = false,
  });

  bool get isSecure => url.startsWith('https://') || url.startsWith('oxide://');
  bool get isOnion => kind == TabKind.onion;
  bool get isPrivate => kind.isPrivate;

  /// Inactive-section membership: a standard tab that is not in front, not
  /// pinned, and was last in front at least [kInactiveTabThreshold] ago.
  /// A tab with no recorded [lastActiveAt] is never inactive.
  bool isInactive({
    required DateTime now,
    required bool isActive,
    Duration threshold = kInactiveTabThreshold,
  }) =>
      kind == TabKind.standard &&
      !isActive &&
      !isPinned &&
      lastActiveAt != null &&
      now.difference(lastActiveAt!) >= threshold;

  TabModel copyWith({
    String? id,
    String? title,
    String? url,
    String? displayHost,
    String? displayPath,
    TabKind? kind,
    bool? isLoading,
    bool? isSlow,
    double? progress,
    bool? canGoBack,
    bool? canGoForward,
    bool? isBookmarked,
    int? blockedCount,
    Color? thumbColorA,
    Color? thumbColorB,
    DateTime? lastActiveAt,
    Uint8List? favicon,
    String? faviconHost,
    String? groupId,
    bool clearGroup = false,
    int? containerSlot,
    bool clearContainer = false,
    String? spaceId,
    bool clearSpace = false,
    bool? isPinned,
    bool? isSleeping,
  }) {
    return TabModel(
      id: id ?? this.id,
      title: title ?? this.title,
      url: url ?? this.url,
      displayHost: displayHost ?? this.displayHost,
      displayPath: displayPath ?? this.displayPath,
      kind: kind ?? this.kind,
      isLoading: isLoading ?? this.isLoading,
      isSlow: isSlow ?? this.isSlow,
      progress: progress ?? this.progress,
      canGoBack: canGoBack ?? this.canGoBack,
      canGoForward: canGoForward ?? this.canGoForward,
      isBookmarked: isBookmarked ?? this.isBookmarked,
      blockedCount: blockedCount ?? this.blockedCount,
      thumbColorA: thumbColorA ?? this.thumbColorA,
      thumbColorB: thumbColorB ?? this.thumbColorB,
      lastActiveAt: lastActiveAt ?? this.lastActiveAt,
      favicon: favicon ?? this.favicon,
      faviconHost: faviconHost ?? this.faviconHost,
      groupId: clearGroup ? null : (groupId ?? this.groupId),
      containerSlot: clearContainer
          ? null
          : (containerSlot ?? this.containerSlot),
      spaceId: clearSpace ? null : (spaceId ?? this.spaceId),
      isPinned: isPinned ?? this.isPinned,
      isSleeping: isSleeping ?? this.isSleeping,
    );
  }

  static TabModel newTab({
    required String id,
    TabKind kind = TabKind.standard,
    int? containerSlot,
    String? spaceId,
  }) {
    return TabModel(
      id: id,
      containerSlot: kind == TabKind.standard ? containerSlot : null,
      spaceId: kind == TabKind.standard ? spaceId : null,
      title: 'New Tab',
      url: 'oxide://newtab',
      displayHost: 'oxide://newtab',
      displayPath: '',
      kind: kind,
      isLoading: false,
      progress: 0,
      blockedCount: 0,
      thumbColorA: const Color(0xFF2A2A30),
      thumbColorB: const Color(0xFF1C1C1F),
      lastActiveAt: DateTime.now(),
    );
  }
}

/// Toast copy for a single closed tab.
/// Standard tabs are named by their page title, falling back to the host
/// when the title is missing or is just the address. Private and onion tabs
/// deliberately stay generic: their title/host must not linger in a toast
/// (or be announced by TalkBack) after the session has been wiped.
String closedTabToastMessage(TabModel tab) {
  if (tab.kind.isPrivate) return 'Tab closed';

  String clean(String value) => value
      .replaceAll(RegExp(r'[\u0000-\u001F\u007F]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  var name = clean(tab.title);
  final titleLooksLikeAddress =
      name.contains('://') || name.toLowerCase().startsWith('www.');
  if (name.isEmpty || titleLooksLikeAddress || name == 'New Tab') {
    name = clean(tab.displayHost);
    if (name.isEmpty) {
      final uri = Uri.tryParse(tab.url);
      name = uri?.scheme == 'oxide' ? '' : uri?.host ?? '';
    }
    if (name.isEmpty || name == 'oxide://newtab') name = 'New Tab';
  }

  const maxNameLength = 42;
  final characters = name.characters;
  if (characters.length > maxNameLength) {
    var shortened = characters.take(maxNameLength - 1).toString().trimRight();
    final lastSpace = shortened.lastIndexOf(' ');
    // Prefer a word boundary when one is reasonably close to the limit.
    if (lastSpace >= maxNameLength ~/ 2) {
      shortened = shortened.substring(0, lastSpace).trimRight();
    }
    name = '$shortened…';
  }
  return 'Closed $name';
}

/// Custom SVG icon for a tab's favicon slot (no generic icons, DESIGN.md).
String tabIconName(TabModel tab) {
  if (tab.isOnion) return 'onion_circuit';
  if (tab.isPrivate) return 'incognito_glasses';
  return 'globe';
}
