import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../services/home_wallpaper.dart';
import '../services/app_language.dart';
import '../services/home_widgets.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'site_icon.dart';

/// Home content over the ember-sunset wallpaper: logo top
/// row, huge thin 24h clock, greeting + date + weather pill, slim frosted
/// search pill, 4x2 glass shortcut tiles with page dots, and weather /
/// now-playing / focus cards. The bottom menu is NOT part of this file:
/// Home keeps the app's previous bottom bar (Normal/Private/Tor mode pill
/// + search/tabs/Burn/menu bar, built in HomeScreen).
/// This file is presentation only and shows no invented data: the clock
/// and date are the device's, weather is opt-in (off = honest empty
/// state), now playing reads the native media session (empty when
/// nothing plays), focus is the local timer, shortcuts are the user's.

const _ember = Color(0xFFFF6B2B);
const _cream = Color(0xFFF7EFE6);
const _creamMuted = Color(0xFFCDBBA8);
const _warmBorder = Color(0xFFFFBE91);

TextStyle _t(double size, FontWeight weight, Color color, {double? ls}) =>
    TextStyle(
      fontFamily: OxideTypography.ui,
      fontSize: size,
      fontWeight: weight,
      letterSpacing: ls,
      color: color,
      height: 1.15,
    );

/// Clean glass: one uniform tint (gentle top-light gradient) over a real
/// backdrop blur, so the wallpaper horizon never cuts a sharp line
/// through a tile/card and no tile reads as a dark box stacked on a
/// lighter one. Small tiles pass [softShadow] to avoid the heavy offset
/// shadow that made them look double-layered.
BoxDecoration _glass({
  double radius = 20,
  double alpha = .52,
  bool softShadow = false,
}) => BoxDecoration(
  gradient: LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [
      const Color(0xFF2C1F19).withValues(alpha: alpha),
      const Color(0xFF130E0C).withValues(alpha: alpha + .06),
    ],
  ),
  borderRadius: BorderRadius.circular(radius),
  border: Border.all(color: _warmBorder.withValues(alpha: .32)),
  boxShadow: [
    BoxShadow(
      color: Colors.black.withValues(alpha: softShadow ? .22 : .35),
      blurRadius: softShadow ? 14 : 22,
      offset: Offset(0, softShadow ? 5 : 10),
    ),
  ],
);

Widget _frosted({
  required double radius,
  required Widget child,
  double alpha = .52,
  bool softShadow = false,
  bool blur = true,
}) {
  final box = DecoratedBox(
    decoration: _glass(radius: radius, alpha: alpha, softShadow: softShadow),
    child: child,
  );
  // Shortcut tiles pass blur:false. Eight simultaneous BackdropFilters
  // in the PageView (plus search/cards) intermittently dropped a tile
  // from the raster on device — hierarchy listed it, pixels were a gap
  // (YouTube/Reddit/Notion/Linear seen missing in turn). The tinted
  // gradient alone reads the same over the wallpaper.
  if (!blur) {
    return ClipRRect(borderRadius: BorderRadius.circular(radius), child: box);
  }
  return ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: BackdropFilter(
      filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
      child: box,
    ),
  );
}

/// Bundled brand logos for the default shortcuts: crisp vector marks in
/// brand colours (Simple Icons paths, CC0, with the white cutouts layered
/// back in), replacing the blurry glyphs extracted from concept art.
/// Known hosts always show these, so a fetched favicon can never swap in
/// a different size/background and break the grid's consistency. Other
/// shortcuts use their real favicon at the same fixed box size.
const homeLogoAssets = <String, String>{
  'youtube.com': 'assets/home/logo_youtube.svg',
  'github.com': 'assets/home/logo_github.svg',
  'x.com': 'assets/home/logo_x.svg',
  'figma.com': 'assets/home/logo_figma.svg',
  'reddit.com': 'assets/home/logo_reddit.svg',
  'twitch.tv': 'assets/home/logo_twitch.svg',
  'notion.so': 'assets/home/logo_notion.svg',
  'linear.app': 'assets/home/logo_linear.svg',
};

/// Optical size per logo inside the shared 30dp tile box, so a wide mark
/// (YouTube), a tall mark (Figma) and a dense mark (X) read at the same
/// visual weight instead of the same bounding box.
const homeLogoScale = <String, double>{
  'youtube.com': 1.0,
  'github.com': .92,
  'x.com': .80,
  'figma.com': 1.0,
  'reddit.com': .95,
  'twitch.tv': .88,
  'notion.so': .92,
  'linear.app': .92,
};

String? _homeLogoKey(String host) {
  final h = host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
  for (final k in homeLogoAssets.keys) {
    if (h == k || h.endsWith('.$k')) return k;
  }
  return null;
}

String? homeLogoForHost(String host) {
  final k = _homeLogoKey(host);
  return k == null ? null : homeLogoAssets[k];
}

double homeLogoScaleForHost(String host) =>
    homeLogoScale[_homeLogoKey(host)] ?? 1.0;

class HomeShortcut {
  final String title;
  final String url;
  final String initial;
  final Color color;
  const HomeShortcut({
    required this.title,
    required this.url,
    required this.initial,
    required this.color,
  });
  String get host => Uri.tryParse(url)?.host ?? '';
}

class HomeExactView extends StatefulWidget {
  final List<HomeShortcut> shortcuts;
  final String? profileName;
  final HomeWeatherData? weather;
  final HomeMediaData media;
  final HomeFocusData focus;

  final bool showClock;
  final bool showGreeting;
  final bool showShortcuts;
  final bool showWeather;
  final bool showNowPlaying;
  final bool showFocus;

  /// Drag-and-drop rearranging of the sections below. Off by default
  /// (Customize Home switch): no grip handles over the cards and no
  /// reorderable list, so Home reads clean. On: grips appear.
  final bool dragRearrange;

  /// Opens Customize Home (wallpaper + widget toggles). Replaces the old
  /// profile avatar (removed; Profiles lives in Settings).
  /// No top-right menu here: the bottom bar already has the Menu button,
  /// so a second 3-dot in the header was a duplicate (removed).
  final VoidCallback onCustomize;
  final VoidCallback onSearchTap;
  final ValueChanged<HomeShortcut> onShortcutTap;
  final ValueChanged<HomeShortcut> onShortcutLongPress;
  final VoidCallback onAddShortcut;
  final VoidCallback onWeatherTap;
  final VoidCallback onWeatherLongPress;
  final VoidCallback onMediaPlayPause;
  final VoidCallback onMediaNext;
  final VoidCallback onMediaPrevious;
  final ValueChanged<int> onMediaSeek;
  final VoidCallback onMediaQueue;

  /// Thumbnail tap: open the exact playing tab (no reload). Null or an
  /// empty tab id leaves the thumbnail inert.
  final ValueChanged<String>? onMediaOpen;
  final VoidCallback onFocusTap;
  final VoidCallback onFocusLongPress;

  const HomeExactView({
    super.key,
    required this.shortcuts,
    required this.profileName,
    required this.weather,
    required this.media,
    required this.focus,
    this.showClock = true,
    this.showGreeting = true,
    this.showShortcuts = true,
    this.showWeather = true,
    this.showNowPlaying = true,
    this.showFocus = true,
    this.dragRearrange = false,
    required this.onCustomize,
    required this.onSearchTap,
    required this.onShortcutTap,
    required this.onShortcutLongPress,
    required this.onAddShortcut,
    required this.onWeatherTap,
    required this.onWeatherLongPress,
    required this.onMediaPlayPause,
    required this.onMediaNext,
    required this.onMediaPrevious,
    required this.onMediaSeek,
    required this.onMediaQueue,
    this.onMediaOpen,
    required this.onFocusTap,
    required this.onFocusLongPress,
  });

  @override
  State<HomeExactView> createState() => _HomeExactViewState();
}

class _HomeExactViewState extends State<HomeExactView> {
  Timer? _timer;
  DateTime _now = DateTime.now();
  final _pageController = PageController();
  int _page = 0;

  /// Seek slider position while dragging (null = follow the session).
  double? _seekDrag;

  /// Drag-and-drop section order (persisted; see HomeSectionOrder).
  List<String> _sectionOrder = HomeSectionOrder.defaults;

  /// Seek target awaiting session confirmation, so the slider does not
  /// snap back to the stale end position while the seek lands.
  double? _seekPending;
  Timer? _seekPendingTimer;

  @override
  void initState() {
    super.initState();
    _arm();
    HomeSectionOrder.load().then((order) {
      if (mounted) setState(() => _sectionOrder = order);
    });
  }

  void _arm() {
    _timer?.cancel();
    final now = DateTime.now();
    _timer = Timer(
      Duration(seconds: 60 - now.second, milliseconds: -now.millisecond),
      () {
        if (!mounted) return;
        setState(() => _now = DateTime.now());
        _arm();
      },
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _seekPendingTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  static const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  @override
  void didUpdateWidget(HomeExactView old) {
    super.didUpdateWidget(old);
    final pending = _seekPending;
    final progress = widget.media.progress;
    if (pending != null &&
        progress != null &&
        (progress - pending).abs() < 0.03) {
      _seekPending = null;
      _seekPendingTimer?.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _topRow(),
        if (widget.showClock || widget.showGreeting) ...[
          const SizedBox(height: 14),
          _clockBlock(),
        ],
        const SizedBox(height: 12),
        _searchPill(),
        const SizedBox(height: 12),
        _reorderableSections(),
      ],
    );
  }

  /// Home sections in the user's saved order. Dragging is opt-in
  /// (Customize Home): off = plain column, no grips over the cards;
  /// on = drag by the grip at a section's top-centre. Order persists
  /// either way; hidden sections keep their place in the stored order.
  Widget _reorderableSections() {
    final sections = <String, Widget>{
      if (widget.showShortcuts) 'shortcuts': _shortcutPages(),
      if (widget.showWeather) 'weather': _weatherCard(),
      if (widget.showNowPlaying) 'nowPlaying': _nowPlayingCard(),
      if (widget.showFocus) 'focus': _focusCard(),
    };
    final visible = [
      for (final id in _sectionOrder)
        if (sections.containsKey(id)) id,
    ];
    if (visible.isEmpty) return const SizedBox.shrink();
    if (!widget.dragRearrange) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < visible.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            sections[visible[i]]!,
          ],
        ],
      );
    }
    return ReorderableListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: visible.length,
      onReorder: (oldIndex, newIndex) {
        setState(() {
          if (newIndex > oldIndex) newIndex--;
          final movedVisible = [...visible];
          final id = movedVisible.removeAt(oldIndex);
          movedVisible.insert(newIndex, id);
          // Merge back into the full stored order (hidden sections
          // keep their slots).
          var i = 0;
          _sectionOrder = [
            for (final existing in _sectionOrder)
              if (sections.containsKey(existing))
                movedVisible[i++]
              else
                existing,
          ];
        });
        HomeSectionOrder.save(_sectionOrder);
      },
      proxyDecorator: (child, index, animation) => Material(
        type: MaterialType.transparency,
        child: AnimatedBuilder(
          animation: animation,
          builder: (context, child) =>
              Transform.scale(scale: 1 + 0.02 * animation.value, child: child),
          child: child,
        ),
      ),
      itemBuilder: (context, index) {
        final id = visible[index];
        return Padding(
          key: ValueKey('home-section-$id'),
          padding: EdgeInsets.only(
            bottom: index == visible.length - 1 ? 0 : 12,
          ),
          child: Stack(
            children: [
              sections[id]!,
              // Grip at top-centre: card titles sit left and controls
              // right, so the centre top edge is free on every section.
              Positioned(
                top: 4,
                left: 0,
                right: 0,
                child: Center(
                  child: ReorderableDragStartListener(
                    index: index,
                    child: Semantics(
                      button: true,
                      label: 'Drag to rearrange $id section',
                      child: Container(
                        width: 40,
                        height: 24,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.28),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const OxideIcon(
                          'grip',
                          size: 16,
                          color: _creamMuted,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _topRow() {
    return Row(
      children: [
        SvgPicture.asset(
          'assets/icons/ic_oxide_logo.svg',
          width: 27,
          height: 27,
        ),
        const SizedBox(width: 9),
        Text('Oxide'.tr, style: _t(20, FontWeight.w600, _cream)),
        const Spacer(),
        Semantics(
          button: true,
          label: 'Customize Home'.tr,
          child: GestureDetector(
            onTap: widget.onCustomize,
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF1A100D).withValues(alpha: .45),
                border: Border.all(
                  color: _warmBorder.withValues(alpha: .65),
                  width: 1.4,
                ),
              ),
              child: const Center(
                child: OxideIcon('tune', size: 19, color: _cream),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _clockBlock() {
    final h = _now.hour;
    final greeting = h < 12
        ? 'Good morning'
        : h < 18
        ? 'Good afternoon'
        : 'Good evening';
    final name = widget.profileName?.trim();
    final hh = h.toString().padLeft(2, '0');
    final mm = _now.minute.toString().padLeft(2, '0');
    final date =
        '${_days[_now.weekday - 1]}, ${_months[_now.month - 1]} ${_now.day}';
    final w = widget.weather;
    final shadow = [
      Shadow(color: Colors.black.withValues(alpha: .5), blurRadius: 16),
    ];
    return Column(
      children: [
        if (widget.showClock)
          Transform.scale(
            scaleX: .94,
            child: Text(
              '$hh:$mm',
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 67,
                fontWeight: FontWeight.w300,
                height: 1.02,
                letterSpacing: .5,
                color: _cream,
                shadows: shadow,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        if (widget.showGreeting) ...[
          const SizedBox(height: 3),
          Text(
            name == null || name.isEmpty ? greeting : '$greeting, $name',
            style: _t(17.5, FontWeight.w500, _cream).copyWith(shadows: shadow),
          ),
        ],
        if (widget.showGreeting) ...[
          const SizedBox(height: 5),
          SizedBox(
            height: 28,
            child: Stack(
              children: [
                Center(
                  child: Text(
                    date,
                    style: _t(
                      14,
                      FontWeight.w400,
                      _creamMuted,
                    ).copyWith(shadows: shadow),
                  ),
                ),
                if (widget.showWeather)
                  Align(
                    alignment: Alignment.centerRight,
                    child: Semantics(
                      button: true,
                      label: w == null
                          ? 'Weather is off. Tap to add your city.'
                          : 'Weather ${w.tempC.round()} degrees, ${w.condition}',
                      child: GestureDetector(
                        onTap: widget.onWeatherTap,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1A100D)
                                .withValues(alpha: .48),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: _warmBorder.withValues(alpha: .35),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              OxideIcon(
                                w?.iconName ?? 'moon',
                                size: 14,
                                color: const Color(0xFFFFC46B),
                              ),
                              const SizedBox(width: 5),
                              Text(
                                w == null ? '--°' : '${w.tempC.round()}°',
                                style: _t(13, FontWeight.w600, _cream),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// Slim search pill (fix): 48dp dark frosted glass, not a
  /// tall orange gradient. Search icon + clear placeholder, then a small
  /// solid-ember go button. The whole pill is one tap target that opens
  /// search.
  Widget _searchPill() {
    return Semantics(
      button: true,
      label: 'Search or enter address'.tr,
      onTap: widget.onSearchTap,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Material(
            color: const Color(0xFF1A100D).withValues(alpha: .58),
            child: InkWell(
              onTap: widget.onSearchTap,
              borderRadius: BorderRadius.circular(999),
              child: Container(
                height: 48,
                padding: const EdgeInsets.fromLTRB(15, 0, 6, 0),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: _warmBorder.withValues(alpha: .34)),
                ),
                child: Row(
                  children: [
                    const OxideIcon('search', size: 19, color: _creamMuted),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Search or enter address'.tr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _t(
                          14.5,
                          FontWeight.w400,
                          _cream.withValues(alpha: .85),
                        ),
                      ),
                    ),
                    Container(
                      width: 36,
                      height: 36,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: _ember,
                      ),
                      child: const Center(
                        child: OxideIcon(
                          'arrow_right',
                          size: 17,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Shortcut grid (fix): smaller 68dp tiles in a proper
  /// 4x2 grid, every logo in the same 30dp box at a consistent optical
  /// size, label under the logo. Page dots show the real page count.
  Widget _shortcutPages() {
    final items = widget.shortcuts;
    final pages = <List<HomeShortcut?>>[];
    for (var i = 0; i < items.length; i += 8) {
      pages.add(items.sublist(i, math.min(i + 8, items.length)));
    }
    if (pages.isEmpty || pages.last.length == 8) pages.add([]);
    pages.last.add(null); // Add tile lives after the last shortcut.
    return Column(
      children: [
        SizedBox(
          height: 144,
          child: PageView.builder(
            controller: _pageController,
            itemCount: pages.length,
            onPageChanged: (p) => setState(() => _page = p),
            itemBuilder: (context, p) {
              final page = pages[p];
              return Column(
                children: [
                  for (var row = 0; row < 2; row++) ...[
                    if (row == 1) const SizedBox(height: 8),
                    Row(
                      children: [
                        for (var col = 0; col < 4; col++) ...[
                          if (col > 0) const SizedBox(width: 8),
                          Expanded(
                            child: row * 4 + col < page.length
                                ? _tile(page[row * 4 + col])
                                : const SizedBox(height: 68),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              );
            },
          ),
        ),
        if (pages.length > 1) ...[
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < pages.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i == _page ? _ember : _cream.withValues(alpha: .38),
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }

  /// One logo, always in a 30dp box: bundled vector brand mark for the
  /// default sites, the site's real favicon (28dp, centred) for the
  /// user's own shortcuts, or a plain initial chip until it loads.
  Widget _tileIcon(HomeShortcut s) {
    final logo = homeLogoForHost(s.host);
    if (logo != null) {
      final size = 30 * homeLogoScaleForHost(s.host);
      return SizedBox(
        width: 30,
        height: 30,
        child: Center(
          child: SvgPicture.asset(logo, width: size, height: size),
        ),
      );
    }
    return SizedBox(
      width: 30,
      height: 30,
      child: Center(
        child: SiteIcon(
          host: s.host,
          size: 28,
          fetchMissing: true,
          fallback: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: s.color.withValues(alpha: .20),
              border: Border.all(color: s.color.withValues(alpha: .45)),
            ),
            child: Center(
              child: Text(
                s.initial,
                style: _t(
                  14,
                  FontWeight.w700,
                  s.color.computeLuminance() < .18 ? _cream : s.color,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tile(HomeShortcut? s) {
    if (s == null) {
      return Semantics(
        button: true,
        label: 'Add shortcut'.tr,
        child: GestureDetector(
          onTap: widget.onAddShortcut,
          child: _frosted(
            radius: 16,
            alpha: .72,
            softShadow: true,
            blur: false,
            child: SizedBox(
              height: 68,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const OxideIcon('plus', size: 22, color: _cream),
                  const SizedBox(height: 4),
                  Text('Add'.tr, style: _t(11.5, FontWeight.w500, _cream)),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return Semantics(
      key: ValueKey('home-shortcut-${s.url}'),
      button: true,
      label: 'Open ${s.title}',
      hint: 'Long press for shortcut options',
      child: GestureDetector(
        onTap: () => widget.onShortcutTap(s),
        onLongPress: () => widget.onShortcutLongPress(s),
        child: _frosted(
          radius: 16,
          alpha: .72,
          softShadow: true,
          blur: false,
          child: SizedBox(
            height: 68,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _tileIcon(s),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    s.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: _t(11.5, FontWeight.w500, _cream),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _weatherCard() {
    final w = widget.weather;
    return Semantics(
      button: true,
      label: w == null
          ? 'Weather is off. Tap to add your city.'
          : 'Weather in ${w.city}: ${w.tempC.round()} degrees, ${w.condition}',
      child: GestureDetector(
        onTap: widget.onWeatherTap,
        onLongPress: widget.onWeatherLongPress,
        child: _frosted(
          radius: 20,
          // Weather off is one compact honest row, not a tall empty card
          // with a fake flat chart.
          child: w == null
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
                  child: Row(
                    children: [
                      const OxideIcon(
                        'moon',
                        size: 21,
                        color: Color(0xFFFFC46B),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Weather is off'.tr,
                              style: _t(14, FontWeight.w500, _cream),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Tap to add your city'.tr,
                              style: _t(12.5, FontWeight.w400, _creamMuted),
                            ),
                          ],
                        ),
                      ),
                      Text('--°', style: _t(16, FontWeight.w500, _creamMuted)),
                      const SizedBox(width: 4),
                      const OxideIcon(
                        'chevron_right',
                        size: 18,
                        color: _creamMuted,
                      ),
                    ],
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.fromLTRB(16, 13, 16, 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 5,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                OxideIcon(
                                  w.iconName,
                                  size: 21,
                                  color: const Color(0xFFFFC46B),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${w.tempC.round()}°',
                                  style: _t(27, FontWeight.w500, _cream),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              w.city.isEmpty
                                  ? w.condition
                                  : '${w.condition} · ${w.city}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: _t(14, FontWeight.w500, _cream),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'H:${w.highC.round()}°  L:${w.lowC.round()}°',
                              style: _t(12.5, FontWeight.w400, _creamMuted),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        flex: 6,
                        child: _WeatherChart(points: w.hourly, empty: false),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  /// Now Playing: auto-shows whatever tab media the real
  /// native media session reports (YouTube etc.) — session artwork
  /// thumbnail, title, artist/host, seek slider when the site reports a
  /// duration, prev/play-pause/next. No session = honest empty state;
  /// no stock art, no fake shuffle/like toggles.
  Widget _nowPlayingCard() {
    final m = widget.media;
    final subtitle = !m.hasMedia
        ? 'Media from your tabs appears here'
        : [
            if (m.artist.isNotEmpty) m.artist,
            if (m.host.isNotEmpty && m.host != m.artist) m.host,
          ].join(' · ');
    return _frosted(
      radius: 20,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 16, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              button: m.hasMedia && m.tabId.isNotEmpty,
              label: 'Open playing tab'.tr,
              child: GestureDetector(
                onTap: m.hasMedia && m.tabId.isNotEmpty
                    ? () => widget.onMediaOpen?.call(m.tabId)
                    : null,
                behavior: HitTestBehavior.opaque,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      color: _ember.withValues(alpha: m.hasMedia ? .20 : .10),
                      border: Border.all(
                        color: _warmBorder.withValues(alpha: .30),
                      ),
                    ),
                    child: m.artwork != null
                        ? Image.memory(
                            m.artwork!,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, __, ___) => const Center(
                              child: OxideIcon(
                                'list_music',
                                size: 34,
                                color: _ember,
                              ),
                            ),
                          )
                        : Center(
                            child: OxideIcon(
                              'list_music',
                              size: 34,
                              color: m.hasMedia ? _ember : _creamMuted,
                            ),
                          ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          m.hasMedia && m.title.isNotEmpty
                              ? m.title
                              : 'Nothing playing'.tr,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _t(16, FontWeight.w600, _cream),
                        ),
                      ),
                      Semantics(
                        button: true,
                        label: 'Open media queue'.tr,
                        child: GestureDetector(
                          onTap: widget.onMediaQueue,
                          behavior: HitTestBehavior.opaque,
                          child: const Padding(
                            padding: EdgeInsets.fromLTRB(8, 4, 0, 4),
                            child: OxideIcon(
                              'list_music',
                              size: 19,
                              color: _creamMuted,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle.isEmpty ? 'Now playing' : subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: _t(13, FontWeight.w400, _creamMuted),
                  ),
                  const SizedBox(height: 6),
                  if (m.canSeek) ...[
                    Semantics(
                      label: 'Seek'.tr,
                      child: SliderTheme(
                        data: SliderThemeData(
                          trackHeight: 3,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 7,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 14,
                          ),
                          activeTrackColor: OxideColors.accentPrimary,
                          inactiveTrackColor: _cream.withValues(alpha: .22),
                          thumbColor: OxideColors.accentGradientStart,
                        ),
                        child: Slider(
                          value: (_seekDrag ?? _seekPending ?? m.progress ?? 0)
                              .clamp(0, 1),
                          onChanged: (v) => setState(() => _seekDrag = v),
                          onChangeEnd: (v) {
                            // Never seek to exactly 100%: that ends the
                            // track, Gecko deactivates the media session,
                            // and seek-back then had nothing to act on
                            // (stuck at 6:12/6:12). Land 1s before end.
                            final targetMs = (v * m.durationMs).round().clamp(
                              0,
                              m.durationMs > 1000
                                  ? m.durationMs - 1000
                                  : m.durationMs,
                            );
                            widget.onMediaSeek(targetMs);
                            _seekPendingTimer?.cancel();
                            _seekPendingTimer = Timer(
                              const Duration(seconds: 3),
                              () {
                                if (mounted) {
                                  setState(() => _seekPending = null);
                                }
                              },
                            );
                            setState(() {
                              _seekDrag = null;
                              _seekPending = m.durationMs > 0
                                  ? targetMs / m.durationMs
                                  : null;
                            });
                          },
                        ),
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          HomeMediaData.formatTime(
                            _seekDrag != null
                                ? (_seekDrag! * m.durationMs).round()
                                : _seekPending != null
                                ? (_seekPending! * m.durationMs).round()
                                : m.positionMs,
                          ),
                          style: _t(11.5, FontWeight.w400, _creamMuted),
                        ),
                        Text(
                          HomeMediaData.formatTime(m.durationMs),
                          style: _t(11.5, FontWeight.w400, _creamMuted),
                        ),
                      ],
                    ),
                  ] else
                    _progressBar(m.progress ?? 0, height: 3),
                  const SizedBox(height: 6),
                  Opacity(
                    opacity: m.hasMedia ? 1 : .38,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _mediaButton(
                          'skip_back',
                          'Previous track',
                          m.hasMedia ? widget.onMediaPrevious : null,
                          size: 22,
                        ),
                        const SizedBox(width: 22),
                        Semantics(
                          button: true,
                          label: m.playing ? 'Pause' : 'Play',
                          child: GestureDetector(
                            onTap: m.hasMedia ? widget.onMediaPlayPause : null,
                            child: Container(
                              width: 44,
                              height: 44,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: LinearGradient(
                                  colors: [
                                    Color(0xFFFF7A33),
                                    Color(0xFFF2541B),
                                  ],
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                ),
                              ),
                              child: Center(
                                child: OxideIcon(
                                  m.playing ? 'pause' : 'play',
                                  size: 20,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 22),
                        _mediaButton(
                          'skip_forward',
                          'Next track',
                          m.hasMedia ? widget.onMediaNext : null,
                          size: 22,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mediaButton(
    String icon,
    String label,
    VoidCallback? onTap, {
    Color color = _cream,
    double size = 20,
  }) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: OxideIcon(icon, size: size, color: color),
        ),
      ),
    );
  }

  Widget _progressBar(double fraction, {double height = 4}) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: SizedBox(
        height: height,
        child: Stack(
          children: [
            Container(color: _cream.withValues(alpha: .22)),
            FractionallySizedBox(
              widthFactor: fraction.clamp(0, 1),
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Color(0xFFFF8A3D), Color(0xFFF2541B)],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _focusCard() {
    final f = widget.focus;
    return Semantics(
      button: true,
      label:
          'Focus, ${f.percent} percent of goal, ${f.todayLabel}. '
          '${f.running ? 'Tap to pause' : 'Tap to start'}',
      child: GestureDetector(
        onTap: widget.onFocusTap,
        onLongPress: widget.onFocusLongPress,
        child: _frosted(
          radius: 20,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _ember.withValues(alpha: .14),
                        border: Border.all(
                          color: _ember.withValues(alpha: .45),
                        ),
                      ),
                      child: const Center(
                        child: OxideIcon('target', size: 18, color: _ember),
                      ),
                    ),
                    const SizedBox(width: 11),
                    Text(
                      'Focus'.tr,
                      style: _t(14.5, FontWeight.w500, _creamMuted),
                    ),
                    const Spacer(),
                    Text(
                      '${f.percent}%',
                      style: _t(14.5, FontWeight.w600, const Color(0xFFFFB27A)),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 45),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 2),
                      Text(
                        f.running
                            ? 'Deep work session'
                            : f.todaySeconds > 0
                            ? 'Focus session paused'
                            : 'Start a focus session'.tr,
                        style: _t(15.5, FontWeight.w600, _cream),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        f.todayLabel,
                        style: _t(12.5, FontWeight.w400, _creamMuted),
                      ),
                      const SizedBox(height: 10),
                      _progressBar(f.fraction),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WeatherChart extends StatelessWidget {
  final List<(String, double)> points;
  final bool empty;
  const _WeatherChart({required this.points, required this.empty});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SizedBox(
          height: 52,
          child: CustomPaint(
            painter: _ChartPainter(points, empty),
            child: const SizedBox.expand(),
          ),
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: 14,
          child: LayoutBuilder(
            builder: (context, constraints) => Stack(
              children: [
                for (var i = 0; i < points.length; i++)
                  if (empty || points[i].$1.isNotEmpty)
                    Positioned(
                      left:
                          (constraints.maxWidth - 34) * i / (points.length - 1),
                      width: 34,
                      child: Text(
                        empty ? '--' : points[i].$1,
                        textAlign: i == 0
                            ? TextAlign.left
                            : i == points.length - 1
                            ? TextAlign.right
                            : TextAlign.center,
                        style: _t(10.5, FontWeight.w400, _creamMuted),
                      ),
                    ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ChartPainter extends CustomPainter {
  final List<(String, double)> points;
  final bool empty;
  const _ChartPainter(this.points, this.empty);

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    final temps = [for (final p in points) p.$2];
    var lo = temps.reduce(math.min);
    var hi = temps.reduce(math.max);
    if (hi - lo < 2) {
      hi += 1;
      lo -= 1;
    }
    final pad = 5.0;
    Offset at(int i) {
      final x = pad + (size.width - pad * 2) * i / (points.length - 1);
      final y =
          size.height - 6 - (size.height - 16) * (temps[i] - lo) / (hi - lo);
      return Offset(x, y);
    }

    final pts = [for (var i = 0; i < points.length; i++) at(i)];
    final line = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 0; i < pts.length - 1; i++) {
      final mid = Offset(
        (pts[i].dx + pts[i + 1].dx) / 2,
        (pts[i].dy + pts[i + 1].dy) / 2,
      );
      line.quadraticBezierTo(pts[i].dx, pts[i].dy, mid.dx, mid.dy);
    }
    line.lineTo(pts.last.dx, pts.last.dy);

    final fill = Path.from(line)
      ..lineTo(pts.last.dx, size.height)
      ..lineTo(pts.first.dx, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = ui.Gradient.linear(Offset(0, 0), Offset(0, size.height), [
          _ember.withValues(alpha: empty ? .05 : .30),
          _ember.withValues(alpha: 0),
        ]),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = _ember.withValues(alpha: empty ? .35 : .95)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
    if (!empty) {
      for (final p in pts) {
        canvas.drawCircle(p, 3, Paint()..color = const Color(0xFFFFB27A));
        canvas.drawCircle(p, 1.6, Paint()..color = _ember);
      }
    }
  }

  @override
  bool shouldRepaint(_ChartPainter old) =>
      old.points != points || old.empty != empty;
}

/// Full-bleed built-in Home wallpaper: the selected HD
/// scene (Ember Hills by default) with a dark vignette so glass and
/// text stay readable over any of them.
class HomeExactWallpaper extends StatelessWidget {
  final String preset;
  const HomeExactWallpaper({super.key, this.preset = 'ember'});

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.asset(
          HomeWallpaper.presetAsset(preset),
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: .34),
                Colors.transparent,
                Colors.black.withValues(alpha: .42),
              ],
              stops: const [0, .42, 1],
            ),
          ),
        ),
      ],
    );
  }
}
