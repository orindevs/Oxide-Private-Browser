import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/app_language.dart';

import '../state/burn_scope.dart';
import '../models/tab_model.dart';
import 'downloads_screen.dart';
import 'extensions_screen.dart';
import 'history_screen.dart';
import 'p2_screens.dart';
import '../state/browser_provider.dart';
import '../models/settings_model.dart';
import '../state/private_session.dart';
import '../widgets/oxide_toast.dart';
import '../state/settings_provider.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../theme/tor_home_palette.dart';
import '../services/customise_layout.dart';
import '../widgets/overflow_menu_sheet.dart';
import '../widgets/motion_transitions.dart';
import '../services/home_customization.dart';
import '../services/home_wallpaper.dart';
import '../widgets/wallpaper_picker.dart';
import '../widgets/coach_marks.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_glass.dart';
import '../widgets/oxide_layout.dart';
import '../widgets/oxide_pressable.dart';
import '../widgets/recently_closed_sheet.dart';
import '../widgets/site_icon.dart';
import '../widgets/home_concept.dart';
import '../widgets/home_exact.dart';
import '../services/home_widgets.dart';
import '../services/profiles.dart';
import '../widgets/tor_home_parts.dart';
import '../widgets/dialog_controllers.dart';
import '../services/data_store.dart';
import '../services/platform_service.dart';
import '../services/local_suggestions.dart';
import '../services/command_palette.dart';
import '../widgets/command_palette_sheet.dart';
import 'settings_screen.dart';
import '../services/top_sites.dart';
import '../widgets/local_suggestion_rows.dart';
import '../theme/oxide_route.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class HomeScreen extends ConsumerStatefulWidget {
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenTabGrid;
  final VoidCallback onBurn;
  final ValueChanged<String> onOpenUrl;
  final ValueChanged<String> onSearch;

  /// Now Playing thumbnail tap: select the exact playing tab.
  final ValueChanged<String>? onOpenMediaTab;

  const HomeScreen({
    super.key,
    required this.onOpenSettings,
    required this.onOpenTabGrid,
    required this.onBurn,
    required this.onOpenUrl,
    required this.onSearch,
    this.onOpenMediaTab,
  });

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  void _showTelemetrySheet() {
    HapticFeedback.selectionClick();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => const _TelemetrySheet(),
    );
  }

  final GlobalKey _moreKey = GlobalKey();

  /// True while the Private Home biometric toggle is checking
  /// availability / authenticating, so the switch shows progress
  /// instead of snapping back (which read as "toggle not working")
  /// and double taps cannot race two prompts.
  bool _lockToggleBusy = false;
  List<PrivateDialEntry> _privateDials = kPrivateSpeedDial;

  // Concept Home widgets: opt-in weather, native media
  // session, local focus timer, profile name for the greeting.
  HomeWeatherData? _weather;
  HomeMediaData _media = HomeMediaData.empty;
  HomeFocusData _focus = const HomeFocusData(
    running: false,
    todaySeconds: 0,
    goalMinutes: 180,
  );
  String? _profileName;
  Timer? _mediaTimer;
  Timer? _focusTimer;
  final ScrollController _homeScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _loadPrivateDials();
    HomeWallpaper.ensureLoaded();
    HomeCustomization.ensureLoaded();
    // Rebuild Home content when Customize toggles / wallpaper change
    // (the wallpaper stack listens itself; clock/widget flags are read
    // in the content child).
    HomeWallpaper.state.addListener(_onHomePrefsChanged);
    HomeCustomization.state.addListener(_onHomePrefsChanged);
    _loadHomeWidgets();
    _mediaTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshMedia(),
    );
    _focusTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
      final f = await HomeFocus.load();
      if (mounted && f.running) setState(() => _focus = f);
    });
  }

  void _onHomePrefsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    HomeWallpaper.state.removeListener(_onHomePrefsChanged);
    HomeCustomization.state.removeListener(_onHomePrefsChanged);
    _mediaTimer?.cancel();
    _focusTimer?.cancel();
    _homeScroll.dispose();
    super.dispose();
  }

  /// Weather fetches directly, outside Tor. In a Tor/private session
  /// only the saved copy is shown; nothing is fetched.
  bool get _weatherFetchBlocked =>
      ref.read(torProvider).phase != TorPhase.off ||
      (ref.read(browserProvider).activeTab?.isPrivate ?? false);

  Future<void> _loadHomeWidgets() async {
    final weather = _weatherFetchBlocked
        ? await HomeWeather.cached()
        : await HomeWeather.load(
            onFresh: (fresh) {
              if (mounted) setState(() => _weather = fresh);
            },
          );
    final focus = await HomeFocus.load();
    final profile = await Profiles.active();
    if (!mounted) return;
    setState(() {
      _weather = weather;
      _focus = focus;
      _profileName = profile.name == Profiles.defaultName ? null : profile.name;
    });
    _refreshMedia();
  }

  Future<void> _refreshMedia() async {
    final media = await HomeMedia.state();
    if (!mounted) return;
    if (media.hasMedia != _media.hasMedia ||
        media.title != _media.title ||
        media.artist != _media.artist ||
        media.host != _media.host ||
        media.playing != _media.playing ||
        media.tabId != _media.tabId ||
        media.positionMs != _media.positionMs ||
        media.durationMs != _media.durationMs ||
        !identical(media.artwork, _media.artwork)) {
      setState(() => _media = media);
    }
  }

  Future<void> _mediaControl(String action) async {
    HapticFeedback.selectionClick();
    await HomeMedia.control(action);
    Future<void>.delayed(const Duration(milliseconds: 450), _refreshMedia);
  }

  Future<void> _mediaSeek(int positionMs) async {
    await HomeMedia.seekTo(positionMs);
    Future<void>.delayed(const Duration(milliseconds: 450), _refreshMedia);
  }

  /// Now Playing queue button: opens the Media Queue (current session +
  /// saved playlist), not the tab grid it used to open.
  void _openMediaQueue() {
    HapticFeedback.selectionClick();
    Navigator.of(context).push(
      OxidePageRoute(
        builder: (queueContext) => MediaPlaylistScreen(
          nowPlaying: _media,
          // Decide from the live session, not Home's last poll, so a
          // quick second tap in the queue toggles the right way.
          onMediaPlayPause: () async {
            final live = await HomeMedia.state();
            await _mediaControl(live.playing ? 'pause' : 'play');
          },
          onMediaNext: () => _mediaControl('next'),
          onMediaPrevious: () => _mediaControl('previous'),
          onOpenMediaTab: widget.onOpenMediaTab,
          onOpen: (url) {
            Navigator.of(queueContext).pop();
            widget.onOpenUrl(url);
          },
        ),
      ),
    );
  }

  /// Weather opt-in: type a city, pick the right match (region/country
  /// shown so same-named cities are not confused), or Save for the first
  /// match. No location is read and nothing is sent until the user types
  /// and searches; turning off deletes the saved city and cache.
  /// Weather errors arrive as English sentences (one carries the typed
  /// city); translate at display, keeping the city untranslated.
  String? _weatherErrorText(String? error) {
    if (error == null) return null;
    const prefix = 'Could not find “';
    const suffix = '”. Check the spelling.';
    if (error.startsWith(prefix) && error.endsWith(suffix)) {
      return 'Could not find “{0}”. Check the spelling.'.trf([
        error.substring(prefix.length, error.length - suffix.length),
      ]);
    }
    return error.tr;
  }

  /// Translated form of [CommandPalette.scopeNotice] (same condition).
  String? _scopeNotice(OmniboxScope scope, CommandTabKind kind) {
    if (CommandPalette.scopeNotice(scope, kind) == null) return null;
    return scope == OmniboxScope.history
        ? 'History is not shown in {0} tabs.'.trf([kind.label.tr])
        : 'Bookmarks are not shown in {0} tabs.'.trf([kind.label.tr]);
  }

  void _showWeatherDialog() {
    HapticFeedback.selectionClick();
    if (_weatherFetchBlocked) {
      OxideToast.show(
        context,
        'Weather is not fetched in private or Tor sessions.'.tr,
      );
      return;
    }
    final controller = TextEditingController(text: _weather?.city ?? '');
    var busy = false;
    var searching = false;
    var searched = false;
    String? error;
    List<HomeWeatherCity> matches = const [];
    Timer? debounce;
    var searchSeq = 0;

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<void> save(Future<String?> Function() action) async {
            if (busy) return;
            setSheetState(() {
              busy = true;
              error = null;
            });
            final err = await action();
            if (!ctx.mounted) return;
            if (err != null) {
              setSheetState(() {
                busy = false;
                error = err;
              });
              return;
            }
            final data = await HomeWeather.cached();
            if (!mounted) return;
            setState(() => _weather = data);
            if (ctx.mounted) Navigator.of(ctx).pop();
          }

          void queueSearch(String text) {
            debounce?.cancel();
            final seq = ++searchSeq;
            if (text.trim().length < 2) {
              setSheetState(() {
                matches = const [];
                searching = false;
              });
              return;
            }
            setSheetState(() => searching = true);
            debounce = Timer(const Duration(milliseconds: 350), () async {
              final found = await HomeWeather.searchCities(text);
              if (!ctx.mounted || seq != searchSeq) return;
              setSheetState(() {
                searching = false;
                searched = true;
                matches = found ?? const [];
                error = found == null
                    ? 'Weather service did not answer. Try again.'.tr
                    : null;
              });
            });
          }

          // Keyboard-aware: the dialog shrinks to the space above the
          // keyboard, the results list scrolls inside what is left,
          // and the buttons stay pinned below it — nothing overlaps.
          final media = MediaQuery.of(ctx);
          final keyboard = media.viewInsets.bottom;
          final maxContentHeight = (media.size.height - keyboard - 230).clamp(
            200.0,
            520.0,
          );
          return AlertDialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 24,
            ),
            title: Text('Home weather'.tr),
            content: SizedBox(
              width: double.maxFinite,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxContentHeight),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (keyboard == 0) ...[
                      Text(
                        ('Optional and off by default. Type a city and Oxide '
                                'fetches its weather from Open-Meteo. No location is '
                                'read and nothing is sent until you search for a city.')
                            .tr,
                      ),
                      const SizedBox(height: 14),
                    ],
                    TextField(
                      controller: controller,
                      autofocus: _weather == null,
                      textInputAction: TextInputAction.done,
                      onChanged: queueSearch,
                      onSubmitted: (_) =>
                          save(() => HomeWeather.enable(controller.text)),
                      decoration: InputDecoration(
                        hintText: 'City name'.tr,
                        errorText: _weatherErrorText(error),
                        suffixIcon: searching
                            ? const Padding(
                                padding: EdgeInsets.all(12),
                                child: SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              )
                            : null,
                      ),
                    ),
                    if (matches.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          children: [
                            for (final city in matches)
                              ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: const OxideIcon('map_pin', size: 18),
                                title: Text(city.label),
                                onTap: busy
                                    ? null
                                    : () => save(
                                        () => HomeWeather.enableCity(city),
                                      ),
                              ),
                          ],
                        ),
                      ),
                    ] else if (searched &&
                        !searching &&
                        controller.text.trim().length >= 2 &&
                        error == null) ...[
                      const SizedBox(height: 10),
                      Text('No matching city. Check the spelling.'.tr),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              if (_weather != null)
                TextButton(
                  onPressed: busy
                      ? null
                      : () async {
                          await HomeWeather.disable();
                          if (!mounted) return;
                          setState(() => _weather = null);
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        },
                  child: Text('Turn off'.tr),
                ),
              TextButton(
                onPressed: busy ? null : () => Navigator.of(ctx).pop(),
                child: Text('Cancel'.tr),
              ),
              FilledButton(
                onPressed: busy
                    ? null
                    : () => save(() => HomeWeather.enable(controller.text)),
                child: Text(busy ? 'Saving…'.tr : 'Save city'.tr),
              ),
            ],
          );
        },
      ),
    ).whenComplete(() {
      debounce?.cancel();
      controller.dispose();
    });
  }

  void _showFocusGoalDialog() {
    HapticFeedback.selectionClick();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => OxideGlassSheet(
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(
                  'Daily focus goal'.tr,
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text('Stored only on this device.'.tr),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Wrap(
                  spacing: 8,
                  children: [
                    for (final m in [60, 120, 180, 240, 300])
                      ChoiceChip(
                        label: Text(
                          m < 60 ? '{0}m'.trf([m]) : '{0}h'.trf([m ~/ 60]),
                        ),
                        selected: _focus.goalMinutes == m,
                        onSelected: (_) async {
                          final f = await HomeFocus.setGoalMinutes(m);
                          if (!mounted) return;
                          setState(() => _focus = f);
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        },
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _loadPrivateDials() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('private_speed_dials_v1');
    if (raw == null) return;
    try {
      final list = (jsonDecode(raw) as List)
          .map(
            (e) => PrivateDialEntry(
              e['title'] as String,
              e['url'] as String,
              'globe',
            ),
          )
          .toList();
      if (list.isNotEmpty && mounted) setState(() => _privateDials = list);
    } catch (_) {}
  }

  Future<void> _savePrivateDials() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'private_speed_dials_v1',
      jsonEncode([
        for (final d in _privateDials) {'title': d.title, 'url': d.url},
      ]),
    );
  }

  void _switchMode(TabKind kind) {
    final b = ref.read(browserProvider);
    // Standard mode lands in the active Space, never on another
    // Space's tab.
    final existing = b.visibleTabsForKind(kind);
    if (existing.isEmpty) {
      ref.read(browserProvider.notifier).createTab(kind: kind);
    } else {
      final id = b.activeTabIdFor(kind);
      ref
          .read(browserProvider.notifier)
          .selectTab(existing.any((t) => t.id == id) ? id! : existing.first.id);
    }
  }

  /// Segmented browsing-mode switcher directly above search. One contained
  /// ember-glass bar (pitch-black on Private) instead of loose chips floating
  /// over home content; counts stay visible without looking like tab labels.
  Widget _modeChips(TabKind current) {
    final b = ref.watch(browserProvider);
    int c(TabKind k) => b.visibleTabsForKind(k).length;
    final priv = current == TabKind.privateTab;
    final onion = current == TabKind.onion;

    Widget segment(String label, String icon, TabKind k) {
      final selected = current == k;
      final selectedColor = switch (k) {
        TabKind.standard => OxideColors.accentPrimary,
        TabKind.privateTab => OxideColors.privateInk,
        TabKind.onion => TorHomePalette.accent,
      };
      final foreground = selected
          ? (k == TabKind.privateTab ? OxideColors.privateBlack : Colors.white)
          : (priv ? OxideColors.privateMuted : OxideColors.textSecondary);
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          label: '$label browsing, ${c(k)} ${c(k) == 1 ? 'tab' : 'tabs'}',
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: selected
                ? null
                : () {
                    HapticFeedback.selectionClick();
                    _switchMode(k);
                  },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              height: 42,
              decoration: BoxDecoration(
                color: selected ? selectedColor : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                boxShadow: selected && !priv
                    ? [
                        BoxShadow(
                          color: selectedColor.withValues(alpha: 0.28),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ]
                    : null,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OxideIcon(icon, size: 16, color: foreground),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label.tr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 12.5,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: foreground,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    constraints: const BoxConstraints(minWidth: 20),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? Colors.black.withValues(alpha: 0.18)
                          : (priv
                                ? OxideColors.privateChip
                                : OxideColors.surfaceElevated),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${c(k)}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: foreground,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final bar = Container(
      padding: const EdgeInsets.all(4),
      decoration: priv
          ? BoxDecoration(
              color: OxideColors.privateGraphite,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: OxideColors.privateSearchBorder),
            )
          : OxideGlass.decoration(
              context,
              radius: 999,
              active: !onion,
              base: onion ? const Color(0xFF171021) : null,
            ),
      child: Row(
        children: [
          segment('Normal', 'globe', TabKind.standard),
          segment('Private', 'mask', TabKind.privateTab),
          segment('Tor', 'onion_circuit', TabKind.onion),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: bar,
    );
  }

  Widget _pasteButton({required Color color}) => Tooltip(
    message: 'Paste and go'.tr,
    child: _bottomIconButton(
      label: 'Paste and go'.tr,
      onTap: _pasteAndGo,
      child: OxideIcon('clipboard', size: 19, color: color),
    ),
  );

  Future<void> _pasteAndGo() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      OxideToast.show(context, 'Clipboard is empty.');
      return;
    }
    final url = _normalizeSpeedDialUrl(text);
    if (url != null) {
      widget.onOpenUrl(url);
    } else {
      widget.onSearch(text);
    }
  }

  /// Customize Home: every Home widget on/off, clock and
  /// greeting separately, shortcuts, and the wallpaper picker. The
  /// bottom menu is not customizable here and stays exactly as before.
  void _showCustomize() {
    HomeCustomization.ensureLoaded();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => Consumer(
        builder: (ctx, ref, _) {
          final st = ref.watch(settingsProvider);
          final n = ref.read(settingsProvider.notifier);
          Widget t(String label, bool v, ValueChanged<bool> f) =>
              SwitchListTile(
                title: Text(label.tr),
                value: v,
                dense: true,
                activeTrackColor: OxideColors.accentPrimary,
                activeThumbColor: OxideColors.white,
                inactiveTrackColor: OxideColors.borderDashed,
                inactiveThumbColor: OxideColors.textSecondary,
                onChanged: f,
              );
          return OxideGlassSheet(
            dense: true,
            child: SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.86,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ListTile(
                        title: Text(
                          'Customize Home'.tr,
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          ('Widgets, shortcuts and wallpaper. '
                                  'Saved on this phone only.')
                              .tr,
                        ),
                      ),
                      ValueListenableBuilder(
                        valueListenable: HomeWallpaper.state,
                        builder: (ctx, wp, _) => t(
                          'Clock',
                          wp.showClock,
                          (v) => HomeWallpaper.setShowClock(v),
                        ),
                      ),
                      ValueListenableBuilder(
                        valueListenable: HomeCustomization.state,
                        builder: (ctx, c, _) => Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            t(
                              'Greeting & date',
                              c.showGreeting,
                              (v) => HomeCustomization.setShowGreeting(v),
                            ),
                            t(
                              'Weather widget',
                              c.showWeather,
                              (v) => HomeCustomization.setShowWeather(v),
                            ),
                            t(
                              'Now Playing widget',
                              c.showNowPlaying,
                              (v) => HomeCustomization.setShowNowPlaying(v),
                            ),
                            t(
                              'Focus widget',
                              c.showFocus,
                              (v) => HomeCustomization.setShowFocus(v),
                            ),
                            SwitchListTile(
                              title: Text('Drag to rearrange'.tr),
                              subtitle: Text(
                                'Shows drag handles on Home sections'.tr,
                              ),
                              value: c.dragRearrange,
                              dense: true,
                              activeTrackColor: OxideColors.accentPrimary,
                              activeThumbColor: OxideColors.white,
                              inactiveTrackColor: OxideColors.borderDashed,
                              inactiveThumbColor: OxideColors.textSecondary,
                              onChanged: (v) =>
                                  HomeCustomization.setDragRearrange(v),
                            ),
                          ],
                        ),
                      ),
                      t(
                        'Shortcuts',
                        st.showSpeedDialOnHome,
                        n.setShowSpeedDialOnHome,
                      ),
                      t(
                        'Shield stats',
                        st.showShieldStatsOnHome,
                        n.setShowShieldStatsOnHome,
                      ),
                      t('Top Sites', st.showTopSites, n.setShowTopSites),
                      t('Jump back in', st.showJumpBackIn, n.setShowJumpBackIn),
                      ListTile(
                        title: Text(
                          'Wallpaper'.tr,
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          ('Built-in HD scenes, or your own photo. '
                                  'Private and Tor Home stay flat.')
                              .tr,
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                        child: WallpaperPicker(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // Customize lives only on the normal-tab Home header (HomeExactView,
  //. Private and Tor Home deliberately show no Customize
  // button: their flat surfaces are not customizable.
  Widget _jumpBackIn(BrowserState browser) {
    final tabs =
        browser.visibleStandardTabs
            .where(
              (t) => t.id != browser.activeTabId && t.url.startsWith('http'),
            )
            .toList()
          ..sort(
            (a, b) => (b.lastActiveAt ?? DateTime(0)).compareTo(
              a.lastActiveAt ?? DateTime(0),
            ),
          );
    final recent = tabs.take(3).toList();
    if (recent.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'JUMP BACK IN'.tr,
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.1,
            color: OxideColors.textMuted,
          ),
        ),
        const SizedBox(height: 10),
        for (final t in recent)
          Card(
            child: ListTile(
              leading: const OxideIcon('history', size: 20),
              title: Text(
                t.title.isEmpty ? t.displayHost : t.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                t.displayHost,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => ref.read(browserProvider.notifier).selectTab(t.id),
            ),
          ),
      ],
    );
  }

  // Fire button: the Ember wipe starts from it.
  final GlobalKey _fireKey = GlobalKey();

  void _showOverflowMenu() {
    HapticFeedback.selectionClick();
    final hostContext = context; // stays valid after the menu closes
    // The ⋮ button is in the bottom bar (the only Home menu; the header
    // duplicate was removed), so the menu opens just above it.
    Rect? anchor;
    final box = _moreKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize && box.attached) {
      anchor = box.localToGlobal(Offset.zero) & box.size;
    }
    // Clear the whole bottom bar: the ⋮ sits ~8 dp below the bar's top edge, and the
    // sheet adds its own 12 dp gap, so the menu opens above the bar, not over it.
    final bottomClearance = anchor == null
        ? 78.0
        : MediaQuery.sizeOf(context).height - anchor.top + 8;
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close the menu'.tr,
      barrierColor: Colors.transparent,
      transitionDuration: Duration.zero,
      pageBuilder: (context, _, __) => OverflowMenuSheet(
        anchorTopRight: true,
        anchorRect: anchor,
        bottomClearance: bottomClearance,
        // Home has no page: page-only rows (Translate, Reader, Find,
        // Desktop, screenshot, QR, media, clipping, Site controls) and
        // the quick-action row are hidden; only tab/library rows show.
        pageActionsEnabled: false,
        layout: parseCustomiseLayout(
          ref.read(settingsProvider).customiseLayoutJson,
        ),
        onOpenSettings: () {
          Navigator.of(context).pop();
          widget.onOpenSettings();
        },
        onNewTab: () {
          Navigator.of(context).pop();
          ref.read(browserProvider.notifier).createTab(kind: TabKind.standard);
        },
        onNewPrivateTab: () {
          Navigator.of(context).pop();
          ref
              .read(browserProvider.notifier)
              .createTab(kind: TabKind.privateTab);
        },
        onNewOnionTab: () {
          Navigator.of(context).pop();
          ref.read(browserProvider.notifier).createTab(kind: TabKind.onion);
        },
        containerNames: ref.read(settingsProvider).containerNames,
        onNewContainerTab: (slot) {
          Navigator.of(context).pop();
          ref
              .read(browserProvider.notifier)
              .createTab(kind: TabKind.standard, containerSlot: slot);
        },
        onOpenBookmarks: () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            OxidePageRoute(
              builder: (_) => const HistoryBookmarksScreen(initialTab: 1),
            ),
          );
        },
        onOpenHistory: () {
          Navigator.of(context).pop();
          Navigator.of(context).push(
            OxidePageRoute(
              builder: (_) => const HistoryBookmarksScreen(initialTab: 0),
            ),
          );
        },
        onOpenDownloads: () {
          Navigator.of(context).pop();
          Navigator.of(context)
              .push(OxidePageRoute(builder: (_) => const DownloadsScreen()));
        },
        onOpenExtensions: () {
          Navigator.of(context).pop();
          Navigator.of(context)
              .push(OxidePageRoute(builder: (_) => const ExtensionsScreen()));
        },
        // Standard-tab list: hidden on Private/Tor Home.
        onRecentlyClosed:
            (!(ref.read(browserProvider).activeTab?.isPrivate ?? false))
            ? () {
                Navigator.of(context).pop();
                showRecentlyClosedSheet(hostContext);
              }
            : null,
        onFindInPage: () {
          Navigator.of(context).pop();
        },
        onToggleReader: () {
          Navigator.of(context).pop();
        },
        onToggleDesktop: () {
          Navigator.of(context).pop();
        },
        onOpenShields: () {}, // hidden on Home (no site)
        onForward: () {},
        onBookmark: () {},
        onSaveOffline: () {},
        onShareClean: () {}, // hidden on Home (no page to share)
        canGoForward: false,
        isBookmarked: false,
        isDesktopSite: false,
        isReaderMode: false,
      ),
    );
  }

  /// Normalizes a speed-dial address the way navigation does: a bare host gets a scheme
  /// (http for .onion, https otherwise), an explicit http(s) scheme is kept, and anything
  /// else (other schemes, credentials, spaces, no host) is rejected with null.
  String? _normalizeSpeedDialUrl(String raw) {
    final t = raw.trim();
    if (t.isEmpty || t.contains(RegExp(r'\s'))) return null;
    final schemeMatch = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.\-]*)://').firstMatch(t);
    // Credentials in the authority can show one address and open another; reject them.
    final authority = (schemeMatch == null ? t : t.substring(schemeMatch.end))
        .split(RegExp(r'[/?#]'))
        .first;
    if (authority.contains('@')) return null;
    if (schemeMatch != null) {
      final scheme = schemeMatch.group(1)!.toLowerCase();
      if (scheme != 'http' && scheme != 'https') return null;
      final uri = Uri.tryParse(t);
      if (uri == null || uri.host.isEmpty) return null;
      return '$scheme://${t.substring(schemeMatch.end)}';
    }
    // A scheme without "//" (javascript, mailto, ..) is never a host. A digit after
    // the colon is a port (example.com:8080), so those stay hosts.
    if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*:(?![0-9/])').hasMatch(t)) {
      return null;
    }
    final uri = Uri.tryParse('https://$t');
    if (uri == null || uri.host.isEmpty) return null;
    final host = uri.host.toLowerCase();
    if (host != 'localhost' && !host.contains('.')) return null;
    return '${host.endsWith('.onion') ? 'http' : 'https'}://$t';
  }

  void _openSpeedDial(SpeedDial dial) {
    HapticFeedback.selectionClick();
    widget.onOpenUrl(dial.url);
  }

  void _showSpeedDialMenu(SpeedDial dial) {
    HapticFeedback.mediumImpact();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return Padding(
          padding: const EdgeInsets.all(12),
          child: OxideGlassSheet(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(top: 6, bottom: 10),
                    decoration: BoxDecoration(
                      color: OxideColors.borderSubtle,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  ListTile(
                    leading: OxideIcon(
                      'edit',
                      color: OxideColors.textSecondary,
                      size: 20,
                    ),
                    title: Text(
                      'Edit URL'.tr,
                      style: TextStyle(color: OxideColors.textPrimary),
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      _editSpeedDial(dial);
                    },
                  ),
                  ListTile(
                    leading: OxideIcon(
                      'pin',
                      color: OxideColors.textSecondary,
                      size: 20,
                    ),
                    title: Text(
                      dial.pinned ? 'Unpin'.tr : 'Pin'.tr,
                      style: TextStyle(color: OxideColors.textPrimary),
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      HapticFeedback.selectionClick();
                      ref
                          .read(browserProvider.notifier)
                          .togglePinSpeedDial(dial.id);
                    },
                  ),
                  ListTile(
                    leading: OxideIcon(
                      'eye_off',
                      color: OxideColors.textSecondary,
                      size: 20,
                    ),
                    title: Text(
                      'Open in Private Tab'.tr,
                      style: TextStyle(color: OxideColors.textPrimary),
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      final url = _normalizeSpeedDialUrl(dial.url);
                      if (url == null) {
                        OxideToast.show(
                          this.context,
                          'This shortcut address is not valid. Edit it first.'
                              .tr,
                        );
                        return;
                      }
                      ref
                          .read(browserProvider.notifier)
                          .createTab(kind: TabKind.privateTab, url: url);
                    },
                  ),
                  ListTile(
                    leading: OxideIcon(
                      'onion_circuit',
                      size: 22,
                      color: OxideColors.statusOnion,
                    ),
                    title: Text(
                      'Open in Onion Tab'.tr,
                      style: TextStyle(color: OxideColors.textPrimary),
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      final url = _normalizeSpeedDialUrl(dial.url);
                      if (url == null) {
                        OxideToast.show(
                          this.context,
                          'This shortcut address is not valid. Edit it first.'
                              .tr,
                        );
                        return;
                      }
                      ref
                          .read(browserProvider.notifier)
                          .createTab(kind: TabKind.onion, url: url);
                    },
                  ),
                  ListTile(
                    leading: const OxideIcon(
                      'trash',
                      color: OxideColors.statusBurn,
                      size: 20,
                    ),
                    title: Text(
                      'Remove'.tr,
                      style: TextStyle(color: OxideColors.statusBurn),
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      ref
                          .read(browserProvider.notifier)
                          .removeSpeedDial(dial.id);
                    },
                  ),
                  const SizedBox(height: 6),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _editSpeedDial(SpeedDial dial) {
    final titleCtrl = TextEditingController(text: dial.title);
    final urlCtrl = TextEditingController(text: dial.url);
    final route = showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: OxideColors.borderSubtle),
          ),
          title: Text('Edit shortcut'.tr, style: OxideTypography.screenHeader),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _dialogField(titleCtrl, 'Title'),
              const SizedBox(height: 10),
              _dialogField(urlCtrl, 'URL'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(
                'Cancel'.tr,
                style: TextStyle(color: OxideColors.textSecondary),
              ),
            ),
            TextButton(
              onPressed: () {
                final t = titleCtrl.text.trim();
                final u = _normalizeSpeedDialUrl(urlCtrl.text);
                if (t.isEmpty || u == null) {
                  OxideToast.show(
                    context,
                    'Enter a title and a valid web address.'.tr,
                  );
                  return;
                }
                ref
                    .read(browserProvider.notifier)
                    .addOrUpdateSpeedDial(
                      dial.copyWith(
                        title: t,
                        url: u,
                        initial: t.characters.first.toUpperCase(),
                      ),
                    );
                Navigator.pop(context);
              },
              child: Text(
                'Save'.tr,
                style: TextStyle(
                  color: OxideColors.accentPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
    disposeWhenDone(route, [titleCtrl, urlCtrl]);
  }

  void _addSpeedDial() {
    final titleCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final route = showDialog<void>(
      context: context,
      builder: (context) {
        return AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: OxideColors.borderSubtle),
          ),
          title: Text('Add shortcut'.tr, style: OxideTypography.screenHeader),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _dialogField(titleCtrl, 'Title'),
              const SizedBox(height: 10),
              _dialogField(urlCtrl, 'URL (https://...)'),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(
                'Cancel'.tr,
                style: TextStyle(color: OxideColors.textSecondary),
              ),
            ),
            TextButton(
              onPressed: () {
                final t = titleCtrl.text.trim();
                final u = _normalizeSpeedDialUrl(urlCtrl.text);
                if (t.isEmpty || u == null) {
                  OxideToast.show(
                    context,
                    'Enter a title and a valid web address.'.tr,
                  );
                  return;
                }
                final id = 'sd_${DateTime.now().microsecondsSinceEpoch}';
                ref
                    .read(browserProvider.notifier)
                    .addOrUpdateSpeedDial(
                      SpeedDial(
                        id: id,
                        title: t,
                        url: u,
                        initial: t.characters.first.toUpperCase(),
                        color: OxideColors.accentPrimary,
                      ),
                    );
                Navigator.pop(context);
              },
              child: Text(
                'Add'.tr,
                style: TextStyle(
                  color: OxideColors.accentPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
    disposeWhenDone(route, [titleCtrl, urlCtrl]);
  }

  Widget _dialogField(TextEditingController ctrl, String hint) {
    return TextField(
      controller: ctrl,
      style: TextStyle(
        color: OxideColors.textPrimary,
        fontFamily: OxideTypography.ui,
      ),
      decoration: InputDecoration(
        hintText: hint.tr,
        hintStyle: TextStyle(color: OxideColors.textSecondary),
        filled: true,
        fillColor: OxideColors.surfaceCard,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 12,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: OxideColors.borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: OxideColors.accentPrimary),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final browser = ref.watch(browserProvider);
    final settings = ref.watch(settingsProvider);
    final stdCount = browser.visibleStandardTabs.length;
    // Badges count the exact kind their grid shows: privateTabs also includes onion tabs.
    final privateCount = browser.tabs
        .where((t) => t.kind == TabKind.privateTab)
        .length;
    final onionCount = browser.tabs
        .where((t) => t.kind == TabKind.onion)
        .length;

    // Only a regular Private tab gets the pitch-black Private Home. Onion and standard keep theirs.
    final isRegularPrivate = browser.activeTab?.kind == TabKind.privateTab;
    if (isRegularPrivate) {
      return _buildPrivateHome(browser, settings, privateCount);
    }

    // An onion tab shows the purple Oxide Tor Home. Standard and Private tabs keep the original Home.
    if (browser.activeTab?.isOnion == true) {
      return _buildTorHome(onionCount, settings.defaultSearchEngine.name);
    }

    // Home content + wallpaper: clock/search/shortcuts/cards
    // over the ember wallpaper, real data only. The bottom menu stays the
    // app's previous one (mode pill + search/tabs/Burn/menu bar below);
    // shield stats / jump-back-in / top sites keep working below the fold.
    final dials = browser.speedDials;
    return ValueListenableBuilder(
      valueListenable: HomeWallpaper.state,
      builder: (context, wp, child) => Stack(
        children: [
          if (wp.path == null)
            Positioned.fill(child: HomeExactWallpaper(preset: wp.preset)),
          if (wp.path != null) ...[
            Positioned.fill(
              child: Image.file(
                File(wp.path!),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    ColoredBox(color: OxideColors.bgCanvas),
              ),
            ),
            Positioned.fill(
              child: ColoredBox(
                color: OxideColors.bgCanvas.withValues(alpha: wp.dim),
              ),
            ),
          ],
          child!,
          const CoachMarkOverlay(
            surface: 'home',
            steps: kHomeCoachSteps,
            bottomInset: 150,
          ),
        ],
      ),
      child: SafeArea(
        bottom: false,
        child: OxideContentWidth(
          maxWidth: 640,
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  controller: _homeScroll,
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
                  child: Column(
                    children: [
                      HomeExactView(
                        shortcuts: [
                          for (final d in dials)
                            HomeShortcut(
                              title: d.title,
                              url: d.url,
                              initial: d.initial,
                              color: d.color,
                            ),
                        ],
                        profileName: _profileName,
                        weather: _weather,
                        media: _media,
                        focus: _focus,
                        showClock: HomeWallpaper.state.value.showClock,
                        showGreeting:
                            HomeCustomization.state.value.showGreeting,
                        showShortcuts: settings.showSpeedDialOnHome,
                        showWeather: HomeCustomization.state.value.showWeather,
                        showNowPlaying:
                            HomeCustomization.state.value.showNowPlaying,
                        showFocus: HomeCustomization.state.value.showFocus,
                        dragRearrange:
                            HomeCustomization.state.value.dragRearrange,
                        onCustomize: _showCustomize,
                        onSearchTap: _openSearchPrompt,
                        onShortcutTap: (s) => _openSpeedDial(
                          dials.firstWhere((d) => d.url == s.url),
                        ),
                        onShortcutLongPress: (s) => _showSpeedDialMenu(
                          dials.firstWhere((d) => d.url == s.url),
                        ),
                        onAddShortcut: _addSpeedDial,
                        onWeatherTap: _showWeatherDialog,
                        onWeatherLongPress: _showWeatherDialog,
                        onMediaPlayPause: () =>
                            _mediaControl(_media.playing ? 'pause' : 'play'),
                        onMediaNext: () => _mediaControl('next'),
                        onMediaPrevious: () => _mediaControl('previous'),
                        onMediaSeek: _mediaSeek,
                        onMediaQueue: _openMediaQueue,
                        onMediaOpen: widget.onOpenMediaTab,
                        onFocusTap: () async {
                          HapticFeedback.selectionClick();
                          final f = await HomeFocus.toggle();
                          if (mounted) setState(() => _focus = f);
                        },
                        onFocusLongPress: _showFocusGoalDialog,
                      ),
                      if (settings.showShieldStatsOnHome) ...[
                        const SizedBox(height: 26),
                        _buildShieldCard(browser),
                      ],
                      if (settings.showJumpBackIn) ...[
                        const SizedBox(height: 26),
                        _jumpBackIn(browser),
                      ],
                      if (settings.showTopSites) ...[
                        const SizedBox(height: 26),
                        _buildTopSitesSection(browser),
                      ],
                    ],
                  ),
                ),
              ),
              // Previous app bottom menu, unchanged: the
              // Normal/Private/Tor mode pill above the search bar with
              // paste, tab count, Burn and menu.
              _modeChips(TabKind.standard),
              _buildBottomActionBar(
                stdCount,
                settings.defaultSearchEngine.name,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Oxide Tor Home: purple ambient canvas, onion emblem, live Tor status, circuit card,
  /// protections card and the onion speed dial. Built from Tor state only. It never fetches a favicon.
  Widget _buildTorHome(int onionCount, String engineName) {
    final tor = ref.watch(torProvider);
    // (Tor): an opaque ColoredBox is the root, so the live page behind Home can never show through.
    // The subtle top tint is painted above it, and the content sits above both (TorHomePalette).
    return ColoredBox(
      key: const ValueKey('tor-home-root'),
      color: const Color(0xFF0A0810),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment.topCenter,
            radius: 1.1,
            colors: [Color(0x73170E24), TorHomePalette.bgBase],
            stops: [0.0, 1.0],
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: OxideContentWidth(
            maxWidth: 640,
            child: Column(
              children: [
                const SizedBox(height: 8),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Column(
                      children: [
                        const OnionEmblem(),
                        const SizedBox(height: 10),
                        Text('Oxide Tor'.tr, style: OxideTypography.brandTitle),
                        const SizedBox(height: 10),
                        TorStatusCapsule(status: tor),
                        // A bridge/circuit change that is not live yet is
                        // said out loud instead of looking applied.
                        if (tor.restartRequired || tor.configPending) ...[
                          const SizedBox(height: 8),
                          Text(
                            tor.restartRequired
                                ? 'Bridge changes apply after Tor restarts.'
                                : 'Tor settings are pending.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 12,
                              color: OxideColors.textSecondary,
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        const TorCircuitCard(),
                        const SizedBox(height: 12),
                        TorProtectionsCard(
                          active: tor.phase == TorPhase.connected,
                        ),
                        const SizedBox(height: 12),
                        _torSecurityRow(),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: _confirmNewIdentity,
                          icon: OxideIcon(
                            'refresh',
                            size: 16,
                            color: OxideColors.textSecondary,
                          ),
                          label: Text('New Identity'.tr),
                        ),
                        const SizedBox(height: 20),
                        TorSpeedDial(onOpen: widget.onOpenUrl),
                        const SizedBox(height: 24),
                      ],
                    ),
                  ),
                ),
                _modeChips(TabKind.onion),
                _buildBottomActionBar(onionCount, engineName, onion: true),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _torSecurityRow() {
    final level = ref.watch(settingsProvider).torSecurityLevel;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Security level'.tr,
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final l in TorSecurityLevel.values)
                  ChoiceChip(
                    label: Text(l.name[0].toUpperCase() + l.name.substring(1)),
                    selected: level == l,
                    onSelected: (_) {
                      ref
                          .read(settingsProvider.notifier)
                          .setTorSecurityLevel(l);
                      OxideToast.show(
                        context,
                        'Tor security level: ${l.name}. Applies to new page loads.',
                      );
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmNewIdentity() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('New Tor Identity?'.tr),
        content: Text(
          'Close all onion tabs, wipe their saved data and start fresh.'.tr,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('New Identity'.tr),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final burned = await runNewTorIdentity(ref);
    if (!mounted) return;
    OxideToast.show(
      context,
      burned
          ? 'New Tor identity ready.'.tr
          : 'New identity did not finish. Some Tor data may not be wiped.'.tr,
    );
  }
  // ---------------------------------------------------------------------------------------------
  // Oxide Private Home. Regular Private tabs only (TabKind.privateTab). Flat, matte,
  // pitch-black monochrome: no glows, no gradients, no blue tints. Built from local settings and tab
  // state only. It fetches no favicon and no remote content.
  // ---------------------------------------------------------------------------------------------

  Widget _buildPrivateHome(
    BrowserState browser,
    SettingsState settings,
    int privateCount,
  ) {
    return ColoredBox(
      color: OxideColors.privateBlack,
      child: SafeArea(
        bottom: false,
        child: OxideContentWidth(
          maxWidth: 640,
          child: Column(
            children: [
              const SizedBox(height: 10),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(
                    children: [
                      _buildPrivateHeader(),
                      const SizedBox(height: 24),
                      _buildPrivateSessionCard(settings),
                      const SizedBox(height: 26),
                      _buildPrivateSpeedDial(),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
              _modeChips(TabKind.privateTab),
              _buildPrivateBottomBar(privateCount, settings),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPrivateHeader() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: OxideColors.privateEmblemFill,
            shape: BoxShape.circle,
            border: Border.all(
              color: OxideColors.privateEmblemBorder,
              width: 1,
            ),
          ),
          child: const OxideIcon(
            'shield_lock',
            size: 36,
            color: OxideColors.privateInk,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Oxide Private'.tr,
          style: OxideTypography.brandTitle.copyWith(
            color: OxideColors.privateInk,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: OxideColors.privateChip,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: OxideColors.privateChipBorder, width: 1),
          ),
          child: Text(
            'Private Browsing · Nothing saved'.tr,
            style: _privateText(12, FontWeight.w500, OxideColors.privateMuted),
          ),
        ),
      ],
    );
  }

  Widget _buildPrivateSessionCard(SettingsState settings) {
    return _privateCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const OxideIcon('mask', size: 18, color: OxideColors.privateInk),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Private browsing'.tr,
                  style: _privateText(
                    15,
                    FontWeight.w600,
                    OxideColors.privateInk,
                  ),
                ),
              ),
              _buildPrivateActivePill(),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Your browsing history is not saved'.tr,
                      style: _privateText(
                        16,
                        FontWeight.w600,
                        OxideColors.privateInk,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Cookies, cache, and search history are wiped the moment you close private tabs.'
                          .tr,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: _privateText(
                        12.5,
                        FontWeight.w400,
                        OxideColors.privateMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              _buildPrivateBurnButton(),
            ],
          ),
          const SizedBox(height: 16),
          _buildPrivateFacts(settings),
          const SizedBox(height: 14),
          Container(height: 1, color: OxideColors.privateHairline),
          const SizedBox(height: 12),
          Row(
            children: [
              const OxideIcon(
                'lock',
                size: 14,
                color: OxideColors.privateMuted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Isolated storage sandbox · Separate from standard tabs'.tr,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: _privateText(
                    12,
                    FontWeight.w400,
                    OxideColors.privateMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(height: 1, color: OxideColors.privateHairline),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildPrivateProtectionColumn(
                  'TRACKER BLOCK',
                  _shieldLabel(settings.shieldLevel),
                ),
              ),
              Expanded(
                child: _buildPrivateProtectionColumn(
                  'HTTPS-ONLY',
                  settings.httpsMode != HttpsMode.off ? 'Active' : 'Off',
                ),
              ),
              Expanded(
                child: _buildPrivateProtectionColumn(
                  'COOKIE SANDBOX',
                  'Isolated',
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildPrivateLockRow(settings),
          const SizedBox(height: 12),
          Text(
            'Sites and your network can still see your IP. Use a Tor tab to hide it.'
                .tr,
            style: _privateText(12.5, FontWeight.w500, OxideColors.privateInk),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => _switchMode(TabKind.onion),
              child: Text('Open Tor tab'.tr),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPrivateActivePill() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: OxideColors.privateChip,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: OxideColors.privateChipBorder, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              color: OxideColors.privateStatusDot,
              shape: BoxShape.circle,
            ),
            child: SizedBox(width: 6, height: 6),
          ),
          const SizedBox(width: 6),
          Text(
            'Active'.tr,
            style: _privateText(12, FontWeight.w600, OxideColors.privateInk),
          ),
        ],
      ),
    );
  }

  Widget _buildPrivateBurnButton() {
    return Material(
      color: OxideColors.privateBurnFill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: OxideColors.privateBurnBorder, width: 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        splashColor: OxideColors.privateChipBorder,
        highlightColor: Colors.transparent,
        onTap: () {
          HapticFeedback.mediumImpact();
          _confirmBurnPrivate();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const OxideIcon(
                'burn_flame',
                size: 16,
                color: OxideColors.privateInk,
              ),
              const SizedBox(width: 6),
              Text(
                'Burn Private'.tr,
                style: _privateText(
                  13,
                  FontWeight.w600,
                  OxideColors.privateInk,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPrivateFacts(SettingsState settings) {
    final trackersOff = settings.shieldLevel == ShieldLevel.disabled;
    final facts = <(String, String, String)>[
      ('history', 'History', 'Not Saved'),
      ('layers', 'Cookies', 'Isolated'),
      ('shield_check', 'Trackers', trackersOff ? 'Off' : 'Blocked'),
      ('ban', 'Suggestions', 'Off'),
    ];
    return Row(
      children: [
        for (final f in facts)
          Expanded(
            child: Column(
              children: [
                OxideIcon(f.$1, size: 18, color: OxideColors.privateMuted),
                const SizedBox(height: 6),
                Text(
                  f.$2,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: _privateText(
                    11,
                    FontWeight.w400,
                    OxideColors.privateMuted,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  f.$3,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: _privateText(
                    12,
                    FontWeight.w600,
                    OxideColors.privateInk,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildPrivateProtectionColumn(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.tr,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _privateText(
            10,
            FontWeight.w600,
            OxideColors.privateFaint,
          ).copyWith(letterSpacing: 0.8),
        ),
        const SizedBox(height: 6),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _privateText(14, FontWeight.w600, OxideColors.privateInk),
        ),
      ],
    );
  }

  /// Biometric Tab Lock row. Shares settingsProvider.lockPrivateTabs with Settings. Turning it on
  /// first runs the same availability check Settings uses for the vault.
  Widget _buildPrivateLockRow(SettingsState settings) {
    // Whole row is the tap target, not just the small switch.
    return InkWell(
      onTap: _lockToggleBusy
          ? null
          : () => _setBiometricTabLock(!settings.lockPrivateTabs),
      child: Row(
        children: [
          const OxideIcon(
            'fingerprint',
            size: 18,
            color: OxideColors.privateInk,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Biometric Tab Lock'.tr,
                  style: _privateText(
                    14,
                    FontWeight.w600,
                    OxideColors.privateInk,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _lockToggleBusy ? 'Checking your device lock…' : 'Locks private tabs when Oxide leaves the screen or you switch into them.',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: _privateText(
                    12,
                    FontWeight.w400,
                    OxideColors.privateMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (_lockToggleBusy)
            const SizedBox(
              width: 52,
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else
            Switch(
              value: settings.lockPrivateTabs,
              onChanged: _setBiometricTabLock,
              activeThumbColor: OxideColors.privateInk,
              activeTrackColor: OxideColors.privateSwitchTrack,
              inactiveThumbColor: OxideColors.privateFaint,
              inactiveTrackColor: OxideColors.privateBurnFill,
              trackOutlineColor: const WidgetStatePropertyAll<Color>(
                OxideColors.privateBurnBorder,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _setBiometricTabLock(bool v) async {
    if (_lockToggleBusy) return;
    HapticFeedback.selectionClick();
    setState(() => _lockToggleBusy = true);
    try {
      if (v && !await biometricTabLockAvailable()) {
        if (!mounted) return;
        OxideToast.show(
          context,
          'Set up a fingerprint, face, or device PIN lock on this device first.',
        );
        return;
      }
      if (!v) {
        // Same rule as Settings: turning the lock off needs
        // authentication, so it cannot be quietly disabled.
        var authed = false;
        try {
          final r = await PlatformService.instance.privateUnlock();
          authed = r['ok'] == true;
        } catch (_) {
          authed = false;
        }
        if (!authed) {
          if (!mounted) return;
          OxideToast.show(
            context,
            'Authentication is needed to turn Biometric Tab Lock off. It stays on.',
          );
          return;
        }
      }
      if (!mounted) return;
      ref.read(settingsProvider.notifier).setLockPrivateTabs(v);
      OxideToast.show(
        context,
        v ? 'Biometric Tab Lock on.' : 'Biometric Tab Lock off.',
      );
    } finally {
      if (mounted) setState(() => _lockToggleBusy = false);
    }
  }

  Widget _buildPrivateSpeedDial() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 14),
          child: Text(
            'SPEED DIAL (PRIVATE)'.tr,
            style: _privateText(
              11,
              FontWeight.w600,
              OxideColors.privateFaint,
            ).copyWith(letterSpacing: 1.1),
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            const spacing = 12.0;
            final tileWidth = (constraints.maxWidth - spacing * 2) / 3;
            return Wrap(
              spacing: spacing,
              runSpacing: 12,
              children: [
                for (final d in _privateDials)
                  SizedBox(
                    width: tileWidth,
                    child: _PrivateDialTile(
                      entry: d,
                      onTap: () => widget.onOpenUrl(d.url),
                      onLongPress: () => _editPrivateDial(d),
                    ),
                  ),
                SizedBox(
                  width: tileWidth,
                  child: _PrivateDialTile(
                    entry: const PrivateDialEntry('Add', '', 'plus'),
                    onTap: _addPrivateDial,
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Future<void> _editPrivateDial(PrivateDialEntry d) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(12),
        child: OxideGlassSheet(
          margin: EdgeInsets.zero,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(top: 6, bottom: 10),
                    decoration: BoxDecoration(
                      color: OxideColors.borderSubtle,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  ListTile(
                    title: Text(
                      d.title,
                      style: TextStyle(color: OxideColors.textPrimary),
                    ),
                    subtitle: Text(
                      d.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: OxideColors.textSecondary),
                    ),
                  ),
                  ListTile(
                    leading: OxideIcon(
                      'trash',
                      size: 20,
                      color: OxideColors.statusBurn,
                    ),
                    title: Text(
                      'Remove'.tr,
                      style: TextStyle(color: OxideColors.textPrimary),
                    ),
                    onTap: () => Navigator.pop(ctx, 'remove'),
                  ),
                  const SizedBox(height: 6),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (action == 'remove') {
      setState(
        () => _privateDials = _privateDials.where((e) => e != d).toList(),
      );
      await _savePrivateDials();
    }
  }

  InputDecoration _privateDialDeco(String hint) => InputDecoration(
    hintText: hint.tr,
    hintStyle: TextStyle(color: OxideColors.textSecondary),
    filled: true,
    fillColor: OxideColors.surfaceCard.withValues(alpha: 0.55),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: OxideColors.borderSubtle),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: OxideColors.accentPrimary),
    ),
  );

  Future<void> _addPrivateDial() async {
    final title = TextEditingController();
    final url = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Add private shortcut'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'This shortcut is saved on this phone and stays until you remove it or burn private tabs.'
                  .tr,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: title,
              style: TextStyle(color: OxideColors.textPrimary),
              decoration: _privateDialDeco('Title'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: url,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              style: TextStyle(color: OxideColors.textPrimary),
              decoration: _privateDialDeco('URL'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Add'.tr),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final u = _normalizeSpeedDialUrl(url.text);
    if (u == null || title.text.trim().isEmpty) {
      if (mounted) OxideToast.show(context, 'Enter a title and valid URL.'.tr);
      return;
    }
    setState(
      () => _privateDials = [
        ..._privateDials,
        PrivateDialEntry(title.text.trim(), u, 'globe'),
      ],
    );
    await _savePrivateDials();
  }

  Widget _buildPrivateBottomBar(int privateCount, SettingsState settings) {
    final engineName = settings
        .searchEngineForTab(isOnion: false, isPrivate: true)
        .name;
    final docked = settings.dockStyle == DockStyle.docked;
    final row = Row(
      children: [
        const SizedBox(width: 6),
        const OxideIcon('mask', size: 20, color: OxideColors.privateInk),
        const SizedBox(width: 10),
        Expanded(
          child: GestureDetector(
            onTap: () {
              HapticFeedback.selectionClick();
              _openSearchPrompt();
            },
            child: Text(
              'Search privately…'.tr,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _privateText(
                14,
                FontWeight.w400,
                OxideColors.privateMuted,
              ),
            ),
          ),
        ),
        _pasteButton(color: OxideColors.privateInk),
        _bottomIconButton(
          label: 'Tabs, $privateCount open',
          onTap: widget.onOpenTabGrid,
          child: Container(
            constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
            padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: OxideColors.privateInk, width: 1.6),
            ),
            child: Text(
              '$privateCount',
              style: _privateText(11, FontWeight.w700, OxideColors.privateInk),
            ),
          ),
        ),
        KeyedSubtree(
          key: _fireKey,
          child: _bottomIconButton(
            label: 'Burn'.tr,
            onTap: () => EmberWipe.playFromKey(_fireKey, widget.onBurn),
            child: const OxideIcon(
              'burn_flame',
              size: 20,
              color: OxideColors.privateInk,
            ),
          ),
        ),
        KeyedSubtree(
          key: _moreKey,
          child: _bottomIconButton(
            label: 'Menu'.tr,
            onTap: _showOverflowMenu,
            child: const OxideIcon(
              'more_vert',
              size: 20,
              color: OxideColors.privateInk,
            ),
          ),
        ),
      ],
    );
    // The engine name is shown to the screen reader only, so the bar keeps one line of text.
    final bar = Semantics(
      explicitChildNodes: true,
      label: 'Search privately with $engineName',
      child: Container(
        height: 58,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: docked
            ? const BoxDecoration(
                color: OxideColors.privateGraphite,
                border: Border(
                  top: BorderSide(
                    color: OxideColors.privateSearchBorder,
                    width: 1,
                  ),
                ),
              )
            : BoxDecoration(
                color: OxideColors.privateGraphite,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: OxideColors.privateSearchBorder,
                  width: 1,
                ),
              ),
        child: row,
      ),
    );
    if (docked) {
      return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
        child: bar,
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: bar,
    );
  }

  /// Burn Private: closes every private tab and wipes their private storage after a confirmation.
  /// It never wipes standard or onion tabs. The full Burn stays on the bottom bar's fire icon.
  Future<void> _confirmBurnPrivate() async {
    // Burn Private closes privateTab tabs only; onion tabs are not counted or burned.
    final count = ref
        .read(browserProvider)
        .tabs
        .where((t) => t.kind == TabKind.privateTab)
        .length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Burn private tabs?'.tr),
        content: Text(
          count == 1
              ? 'This closes {0} private tab and wipes their private storage. It cannot be undone.'
                    .trf([count])
              : 'This closes {0} private tabs and wipes their private storage. It cannot be undone.'
                    .trf([count]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Burn'.tr,
              style: TextStyle(color: OxideColors.statusBurn),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    // Success toast only when the burn actually succeeded; on false
    // runBurnScope has already shown the failure notice (no double toast).
    final burned = await burnPrivateTabs(ref);
    if (!mounted || !burned) return;
    OxideToast.show(context, burnToastFor(BurnScope.private));
  }

  Widget _buildShieldCard(BrowserState browser) {
    return OxidePressable(
      pressedScale: 0.99,
      semanticLabel:
          'Privacy Shield, active. ${browser.totalTrackersBlocked} trackers blocked, '
          '${browser.totalAdsBlocked} ads blocked. Tap for details.',
      onTap: _showTelemetrySheet,
      child: Container(
        width: double.infinity,
        decoration: OxideGlass.decoration(context, radius: 20),
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              children: [
                OxideIcon(
                  'oxide_shield',
                  size: 20,
                  color: OxideGlass.onGlassAccent,
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Privacy Shield'.tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: OxideColors.textPrimary,
                    ),
                  ),
                ),
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: OxideColors.statusSuccessBg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: OxideColors.statusSuccess,
                          shape: BoxShape.circle,
                        ),
                      ),
                      SizedBox(width: 6),
                      Text(
                        'Active • Full Protection'.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: OxideColors.statusSuccess,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: 18),
            IntrinsicHeight(
              child: Row(
                children: [
                  Expanded(
                    child: _statCell(
                      'eye_off',
                      _formatNumber(browser.totalTrackersBlocked),
                      'Trackers\nBlocked',
                    ),
                  ),
                  VerticalDivider(
                    width: 1,
                    thickness: 1,
                    color: OxideColors.borderSubtle,
                  ),
                  Expanded(
                    child: _statCell(
                      'block',
                      _formatNumber(browser.totalAdsBlocked),
                      'Ads\nBlocked',
                    ),
                  ),
                  VerticalDivider(
                    width: 1,
                    thickness: 1,
                    color: OxideColors.borderSubtle,
                  ),
                  Expanded(
                    child: _statCell(
                      'lock',
                      _formatNumber(browser.totalHttpsUpgraded),
                      'HTTPS\nUpgraded',
                      iconColor: OxideColors.accentPrimary,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(height: 16),
            Container(height: 1, color: OxideColors.borderSubtle),
            SizedBox(height: 12),
            Row(
              children: [
                OxideIcon('check_circle', size: 16),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    // Estimate: 2 KB per blocked request (native ShieldFilterEngine). Time saved is not measured, so it is not shown.
                    'About ${_formatData(browser.dataSavedMb)} of data saved (estimate)',
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: OxideColors.textSecondary,
                    ),
                  ),
                ),
                OxideIcon(
                  'chevron_right',
                  color: OxideColors.textMuted,
                  size: 18,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _statCell(
    String iconName,
    String value,
    String label, {
    Color? iconColor,
  }) {
    iconColor ??= OxideColors.textSecondary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(
        children: [
          OxideIcon(iconName, size: 18, color: iconColor),
          const SizedBox(height: 8),
          Text(
            value,
            style: OxideTypography.shieldStat,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 4),
          Text(
            label.tr,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 11,
              height: 1.3,
              color: OxideColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  String _formatNumber(int n) {
    final s = n.toString();
    final buf = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      final posFromEnd = s.length - i;
      buf.write(s[i]);
      if (posFromEnd > 1 && posFromEnd % 3 == 1) buf.write(',');
    }
    return buf.toString();
  }

  String _formatData(double mb) {
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(1)} GB';
    return '${mb.toStringAsFixed(0)} MB';
  }

  Widget _buildTopSitesSection(BrowserState browser) {
    final dialHosts = {
      for (final d in browser.speedDials)
        (Uri.tryParse(d.url)?.host ?? '').replaceFirst('www.', ''),
    };
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: DataStore.history(),
      builder: (context, snap) {
        final sites = snap.hasData
            ? rankTopSites(snap.data!, excludeHosts: dialHosts)
            : const <TopSite>[];
        if (sites.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 14),
              child: Text('TOP SITES'.tr, style: OxideTypography.sectionHeader),
            ),
            LayoutBuilder(
              builder: (context, constraints) {
                final tileWidth = (constraints.maxWidth - 14 * 3) / 4;
                return Wrap(
                  spacing: 14,
                  runSpacing: 16,
                  children: [
                    for (final s in sites)
                      SizedBox(
                        width: tileWidth,
                        child: OxidePressable(
                          semanticLabel: s.displayName == s.host
                              ? 'Open ${s.host}'
                              : 'Open ${s.displayName} (${s.host})',
                          onTap: () => widget.onOpenUrl(s.url),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // Same tile as the speed dials above it.
                              Container(
                                width: 60,
                                height: 60,
                                decoration: homeGlassTile(),
                                child: Center(
                                  child: SiteIcon(
                                    host: s.host,
                                    size: 32,
                                    fetchMissing: true,
                                    fallback: Text(
                                      s.displayName.isEmpty
                                          ? '?'
                                          : s.displayName[0].toUpperCase(),
                                      style: TextStyle(
                                        fontFamily: OxideTypography.ui,
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                        color: OxideColors.textSecondary,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                // Website/page name, domain only as fallback.
                                s.displayName,
                                // 2 lines at 2x font instead of a stub.
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: OxideTypography.caption,
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildBottomActionBar(
    int tabCount,
    String engineName, {
    bool onion = false,
  }) {
    // Onion Home (polished): hairline border, no glow, muted violet icons. Standard Home is unchanged.
    final accent = onion
        ? TorHomePalette.accentSoft
        : OxideColors.accentPrimary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Container(
        height: 58,
        decoration: OxideGlass.decoration(context, radius: 999, active: !onion),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            const SizedBox(width: 6),
            OxideIcon('oxide_shield', size: 20, color: accent),
            const SizedBox(width: 10),
            Expanded(
              child: GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  _openSearchPrompt();
                },
                child: Text(
                  onion
                      ? 'Search privately or enter .onion…'
                      : 'Search with $engineName...',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                    color: OxideColors.textSecondary,
                  ),
                ),
              ),
            ),
            _pasteButton(color: accent),
            _bottomIconButton(
              label: 'Tabs, $tabCount open',
              onTap: widget.onOpenTabGrid,
              child: Container(
                constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
                padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(
                    color: onion
                        ? TorHomePalette.accentSoft
                        : OxideColors.textPrimary,
                    width: 1.6,
                  ),
                ),
                child: Text(
                  '$tabCount',
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: onion
                        ? TorHomePalette.accentSoft
                        : OxideColors.textPrimary,
                  ),
                ),
              ),
            ),
            KeyedSubtree(
              key: _fireKey,
              child: _bottomIconButton(
                label: 'Burn'.tr,
                onTap: () => EmberWipe.playFromKey(_fireKey, widget.onBurn),
                child: onion
                    ? const OxideIcon(
                        'burn_flame',
                        size: 20,
                        color: TorHomePalette.accentSoft,
                      )
                    : const OxideIcon('burn_flame', size: 20),
              ),
            ),
            KeyedSubtree(
              key: _moreKey,
              child: _bottomIconButton(
                label: 'Menu'.tr,
                onTap: _showOverflowMenu,
                child: OxideIcon(
                  'more_vert',
                  color: OxideColors.textPrimary,
                  size: 20,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bottomIconButton({
    required String label,
    required VoidCallback onTap,
    required Widget child,
  }) {
    // TalkBack: icon-only buttons carry one labelled node.
    return Semantics(
      button: true,
      label: label,
      onTap: onTap,
      child: ExcludeSemantics(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: child,
          ),
        ),
      ),
    );
  }

  /// Palette host for Home: no page actions, URLs open via Home routing,
  /// and a prefilled Settings query pushes directly only in a standard
  /// tab (private/onion keep the shell's private-lock guard).
  CommandPaletteHost _commandHost() {
    final current = ref.read(browserProvider).activeTab;
    return CommandPaletteHost(
      kind: commandKindOf(current?.kind ?? TabKind.standard),
      currentTabId: current?.id,
      hasPage: false,
      isBookmarked: false,
      onOpenUrl: widget.onOpenUrl,
      onOpenSettings: (query) {
        final now = ref.read(browserProvider).activeTab;
        if (query == null || (now?.isPrivate ?? false)) {
          widget.onOpenSettings();
        } else {
          Navigator.of(context).push(
            OxidePageRoute<void>(
              builder: (_) => SettingsScreen(initialQuery: query),
            ),
          );
        }
      },
      onOpenTabGrid: widget.onOpenTabGrid,
    );
  }

  void _openSearchPrompt() {
    final hostContext = context;
    final controller = TextEditingController();
    var localSuggestions = const <LocalSuggestion>[];
    var commandEntries = const <CommandEntry>[];
    String? commandNotice;
    List<Map<String, dynamic>>? localHistory;
    List<Map<String, dynamic>>? localBookmarks;
    // The engine this search will use: the active tab's (Tor, private, or standard), as in BrowserShell._openFromHome.
    final current = ref.read(browserProvider).activeTab;
    final engine = ref
        .read(settingsProvider)
        .searchEngineForTab(
          isOnion: current?.isOnion ?? false,
          isPrivate: current?.isPrivate ?? false,
        );
    final route = showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            void updateLocal(String text) {
              // @-commands / >actions are local-only and replace the
              // ordinary local suggestions while they are typed.
              if (CommandPalette.isCommandInput(text.trim())) {
                final host = _commandHost();
                void applyCommand() {
                  if (controller.text != text) return;
                  final entries = CommandPalette.resultsFor(
                    text.trim(),
                    context: host.context,
                    tabs: commandTabsOf(ref.read(browserProvider)),
                    history: localHistory ?? const [],
                    bookmarks: localBookmarks ?? const [],
                    maxResults: CommandPalette.omniboxMaxResults,
                  );
                  String? notice;
                  if (entries.isEmpty) {
                    final scoped = CommandPalette.parse(text.trim());
                    if (scoped != null) {
                      notice =
                          _scopeNotice(scoped.scope, host.kind) ??
                          ((scoped.scope == OmniboxScope.bookmarks ||
                                      scoped.scope == OmniboxScope.history) &&
                                  (localHistory == null ||
                                      localBookmarks == null)
                              ? 'Loading…'.tr
                              : scoped.isBare
                              ? switch (scoped.scope) {
                                  OmniboxScope.tabs => 'No tabs yet.'.tr,
                                  OmniboxScope.bookmarks =>
                                    'No bookmarks yet.'.tr,
                                  OmniboxScope.history => 'No history yet.'.tr,
                                  OmniboxScope.settings =>
                                    'No settings yet.'.tr,
                                }
                              : switch (scoped.scope) {
                                  OmniboxScope.tabs =>
                                    'No tabs match “{0}”.'.trf([scoped.query]),
                                  OmniboxScope.bookmarks =>
                                    'No bookmarks match “{0}”.'.trf([
                                      scoped.query,
                                    ]),
                                  OmniboxScope.history =>
                                    'No history match “{0}”.'.trf([
                                      scoped.query,
                                    ]),
                                  OmniboxScope.settings =>
                                    'No settings match “{0}”.'.trf([
                                      scoped.query,
                                    ]),
                                });
                    } else {
                      notice = 'No commands match “{0}”.'.trf([
                        CommandPalette.actionQuery(text.trim()) ?? text.trim(),
                      ]);
                    }
                  }
                  setSheetState(() {
                    localSuggestions = const [];
                    commandEntries = entries;
                    commandNotice = notice;
                  });
                }

                final scoped = CommandPalette.parse(text.trim());
                final needsData =
                    !host.kind.isPrivate &&
                    scoped != null &&
                    (scoped.scope == OmniboxScope.bookmarks ||
                        scoped.scope == OmniboxScope.history);
                if (needsData &&
                    (localHistory == null || localBookmarks == null)) {
                  applyCommand();
                  Future.wait([DataStore.history(), DataStore.bookmarks()])
                      .then((r) {
                        localHistory = r[0];
                        localBookmarks = r[1];
                        applyCommand();
                      });
                } else {
                  applyCommand();
                }
                return;
              }
              if (commandEntries.isNotEmpty || commandNotice != null) {
                setSheetState(() {
                  commandEntries = const [];
                  commandNotice = null;
                });
              }
              final active = ref.read(browserProvider).activeTab;
              final allowed =
                  ref.read(settingsProvider).showLocalSuggestions &&
                  !(active?.isPrivate ?? false) &&
                  text.trim().isNotEmpty;
              if (!allowed) {
                if (localSuggestions.isNotEmpty) {
                  setSheetState(() => localSuggestions = const []);
                }
                return;
              }
              void apply() {
                final ranked = LocalSuggestions.rank(
                  text,
                  history: localHistory ?? const [],
                  bookmarks: localBookmarks ?? const [],
                  dials: [
                    for (final d in ref.read(browserProvider).speedDials)
                      d.toJson(),
                  ],
                );
                setSheetState(() => localSuggestions = ranked);
              }

              if (localHistory != null && localBookmarks != null) {
                apply();
              } else {
                Future.wait([DataStore.history(), DataStore.bookmarks()])
                    .then((r) {
                      localHistory = r[0];
                      localBookmarks = r[1];
                      if (controller.text == text) apply();
                    });
              }
            }

            void activateCommand(CommandEntry entry) {
              if (entry.kind == CommandEntryKind.scopeHint) {
                final text = entry.completion ?? '';
                controller.value = TextEditingValue(
                  text: text,
                  selection: TextSelection.collapsed(offset: text.length),
                );
                updateLocal(text);
                return;
              }
              Navigator.pop(context);
              activateCommandEntry(hostContext, ref, entry, _commandHost());
            }

            void submitCommand(String q) {
              final hints = CommandPalette.scopeHints(q);
              if (hints.isNotEmpty) {
                activateCommand(hints.first);
                return;
              }
              final scoped = CommandPalette.parse(q);
              if (scoped != null && scoped.isBare) {
                final host = _commandHost();
                Navigator.pop(context);
                switch (scoped.scope) {
                  case OmniboxScope.tabs:
                    widget.onOpenTabGrid();
                  case OmniboxScope.bookmarks:
                    if (host.kind.isPrivate) {
                      showCommandPalette(
                        hostContext,
                        host: host,
                        initialQuery: q,
                      );
                    } else {
                      Navigator.of(hostContext).push(
                        OxidePageRoute<void>(
                          builder: (_) =>
                              const HistoryBookmarksScreen(initialTab: 1),
                        ),
                      );
                    }
                  case OmniboxScope.history:
                    if (host.kind.isPrivate) {
                      showCommandPalette(
                        hostContext,
                        host: host,
                        initialQuery: q,
                      );
                    } else {
                      Navigator.of(hostContext).push(
                        OxidePageRoute<void>(
                          builder: (_) => const HistoryBookmarksScreen(),
                        ),
                      );
                    }
                  case OmniboxScope.settings:
                    host.onOpenSettings(null);
                }
                return;
              }
              if (commandEntries.isNotEmpty) {
                activateCommand(commandEntries.first);
              } else {
                Navigator.pop(context);
                showCommandPalette(
                  hostContext,
                  host: _commandHost(),
                  initialQuery: q,
                );
              }
            }

            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom,
              ),
              child: OxideGlassSheet(
                solid: current != null && current.kind != TabKind.standard,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Search or type URL'.tr,
                      style: OxideTypography.settingTitle,
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: controller,
                      autofocus: true,
                      style: TextStyle(
                        color: OxideColors.textPrimary,
                        fontFamily: OxideTypography.ui,
                        fontSize: 15,
                      ),
                      decoration: InputDecoration(
                        hintText: 'Search with {0} or enter address'.trf([
                          engine.name,
                        ]),
                        hintStyle: TextStyle(color: OxideColors.textSecondary),
                        prefixIcon: Padding(
                          padding: EdgeInsets.all(12),
                          child: OxideIcon(
                            'search',
                            color: OxideColors.textSecondary,
                            size: 20,
                          ),
                        ),
                        filled: true,
                        fillColor: OxideColors.surfaceCard,
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(
                            color: OxideColors.borderSubtle,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(
                            color: OxideColors.accentPrimary,
                          ),
                        ),
                      ),
                      textInputAction: TextInputAction.go,
                      onChanged: (v) {
                        setSheetState(() {});
                        updateLocal(v);
                      },
                      onSubmitted: (v) {
                        final q = v.trim();
                        if (q.isEmpty) return;
                        if (CommandPalette.isCommandInput(q)) {
                          submitCommand(q);
                          return;
                        }
                        Navigator.pop(context);
                        widget.onSearch(q);
                      },
                    ),
                    if (commandEntries.isNotEmpty || commandNotice != null) ...[
                      const SizedBox(height: 8),
                      CommandEntryRows(
                        entries: commandEntries,
                        notice: commandNotice,
                        onTap: activateCommand,
                      ),
                    ] else if (controller.text.trim().isEmpty) ...[
                      const SizedBox(height: 10),
                      CommandScopeChips(
                        kind: _commandHost().kind,
                        onOpenPalette: () {
                          Navigator.pop(context);
                          showCommandPalette(hostContext, host: _commandHost());
                        },
                        onScope: (scope) {
                          final text = '${scope.token} ';
                          controller.value = TextEditingValue(
                            text: text,
                            selection: TextSelection.collapsed(
                              offset: text.length,
                            ),
                          );
                          updateLocal(text);
                        },
                      ),
                    ],
                    if (localSuggestions.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      LocalSuggestionRows(
                        suggestions: localSuggestions,
                        onTap: (s) {
                          Navigator.pop(context);
                          widget.onOpenUrl(s.url);
                        },
                      ),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      _commandHost().kind.isPrivate
                          ? 'Tip: @tabs or @settings search this device only.'
                                .tr
                          : 'Tip: @tabs, @bookmarks, @history, @settings — or > for commands.'
                                .tr,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 11,
                        color: OxideColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    disposeWhenDone(route, [controller]);
  }
}

class _TelemetrySheet extends ConsumerWidget {
  const _TelemetrySheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final browser = ref.watch(browserProvider);
    return DraggableScrollableSheet(
      initialChildSize: 0.62,
      minChildSize: 0.4,
      maxChildSize: 0.9,
      builder: (context, controller) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: OxideGlassSheet(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: OxideColors.borderSubtle,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Row(
                    children: [
                      OxideIcon(
                        'oxide_shield',
                        size: 20,
                        color: OxideColors.accentPrimary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Blocked trackers'.tr,
                          style: OxideTypography.screenHeader,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: OxideColors.statusSuccessBg,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'Live'.tr,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: OxideColors.statusSuccess,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Recently blocked trackers and data saved.'.tr,
                      style: OxideTypography.settingSubtitle,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Expanded(
                  child: browser.recentBlockedEvents.isEmpty
                      ? Center(
                          child: Text(
                            'Nothing blocked yet.'.tr,
                            style: TextStyle(color: OxideColors.textSecondary),
                          ),
                        )
                      : ListView.separated(
                          controller: controller,
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                          itemCount: browser.recentBlockedEvents.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (context, i) {
                            final e = browser.recentBlockedEvents[i];
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 12,
                              ),
                              decoration: BoxDecoration(
                                color: OxideColors.surfaceElevated,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: OxideColors.borderSubtle,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 34,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      color: OxideColors.accentTint,
                                      borderRadius: BorderRadius.circular(9),
                                    ),
                                    child: OxideIcon(
                                      e.category == 'Ad' ? 'block' : 'eye_off',
                                      color: OxideColors.accentPrimary,
                                      size: 18,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          e.domain,
                                          style: TextStyle(
                                            fontFamily: OxideTypography.ui,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                            color: OxideColors.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          e.category.tr,
                                          style: TextStyle(
                                            fontFamily: OxideTypography.ui,
                                            fontSize: 11,
                                            color: OxideColors.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Text(
                                    _fmtBytes(e.bytesSaved),
                                    style: const TextStyle(
                                      fontFamily: OxideTypography.ui,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: OxideColors.statusSuccess,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static String _fmtBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '$bytes B';
  }
}

// ---- Oxide Private Home helpers ----

TextStyle _privateText(double size, FontWeight weight, Color color) =>
    TextStyle(
      fontFamily: OxideTypography.ui,
      fontSize: size,
      fontWeight: weight,
      color: color,
    );

String _shieldLabel(ShieldLevel level) => switch (level) {
  ShieldLevel.aggressive => 'Strict',
  ShieldLevel.standard => 'Standard',
  ShieldLevel.disabled => 'Off',
};

/// Flat matte card for the Private Home: graphite fill, 1px hairline, no shadow.
Widget _privateCard({required Widget child}) {
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: OxideColors.privateGraphite,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: OxideColors.privateHairline, width: 1),
    ),
    child: child,
  );
}

/// One bundled, privacy-first Private speed dial entry. The icon is a bundled glyph, so no favicon is fetched.
class PrivateDialEntry {
  final String title;
  final String url;
  final String icon;

  const PrivateDialEntry(this.title, this.url, this.icon);
}

const List<PrivateDialEntry> kPrivateSpeedDial = [
  PrivateDialEntry('DuckDuckGo', 'https://duckduckgo.com/', 'search'),
  PrivateDialEntry('Startpage', 'https://www.startpage.com/', 'shield_check'),
  PrivateDialEntry('Proton', 'https://proton.me/', 'lock'),
  PrivateDialEntry('Wikipedia', 'https://en.wikipedia.org/', 'file_text'),
  PrivateDialEntry('Mojeek', 'https://www.mojeek.com/', 'globe'),
  PrivateDialEntry('Qwant', 'https://www.qwant.com/', 'eye_off'),
];

class _PrivateDialTile extends StatelessWidget {
  final PrivateDialEntry entry;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  const _PrivateDialTile({
    required this.entry,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: OxideColors.privateTile,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: OxideColors.privateHairline, width: 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        splashColor: OxideColors.privateChipBorder,
        highlightColor: Colors.transparent,
        onTap: onTap,
        onLongPress: onLongPress,
        child: SizedBox(
          height: 84,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              OxideIcon(entry.icon, size: 22, color: OxideColors.privateInk),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  entry.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: _privateText(
                    12,
                    FontWeight.w500,
                    OxideColors.privateMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
