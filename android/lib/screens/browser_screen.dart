import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import '../services/app_language.dart';

import '../models/batch_b_models.dart';

import '../widgets/close_all_tabs.dart';
import '../services/bitwarden_client.dart';
import '../services/data_store.dart';
import '../services/auto_shred.dart';
import '../services/platform_service.dart';
import '../services/bergamot_translator.dart';
import '../services/translate_language.dart';
import 'translation_settings_screen.dart';
import '../services/connectivity.dart';
import '../services/load_error_text.dart';
import '../widgets/url_field_controller.dart';
import '../widgets/edge_swipe_nav.dart';
import '../widgets/site_info_sheet.dart';
import '../widgets/load_error_card.dart';
import '../widgets/tab_icon.dart';
import '../widgets/oxide_toast.dart';
import '../services/addon_service.dart';

import 'package:flutter/material.dart';

import '../theme/oxide_motion.dart';
import '../theme/oxide_haptics.dart';

import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../models/reading_item.dart';
import '../models/tab_model.dart';
import '../models/settings_model.dart';
import '../state/browser_provider.dart';
import '../state/go_home.dart';
import '../state/home_transition.dart';
import '../widgets/page_skeleton.dart';
import '../widgets/gecko_page.dart';
import '../widgets/glass_blur.dart';
import '../widgets/oxide_glass.dart';
import '../services/gecko_engine.dart';
import '../state/settings_provider.dart';
import '../state/omnibox_focus.dart';
import '../state/site_shield_provider.dart';
import '../state/split_view.dart';
import '../widgets/group_chip.dart';
import '../widgets/split_view_panes.dart';
import '../state/swipe_handoff.dart';
import '../services/omnibox_resolver.dart';
import '../services/search_suggestions.dart';
import '../services/local_suggestions.dart';
import '../services/command_palette.dart';
import '../widgets/local_suggestion_rows.dart';
import '../widgets/copied_link_row.dart';
import '../widgets/command_palette_sheet.dart';
import '../state/webview_provider.dart';
import '../services/webview_manager.dart';
import '../state/tor_provider.dart';
import '../services/platform_service.dart';
import '../services/sync_service.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/floating_nav_dock.dart';
import '../services/thumbnail_store.dart';
import '../widgets/motion_transitions.dart';
import '../widgets/tab_swipe_transition.dart';
import '../widgets/overflow_menu_sheet.dart';
import '../widgets/download_media_sheet.dart';
import '../widgets/predictive_back_preview.dart';
import '../widgets/chrome_scroll_link.dart';
import '../widgets/smooth_progress_bar.dart';
import '../widgets/translate_offer_bar.dart';
import '../widgets/settings_kit.dart';
import '../widgets/recently_closed_sheet.dart';
import '../widgets/page_context_sheet.dart';
import '../widgets/peek_preview.dart';
import '../widgets/address_bar_menu.dart';
import '../widgets/tor_connecting_card.dart';
import '../models/url_display.dart';
import '../services/oxide_url_mapper.dart';
import '../services/page_context.dart';
import '../services/customise_layout.dart';
import '../services/site_policy.dart';
import '../services/login_capture.dart';
import '../services/vault_store.dart';
import 'settings_screen.dart';
import '../services/page_actions.dart';
import '../services/download_starter.dart';
import '../services/media_sniffer.dart';
import '../services/notes_store.dart';

import 'package:share_plus/share_plus.dart';

import '../widgets/shield_popover.dart';
import '../widgets/oxide_icon.dart';
import 'downloads_screen.dart';
import 'extensions_screen.dart';
import 'history_screen.dart';
import 'reader_view.dart';
import '../widgets/clean_share_sheet.dart';
import 'qr_scan_screen.dart';
import '../services/favicon_store.dart';
import '../widgets/engine_mark.dart';
import '../services/engine_icons.dart';
import '../widgets/onion_circuit_sheet.dart';
import '../theme/oxide_route.dart';

/// The mounted browser screen's "close the top layer" step. The shell's Back calls it first. It closes
/// Reader Mode, then the find bar, and returns true when something was closed. Null when no browser screen is mounted.
bool Function()? browserCloseTopLayer;

/// Side-effect-free peek at the same layers, so the shell can resolve a
/// predictive-back gesture (which layer will close) before it commits.
/// Null when no browser screen is mounted.
bool Function()? browserHasTopLayer;

/// An origin site key for display. Only the leading `https://` is
/// stripped; `http://localhost:3000` stays fully visible so a cleartext
/// loopback login never looks like an https one. Legacy bare hosts pass
/// through unchanged. Storage/matching keys are never altered by this.
String displaySiteKey(String site) =>
    site.startsWith('https://') ? site.substring('https://'.length) : site;

class BrowserScreen extends ConsumerStatefulWidget {
  final TabModel tab;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenTabGrid;
  final VoidCallback onBurn;

  /// True while Home is showing over this screen. The page stays mounted, but it sends no
  /// changes, so a late event cannot move the tab off Home.
  final bool parked;

  /// Snapshot that covers this tab's page until its session is active after a swipe.
  final Uint8List? handoffCover;

  const BrowserScreen({
    super.key,
    required this.tab,
    required this.onOpenSettings,
    required this.onOpenTabGrid,
    required this.onBurn,
    this.parked = false,
    this.handoffCover,
  });

  @override
  ConsumerState<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends ConsumerState<BrowserScreen>
    with TickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();

  // Fills awaiting the page script's fillResult, tabId -> site key.
  // The success toast waits for the result instead of assuming the fill
  // landed; a result for a tab this screen did not fill is ignored.
  final Map<String, String> _pendingFillSite = {};
  void Function(String, bool, String?)? _fillResultHandler;
  void Function(String, bool, String?)? _prevFillResultHandler;
  WebViewManager? _fillManager;
  final UrlFieldController _urlController = UrlFieldController();
  final FocusNode _urlFocus = FocusNode();

  bool _chromeVisible = true;

  // Home-to-site transition timers (cancelled on dispose and on a new transition).
  Timer? _homeFallbackTimer;
  Timer? _homeFadeTimer;
  // Token the fallback timer is armed for, so a mount-time re-check never re-arms it.
  int? _homeFallbackToken;

  /// 0 = chrome hidden, 1 = chrome shown. While the page scrolls this tracks
  /// the scroll delta 1:1 (scroll-linked, Chrome-style); when scrolling
  /// settles it springs to fully shown/hidden. See [ChromeScrollLink].
  late final AnimationController _chromeAnim;
  final ChromeScrollLink _chromeLink = ChromeScrollLink();
  Timer? _chromeSnapTimer;
  DateTime? _lastScrollAt;
  double _scrollVelocity = 0; // page dp/second, smoothed; seeds the snap spring

  bool get _reduceMotion =>
      (MediaQuery.maybeOf(context)?.disableAnimations ?? false) ||
      OxideMotion.reduced;

  void _setChromeVisible(bool visible, {double velocity = 0}) {
    _chromeSnapTimer?.cancel();
    _chromeVisible = visible;
    final target = visible ? 1.0 : 0.0;
    _chromeLink.reset(target);
    if (_chromeAnim.value == target) return;
    // Either the OS "Remove animations" flag or Settings > Animation Speed > Reduced.
    if (_reduceMotion) {
      _chromeAnim.value = target;
      return;
    }
    _chromeAnim.animateWith(
      SpringSimulation(
        OxideMotion.spring(stiffness: 500, damping: 45),
        _chromeAnim.value,
        target,
        velocity,
      ),
    );
  }

  /// Scrolling stopped (no delta for a beat): settle the partially-hidden
  /// chrome to whichever side the release velocity / position implies.
  void _snapChrome() {
    if (!mounted || _chromeLink.settled) {
      _chromeVisible = _chromeLink.visible;
      return;
    }
    // Page velocity -> chrome-value velocity (downward fling hides).
    final valueVelocity = (-_scrollVelocity / ChromeScrollLink.travel)
        .clamp(-4.0, 4.0)
        .toDouble();
    _setChromeVisible(
      _chromeLink.snapTarget(valueVelocity) == 1,
      velocity: valueVelocity,
    );
  }

  double _lastScrollOffset = 0;
  bool _omniboxExpanded = false;

  /// True while the address bar holds a search (not a URL): shows the one-tap engine row.
  bool _showEnginePills = false;
  // Search suggestions.
  List<String> _suggestions = const [];
  Timer? _suggestTimer;
  int _suggestSeq = 0;
  // Local (on-device) suggestions: lists cached per omnibox focus.
  List<LocalSuggestion> _localSuggestions = const [];
  List<Map<String, dynamic>>? _localHistory;
  List<Map<String, dynamic>>? _localBookmarks;
  // Command palette / @-command rows for the current omnibox text.
  List<CommandEntry> _commandEntries = const [];
  String? _commandNotice;
  bool _omniboxEmpty = true;
  bool _showFindInPage = false;
  final TextEditingController _findController = TextEditingController();
  // window.find() cannot count matches, so the UI only reports found / not found.
  bool _findFound = false;
  int _findCount = 0;
  int _findIndex = 0;
  // Generation guard so a late find reply cannot land on another tab/query.
  int _findSeq = 0;
  final Set<String> _shieldOffHosts = <String>{};
  // Failed main-frame loads by tab. Cleared when the next page starts loading.
  final Map<String, _LoadErrorInfo> _loadErrors = {};
  Timer? _offlineRetryTimer;
  bool _readerMode = false;

  /// The address layer asked for the extension list once this screen was built.
  bool _askedExtensionDirectory = false;
  ReaderArticle? _readerArticle;
  bool _readerLoading = false;
  // Generation guard so a late extraction cannot land after navigation.
  int _readerSeq = 0;
  ReaderPrefs _readerPrefs = const ReaderPrefs();
  bool _desktopSite = false;
  bool _fullscreen = false;

  // Chrome/Brave-style Google Translate offer. Detection is local; the
  // bar is the consent point for sending page text to Google.
  _TranslateOfferState? _translateOffer;
  final Set<String> _translateDismissed = <String>{};
  final Set<String> _translateBarHidden = <String>{};
  String? _translateCheckKey;
  bool _translateBusy = false;
  String? _dismissedAutofillSite;
  int? _appliedZoomPct;

  /// Live horizontal drag on the URL pill. A notifier, not
  /// setState: drag and settle frames rebuild only the snapshot overlay
  /// and the pill labels, not the whole screen.
  final ValueNotifier<double> _swipeDxNotifier = ValueNotifier<double>(0);
  double get _swipeDx => _swipeDxNotifier.value;

  /// Finger travel before rubber-banding/clamping; [_swipeDx] is what
  /// the pages actually show.
  double _swipeRawDx = 0;

  /// Commit-point detent for the pill tab swipe: ticks when
  /// the drag crosses the 28%-of-width commit distance either way.
  ThresholdDetent? _swipeDetent;

  /// The tab the swipe started from. The
  /// live session swaps to the target at settle start (under the
  /// overlay), so widget.tab is the target while [_swipeSwapped]; a
  /// re-grabbed cancel swaps back to the origin the same way.
  String? _swipeOriginTabId;
  bool _swipeSwapped = false;
  String _swipeFromLabel = '';
  String _swipeToLabel = '';
  double _gridPullDy = 0; // live vertical drag on the pill toward the tab grid
  final TwoFingerSwipeTracker _twoFinger = TwoFingerSwipeTracker();

  /// Snapshot that covers the live page until its session is active (transitions pass).
  Uint8List? _handoff;
  bool _handoffFading = false;
  bool _handoffEnding = false;

  /// Refreshes this tab's snapshot as Home opens over it, so the Home cover shows the latest page.
  void _captureForHome() {
    unawaited(
      ThumbnailStore.capture(ref.read(webViewManagerProvider), widget.tab),
    );
  }

  /// Fades the handoff cover out 50 ms after this tab's session is active, then clears it.
  void _endHandoff() {
    if (_handoff == null || _handoffEnding) return;
    _handoffEnding = true;
    Future<void>.delayed(const Duration(milliseconds: 50), () {
      if (!mounted) return;
      setState(() => _handoffFading = true);
      Future<void>.delayed(
        OxideMotion.d(const Duration(milliseconds: 120)),
        () {
          if (!mounted) return;
          setState(() => _handoff = null);
          final pending = ref.read(swipeHandoffProvider);
          if (pending != null && pending.tabId == widget.tab.id) {
            ref.read(swipeHandoffProvider.notifier).state = null;
          }
        },
      );
    });
  }

  // Snapshot-backed tab swipe: the overlay and the direction of the drag in progress.
  final GlobalKey<TabSwipeTransitionState> _swipeKey =
      GlobalKey<TabSwipeTransitionState>();
  int _swipeDirection = 0;
  // Anchors the ⋮ menu above its dock button.
  final GlobalKey _moreKey = GlobalKey();
  // Height of the bottom bar, from the last build. The ⋮ menu sits above it (owner spec).
  double _lastBarClearance = 0;

  bool _webViewAttached = false;
  bool _callbacksAttached = false;

  @override
  void initState() {
    super.initState();
    browserCloseTopLayer = _closeTopLayer;
    browserHasTopLayer = _hasTopLayer;
    // Chain onto any existing fill-result handler (other mounted
    // browser screens) and restore it on dispose.
    final manager = ref.read(webViewManagerProvider);
    _fillManager = manager;
    _prevFillResultHandler = manager.onFillResult;
    _fillResultHandler = (tabId, ok, origin) {
      _prevFillResultHandler?.call(tabId, ok, origin);
      final site = _pendingFillSite.remove(tabId);
      if (site == null || !mounted) return;
      OxideToast.show(
        context,
        ok
            ? 'Filled login for ${displaySiteKey(site)}.'
            : 'Could not fill login for ${displaySiteKey(site)}.',
      );
    };
    manager.onFillResult = _fillResultHandler;
    _handoff = widget.handoffCover;
    // Safety net: if the activate reply never comes, the cover still goes away.
    if (_handoff != null) {
      Future<void>.delayed(const Duration(milliseconds: 3000), _endHandoff);
    }
    _scrollController.addListener(_onScroll);
    // Engine logos for the search pills (never fetched while Tor is on).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final torOn = ref.read(torProvider).phase != TorPhase.off;
      // Only the one-tap engines are fetched here.
      final pills = ref.read(settingsProvider).quickSearchEngines;
      EngineIcons.ensureAll(pills, torOn: torOn).then((_) {
        if (mounted) setState(() {});
      });
    });
    // If the Home transition began before this screen mounted, ref.listen
    // will not replay it, so arm the skeleton fallback from the current value.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _armHomeFallbackIfNeeded(),
    );
    ReaderPrefs.load().then((p) {
      if (mounted) setState(() => _readerPrefs = p);
    });
    DataStore.siteShieldOff().then((hosts) {
      if (!mounted) return;
      setState(() => _shieldOffHosts.addAll(hosts));
      ref.read(siteShieldOffProvider.notifier).state = Set<String>.of(
        _shieldOffHosts,
      );
      ref
          .read(webViewManagerProvider)
          .setShieldOffHosts(Set<String>.of(_shieldOffHosts));
      // Native may still hold another profile's exceptions from a
      // previous run: push the active profile's set as the whole set.
      PlatformService.instance.replaceSiteShield(
        Set<String>.of(_shieldOffHosts),
      ); // 14.9
    });
    _desktopSite = ref.read(webViewManagerProvider).isDesktop(widget.tab.id);
    _chromeAnim = AnimationController.unbounded(vsync: this, value: 1.0)
      ..addListener(() => setState(() {}));
    _urlController.addListener(_onOmniboxTextChanged);
    _urlFocus.addListener(() {
      if (_urlFocus.hasFocus) {
        setState(() => _omniboxExpanded = true);
      } else {
        _suggestTimer?.cancel();
        _suggestSeq++; // An in-flight fetch must not repopulate after unfocus.
        if (!mounted) return;
        setState(() {
          _omniboxExpanded = false;
          _suggestions = const [];
          _localSuggestions = const [];
          _commandEntries = const [];
          _commandNotice = null;
          _localHistory = null;
          _localBookmarks = null;
          _showEnginePills = false;
        });
      }
    });
  }

  /// Opens the address bar. The text field only exists while the bar is open, so the bar
  /// must be opened first and focus requested after the field is built (items 6 and 11).
  // Double-tap on the URL pill selects all text. Pointer events, not a gesture recognizer,
  // so it also works while the field is already editing (the TextField takes its own double-tap).
  Offset? _pillDownPos;
  DateTime? _pillLastTapAt;
  Offset? _pillLastTapPos;

  void _onPillPointerDown(PointerDownEvent e) {
    _pillDownPos = e.localPosition;
    _twoFinger.down(e.pointer, e.localPosition);
  }

  /// Two-finger swipe on the pill: right goes back, left goes forward (the
  /// edge-swipe directions). Gated by the same history-gesture setting.
  void _onPillPointerMove(PointerMoveEvent e) {
    final gesture = _twoFinger.move(e.pointer, e.localPosition);
    if (gesture == null) return;
    if (!ref.read(settingsProvider).edgeSwipeNavigation) return;
    // The one-finger tab swipe must not also run under two fingers.
    _endSwipeSnapshots(commit: false, direction: 0);
    final manager = ref.read(webViewManagerProvider);
    if (gesture == HistoryGesture.back && widget.tab.canGoBack) {
      HapticFeedback.selectionClick();
      manager.goBack(widget.tab.id);
    } else if (gesture == HistoryGesture.forward && widget.tab.canGoForward) {
      HapticFeedback.selectionClick();
      manager.goForward(widget.tab.id);
    }
  }

  void _onPillPointerCancel(PointerCancelEvent e) {
    _twoFinger.up(e.pointer);
    _pillDownPos = null;
    if (_gridPullDy != 0) setState(() => _gridPullDy = 0);
  }

  void _onPillPointerUp(PointerUpEvent e) {
    // A two-finger touch is a history gesture, never a double-tap.
    if (_twoFinger.up(e.pointer)) {
      _pillDownPos = null;
      _pillLastTapAt = null;
      _pillLastTapPos = null;
      return;
    }
    final down = _pillDownPos;
    _pillDownPos = null;
    if (down == null || (e.localPosition - down).distance > 12) {
      _pillLastTapAt = null;
      return;
    }
    final now = DateTime.now();
    final lastAt = _pillLastTapAt;
    final lastPos = _pillLastTapPos;
    if (lastAt != null &&
        lastPos != null &&
        now.difference(lastAt) < const Duration(milliseconds: 300) &&
        (e.localPosition - lastPos).distance < 40) {
      _pillLastTapAt = null;
      _pillLastTapPos = null;
      _selectAllOmnibox();
      return;
    }
    _pillLastTapAt = now;
    _pillLastTapPos = e.localPosition;
  }

  /// The picture of the page one step back or forward, for the edge-swipe preview.
  Future<Uint8List?> _edgePreview(String tabId, bool forward) async {
    final targets = await GeckoPageChannel.historyTargets(tabId);
    final url = forward ? targets.forward : targets.back;
    if (url == null) return null;
    return GeckoPageChannel.snapshotFor(tabId, url);
  }

  void _selectAllOmnibox() {
    HapticFeedback.selectionClick();
    _focusOmnibox();
    void selectAll() {
      if (!mounted) return;
      _urlController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _urlController.text.length,
      );
    }

    selectAll();
    // Focusing rebuilds the field and may place the caret again; select once more after the frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => selectAll());
  }

  /// Long-press on the address bar (Chrome/Brave parity): Copy URL, Copy
  /// Clean Link, Paste and Go, Paste, Share, Edit URL. Paste rows only
  /// appear when the clipboard holds text.
  Future<void> _showAddressMenu(TabModel tab) async {
    HapticFeedback.mediumImpact();
    String clip = '';
    try {
      clip =
          (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    } catch (_) {}
    if (!mounted) return;
    final actions = addressActionsFor(
      hasPage: _hasPageForCard(tab),
      extensionPage: OxideUrlMapper.hidesWebsiteActions(tab.url),
      hasClipboard: clip.isNotEmpty,
    );
    if (actions.isEmpty) return;
    await showAddressBarMenu(
      context,
      solid: tab.kind != TabKind.standard,
      url: _hasPageForCard(tab) ? OxideUrlMapper.toOxide(tab.url) : '',
      actions: actions,
      onAction: (action) async {
        switch (action) {
          case AddressAction.copyUrl:
            await _copyCurrentUrl(tab);
          case AddressAction.copyCleanLink:
            await Clipboard.setData(ClipboardData(text: cleanPageUrl(tab.url)));
            if (mounted) OxideToast.show(context, 'Clean link copied.');
          case AddressAction.pasteAndGo:
            _submitUrl(clip);
          case AddressAction.paste:
            _focusOmnibox();
            _urlController.value = TextEditingValue(
              text: clip,
              selection: TextSelection.collapsed(offset: clip.length),
            );
          case AddressAction.share:
            await _shareUrlAndRecoverSurface(tab, tab.url);
          case AddressAction.editUrl:
            _editCurrentUrl(tab);
        }
      },
    );
  }

  /// System share chooser return: the translucent chooser can destroy
  /// the Gecko TextureView surface (black page on Back, Qasim phone
  /// 25 Dec). Explicitly re-activate the tab so native staged surface
  /// recovery runs (force, bypassing its 900ms dedupe). No reload.
  Future<void> _shareUrlAndRecoverSurface(TabModel tab, String url) async {
    try {
      await Share.share(url);
    } finally {
      try {
        await GeckoPageChannel.activate(tab.id);
      } catch (_) {}
    }
  }

  void _focusOmnibox() {
    // Never focus the invisible field while Home covers this screen (parked).
    // The shell routes such requests to Home search instead.
    if (widget.parked) return;
    if (!_omniboxExpanded) {
      // The field opens empty with "Search or type URL". Edit URL fills it on request.
      setState(() {
        _omniboxExpanded = true;
        _urlController.clear();
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.parked) _urlFocus.requestFocus();
    });
  }

  /// Search suggestions. Debounced. Off unless the setting is on, never on onion tabs.
  void _onOmniboxTextChanged() {
    _suggestTimer?.cancel();
    final settings = ref.read(settingsProvider);
    final text = _urlController.text.trim();
    if (text.isEmpty != _omniboxEmpty && mounted) {
      setState(() => _omniboxEmpty = text.isEmpty);
    }
    // Command input (@tabs/@bookmarks/@history/@settings, partial scopes,
    // >actions) is local-only: it never reaches search suggestions, the
    // engine pills, or a search engine.
    if (CommandPalette.isCommandInput(text)) {
      _suggestSeq++;
      if (mounted) {
        setState(() {
          _showEnginePills = false;
          _suggestions = const [];
          _localSuggestions = const [];
        });
      }
      _updateCommandEntries(text);
      return;
    }
    if ((_commandEntries.isNotEmpty || _commandNotice != null) && mounted) {
      setState(() {
        _commandEntries = const [];
        _commandNotice = null;
      });
    }
    final typedSearch =
        text.isNotEmpty &&
        OmniboxResolver.resolve(
          text,
          engine: settings.defaultSearchEngine,
        ).isSearch;
    if (typedSearch != _showEnginePills && mounted) {
      setState(() => _showEnginePills = typedSearch);
    }
    _updateLocalSuggestions(settings, text);
    // No suggestions in Private or Tor tabs. isPrivate covers onion tabs too.
    final askable =
        settings.showSearchSuggestions &&
        _urlFocus.hasFocus &&
        !widget.tab.isPrivate &&
        text.isNotEmpty &&
        OmniboxResolver.resolve(
          text,
          engine: settings.defaultSearchEngine,
        ).isSearch;
    if (!askable) {
      // Clear/unfocus/private-tab paths invalidate any fetch already in flight.
      _suggestSeq++;
      if (_suggestions.isNotEmpty && mounted) {
        setState(() => _suggestions = const []);
      }
      return;
    }
    final seq = ++_suggestSeq;
    final tabId = widget.tab.id;
    bool stillCurrent() =>
        mounted &&
        seq == _suggestSeq &&
        widget.tab.id == tabId &&
        !widget.tab.isPrivate &&
        !widget.parked &&
        _urlFocus.hasFocus &&
        _urlController.text.trim() == text &&
        ref.read(settingsProvider).showSearchSuggestions;
    _suggestTimer = Timer(const Duration(milliseconds: 250), () async {
      if (!stillCurrent()) return;
      // While Tor is on (any phase but off), suggestions go through Tor or not at all.
      final torOn = ref.read(torProvider).phase != TorPhase.off;
      // The tab's own engine (private or standard). Onion tabs never reach this line.
      final list = await SearchSuggestions.fetchFor(
        settings.searchEngineForTab(
          isOnion: false,
          isPrivate: widget.tab.isPrivate,
        ),
        text,
        viaTor: torOn,
      );
      // Never surface a standard tab's terms after clear/unfocus/tab switch,
      // and never in a private/onion tab.
      if (!stillCurrent()) return;
      setState(() => _suggestions = list);
    });
  }

  CommandPaletteHost get _commandHost => CommandPaletteHost(
    kind: commandKindOf(widget.tab.kind),
    currentTabId: widget.tab.id,
    hasPage: _hasPageForCard(widget.tab),
    isBookmarked: widget.tab.isBookmarked,
    onOpenUrl: _submitUrl,
    onOpenSettings: _openSettingsQuery,
    onOpenTabGrid: widget.onOpenTabGrid,
    onFindInPage: () {
      if (mounted) setState(() => _showFindInPage = true);
    },
  );

  /// Settings from a palette/@settings row. A prefilled query pushes
  /// directly in a standard tab; private/onion go through the shell
  /// callback so its private-lock guard always applies.
  void _openSettingsQuery(String? query) {
    if (query == null || widget.tab.isPrivate) {
      widget.onOpenSettings();
      return;
    }
    Navigator.of(context).push(
      OxidePageRoute<void>(builder: (_) => SettingsScreen(initialQuery: query)),
    );
  }

  void _openCommandPalette([String initialQuery = '']) {
    _urlFocus.unfocus();
    unawaited(
      showCommandPalette(
        context,
        host: _commandHost,
        initialQuery: initialQuery,
      ),
    );
  }

  void _insertScope(OmniboxScope scope) {
    final text = '${scope.token} ';
    _urlController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _urlFocus.requestFocus();
  }

  void _activateInlineCommand(CommandEntry entry) {
    HapticFeedback.selectionClick();
    if (entry.kind == CommandEntryKind.scopeHint) {
      final text = entry.completion ?? '';
      // Enter on a partial scope arrives here already unfocused/collapsed.
      if (!_omniboxExpanded) _focusOmnibox();
      _urlController.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      _urlFocus.requestFocus();
      return;
    }
    _urlFocus.unfocus();
    activateCommandEntry(context, ref, entry, _commandHost);
  }

  List<CommandEntry> _commandResultsFor(String text) =>
      CommandPalette.resultsFor(
        text,
        context: _commandHost.context,
        tabs: commandTabsOf(ref.read(browserProvider)),
        history: _localHistory ?? const [],
        bookmarks: _localBookmarks ?? const [],
        maxResults: CommandPalette.omniboxMaxResults,
      );

  String? _noticeFor(String text, List<CommandEntry> entries) {
    if (entries.isNotEmpty) return null;
    final scoped = CommandPalette.parse(text);
    if (scoped != null) {
      final notice = CommandPalette.scopeNotice(
        scoped.scope,
        commandKindOf(widget.tab.kind),
      );
      if (notice != null) return notice;
      final needsData =
          scoped.scope == OmniboxScope.bookmarks ||
          scoped.scope == OmniboxScope.history;
      if (needsData && (_localHistory == null || _localBookmarks == null)) {
        return 'Loading…';
      }
      return scoped.isBare
          ? 'No ${scoped.scope.label.toLowerCase()} yet.'
          : 'No ${scoped.scope.label.toLowerCase()} match '
                '“${scoped.query}”.';
    }
    return 'No commands match “${CommandPalette.actionQuery(text) ?? text}”.';
  }

  /// Inline @-command / >action rows. Explicit commands load the local
  /// history/bookmarks lists even when passive local suggestions are off;
  /// private/onion tabs never read them at all.
  void _updateCommandEntries(String text) {
    void apply() {
      if (!mounted || _urlController.text.trim() != text) return;
      final entries = _commandResultsFor(text);
      setState(() {
        _commandEntries = entries;
        _commandNotice = _noticeFor(text, entries);
      });
    }

    final scoped = CommandPalette.parse(text);
    final needsData =
        !widget.tab.isPrivate &&
        scoped != null &&
        (scoped.scope == OmniboxScope.bookmarks ||
            scoped.scope == OmniboxScope.history);
    if (needsData && (_localHistory == null || _localBookmarks == null)) {
      apply(); // shows Loading… until the lists land
      Future.wait([DataStore.history(), DataStore.bookmarks()]).then((r) {
        _localHistory = r[0];
        _localBookmarks = r[1];
        apply();
      });
    } else {
      apply();
    }
  }

  /// Enter on command input: activate the top row, open the scope's home
  /// screen for a bare `@scope`, or fall back to the palette. A command
  /// query is never sent to a search engine.
  void _submitCommand(String text) {
    final hints = CommandPalette.scopeHints(text);
    if (hints.isNotEmpty) {
      _activateInlineCommand(hints.first);
      return;
    }
    final scoped = CommandPalette.parse(text);
    if (scoped != null && scoped.isBare) {
      switch (scoped.scope) {
        case OmniboxScope.tabs:
          widget.onOpenTabGrid();
        case OmniboxScope.bookmarks:
          if (widget.tab.isPrivate) {
            _openCommandPalette(text);
          } else {
            Navigator.of(context).push(
              OxidePageRoute<void>(
                builder: (_) => const HistoryBookmarksScreen(initialTab: 1),
              ),
            );
          }
        case OmniboxScope.history:
          if (widget.tab.isPrivate) {
            _openCommandPalette(text);
          } else {
            Navigator.of(context).push(
              OxidePageRoute<void>(
                builder: (_) => const HistoryBookmarksScreen(),
              ),
            );
          }
        case OmniboxScope.settings:
          _openSettingsQuery(null);
      }
      return;
    }
    final entries = _commandResultsFor(text);
    if (entries.isNotEmpty) {
      activateCommandEntry(context, ref, entries.first, _commandHost);
    } else {
      _openCommandPalette(text);
    }
  }

  /// Local suggestions from history/bookmarks/speed dials. On-device only,
  /// never in private/onion tabs (isPrivate covers onion).
  void _updateLocalSuggestions(SettingsState settings, String text) {
    if (!settings.showLocalSuggestions ||
        widget.tab.isPrivate ||
        text.isEmpty ||
        !_urlFocus.hasFocus) {
      if (_localSuggestions.isNotEmpty && mounted) {
        setState(() => _localSuggestions = const []);
      }
      return;
    }
    final dials = [
      for (final d in ref.read(browserProvider).speedDials) d.toJson(),
    ];
    void apply() {
      if (!mounted ||
          widget.tab.isPrivate ||
          _urlController.text.trim() != text ||
          !ref.read(settingsProvider).showLocalSuggestions) {
        return;
      }
      final ranked = LocalSuggestions.rank(
        text,
        history: _localHistory ?? const [],
        bookmarks: _localBookmarks ?? const [],
        dials: dials,
      );
      setState(() => _localSuggestions = ranked);
    }

    if (_localHistory != null && _localBookmarks != null) {
      apply();
    } else {
      Future.wait([DataStore.history(), DataStore.bookmarks()]).then((r) {
        _localHistory = r[0];
        _localBookmarks = r[1];
        apply();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachManagerCallbacks();
    _ensureWebView();
  }

  void _attachManagerCallbacks() {
    if (_callbacksAttached) return;
    _callbacksAttached = true;
    final manager = ref.read(webViewManagerProvider);
    manager.onNotice = (tabId, message) {
      if (!mounted || tabId != widget.tab.id) return;
      OxideToast.show(context, message);
    };
    manager.onPageContextMenu = (tabId, target) {
      if (!mounted || tabId != widget.tab.id) return;
      _showPageContext(target);
    };
    manager.onHttpWarning = (tabId, url) async {
      if (!mounted || tabId != widget.tab.id) return false;
      final allow = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          title: Text(
            'Not encrypted'.tr,
            style: TextStyle(color: OxideColors.textPrimary),
          ),
          content: Text(
            '{0} uses plain HTTP. Anyone on the network can read or change this page.'
                .trf([url]),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: OxideColors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Load over HTTP'.tr),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Use HTTPS'.tr),
            ),
          ],
        ),
      );
      return allow ?? false;
    };
    manager.onOnionLocation = (tabId, url) {
      if (!mounted || tabId != widget.tab.id) return;
      final settings = ref.read(settingsProvider);
      // Auto-Redirect off means the .onion offer is never shown.
      if (!settings.autoRedirectOnion) return;
      showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          title: Text(
            'Onion version available'.tr,
            style: TextStyle(color: OxideColors.textPrimary),
          ),
          content: Text(
            'This site also has an onion address. Opening it in an onion tab routes that page through Tor.'
                .tr,
            style: TextStyle(color: OxideColors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Stay here'.tr),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Open onion tab'.tr),
            ),
          ],
        ),
      ).then((open) {
        if (open == true && mounted) {
          ref
              .read(browserProvider.notifier)
              .createTab(kind: TabKind.onion, url: url);
        }
      });
    };
    manager.onScroll = (tabId, offset, delta, pinned) {
      if (!mounted || tabId != widget.tab.id) return;
      _applyScroll(offset, delta, pinned: pinned);
    };
    manager.onLoadError = (tabId, code, description, url) {
      if (!mounted) return;
      final onion = ref
          .read(browserProvider)
          .tabs
          .any((t) => t.id == tabId && t.isOnion);
      setState(
        () => _loadErrors[tabId] = _LoadErrorInfo(
          loadErrorMessage(code, onion: isOnionUrl(url), tor: onion),
          url,
        ),
      );
      // A DNS/network failure may just mean the phone is offline: check
      // before the card blames the site.
      if (code == -2 || code == -6 || code == -7 || code == -8) {
        unawaited(_markOfflineIfNoConnection(tabId, url, tor: onion));
      }
    };
    manager.onFavicon = (tabId, pageUrl, png) {
      if (!mounted) return;
      final host = Uri.tryParse(pageUrl)?.host ?? '';
      if (host.isEmpty) return;
      ref
          .read(browserProvider.notifier)
          .setTabFavicon(tabId, pageHost: host, png: png);
      // Keep the icon for speed dials and history. Standard tabs only.
      final isStandard = ref
          .read(browserProvider)
          .tabs
          .any((t) => t.id == tabId && !t.isPrivate);
      if (isStandard) unawaited(FaviconStore.put(host, png));
    };
    manager.onPageState =
        (tabId, {url, title, isLoading, progress, canGoBack, canGoForward}) {
          if (!mounted) return;
          // A new page starting to load clears any error card. Progress events carry no URL, so they do not.
          if (url != null &&
              isLoading == true &&
              _loadErrors.containsKey(tabId)) {
            setState(() => _loadErrors.remove(tabId));
          }
          ref
              .read(browserProvider.notifier)
              .updateTabFromWebView(
                tabId,
                url: url,
                title: title,
                isLoading: isLoading,
                progress: progress,
                canGoBack: canGoBack,
                canGoForward: canGoForward,
              );
        };
    manager.onMultipleLogins = (tabId, site, matches) {
      if (!mounted || tabId != widget.tab.id) return;
      unawaited(_showLoginPickerSheet(tabId, site, matches));
    };
  }

  void _ensureWebView() {
    _attachManagerCallbacks();
    if (_webViewAttached) return;
    if (widget.tab.url == 'oxide://newtab') return;
    ref
        .read(webViewManagerProvider)
        .ensureTab(widget.tab, initialUrl: widget.tab.url);
    _webViewAttached = true;
  }

  @override
  void didUpdateWidget(covariant BrowserScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _attachManagerCallbacks();
    // A new handoff cover (a new swipe to this tab) replaces the old one and starts its fade.
    if (!identical(oldWidget.handoffCover, widget.handoffCover)) {
      if (widget.handoffCover != null) {
        _handoff = widget.handoffCover;
        _handoffEnding = false;
        Future<void>.delayed(const Duration(milliseconds: 3000), _endHandoff);
      } else if (oldWidget.tab.id != widget.tab.id) {
        _handoff = null;
        _handoffEnding = false;
        _handoffFading = false;
      }
    }
    if (oldWidget.tab.id != widget.tab.id) {
      if (_urlFocus.hasFocus) _urlFocus.unfocus();
      _suggestTimer?.cancel();
      _suggestSeq++; // Drop suggestions fetched for the previous tab.
      _omniboxExpanded = false;
      _suggestions = const [];
      _showEnginePills = false;
      _resetReaderAndFindState(); // Incl. find counts and stale-reply guards.
      _translateOffer = null;
      _translateCheckKey = null;
      _desktopSite = ref.read(webViewManagerProvider).isDesktop(widget.tab.id);
      _applySiteViewportPolicies(widget.tab, widget.tab.url);
      if (_fullscreen) _setFullscreen(false);
      _lastScrollOffset = 0;
      _chromeVisible = true;
      _chromeLink.reset();
      _chromeSnapTimer?.cancel();
      _scrollVelocity = 0;
      _lastScrollAt = null;
      final openIds = ref.read(browserProvider).tabs.map((t) => t.id).toSet();
      _loadErrors.removeWhere((id, _) => !openIds.contains(id));
      // Reset outside the build phase: the controller listener calls setState.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _chromeAnim.value = 1.0;
      });
    }
    // Same-tab navigation (link, redirect, back/forward, Home opening a
    // site in this tab) invalidates Reader Mode and find results for the old page.
    // A fragment-only change is the same document, so it keeps them.
    if (oldWidget.tab.id == widget.tab.id &&
        _urlWithoutFragment(oldWidget.tab.url) !=
            _urlWithoutFragment(widget.tab.url)) {
      final findWasOpen = _showFindInPage;
      _resetReaderAndFindState();
      _translatedTabs.remove(widget.tab.id);
      _translateOffer = null;
      _translateCheckKey = null;
      if (findWasOpen) {
        ref.read(webViewManagerProvider).clearFind(widget.tab.id);
      }
    }
    // A reload replaces the document, so a translated page is original
    // again and the offer should be re-checked after it loads.
    if (oldWidget.tab.id == widget.tab.id &&
        !oldWidget.tab.isLoading &&
        widget.tab.isLoading &&
        _urlWithoutFragment(oldWidget.tab.url) ==
            _urlWithoutFragment(widget.tab.url)) {
      _translatedTabs.remove(widget.tab.id);
      _translateOffer = null;
      _translateCheckKey = null;
    }
    // Home covering this screen drops omnibox focus/suggestions,
    // so nothing typed or fetched for this tab surfaces invisibly under Home.
    if (!oldWidget.parked && widget.parked) {
      _suggestTimer?.cancel();
      _suggestSeq++;
      _suggestions = const [];
      _showEnginePills = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.parked && _urlFocus.hasFocus) _urlFocus.unfocus();
      });
    }
    // This screen may have just become the transition's tab (tab switch
    // or unparking) after the transition began; arm the fallback if needed.
    if (oldWidget.tab.id != widget.tab.id ||
        oldWidget.parked != widget.parked) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _armHomeFallbackIfNeeded(),
      );
    }
    // The address field copies the page URL when it gains focus. If the page moves on while the field
    // is focused and the user has not typed, show the new address (phone test: the bar kept
    // the old search address while the Add-ons page was showing).
    final oldShown = _fieldTextFor(oldWidget.tab.url);
    final newShown = _fieldTextFor(widget.tab.url);
    if (newShown != oldShown &&
        _urlFocus.hasFocus &&
        _urlController.text == oldShown) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_urlFocus.hasFocus ||
            _urlController.text != oldShown) {
          return;
        }
        _urlController.text = newShown;
        _urlController.selection = TextSelection(
          baseOffset: newShown.length,
          extentOffset: 0,
        );
      });
    }
  }

  @override
  void dispose() {
    if (_fullscreen) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    if (browserCloseTopLayer == _closeTopLayer) browserCloseTopLayer = null;
    if (browserHasTopLayer == _hasTopLayer) browserHasTopLayer = null;
    if (_fillManager?.onFillResult == _fillResultHandler) {
      _fillManager?.onFillResult = _prevFillResultHandler;
    }
    _swipeDxNotifier.dispose();
    // Leaving the browser releases the auto-hide height, so Home is not clipped.
    if (_lastToolbarPx > 0) {
      unawaited(
        GeckoPageChannel.setDynamicToolbar(maxHeightPx: 0, bottomClipPx: 0),
      );
    }
    _scrollController.dispose();
    _suggestTimer?.cancel();
    _urlController.removeListener(_onOmniboxTextChanged);
    _urlController.dispose();
    _urlFocus.dispose();
    _chromeAnim.dispose();
    _findController.dispose();
    _chromeSnapTimer?.cancel();
    _homeFallbackTimer?.cancel();
    _homeFadeTimer?.cancel();
    _offlineRetryTimer?.cancel();
    super.dispose();
  }

  void _onScroll() {
    final offset = _scrollController.offset;
    _applyScroll(offset, offset - _lastScrollOffset);
  }

  /// Scroll-linked chrome: the bar/dock follow the page scroll delta
  /// proportionally, then snap fully shown/hidden when scrolling settles.
  /// Fed by the native page scroll events and by the placeholder scroll view.
  /// The page (GeckoView) is never resized by this; the chrome overlays it.
  void _applyScroll(double offset, double delta, {bool pinned = false}) {
    _lastScrollOffset = offset;
    // The page asked to keep the toolbar on screen (GeckoDisplay.shouldPinOnScreen): keep it shown.
    if (pinned) {
      if (!_chromeVisible || _chromeAnim.value != 1.0) {
        _setChromeVisible(true);
      }
      return;
    }
    if (delta == 0) return;
    // Smoothed page velocity (dp/s) for the snap spring. A long gap means a
    // new gesture, so the old velocity must not leak into it.
    final now = DateTime.now();
    final last = _lastScrollAt;
    _lastScrollAt = now;
    if (last == null || now.difference(last).inMilliseconds > 250) {
      _scrollVelocity = 0;
    } else {
      final dt = now.difference(last).inMicroseconds / 1e6;
      if (dt > 0) {
        final instant = (delta / dt).clamp(-4000.0, 4000.0).toDouble();
        _scrollVelocity = _scrollVelocity * 0.6 + instant * 0.4;
      }
    }
    // Track the finger directly: cancel any snap spring still running and
    // set the value from the accumulated delta. This is user-driven motion,
    // so it applies under Reduce Motion too; only the snap spring is gated.
    _chromeAnim.stop();
    // Only re-sync from the animation when a snap spring was mid-flight
    // (values diverged). Resetting every event would clear the
    // direction hysteresis and bring back bar shaking on jitter.
    if ((_chromeAnim.value - _chromeLink.value).abs() > 0.001) {
      _chromeLink.reset(_chromeAnim.value.clamp(0.0, 1.0).toDouble());
    }
    final value = _chromeLink.apply(offset: offset, delta: delta);
    _chromeVisible = _chromeLink.visible;
    if (value != _chromeAnim.value) _chromeAnim.value = value;
    _chromeSnapTimer?.cancel();
    if (!_chromeLink.settled) {
      _chromeSnapTimer = Timer(const Duration(milliseconds: 220), _snapChrome);
    }
  }

  /// URL with any fragment removed, for same-document comparison.
  String _urlWithoutFragment(String url) {
    final i = url.indexOf('#');
    return i < 0 ? url : url.substring(0, i);
  }

  /// Closes Reader Mode and the find bar and invalidates any
  /// extraction/find reply still in flight. Mutates state only; callers that
  /// are not already rebuilding must wrap this in setState.
  void _resetReaderAndFindState() {
    _readerSeq++;
    _findSeq++;
    _readerMode = false;
    _readerArticle = null;
    _readerLoading = false;
    _showFindInPage = false;
    _findCount = 0;
    _findIndex = 0;
    _findFound = false;
    _findController.clear();
  }

  void _submitUrl(String text, {SearchEngine? engine}) {
    _suggestTimer?.cancel();
    _suggestSeq++;
    if (_suggestions.isNotEmpty) setState(() => _suggestions = const []);
    _urlFocus.unfocus();
    // An empty submit (accidental Go on the empty pill) does nothing.
    // It must not resolve to oxide://newtab and hand that to GeckoView.
    if (text.trim().isEmpty) return;
    // @-commands and >actions run locally; they never reach GeckoView or
    // a search engine.
    if (CommandPalette.isCommandInput(text.trim())) {
      _submitCommand(text.trim());
      return;
    }
    // An oxide:// address is routed here. It never reaches GeckoView.
    if (OxideUrlMapper.isOxideUrl(text)) {
      unawaited(_openOxideRoute(text));
      return;
    }
    final settings = ref.read(settingsProvider);
    final tabEngine = settings.searchEngineForTab(
      isOnion: widget.tab.isOnion,
      isPrivate: widget.tab.isPrivate,
    );
    final resolved = _resolveInput(text, engine: engine ?? tabEngine);
    final routed = ref
        .read(browserProvider.notifier)
        .navigateTab(widget.tab.id, resolved, engine: engine ?? tabEngine);
    // The address went to another container's tab, so this tab does not load it too.
    if (routed) return;
    // This tab is navigating, so the old page's Reader/find state goes.
    if (_readerMode || _showFindInPage) {
      final findWasOpen = _showFindInPage;
      setState(_resetReaderAndFindState);
      if (findWasOpen) {
        ref.read(webViewManagerProvider).clearFind(widget.tab.id);
      }
    }
    unawaited(
      GeckoPageChannel.trace(
        widget.tab.id,
        '1_dart_submit',
        persist: !(widget.tab.isOnion || widget.tab.isPrivate),
      ),
    );
    try {
      _attachManagerCallbacks();
      final manager = ref.read(webViewManagerProvider);
      // The page is loaded now when it is on screen; otherwise it loads [resolved] when it is created.
      manager.ensureTab(widget.tab, initialUrl: resolved);
      // showAndLoad activates the tab first (its session is attached, active and focused), then loads
      // the address. A load alone could leave a page detached under Home.
      unawaited(manager.showAndLoad(widget.tab.id, resolved));
      _webViewAttached = true;
    } catch (_) {}
  }

  /// Opens an oxide:// address. Native screens open as pages on top. Tabs open in the
  /// mode the address names. Settings for an extension open its real options page in a standard tab.
  Future<void> _openOxideRoute(String text) async {
    final route = OxideUrlMapper.parse(text);
    final notifier = ref.read(browserProvider.notifier);
    void openPage(Widget page) {
      if (!mounted) return;
      Navigator.of(context).push(OxidePageRoute<void>(builder: (_) => page));
    }

    // An extension page address (options or any other page) reopens
    // the real page via engineUrlFor; the Extensions list is only the
    // fallback when it cannot be mapped (unknown extension / no such page).
    if (route.kind == OxideRouteKind.extensionSettings ||
        route.kind == OxideRouteKind.extensionPage) {
      if (OxideUrlMapper.directory.value.isEmpty) {
        await OxideUrlMapper.refreshDirectory();
        if (!mounted) return;
      }
      final url = OxideUrlMapper.engineUrlFor(text);
      if (url == null) {
        openPage(const ExtensionsScreen());
        return;
      }
      // Always a standard tab: extension pages render blank in private.
      notifier.createTab(kind: TabKind.standard, url: url);
      return;
    }
    switch (route.kind) {
      case OxideRouteKind.newtab:
      case OxideRouteKind.unknown:
        goHomeActiveTab(ref);
      case OxideRouteKind.extensions:
        openPage(const ExtensionsScreen());
      case OxideRouteKind.extensionPage:
        break; // handled above
      case OxideRouteKind.settings:
      case OxideRouteKind.sync:
        // Sync lives inside Settings. There is no separate sync screen.
        openPage(const SettingsScreen());
      case OxideRouteKind.history:
        openPage(const HistoryBookmarksScreen());
      case OxideRouteKind.bookmarks:
        openPage(const HistoryBookmarksScreen(initialTab: 1));
      case OxideRouteKind.downloads:
        openPage(const DownloadsScreen());
      case OxideRouteKind.tor:
        notifier.createTab(kind: TabKind.onion, url: 'oxide://newtab');
      case OxideRouteKind.extensionSettings:
        break;
    }
  }

  String _resolveInput(String input, {SearchEngine? engine}) {
    final settings = ref.read(settingsProvider);
    return OmniboxResolver.resolve(
      input,
      engine:
          engine ??
          settings.searchEngineForTab(
            isOnion: widget.tab.isOnion,
            isPrivate: widget.tab.isPrivate,
          ),
      bangsEnabled: settings.searchBangsEnabled,
      onion: widget.tab.isOnion,
    ).url;
  }

  void _setFullscreen(bool on) {
    if (_fullscreen == on) return;
    if (mounted) {
      setState(() => _fullscreen = on);
    } else {
      _fullscreen = on;
    }
    unawaited(
      SystemChrome.setEnabledSystemUIMode(
        on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ),
    );
  }

  /// Fullscreen first, then Reader Mode, then the find bar. Returns true when one of them was open and is now closed.
  bool _hasTopLayer() =>
      !widget.parked &&
      (_fullscreen || _omniboxExpanded || _readerMode || _showFindInPage);

  bool _closeTopLayer() {
    // While Home covers this screen, Back belongs to Home, not to an
    // invisible Reader/find layer parked underneath it.
    if (widget.parked) return false;
    if (_fullscreen) {
      _setFullscreen(false);
      return true;
    }
    // An expanded omnibox is the topmost layer: Back collapses it (and its
    // suggestions/tools) before Reader/find/history. The IME usually eats
    // the first Back to hide the keyboard; this catches the next one, and
    // the case where the keyboard was already hidden.
    if (_omniboxExpanded) {
      if (_urlFocus.hasFocus) {
        _urlFocus.unfocus();
      } else {
        setState(() => _omniboxExpanded = false);
      }
      return true;
    }
    if (_readerMode) {
      _readerSeq++; // Drop any extraction still in flight.
      setState(() => _readerMode = false);
      return true;
    }
    if (_showFindInPage) {
      _closeFind();
      return true;
    }
    return false;
  }

  /// Closes the find bar and clears the native match highlights.
  void _closeFind() {
    _findSeq++; // A reply arriving after close must not restore counts.
    setState(() {
      _showFindInPage = false;
      _findCount = 0;
      _findIndex = 0;
      _findFound = false;
    });
    ref.read(webViewManagerProvider).clearFind(widget.tab.id);
  }

  /// Find-in-page (browser tools): incremental search through the page.
  Future<void> _runFind(String query, {bool backwards = false}) async {
    final manager = ref.read(webViewManagerProvider);
    final tabId = widget.tab.id;
    final seq = ++_findSeq; // Only the latest tab/query reply may land.
    final r = await manager.findInPage(tabId, query, backwards: backwards);
    if (!mounted ||
        seq != _findSeq ||
        widget.tab.id != tabId ||
        !_showFindInPage ||
        _findController.text != query) {
      return;
    }
    setState(() {
      _findCount = r.count;
      _findIndex = r.index;
      _findFound = query.isNotEmpty && r.count > 0;
    });
  }

  /// Turns Shields on or off for the current site. Shared by the shield popover and the site sheet.
  void _setShieldsForSite(bool v) {
    // Never persist a per-site shield override for a private/onion
    // host — that would leave an on-disk record of a private visit.
    if (widget.tab.isPrivate || widget.tab.isOnion) {
      OxideToast.show(
        context,
        'Site settings are not saved in private or Tor tabs',
      );
      return;
    }
    final host = widget.tab.displayHost;
    if (v) {
      _shieldOffHosts.remove(host);
    } else {
      _shieldOffHosts.add(host);
    }
    PlatformService.instance.setSiteShield(host, v);
    ref.read(siteShieldOffProvider.notifier).state = Set<String>.of(
      _shieldOffHosts,
    );
    ref
        .read(webViewManagerProvider)
        .setShieldOffHosts(Set<String>.of(_shieldOffHosts)); // 14.9
    // Only claim success once the choice persisted. page
    // scripts already injected in the open page rerun on reload, so say so.
    unawaited(
      DataStore.saveSiteShieldOff(Set<String>.of(_shieldOffHosts)).then((
        saved,
      ) {
        if (!mounted) return;
        final base = v
            ? 'Shields enabled for this site. Reload the page to apply fully.'
            : 'Shields disabled for this site. Reload the page to apply fully.';
        OxideToast.show(
          context,
          saved ? base : '$base This choice could not be saved.',
        );
      }),
    );
  }

  /// Lock icon: connection, certificate, permissions and per-site Shields for this page.
  void _openSiteInfo() {
    HapticFeedback.selectionClick();
    // Slides up from the bottom (owner's phone test). Capped at 60% of the screen height
    // so it stays small and scrolls inside.
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x99000000),
      builder: (context) => SiteInfoSheet(
        tab: widget.tab,
        loadCertificate: () =>
            ref.read(webViewManagerProvider).certificate(widget.tab.id),
      ),
    );
  }

  final GlobalKey _shieldKey = GlobalKey();

  /// Where the shield icon is on screen, so the Shield panel opens under it.
  Rect? _shieldRect() {
    final box = _shieldKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// True only while [tabId] is still the visible standard tab on
  /// [site]. Re-read from the provider, never from a captured TabModel, so a
  /// navigation/redirect (or tab switch/close) during unlock or the picker
  /// aborts the fill instead of delivering credentials to a different site.
  bool _tabStillOnSite(String tabId, String site) {
    if (!mounted || widget.parked || widget.tab.id != tabId) return false;
    for (final t in ref.read(browserProvider).tabs) {
      if (t.id != tabId) continue;
      return !t.isPrivate &&
          t.kind == TabKind.standard &&
          LoginCapture.siteOf(t.url) == site;
    }
    return false;
  }

  Future<void> _fillPasswordFromVault(TabModel tab) async {
    if (tab.isPrivate || tab.kind != TabKind.standard) return;
    final site = LoginCapture.siteOf(tab.url);
    if (site == null) return;
    final provider = ref.read(settingsProvider).passwordProvider;
    if (provider == 'External autofill') {
      OxideToast.show(
        context,
        'Tap the login field and pick your autofill app.'.tr,
      );
      return;
    }
    if (provider == 'Bitwarden') {
      await _fillFromBitwarden(tab, site);
      return;
    }
    final store = VaultStore.instance;
    final err = await store.ensureUnlocked();
    if (!mounted) return;
    if (err != null) {
      OxideToast.show(context, vaultErrorText(err));
      return;
    }
    // The page may have navigated while the unlock prompt was open.
    if (!_tabStillOnSite(tab.id, site)) {
      OxideToast.show(context, 'Page changed. Login not filled.');
      return;
    }
    final matches = LoginCapture.matches(store.entries, site);
    if (matches.isEmpty) {
      OxideToast.show(context, 'No saved logins for ${displaySiteKey(site)}.');
      return;
    }
    if (matches.length == 1) {
      // Re-validate immediately before the fill itself.
      if (!_tabStillOnSite(tab.id, site)) {
        OxideToast.show(context, 'Page changed. Login not filled.');
        return;
      }
      // Bind the fill to the origin Dart matched on ([site] is
      // LoginCapture.siteOf(tab.url); a matched origin-key entry's site is
      // the same value, and a legacy bare-host entry must still fill only
      // on this https origin, never on its bare host).
      _pendingFillSite[tab.id] = site;
      await ref
          .read(webViewManagerProvider)
          .fillLogin(
            tab.id,
            matches.first.username,
            matches.first.password,
            expectedOrigin: site,
          );
      return;
    }
    await _showLoginPickerSheet(tab.id, site, matches);
  }


  /// Bitwarden/Vaultwarden fetch-on-tap: master password (and 2FA /
  /// optional API key) are asked per fetch, used in memory, and never
  /// stored. Only logins matching this site are decrypted.
  Future<void> _fillFromBitwarden(TabModel tab, String site) async {
    final settings = ref.read(settingsProvider);
    if (settings.bitwardenEmail.isEmpty) {
      OxideToast.show(
        context,
        'Add your Bitwarden account email in Settings first.'.tr,
      );
      return;
    }
    final masterCtrl = TextEditingController();
    final apiCtrl = TextEditingController();
    final codeCtrl = TextEditingController();
    var needs2fa = false;
    int? provider2fa;
    try {
      while (true) {
        final go = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: OxideColors.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: OxideColors.borderSubtle),
            ),
            title: Text(
              'Fetch login'.tr,
              style: OxideTypography.screenHeader,
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'From {0} for {1}. Nothing is stored in Oxide.'
                        .trf([settings.bitwardenServer, displaySiteKey(site)]),
                    style: TextStyle(
                      color: OxideColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: masterCtrl,
                    obscureText: true,
                    autofocus: !needs2fa,
                    style: TextStyle(color: OxideColors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Master password'.tr,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: apiCtrl,
                    obscureText: true,
                    style: TextStyle(color: OxideColors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'API key (optional, clientId:secret)'.tr,
                    ),
                  ),
                  if (needs2fa) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: codeCtrl,
                      keyboardType: TextInputType.number,
                      autofocus: true,
                      style: TextStyle(color: OxideColors.textPrimary),
                      decoration: InputDecoration(
                        labelText: 'Two-step code'.tr,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(
                  'Cancel'.tr,
                  style: TextStyle(color: OxideColors.textSecondary),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(
                  'Fetch'.tr,
                  style: TextStyle(
                    color: OxideColors.accentPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        );
        if (go != true || !mounted) return;
        if (!_tabStillOnSite(tab.id, site)) {
          OxideToast.show(context, 'Page changed. Login not filled.'.tr);
          return;
        }
        OxideToast.show(context, 'Fetching login…'.tr);
        final result = await BitwardenClient.fetchForSite(
          server: settings.bitwardenServer,
          email: settings.bitwardenEmail,
          masterPassword: masterCtrl.text,
          site: site,
          apiKey: apiCtrl.text.isEmpty ? null : apiCtrl.text,
          twoFactorCode: codeCtrl.text.isEmpty ? null : codeCtrl.text,
          twoFactorProvider: provider2fa,
        );
        if (!mounted) return;
        if (result.error == 'needs_2fa') {
          needs2fa = true;
          provider2fa = result.twoFactorProvider;
          continue;
        }
        if (result.error != null) {
          OxideToast.show(context, result.error!.tr);
          return;
        }
        if (result.logins.isEmpty) {
          OxideToast.show(
            context,
            'No saved logins for ${displaySiteKey(site)}.'.tr,
          );
          return;
        }
        BitwardenLogin? chosen = result.logins.length == 1
            ? result.logins.first
            : await showModalBottomSheet<BitwardenLogin>(
                context: context,
                backgroundColor: OxideColors.surfaceElevated,
                builder: (ctx) => SafeArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Center(
                        child: OxideSheetDragHandle(
                          onDismiss: () => Navigator.of(ctx).pop(),
                        ),
                      ),
                      for (final login in result.logins)
                        ListTile(
                          leading: OxideIcon(
                            'key',
                            size: 20,
                            color: OxideColors.accentPrimary,
                          ),
                          title: Text(
                            login.username.isEmpty
                                ? login.name
                                : login.username,
                          ),
                          subtitle: Text('${login.name} · ••••••••'),
                          onTap: () => Navigator.pop(ctx, login),
                        ),
                      const SizedBox(height: 12),
                    ],
                  ),
                ),
              );
        if (chosen == null || !mounted) return;
        if (!_tabStillOnSite(tab.id, site)) {
          OxideToast.show(context, 'Page changed. Login not filled.'.tr);
          return;
        }
        _pendingFillSite[tab.id] = site;
        await ref
            .read(webViewManagerProvider)
            .fillLogin(
              tab.id,
              chosen.username,
              chosen.password,
              expectedOrigin: site,
            );
        return;
      }
    } finally {
      masterCtrl.clear();
      apiCtrl.clear();
      codeCtrl.clear();
      masterCtrl.dispose();
      apiCtrl.dispose();
      codeCtrl.dispose();
    }
  }

  Future<void> _fillProfileFromVault(TabModel tab, {required bool card}) async {
    if (tab.isPrivate || tab.kind != TabKind.standard) return;
    final site = LoginCapture.siteOf(tab.url);
    if (site == null) return;
    final store = VaultStore.instance;
    final err = await store.ensureUnlocked();
    if (!mounted) return;
    if (err != null) {
      OxideToast.show(context, vaultErrorText(err));
      return;
    }
    if (!_tabStillOnSite(tab.id, site)) {
      OxideToast.show(context, 'Page changed. Nothing filled.');
      return;
    }
    Map<String, String>? fields;
    if (card) {
      if (store.cards.length == 1) {
        fields = store.cards.first.fillFields();
      } else {
        final chosen = await showModalBottomSheet<VaultCard>(
          context: context,
          backgroundColor: OxideColors.surfaceElevated,
          builder: (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: OxideSheetDragHandle(
                    onDismiss: () => Navigator.of(ctx).pop(),
                  ),
                ),
                for (final c in store.cards)
                  ListTile(
                    title: Text(
                      c.label.isEmpty
                          ? 'Card {0}'.trf([c.masked])
                          : '{0} · {1}'.trf([c.label, c.masked]),
                    ),
                    subtitle: Text(
                      'Expires {0}/{1}'.trf([c.expiryMonth, c.expiryYear]),
                    ),
                    onTap: () => Navigator.pop(ctx, c),
                  ),
              ],
            ),
          ),
        );
        fields = chosen?.fillFields();
      }
    } else {
      if (store.addresses.length == 1) {
        fields = store.addresses.first.fillFields();
      } else {
        final chosen = await showModalBottomSheet<VaultAddress>(
          context: context,
          backgroundColor: OxideColors.surfaceElevated,
          builder: (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: OxideSheetDragHandle(
                    onDismiss: () => Navigator.of(ctx).pop(),
                  ),
                ),
                for (final a in store.addresses)
                  ListTile(
                    title: Text(
                      a.label.isEmpty
                          ? a.name
                          : '{0} · {1}'.trf([a.label, a.name]),
                    ),
                    subtitle: Text('{0}, {1}'.trf([a.street, a.city])),
                    onTap: () => Navigator.pop(ctx, a),
                  ),
              ],
            ),
          ),
        );
        fields = chosen?.fillFields();
      }
    }
    if (fields == null || !mounted) return;
    if (!_tabStillOnSite(tab.id, site)) {
      OxideToast.show(context, 'Page changed. Nothing filled.');
      return;
    }
    _pendingFillSite[tab.id] = site;
    await ref
        .read(webViewManagerProvider)
        .fillProfile(tab.id, fields, expectedOrigin: site);
  }

  Future<void> _showLoginPickerSheet(
    String tabId,
    String site,
    List<VaultEntry> matches,
  ) async {
    // Matches may have been computed for a page that has since moved.
    if (!_tabStillOnSite(tabId, site)) return;
    final chosen = await showModalBottomSheet<VaultEntry>(
      context: context,
      // Cap the sheet and scroll inside it, so many logins for one
      // site stay reachable instead of overflowing (mirrors site-info sheet).
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.6,
      ),
      backgroundColor: OxideColors.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: OxideSheetDragHandle(
                  onDismiss: () => Navigator.of(ctx).pop(),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
                child: Text(
                  'Choose login for {0}'.trf([displaySiteKey(site)]),
                  style: OxideTypography.screenHeader,
                ),
              ),
              for (final entry in matches)
                ListTile(
                  leading: OxideIcon(
                    'key',
                    size: 18,
                    color: OxideColors.accentPrimary,
                  ),
                  title: Text(
                    entry.username.isEmpty
                        ? '(no username)'.tr
                        : entry.username,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      color: OxideColors.textPrimary,
                    ),
                  ),
                  onTap: () => Navigator.pop(ctx, entry),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    // The page may have navigated while the picker was open. Abort
    // unless this exact tab is still the visible standard tab on this site,
    // and the chosen entry is one of the matches offered for it.
    if (!matches.contains(chosen) || !_tabStillOnSite(tabId, site)) {
      OxideToast.show(context, 'Page changed. Login not filled.');
      return;
    }
    // expectedOrigin is the matched page origin (see above).
    _pendingFillSite[tabId] = site;
    await ref
        .read(webViewManagerProvider)
        .fillLogin(
          tabId,
          chosen.username,
          chosen.password,
          expectedOrigin: site,
        );
  }

  void _applySiteViewportPolicies(TabModel tab, String? url) {
    final effectiveUrl = url ?? tab.url;
    final host = siteHostOf(effectiveUrl);
    final site = LoginCapture.siteOf(effectiveUrl);
    if (_dismissedAutofillSite != null && _dismissedAutofillSite != site) {
      _dismissedAutofillSite = null;
    }
    final settings = ref.read(settingsProvider);
    final mgr = ref.read(webViewManagerProvider);
    if (!tab.isOnion) {
      // Always apply this site's mode — its override, else the global
      // default — so the previous site's override cannot leak to the next site
      // (including via an internal/blank page with no host).
      final desktopOv = host.isEmpty
          ? null
          : siteDesktopOverride(settings, host);
      final targetDesktop =
          desktopOv ?? (settings.siteDesktopDefault == 'Desktop');
      if (targetDesktop != _desktopSite) {
        if (mounted) {
          setState(() => _desktopSite = targetDesktop);
        } else {
          _desktopSite = targetDesktop;
        }
        unawaited(mgr.setDesktopMode(tab.id, targetDesktop, reloadPage: false));
      }
    }
    // Audit fix: text zoom is one setting for the whole GeckoView runtime, so only the tab on screen may set it.
    // A background tab's page load must not change the zoom of the page the user is reading.
    final shownTabId = ref.read(browserProvider).activeTab?.id;
    if (shownTabId != tab.id) return;
    final zoomOv = host.isEmpty ? null : siteZoomOverride(settings, host);
    final targetZoom =
        zoomOv ?? (settings.textScale * 100).round().clamp(50, 300);
    if (_appliedZoomPct != targetZoom) {
      _appliedZoomPct = targetZoom;
      unawaited(GeckoPageChannel.setTextZoom(targetZoom));
    }
  }

  Widget _buildAutofillBar(TabModel tab, {required double bottomOffset}) {
    if (tab.isPrivate || tab.isOnion || _readerMode || _fullscreen) {
      return const SizedBox.shrink();
    }
    final site = LoginCapture.siteOf(tab.url);
    if (site == null || _dismissedAutofillSite == site) {
      return const SizedBox.shrink();
    }
    final provider = ref.watch(settingsProvider).passwordProvider;
    if (provider == 'External autofill') return const SizedBox.shrink();
    if (provider == 'Bitwarden') {
      return Positioned(
        left: 16,
        right: 16,
        bottom: bottomOffset,
        child: Material(
          color: OxideColors.surfaceElevated.withValues(alpha: 0.96),
          elevation: 6,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: OxideColors.borderSubtle),
            ),
            child: Row(
              children: [
                OxideIcon('key', size: 18, color: OxideColors.accentPrimary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Bitwarden · ${displaySiteKey(site)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: OxideColors.textPrimary,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => unawaited(_fillPasswordFromVault(tab)),
                  child: Text(
                    'Fetch login'.tr,
                    style: TextStyle(
                      color: OxideColors.accentPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                InkWell(
                  onTap: () => setState(() => _dismissedAutofillSite = site),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: OxideIcon(
                      'close',
                      size: 16,
                      color: OxideColors.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final vault = VaultStore.instance;
    if (!vault.isUnlocked) return const SizedBox.shrink();
    final matches = LoginCapture.matches(vault.entries, site);
    if (matches.isEmpty && vault.cards.isEmpty && vault.addresses.isEmpty) {
      return const SizedBox.shrink();
    }
    final shownSite = displaySiteKey(site);
    final label = matches.isEmpty
        ? 'Vault autofill · ${displaySiteKey(site)}'
        : matches.length == 1
        ? (matches.first.username.isEmpty
              ? 'Saved login ($shownSite)'
              : '${matches.first.username} · $shownSite')
        : '${matches.length} saved logins · $shownSite';
    return Positioned(
      left: 16,
      right: 16,
      // In auto-hide mode the caller offsets this above the dock.
      bottom: bottomOffset,
      child: Material(
        color: OxideColors.surfaceElevated.withValues(alpha: 0.96),
        elevation: 6,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: OxideColors.borderSubtle),
          ),
          child: Row(
            children: [
              OxideIcon('key', size: 18, color: OxideColors.accentPrimary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label.tr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: OxideColors.textPrimary,
                  ),
                ),
              ),
              if (vault.cards.isNotEmpty)
                TextButton(
                  onPressed: () =>
                      unawaited(_fillProfileFromVault(tab, card: true)),
                  child: Text('Card'.tr),
                ),
              if (vault.addresses.isNotEmpty)
                TextButton(
                  onPressed: () =>
                      unawaited(_fillProfileFromVault(tab, card: false)),
                  child: Text('Address'.tr),
                ),
              if (matches.isNotEmpty)
                TextButton(
                  onPressed: () => unawaited(_fillPasswordFromVault(tab)),
                  child: Text(
                    'Fill'.tr,
                    style: TextStyle(
                      color: OxideColors.accentPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              InkWell(
                onTap: () => setState(() => _dismissedAutofillSite = site),
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: OxideIcon(
                    'close',
                    size: 16,
                    color: OxideColors.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openShieldPopover() {
    HapticFeedback.selectionClick();
    // A full-screen route, not a dialog: a dialog centres its child, so the anchored offsets drifted.
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close the shield panel'.tr,
      barrierColor: const Color(0x33000000), // subtle scrim (owner spec)
      transitionDuration: Duration.zero,
      pageBuilder: (context, _, __) => ShieldPopover(
        anchorRect: _shieldRect(),
        tab: widget.tab,
        loadCertificate: () =>
            ref.read(webViewManagerProvider).certificate(widget.tab.id),
        shieldsEnabledForSite: !_shieldOffHosts.contains(
          widget.tab.displayHost,
        ),
        recentBlockedHosts: () {
          final perTab = ref
              .read(browserProvider.notifier)
              .blockedHostsForTab(widget.tab.id);
          if (perTab.isNotEmpty) return perTab.take(4).toList();
          // Never fall back to the standard-scope recent-blocked list
          // inside a private/onion tab (it would show other scopes' domains).
          if (widget.tab.isPrivate || widget.tab.isOnion) {
            return const <String>[];
          }
          return ref
              .read(browserProvider)
              .recentBlockedEvents
              .map((e) => e.domain)
              .toSet()
              .take(4)
              .toList();
        }(),
        onToggleShields: _setShieldsForSite,
        // Shield footer Burn: confirms in the popover, then the shell Burn.
        onBurn: widget.onBurn,
        // Keep the applied-zoom cache in sync with popover zoom changes.
        onZoomApplied: (pct) => _appliedZoomPct = pct,
        onNewTorCircuit: () => ref.read(torProvider.notifier).newCircuit(),
        onViewCircuit: () => showOnionCircuitSheet(this.context), // 15.3
        // The Shield popover's Site Settings button opens the Site settings page.
        onOpenPrivacySettings: () => Navigator.of(
          this.context,
        ).push(OxidePageRoute<void>(builder: (_) => const SiteSettingsPage())),
      ),
    );
  }

  /// Reload, or stop while the page loads. It lives in the ⋮ menu, not the address bar.
  Future<void> _reloadOrStop(TabModel tab) async {
    HapticFeedback.selectionClick();
    final manager = ref.read(webViewManagerProvider);
    if (tab.isLoading) {
      await manager.stop(tab.id);
      ref.read(browserProvider.notifier).setTabLoadingProgress(tab.id, 1.0);
    } else {
      // A reload replaces the document; old Reader/find state is stale.
      if (_readerMode || _showFindInPage) {
        final findWasOpen = _showFindInPage;
        setState(_resetReaderAndFindState);
        if (findWasOpen) manager.clearFind(tab.id);
      }
      try {
        await manager.reload(tab.id);
      } catch (_) {
        ref.read(browserProvider.notifier).navigateTab(tab.id, tab.url);
      }
    }
  }

  /// Bookmark toggle with its toast, shared by the overflow menu and the
  /// optional toolbar-shortcut dock button.
  void _toggleBookmark(TabModel tab) {
    final wasBookmarked = tab.isBookmarked;
    final ok = ref.read(browserProvider.notifier).toggleBookmark(tab.id);
    if (mounted) {
      OxideToast.show(
        context,
        !ok
            ? (tab.isPrivate
                  ? 'Private and Tor tabs are not bookmarked.'
                  : 'Open a web page before bookmarking.')
            : wasBookmarked
            ? 'Bookmark removed.'
            : 'Bookmark saved.',
      );
    }
  }

  /// Clean Share sheet behind the Share quick action (and dock shortcut).
  /// The QR code lives in this sheet (cleanShareQr setting, default on);
  /// there is no separate Share-as-QR menu row (owner).
  void _shareClean(TabModel tab) {
    showCleanShare(
      context,
      url: tab.url,
      title: tab.title,
      showQr: ref.read(settingsProvider).cleanShareQr,
      onPrint: _printPage,
    );
  }

  Future<void> _downloadMedia(TabModel tab) async {
    if (tab.kind != TabKind.standard) return;
    final items = await MediaSniffer.fetch(pageUrl: tab.url);
    if (!mounted) return;
    // Always show the sheet, finds or none: a toast-only "nothing found"
    // made the feature look missing on media sites.
    final picked = await showDownloadMediaSheet(
      context,
      items: items,
      pageUrl: tab.url,
    );
    if (picked == null || !mounted) return;
    final r = await MediaSniffer.download(
      picked,
      settings: ref.read(settingsProvider),
    );
    if (mounted) OxideToast.show(context, r.message);
  }

  Future<void> _saveClipping(TabModel tab) async {
    if (tab.kind != TabKind.standard) return;
    final note = await NotesStore.clip(
      text: tab.title,
      sourceUrl: tab.url,
      sourceTitle: tab.title,
      sourceKind: tab.kind,
    );
    if (mounted)
      OxideToast.show(
        context,
        note == null ? 'Could not save clipping.' : 'Saved to Notes.',
      );
  }

  /// Full-page screenshot: scroll-stitched JPEG to a file the
  /// user picks. Standard web tabs only — private/onion pages are never
  /// captured to disk (same rule as thumbnails and Save Offline).
  Future<void> _fullPageScreenshot(TabModel tab) async {
    if (tab.kind != TabKind.standard || !isArchivableUrl(tab.url)) {
      OxideToast.show(
        context,
        'Screenshots are off in private and onion tabs.',
      );
      return;
    }
    final name = tab.title.trim().isEmpty ? tab.displayHost : tab.title.trim();
    final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]+'), ' ').trim();
    final pick = await PlatformService.instance.pickDestination(
      'create',
      suggestedName: '${safe.isEmpty ? 'page' : safe}.jpg',
      mimeType: 'image/jpeg',
    );
    if (!mounted) return;
    if (pick['ok'] != true || pick['uri'] is! String) {
      if (pick['reason'] != 'cancelled') {
        OxideToast.show(context, 'Could not choose a file to save to.');
      }
      return;
    }
    OxideToast.show(context, 'Capturing full page…');
    final res = await GeckoPageChannel.fullPageScreenshot(
      tab.id,
      pick['uri'] as String,
    );
    if (!mounted) return;
    if (res['ok'] == true) {
      final truncated = res['truncated'] == true;
      OxideToast.show(
        context,
        truncated
            ? 'Screenshot saved (very long page, captured part of it).'
            : 'Full-page screenshot saved.',
      );
    } else {
      OxideToast.show(context, 'Could not capture this page. Try again.');
    }
  }

  /// Local page archive: page text + sanitised HTML stored on
  /// this device (History & Bookmarks > Archives). Standard tabs only.
  Future<void> _archivePage(TabModel tab) async {
    if (tab.kind != TabKind.standard || !isArchivableUrl(tab.url)) {
      OxideToast.show(
        context,
        'Page archives are off in private and onion tabs.',
      );
      return;
    }
    final url = tab.url;
    final raw = await ref
        .read(webViewManagerProvider)
        .runPageAction(tab.id, 'pageArchive');
    if (!mounted) return;
    Map<String, dynamic>? data;
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) data = decoded.cast<String, dynamic>();
      } catch (_) {}
    }
    // The tab moved on while reading: do not archive the wrong page
    // under this address.
    final current = ref
        .read(browserProvider)
        .tabs
        .where((t) => t.id == tab.id)
        .firstOrNull;
    if (data == null || current == null || current.url != url) {
      OxideToast.show(context, 'Could not archive this page. Try again.');
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final saved = await DataStore.addPageArchive(
      PageArchive(
        id: '$now',
        url: url,
        title: ('${data['title'] ?? ''}'.trim().isEmpty
            ? tab.title
            : '${data['title']}'.trim()),
        savedAt: now,
        text: '${data['text'] ?? ''}',
        html: '${data['html'] ?? ''}',
      ),
    );
    if (!mounted) return;
    OxideToast.show(
      context,
      saved
          ? 'Page archived on this device (History > Archives).'
          : 'Could not archive this page.',
    );
  }

  void _openDownloads() {
    Navigator.of(context)
        .push(OxidePageRoute(builder: (_) => const DownloadsScreen()));
  }

  /// Runs the optional toolbar-shortcut dock button (Settings > Appearance).
  void _runToolbarShortcut(TabModel tab) {
    switch (ref.read(settingsProvider).toolbarShortcut) {
      case ToolbarShortcut.none:
        break;
      case ToolbarShortcut.bookmark:
        _toggleBookmark(tab);
      case ToolbarShortcut.share:
        _shareClean(tab);
      case ToolbarShortcut.downloads:
        _openDownloads();
      case ToolbarShortcut.reader:
        _toggleReader();
    }
  }

  /// Add to Home screen: pins a launcher shortcut for this page. Only ever
  /// offered for a standard tab on an https page (see _showOverflowMenu), so
  /// a private/onion visit never leaves a Home-screen trace. The launcher
  /// shows its own confirmation; a refusal is reported, not hidden.
  Future<void> _addToHome(TabModel tab) async {
    final ok = await PlatformService.instance.pinToHome(
      url: tab.url,
      title: tab.title,
      iconBytes: tab.favicon,
    );
    if (!mounted) return;
    OxideToast.show(
      context,
      ok
          ? 'Shortcut requested. Confirm on your Home screen.'
          : 'Your launcher does not support pinned shortcuts.',
    );
  }

  /// Ends split view. Neither tab closes; the secondary becomes a
  /// background tab with its session kept.
  void _closeSplit() {
    ref.read(splitViewProvider.notifier).close();
    unawaited(GeckoPageChannel.clearSecondary());
  }

  /// Focuses the secondary pane: the panes swap and that tab becomes the
  /// active one, so the chrome always acts on the primary pane.
  void _focusSplitSecondary(SplitViewState split) {
    final secondaryId = split.secondaryId;
    if (secondaryId == null) return;
    HapticFeedback.selectionClick();
    ref.read(splitViewProvider.notifier).adopt(split.swapped());
    ref.read(browserProvider.notifier).selectTab(secondaryId);
  }

  /// Picks the second live pane from the other same-kind tabs.
  Future<void> _openSplitPicker(TabModel tab) async {
    // Tablet/foldable only: never open the picker on a phone-width window.
    if (!splitViewSupported(MediaQuery.sizeOf(context).width)) return;
    final candidates = splitCandidates(ref.read(browserProvider).tabs, tab);
    if (candidates.isEmpty) {
      OxideToast.show(context, switch (tab.kind) {
        TabKind.standard => 'Open another tab first, then split.',
        TabKind.privateTab => 'Open another private tab first, then split.',
        TabKind.onion => 'Open another onion tab first, then split.',
      });
      return;
    }
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetContext) => OxideGlassSheet(
        overWeb: true,
        solid: tab.kind != TabKind.standard,
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
                child: Text(
                  'Split view'.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: OxideColors.textPrimary,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Text(
                  'Pick a tab for the second pane. Both pages stay live.'.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 13,
                    color: OxideColors.textSecondary,
                  ),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (context, index) {
                    final candidate = candidates[index];
                    return ListTile(
                      leading: TabIcon(
                        tab: candidate,
                        size: 18,
                        color: OxideColors.textSecondary,
                      ),
                      title: Text(
                        candidate.title.trim().isEmpty
                            ? candidate.displayHost
                            : candidate.title.trim(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 14,
                          color: OxideColors.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        candidate.displayHost,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 12,
                          color: OxideColors.textMuted,
                        ),
                      ),
                      onTap: () => Navigator.pop(sheetContext, candidate.id),
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    // The primary may have moved while the picker was up; only split the
    // tab that is still active.
    if (ref.read(browserProvider).activeTabId != tab.id) return;
    // A sleeping tab picked for the second pane wakes and reloads there.
    ref.read(browserProvider.notifier).wakeTab(picked);
    ref.read(splitViewProvider.notifier).open(tab.id, picked);
  }

  void _showOverflowMenu() {
    HapticFeedback.selectionClick();
    final tab = widget.tab;
    final hostContext = context; // stays valid after the menu closes
    // The ⋮ button is in the bottom bar, so the menu opens just above it (not at the top).
    Rect? anchor;
    final box = _moreKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize && box.attached) {
      anchor = box.localToGlobal(Offset.zero) & box.size;
    }
    // Contextual menu: page-only rows exist only on a real web page
    // (http/https, incl.onion). oxide://newtab, about: and other
    // internal pages get the Home/library menu, nothing page-shaped.
    final uri = Uri.tryParse(tab.url);
    final hasWebPage =
        uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close the menu'.tr,
      barrierColor: Colors.transparent,
      transitionDuration: Duration.zero,
      pageBuilder: (context, _, __) => OverflowMenuSheet(
        anchorRect: anchor,
        bottomClearance: _lastBarClearance,
        pageActionsEnabled: hasWebPage,
        layout: parseCustomiseLayout(
          ref.read(settingsProvider).customiseLayoutJson,
        ),
        isLoading: tab.isLoading,
        onReload: hasWebPage
            ? () {
                Navigator.pop(context);
                _reloadOrStop(tab);
              }
            : null,
        canGoForward: hasWebPage && tab.canGoForward,
        isBookmarked: tab.isBookmarked,
        isDesktopSite: _desktopSite,
        isReaderMode: _readerMode,
        onOpenSettings: () {
          Navigator.pop(context);
          widget.onOpenSettings();
        },
        onNewTab: () {
          Navigator.pop(context);
          ref.read(browserProvider.notifier).createTab(kind: TabKind.standard);
        },
        containerNames: ref.read(settingsProvider).containerNames,
        onNewContainerTab: (slot) {
          Navigator.pop(context);
          ref
              .read(browserProvider.notifier)
              .createTab(kind: TabKind.standard, containerSlot: slot);
        },
        onNewPrivateTab: () {
          Navigator.pop(context);
          ref
              .read(browserProvider.notifier)
              .createTab(kind: TabKind.privateTab);
        },
        onNewOnionTab: () {
          Navigator.pop(context);
          ref.read(browserProvider.notifier).createTab(kind: TabKind.onion);
        },
        onOpenBookmarks: () {
          Navigator.pop(context);
          Navigator.of(hostContext).push(
            OxidePageRoute(
              builder: (_) => const HistoryBookmarksScreen(initialTab: 1),
            ),
          );
        },
        onOpenHistory: () {
          Navigator.pop(context);
          Navigator.of(hostContext).push(
            OxidePageRoute(
              builder: (_) => const HistoryBookmarksScreen(initialTab: 0),
            ),
          );
        },
        onOpenDownloads: () {
          Navigator.pop(context);
          _openDownloads();
        },
        onOpenExtensions: () {
          Navigator.pop(context);
          Navigator.of(hostContext)
              .push(OxidePageRoute(builder: (_) => const ExtensionsScreen()));
        },
        onFindInPage: () {
          Navigator.pop(context);
          setState(() => _showFindInPage = true);
        },
        // Standard tabs only, so the row is hidden in private/onion tabs
        // rather than listing standard hosts inside a private context.
        onRecentlyClosed: tab.kind == TabKind.standard
            ? () {
                Navigator.pop(context);
                showRecentlyClosedSheet(hostContext);
              }
            : null,
        onToggleReader: () {
          Navigator.pop(context);
          _toggleReader();
        },
        onSaveToReadingList:
            (tab.isPrivate || !ReadingItem.isSaveableUrl(tab.url))
            ? null
            : () {
                Navigator.pop(context);
                unawaited(_saveToReadingList(tab));
              },
        // Standard web tabs only: a private/onion tab is never sent to
        // another device, and .onion/userinfo URLs are refused again by
        // the queue. Queued locally; delivered on the next sync round.
        onSendToDevice:
            (tab.kind == TabKind.standard &&
                hasWebPage &&
                !uri.host.toLowerCase().endsWith('.onion'))
            ? () {
                Navigator.pop(context);
                unawaited(() async {
                  final queued = await SyncService.queueSentTab(
                    tab.url,
                    tab.title,
                  );
                  if (!hostContext.mounted) return;
                  OxideToast.show(
                    hostContext,
                    queued
                        ? 'Queued for your other device. Sync on both devices to deliver it.'
                        : 'This page cannot be sent to another device.',
                  );
                }());
              }
            : null,
        onTranslatePage: hasWebPage
            ? () {
                Navigator.pop(context);
                _translatePage(tab);
              }
            : null,
        // Standard web tabs only. Private/onion pages are never
        // screenshotted or archived to disk.
        onFullPageScreenshot:
            (tab.kind == TabKind.standard && isArchivableUrl(tab.url))
            ? () {
                Navigator.pop(context);
                unawaited(_fullPageScreenshot(tab));
              }
            : null,
        onArchivePage:
            (tab.kind == TabKind.standard && isArchivableUrl(tab.url))
            ? () {
                Navigator.pop(context);
                unawaited(_archivePage(tab));
              }
            : null,
        // Compulsory on every standard web page, incl.
        // media sites where nothing is downloadable: the sheet says so
        // honestly instead of the row vanishing.
        onDownloadMedia: (tab.kind == TabKind.standard && hasWebPage)
            ? () {
                Navigator.pop(context);
                unawaited(_downloadMedia(tab));
              }
            : null,
        onSaveClipping:
            (tab.kind == TabKind.standard && isArchivableUrl(tab.url))
            ? () {
                Navigator.pop(context);
                unawaited(_saveClipping(tab));
              }
            : null,
        onOpenPageArchives: () {
          Navigator.pop(context);
          Navigator.of(hostContext).push(
            OxidePageRoute(
              builder: (_) => const HistoryBookmarksScreen(initialTab: 3),
            ),
          );
        },
        // Split view: tablet/foldable only (>= 600dp window). On a phone
        // the row does not exist; on a wide window it is offered when
        // split is on (to close it) or another same-kind tab can be the
        // second live pane.
        isSplitView: ref.read(splitViewProvider).active,
        onSplitView:
            (splitViewSupported(MediaQuery.sizeOf(context).width) &&
                (ref.read(splitViewProvider).active ||
                    splitCandidates(
                      ref.read(browserProvider).tabs,
                      tab,
                    ).isNotEmpty))
            ? () {
                Navigator.pop(context);
                if (ref.read(splitViewProvider).active) {
                  _closeSplit();
                } else {
                  unawaited(_openSplitPicker(tab));
                }
              }
            : null,
        onToggleDesktop: () {
          Navigator.pop(context);
          final next = !_desktopSite;
          setState(() => _desktopSite = next);
          final host = siteHostOf(tab.url);
          if (host.isNotEmpty && tab.kind == TabKind.standard) {
            final s = ref.read(settingsProvider);
            ref
                .read(settingsProvider.notifier)
                .setSiteOverridesJson(
                  siteOverrideSet(
                    s.siteOverridesJson,
                    host,
                    'desktop',
                    next ? 'allow' : 'block',
                  ),
                );
          }
          ref
              .read(webViewManagerProvider)
              .setDesktopMode(widget.tab.id, _desktopSite);
        },
        onFillPassword: (!tab.isPrivate && LoginCapture.siteOf(tab.url) != null)
            ? () {
                Navigator.pop(context);
                unawaited(_fillPasswordFromVault(tab));
              }
            : null,
        onOpenShields: () {
          Navigator.pop(context);
          _openShieldPopover();
        },
        onForward: () {
          Navigator.pop(context);
          ref.read(webViewManagerProvider).goForward(tab.id);
        },
        onBookmark: () {
          Navigator.pop(context);
          _toggleBookmark(tab);
        },
        onSaveOffline: () {
          Navigator.pop(context);
          _saveOffline();
        },
        onShareClean: () {
          Navigator.pop(context);
          _shareClean(tab);
        },
        // Add to Home screen: standard tabs on https only. Private, onion
        // and http pages get no row at all.
        onAddToHome:
            (tab.kind == TabKind.standard &&
                PlatformService.canPinToHome(tab.url))
            ? () {
                Navigator.pop(context);
                unawaited(_addToHome(tab));
              }
            : null,
      ),
    );
  }

  /// Pill label for a tab during a swipe: its host, or its title for a
  /// new-tab page.
  String _swipeLabel(TabModel tab) {
    final host = tab.displayHost;
    if (host.isNotEmpty && host != 'oxide://newtab') return host;
    return tab.title.isEmpty ? 'New Tab' : tab.title;
  }

  /// The tab next to the swipe's origin in [direction], or null at the
  /// ends of the list. Measured from the origin, not widget.tab: after a
  /// commit swaps the session at settle start, widget.tab is already
  /// the target while the pages are still sliding.
  TabModel? _swipeNeighbour(int direction) {
    final browser = ref.read(browserProvider);
    // Swipe moves within the active Space's standard tabs only.
    final tabs = browser.tabSwitcherMode == TabKind.standard
        ? browser.visibleStandardTabs
        : browser.privateTabs;
    if (tabs.length < 2) return null;
    final originId = _swipeOriginTabId ?? widget.tab.id;
    final idx = tabs.indexWhere((t) => t.id == originId);
    if (idx == -1) return null;
    final next = idx + direction;
    if (next < 0 || next >= tabs.length) return null;
    return tabs[next];
  }

  /// Snapshot-backed swipe: shows the outgoing and incoming tabs from
  /// their cached snapshots. At the ends of the list there is no
  /// incoming tab; the overlay still begins so the outgoing page can
  /// rubber-band against the canvas instead of not moving at all.
  void _beginSwipeSnapshots(int direction) {
    _swipeOriginTabId ??= widget.tab.id;
    final neighbour = _swipeNeighbour(direction);
    if (!_swipeSwapped) {
      // Refresh the outgoing snapshot while the origin is still shown.
      unawaited(
        ThumbnailStore.capture(ref.read(webViewManagerProvider), widget.tab),
      );
      _swipeFromLabel = _swipeLabel(widget.tab);
    }
    _swipeDirection = direction;
    _swipeToLabel = neighbour == null ? '' : _swipeLabel(neighbour);
    _swipeKey.currentState?.begin(
      direction: direction,
      outgoing: ThumbnailStore.bytesFor(_swipeOriginTabId!),
      incoming: neighbour == null
          ? null
          : ThumbnailStore.bytesFor(neighbour.id),
      incomingTitle: neighbour?.displayHost ?? '',
    );
  }

  void _finishSwipe() {
    _swipeKey.currentState?.hide();
    _swipeDirection = 0;
    _swipeOriginTabId = null;
    _swipeSwapped = false;
    _swipeFromLabel = '';
    _swipeToLabel = '';
    _swipeRawDx = 0;
    _swipeDetent = null;
    _swipeDxNotifier.value = 0;
    if (mounted) setState(() {});
  }

  /// Ends the swipe with a velocity-seeded spring. On a commit the live
  /// session swaps to the neighbour at settle start, underneath the
  /// overlay, and the overlay crossfades into the live page over the
  /// final stretch — one continuous motion, no fixed hide timer. A
  /// cancel after a re-grabbed commit swaps back to the origin the
  /// same way.
  void _endSwipeSnapshots({
    required bool commit,
    required int direction,
    double velocity = 0,
  }) {
    final width = MediaQuery.sizeOf(context).width;
    final dir = _swipeDirection;
    final overlay = _swipeKey.currentState;
    if (dir == 0 || overlay == null || !overlay.isVisible) {
      _finishSwipe();
      return;
    }
    final neighbour = _swipeNeighbour(dir);
    if (commit && direction == dir && neighbour != null) {
      HapticFeedback.selectionClick();
      if (!_swipeSwapped) {
        _swipeSwapped = true;
        ref.read(browserProvider.notifier).selectTab(neighbour.id);
      }
      overlay.settle(
        from: _swipeDx,
        to: -dir * width,
        velocity: velocity,
        crossfadeReveal: true,
        onSettled: _finishSwipe,
      );
    } else {
      var crossfade = false;
      if (_swipeSwapped && _swipeOriginTabId != null) {
        _swipeSwapped = false;
        crossfade = true;
        ref.read(browserProvider.notifier).selectTab(_swipeOriginTabId!);
      }
      overlay.settle(
        from: _swipeDx,
        to: 0,
        velocity: velocity,
        crossfadeReveal: crossfade,
        onSettled: _finishSwipe,
      );
    }
  }

  /// Re-grab: a new drag on the pill while the settle spring is still
  /// running freezes the pages where they are and hands the offset to
  /// the drag, so the gesture continues with no jump.
  void _regrabSwipeIfSettling() {
    final grabbed = _swipeKey.currentState?.grab();
    if (grabbed == null) return;
    _swipeRawDx = grabbed;
    _swipeDxNotifier.value = grabbed;
  }

  /// Pill contents during a swipe: the outgoing label slides out with
  /// the page while the incoming label slides in from the same side
  /// the incoming page does, crossfading with progress — the pill
  /// tracks the pages instead of swapping text at the commit.
  Widget _swipePillLabels(double dx) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final progress = (dx.abs() / screenWidth).clamp(0.0, 1.0);
    final style = TextStyle(
      fontFamily: OxideTypography.ui,
      fontSize: 14,
      fontWeight: FontWeight.w500,
      color: OxideColors.textPrimary,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        return ClipRect(
          child: Stack(
            alignment: Alignment.centerLeft,
            children: [
              Transform.translate(
                offset: Offset(dx, 0),
                child: Opacity(
                  opacity: 1 - progress,
                  child: Text(
                    _swipeFromLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
              ),
              if (_swipeToLabel.isNotEmpty)
                Transform.translate(
                  offset: Offset(dx + _swipeDirection * w, 0),
                  child: Opacity(
                    opacity: progress,
                    child: Text(
                      _swipeToLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // Home-to-site transition. Starts its fallback timer when a new one begins.
    ref.listen<HomeTransition?>(
      homeTransitionProvider,
      _onHomeTransitionChanged,
    );
    // the cover ends as soon as its tab is no longer loading, or its progress reaches 0.80.
    ref.listen<BrowserState>(
      browserProvider,
      (_, next) => _endHomeCoverIfDone(next),
    );
    final homeT = ref.watch(homeTransitionProvider);
    // The Search launcher shortcut asks for the address bar to take focus.
    ref.listen<int>(omniboxFocusRequestProvider, (_, __) => _focusOmnibox());
    // Site exceptions reset from Settings: keep this tab's copy in step.
    ref.listen<Set<String>>(siteShieldOffProvider, (_, next) {
      final same =
          next.length == _shieldOffHosts.length &&
          next.containsAll(_shieldOffHosts);
      if (!mounted || same) return;
      setState(() {
        _shieldOffHosts
          ..clear()
          ..addAll(next);
      });
    });
    final browser = ref.watch(browserProvider);
    final settings = ref.watch(settingsProvider);
    final barAtBottom =
        settings.addressBarPosition == AddressBarPosition.bottom;
    final hideChrome = _fullscreen;
    final compactDock = settings.dockMode == DockMode.minimalist;
    final autoHideDock = settings.dockMode == DockMode.autoHideOnScroll;
    final v = _chromeAnim.value.clamp(0.0, 1.0).toDouble(); // 0 hidden. 1 shown
    // Scroll-linked hide: only a (nearly) fully hidden dock drops touches;
    // a partially shown one is still where the thumb expects it.
    final dockHidden = autoHideDock && v < 0.05;
    final safeBottom = MediaQuery.of(context).padding.bottom;
    final dockBottomPad = (safeBottom > 0 ? safeBottom * 0.4 : 0.0) + 16.0;
    final dockHeight = compactDock ? 46.0 : 54.0;
    final pillHeight = barAtBottom ? dockHeight + 50.0 : dockHeight;
    // The room the bottom bar takes. Docked: the whole bar, inset included, with no gap above it.
    // Floating: the pill as before, with its 8 dp gap.
    final barClearance = settings.dockStyle == DockStyle.docked
        ? safeBottom +
              1.0 +
              FloatingNavDock.dockedRowHeight(compact: compactDock) +
              (barAtBottom ? FloatingNavDock.dockedHeaderHeight : 0.0)
        : dockBottomPad + pillHeight + 8.0;
    _lastBarClearance = barClearance;
    // Bottom omnibox: the shell/browser scaffolds do not resize for the
    // keyboard, so a bottom bar left at bottom: 0 edits blind under it.
    // Lift the dock (which carries the bottom address row) and its tools
    // above the keyboard while the omnibox is expanded; the top bar and
    // page-form keyboards keep the dock where it was.
    final bottomBarLift = (barAtBottom && _omniboxExpanded && !hideChrome)
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    // Top address bar reserve below the status bar (bar row + padding).
    // The page view is translated down by the shown part of this and
    // GeckoView's dynamic-toolbar reserve covers it, so when the bar
    // scroll-hides the page fills up to the status bar instead of
    // leaving a black strip (YouTube scroll report). Bottom-bar layout
    // and fullscreen have no top bar to reclaim.
    final topReserve = (!barAtBottom && !hideChrome) ? 60.0 : 0.0;
    _syncDynamicToolbar(
      autoHideDock && !hideChrome,
      // Fullscreen reserves nothing; otherwise the dock clearance is
      // always reserved inside Gecko (the page extends behind the
      // dock in every mode) and only reclaimed when it auto-hides.
      hideChrome ? 0 : barClearance,
      MediaQuery.of(context).devicePixelRatio,
      // Clip tracks the slide (GeckoView sign convention): chrome shown
      // => clip 0, site fixed bars rest inside the reserves via
      // maxHeight; chrome hidden => clip -(top + bottom reserve), the
      // page fills the screen. See dynamicToolbarInsets.
      shownFraction: v,
      topReserveDp: topReserve,
    );
    final tab = browser.tabs.firstWhere(
      (t) => t.id == widget.tab.id,
      orElse: () => widget.tab,
    );
    final isOnion = tab.kind == TabKind.onion;
    final tabCount = tab.kind == TabKind.standard
        ? browser.visibleStandardTabs.length
        : browser.privateTabs.length;
    // Split view (dual-live): the stored pair reconciled against the tabs
    // that exist now and the active tab. A closed/ineligible pane or leaving
    // the pair ends split; picking the secondary in the grid swaps the panes.
    // Reader, fullscreen and Home (parked) show the primary alone; the
    // secondary surface unmounts there and remounts with its session intact.
    final splitState = ref.watch(splitViewProvider);
    final splitSupported = splitViewSupported(MediaQuery.sizeOf(context).width);
    final split = splitSupported
        ? reconcileSplit(splitState, browser.tabs, tab.id)
        : null;
    if (splitState.active && split != splitState) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || ref.read(splitViewProvider) != splitState) return;
        final notifier = ref.read(splitViewProvider.notifier);
        if (split == null) {
          notifier.close();
          unawaited(GeckoPageChannel.clearSecondary());
        } else {
          notifier.adopt(split);
        }
      });
    }
    final visibleSplit =
        (split != null && !hideChrome && !_readerMode && !widget.parked)
        ? split
        : null;
    // The split secondary is on screen (or part of the arrangement):
    // sleeping tabs must never take it. Plain field, like ensureTab.
    ref.read(browserProvider.notifier).alsoVisibleTabIds = {
      if (split?.secondaryId != null) split!.secondaryId!,
    };
    // Split view: the extension acts on the active tab, so do not sample
    // or offer for a pane that might not be the one it would translate.
    final translateHidden = hideChrome || visibleSplit != null;
    _scheduleTranslateOfferCheck(tab, settings, hideChrome: translateHidden);
    final translateBar = _translateBarFor(
      tab,
      settings,
      hideChrome: translateHidden,
    );

    return Scaffold(
      backgroundColor: OxideColors.bgCanvas,
      resizeToAvoidBottomInset: false,
      // (defensive, this file's side): while parked under Home this
      // screen takes no touches and exposes no semantics. The shell layer
      // should do the same for whichever screen is hidden.
      body: IgnorePointer(
        ignoring: widget.parked,
        child: ExcludeSemantics(
          excluding: widget.parked,
          child: Stack(
            children: [
              // Web content (mock)
              Positioned.fill(
                child: Column(
                  children: [
                    // Status-bar spacer only. FIXED height: it must not
                    // track the chrome value, or GeckoView would resize
                    // on every scroll frame and reflow the page under
                    // the finger. The top bar is a Positioned overlay
                    // that slides/fades; the page area below never
                    // changes size while scrolling. Its shown part is
                    // reclaimed by translating the page stack down by
                    // topReserve * v (below) while GeckoView's
                    // dynamic-toolbar reserve + vertical clipping keep
                    // the layout viewport constant — the Fenix
                    // two-toolbar model. (The old fixed 60dp spacer
                    // stayed behind as a black strip when the bar hid.)
                    Container(
                      height: hideChrome
                          ? 0
                          : barAtBottom
                          ? MediaQuery.of(context).padding.top + 8
                          : MediaQuery.of(context).padding.top,
                      color: OxideColors.bgCanvas,
                    ),
                    AnimatedReveal(
                      visible: _omniboxExpanded && !barAtBottom && !hideChrome,
                      // The top address bar is a Positioned overlay; the
                      // tools must start below its reserve or the Current
                      // Page Card renders hidden and untappable under it.
                      child: Padding(
                        padding: EdgeInsets.only(top: topReserve),
                        child: _buildOmniboxTools(settings, tab),
                      ),
                    ),
                    Expanded(
                      // StackFit.expand is load-bearing: every child here is
                      // Positioned (or a shrink autofill bar), and the Column
                      // gives loose width, so a loose Stack sized itself to
                      // width 0. The GeckoView platform view then had an
                      // empty size, was never created, its session never
                      // attached, and the first load queued forever at 15%.
                      // Translated down by the shown top-bar reserve:
                      // layout size is constant (no GeckoView resize),
                      // the overflow past the bottom is clipped by the
                      // outer Stack, and dynamicToolbarInsets reserves
                      // the same amount inside Gecko so fixed site bars
                      // rest above the dock / below the address bar.
                      child: Transform.translate(
                        offset: Offset(0, topReserve * v),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Positioned.fill(
                              child: _readerMode
                                  ? PredictiveBackPreview(
                                      actions: const {
                                        RootBackAction.closeTopLayer,
                                      },
                                      shrink: false,
                                      fade: true,
                                      child: _buildReaderMode(tab),
                                    )
                                  : _buildWebOrMockContent(tab, visibleSplit),
                            ),
                            // Snapshot swipe layer. It never takes touches.
                            Positioned.fill(
                              child: IgnorePointer(
                                child: ValueListenableBuilder<double>(
                                  valueListenable: _swipeDxNotifier,
                                  builder: (context, dx, _) =>
                                      TabSwipeTransition(
                                        key: _swipeKey,
                                        dx: dx,
                                        onDxChanged: (v) =>
                                            _swipeDxNotifier.value = v,
                                      ),
                                ),
                              ),
                            ),
                            if (_handoff != null)
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: AnimatedOpacity(
                                    opacity: _handoffFading ? 0 : 1,
                                    duration: OxideMotion.d(
                                      const Duration(milliseconds: 120),
                                    ),
                                    child: ColoredBox(
                                      color: const Color(0xFF121212),
                                      child: Image.memory(
                                        _handoff!,
                                        fit: BoxFit.cover,
                                        gaplessPlayback: true,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            // The page skeleton over this tab's page while Home's navigation loads. It is opaque
                            // and blocks touches until the fade starts. It is on top of the page and does not change the page's place.
                            // (Tor): never shown when the tab is not loading. Progress of 0.80 or more ends it.
                            // Stale-frame guard: cover from the moment the
                            // Home transition begins, before loading/progress
                            // events arrive. Gating on isLoading left a window
                            // where Home faded out over the previous page.
                            if (homeT != null && homeT.tabId == tab.id)
                              Positioned.fill(
                                child: AbsorbPointer(
                                  absorbing:
                                      homeT.phase != HomeTransitionPhase.fading,
                                  child: AnimatedOpacity(
                                    key: const ValueKey(
                                      'home-transition-overlay',
                                    ),
                                    opacity:
                                        homeT.phase ==
                                            HomeTransitionPhase.fading
                                        ? 0
                                        : 1,
                                    duration: OxideMotion.d(
                                      const Duration(milliseconds: 150),
                                    ),
                                    child: const PageSkeleton(),
                                  ),
                                ),
                              ),
                            if (!widget.parked)
                              _buildAutofillBar(
                                tab,
                                // Auto-hide page fills the screen and the
                                // dock floats over it; track the dock's slide (v)
                                // so Fill/dismiss are never under the dock. The
                                // topReserve term cancels this stack's own
                                // downward translation.
                                bottomOffset:
                                    (hideChrome
                                        ? 12
                                        : autoHideDock
                                        ? 12 + barClearance * v
                                        : 12 + barClearance) +
                                    topReserve * v,
                              ),
                          ],
                        ),
                      ),
                    ),
                    // No bottom spacer in any mode: the page fills to
                    // the screen bottom behind the dock, and
                    // GeckoView's dynamic-toolbar reserve keeps site
                    // fixed bottom bars above it (reclaiming the
                    // clearance only when the dock auto-hides).
                  ],
                ),
              ),

              // Top address bar (slides up by its whole reserve on scroll,
              // in step with the page translation below it). In Bottom
              // layout the same row is the dock header.
              if (!barAtBottom && !hideChrome)
                Positioned(
                  top: -topReserve * (1 - v),
                  left: 0,
                  right: 0,
                  // The auto-hidden top bar's remaining strip must not
                  // stay tappable (or in semantics) while invisible.
                  child: IgnorePointer(
                    ignoring: v < 0.05,
                    child: ExcludeSemantics(
                      excluding: v < 0.05,
                      child: Opacity(
                        opacity: v,
                        child: _buildTopBar(tab, isOnion),
                      ),
                    ),
                  ),
                ),

              // Edge swipe: left edge goes back, right edge goes forward, with a picture of the page.
              // The strips sit below the top bar and above the dock, so the bar and the dock keep their taps.
              // Settings > Tabs & Navigation can turn edge swipe off.
              if (!hideChrome &&
                  visibleSplit == null &&
                  ref.watch(
                    settingsProvider.select((s) => s.edgeSwipeNavigation),
                  ))
                Positioned(
                  // Below the shown top bar; reclaims its strip as it hides.
                  top:
                      MediaQuery.of(context).padding.top +
                      (barAtBottom ? 8 : topReserve * v),
                  // Reclaim the hidden dock's strip for edge swipe too.
                  bottom: autoHideDock ? barClearance * v : barClearance,
                  left: 0,
                  right: 0,
                  child: EdgeSwipeNav(
                    canGoBack: tab.canGoBack,
                    canGoForward: tab.canGoForward,
                    previewFor: (forward) => _edgePreview(tab.id, forward),
                    onBack: () =>
                        ref.read(webViewManagerProvider).goBack(tab.id),
                    onForward: () =>
                        ref.read(webViewManagerProvider).goForward(tab.id),
                  ),
                ),

              // Find in page bar
              if (_showFindInPage && !hideChrome)
                Positioned(
                  top: MediaQuery.of(context).padding.top + 68,
                  left: 12,
                  right: 12,
                  child: PredictiveBackPreview(
                    actions: const {RootBackAction.closeTopLayer},
                    shrink: false,
                    fade: true,
                    child: _buildFindInPageBar(),
                  ),
                ),

              // Omnibox tools sit above the merged bottom pill.
              if (barAtBottom && _omniboxExpanded && !hideChrome)
                AnimatedPositioned(
                  duration: OxideMotion.short,
                  curve: OxideMotion.standard,
                  left: 0,
                  right: 0,
                  bottom: barClearance + bottomBarLift,
                  child: _buildOmniboxTools(settings, tab),
                ),

              if (translateBar != null)
                AnimatedPositioned(
                  duration: OxideMotion.short,
                  curve: OxideMotion.standard,
                  left: 12,
                  right: 12,
                  bottom:
                      bottomBarLift +
                      (autoHideDock ? barClearance * v : barClearance) +
                      8,
                  child: translateBar,
                ),

              // Floating dock (carries the bottom address-bar row in Bottom layout)
              if (!hideChrome)
                AnimatedPositioned(
                  duration: OxideMotion.short,
                  curve: OxideMotion.standard,
                  left: 0,
                  right: 0,
                  bottom: bottomBarLift,
                  child: IgnorePointer(
                    // A hidden auto-hide bar takes no touches. Hidden means the slide is nearly done.
                    ignoring: dockHidden || (autoHideDock && v < 0.05),
                    child: ExcludeSemantics(
                      excluding: dockHidden || (autoHideDock && v < 0.05),
                      child: DockAutoHideSlide(
                        active: autoHideDock,
                        offset: barClearance * (1.0 - v),
                        opacity: v,
                        child: FloatingNavDock(
                          style: settings.dockStyle,
                          shortcut: settings.toolbarShortcut,
                          layout: parseCustomiseLayout(
                            settings.customiseLayoutJson,
                          ),
                          shortcutActive: switch (settings.toolbarShortcut) {
                            ToolbarShortcut.bookmark => tab.isBookmarked,
                            ToolbarShortcut.reader => _readerMode,
                            _ => false,
                          },
                          onShortcut: () => _runToolbarShortcut(tab),
                          tabCount: tabCount,
                          containerNames: ref
                              .watch(settingsProvider)
                              .containerNames,
                          onNewContainerTab: (slot) => ref
                              .read(browserProvider.notifier)
                              .createTab(
                                kind: TabKind.standard,
                                containerSlot: slot,
                              ),
                          onCloseCurrentTab: () => ref
                              .read(browserProvider.notifier)
                              .closeTab(tab.id),
                          onCloseAllTabs: () => _confirmCloseAllTabs(),
                          compact: compactDock,
                          header: barAtBottom
                              ? _buildTopBar(tab, isOnion, inDock: true)
                              : null,
                          onMore: _showOverflowMenu,
                          moreKey: _moreKey,
                          onSearch: () {
                            _setChromeVisible(true);
                            _focusOmnibox();
                          },
                          onNewTab: () => ref
                              .read(browserProvider.notifier)
                              .createTab(kind: TabKind.standard),
                          onNewPrivateTab: () => ref
                              .read(browserProvider.notifier)
                              .createTab(kind: TabKind.privateTab),
                          onNewOnionTab: () => ref
                              .read(browserProvider.notifier)
                              .createTab(kind: TabKind.onion),
                          onTabs: widget.onOpenTabGrid,
                          onBurn: widget.onBurn,
                          centerAction: tab.isPrivate || tab.isOnion
                              ? DockCenterAction.burn
                              : settings.dockCenterAction,
                          onSettings: widget.onOpenSettings,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Last bottom-bar height sent to GeckoView, in device pixels. -1 until the first send.
  int _lastToolbarPx = -1;
  int _lastToolbarClipPx = -1;

  /// Sends the dynamic-toolbar reserve (top bar + auto-hide dock) to
  /// GeckoView once per change, after the frame (never during build).
  /// Zero in fullscreen / bottom-bar layout with a fixed dock, so the
  /// page is not clipped there.
  void _syncDynamicToolbar(
    bool autoHide,
    double clearanceDp,
    double dpr, {
    required double shownFraction,
    double topReserveDp = 0,
  }) {
    final insets = dynamicToolbarInsets(
      autoHide: autoHide,
      clearanceDp: clearanceDp,
      topReserveDp: topReserveDp,
      shownFraction: shownFraction,
      devicePixelRatio: dpr,
    );
    if (insets.maxHeightPx == _lastToolbarPx &&
        insets.bottomClipPx == _lastToolbarClipPx) {
      return;
    }
    _lastToolbarPx = insets.maxHeightPx;
    _lastToolbarClipPx = insets.bottomClipPx;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        GeckoPageChannel.setDynamicToolbar(
          maxHeightPx: insets.maxHeightPx,
          bottomClipPx: insets.bottomClipPx,
        ),
      );
    });
  }

  Future<void> _confirmRemoveHomeButton() async {
    OxideHaptics.heavy();
    final remove = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        title: Text(
          'Remove Home button?'.tr,
          style: TextStyle(color: OxideColors.textPrimary),
        ),
        content: Text(
          'You can turn it back on in Settings > Appearance & Themes > Show Home Button.'
              .tr,
          style: TextStyle(color: OxideColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Remove'.tr),
          ),
        ],
      ),
    );
    if (remove != true || !mounted) return;
    ref.read(settingsProvider.notifier).setShowHomeButton(false);
    OxideToast.show(
      context,
      'Home button removed.'.tr,
      actionLabel: 'Undo'.tr,
      onAction: () =>
          ref.read(settingsProvider.notifier).setShowHomeButton(true),
    );
  }

  Widget _buildTopBar(TabModel tab, bool isOnion, {bool inDock = false}) {
    final focused = _omniboxExpanded;
    final barAtBottom =
        ref.watch(settingsProvider.select((s) => s.addressBarPosition)) ==
        AddressBarPosition.bottom;
    // Group chip: the active tab's group, when it has one. Hidden while the
    // omnibox is focused, so the field keeps the full width.
    final browser = ref.watch(browserProvider);
    final group = focused ? null : groupOfTab(tab, browser.groups);
    return Container(
      color: inDock ? Colors.transparent : OxideColors.bgCanvas,
      padding: inDock
          ? const EdgeInsets.fromLTRB(4, 6, 4, 0)
          : EdgeInsets.only(
              top: MediaQuery.of(context).padding.top + 6,
              left: 10,
              right: 10,
              bottom: 8,
            ),
      child: Row(
        children: [
          // Home sits outside the pill, at the top left. It moved up from the bottom dock.
          // Long-press removes it; re-enable in Settings > Appearance & Themes.
          if (ref.watch(settingsProvider.select((s) => s.showHomeButton))) ...[
            Semantics(
              button: true,
              label: 'Home'.tr,
              hint: 'Long press to remove',
              onTap: () {
                _captureForHome();
                goHomeActiveTab(ref);
              },
              onLongPress: _confirmRemoveHomeButton,
              child: ExcludeSemantics(
                child: InkWell(
                  onTap: () {
                    OxideHaptics.tick();
                    _captureForHome();
                    goHomeActiveTab(ref);
                  },
                  onLongPress: _confirmRemoveHomeButton,
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: OxideIcon(
                        'home',
                        size: 20,
                        color: OxideColors.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
          ],
          if (group != null) ...[
            GroupChip(
              group: group,
              memberCount: groupMemberCount(group.id, browser.tabs),
              onTap: widget.onOpenTabGrid,
            ),
            const SizedBox(width: 6),
          ],
          // One pill to the right edge (swipe to switch tabs). Resting: site info, URL, reload, reader, shield.
          // Focused: the input with QR scan or clear, and no lock, reload, reader or shield.
          Expanded(
            child: Listener(
              onPointerDown: _onPillPointerDown,
              onPointerMove: _onPillPointerMove,
              onPointerUp: _onPillPointerUp,
              onPointerCancel: _onPillPointerCancel,
              child: GestureDetector(
                onTap: _focusOmnibox,
                // Long-press menu; while editing, the field's own long-press
                // (text selection) wins instead.
                onLongPress: focused ? null : () => _showAddressMenu(tab),
                onHorizontalDragStart: (_) {
                  if (_twoFinger.active) return;
                  if (!ref.read(settingsProvider).swipeToSwitchTabs) return;
                  _regrabSwipeIfSettling();
                },
                onHorizontalDragUpdate: (details) {
                  if (_twoFinger.active) return;
                  if (!ref.read(settingsProvider).swipeToSwitchTabs) return;
                  _regrabSwipeIfSettling();
                  _swipeRawDx += details.delta.dx;
                  final raw = _swipeRawDx;
                  if (raw.abs() > 6) {
                    final dir = raw < 0 ? 1 : -1;
                    // Begin, or flip to the other neighbour when the
                    // drag reverses past the origin (not after a swap:
                    // one tab per gesture, overshoot rubber-bands).
                    if (_swipeDirection == 0 ||
                        (dir != _swipeDirection && !_swipeSwapped)) {
                      _beginSwipeSnapshots(dir);
                    }
                  }
                  final width = MediaQuery.sizeOf(context).width;
                  _swipeDetent ??= ThresholdDetent(width * 0.28);
                  if (_swipeDirection != 0 &&
                      _swipeNeighbour(_swipeDirection) != null &&
                      _swipeDetent!.update(raw.abs())) {
                    OxideHaptics.tick();
                  }
                  final noNeighbour =
                      _swipeDirection != 0 &&
                      _swipeNeighbour(_swipeDirection) == null;
                  final pastOrigin = _swipeSwapped && raw * _swipeDirection > 0;
                  _swipeDxNotifier.value = (noNeighbour || pastOrigin)
                      ? tabSwipeRubberBand(raw)
                      : raw.clamp(-width, width).toDouble();
                },
                onHorizontalDragCancel: () =>
                    _endSwipeSnapshots(commit: false, direction: 0),
                // The pill follows the finger toward the tab grid (damped);
                // release past the commit distance, or flick, to open it.
                onVerticalDragUpdate: (details) {
                  if (focused || _twoFinger.active) return;
                  if (!ref.read(settingsProvider).swipeDownOpensTabGrid) {
                    return;
                  }
                  setState(() => _gridPullDy += details.delta.dy);
                },
                onVerticalDragCancel: () => setState(() => _gridPullDy = 0),
                onVerticalDragEnd: (details) {
                  final pull = _gridPullDy;
                  if (pull != 0) setState(() => _gridPullDy = 0);
                  if (!ref.read(settingsProvider).swipeDownOpensTabGrid) return;
                  // Top bar: swipe down opens the tab grid. Bottom bar: swipe up opens it.
                  final v = details.primaryVelocity ?? 0;
                  final atBottom =
                      ref.read(settingsProvider).addressBarPosition ==
                      AddressBarPosition.bottom;
                  final flick = atBottom ? v < -300 : v > 300;
                  final opens =
                      flick || GridPull.pastCommit(pull, atBottom: atBottom);
                  if (!opens) return;
                  HapticFeedback.selectionClick();
                  widget.onOpenTabGrid();
                },
                onHorizontalDragEnd: (details) {
                  final dx = _swipeDx;
                  final v = details.primaryVelocity ?? 0;
                  if (!ref.read(settingsProvider).swipeToSwitchTabs) {
                    _finishSwipe();
                    return;
                  }
                  // Commit past 28% of the width, or on a same-direction
                  // flick; a flick back cancels. The spring is seeded
                  // with the release velocity either way.
                  final committed = tabSwipeShouldCommit(
                    dx: dx,
                    width: MediaQuery.sizeOf(context).width,
                    velocity: v,
                  );
                  _endSwipeSnapshots(
                    commit: committed,
                    direction: dx < 0 ? 1 : -1,
                    velocity: v,
                  );
                },
                child: Transform.translate(
                  offset: Offset(
                    0,
                    GridPull.visualOffset(_gridPullDy, atBottom: barAtBottom),
                  ),
                  child: Container(
                    height: 42,
                    decoration: OxideGlass.decoration(
                      context,
                      radius: 21,
                      overWeb: true,
                      active: focused,
                    ),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        if (GridPull.toward(
                              _gridPullDy,
                              atBottom: barAtBottom,
                            ) >
                            20)
                          Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: OxideColors.surfaceElevated,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color:
                                      GridPull.pastCommit(
                                        _gridPullDy,
                                        atBottom: barAtBottom,
                                      )
                                      ? OxideColors.accentPrimary
                                      : OxideColors.borderSubtle,
                                ),
                              ),
                              child: Text(
                                GridPull.pastCommit(
                                      _gridPullDy,
                                      atBottom: barAtBottom,
                                    )
                                    ? 'Release for tabs'
                                    : 'Tabs',
                                style: TextStyle(
                                  fontFamily: OxideTypography.ui,
                                  fontSize: 12,
                                  color: OxideColors.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.only(left: 2, right: 4),
                          child: Row(
                            children: [
                              _pillIconSlot(
                                focused ||
                                        OxideUrlMapper.isExtensionUrl(tab.url)
                                    ? null
                                    : _pillLock(tab),
                                'lock',
                              ),
                              Expanded(
                                child: focused
                                    ? _pillField()
                                    : ValueListenableBuilder<double>(
                                        valueListenable: _swipeDxNotifier,
                                        builder: (context, dx, _) =>
                                            _swipeDirection == 0
                                            ? _pillUrl(tab)
                                            : _swipePillLabels(dx),
                                      ),
                              ),
                              _pillIconSlot(
                                focused
                                    ? _pillTrailing()
                                    : _pillRestingTrailing(tab, isOnion),
                                focused ? 'trail' : 'shield',
                              ),
                            ],
                          ),
                        ),
                        // Progress bar along bottom edge: smoothed value,
                        // indeterminate below 0.08, completes before fading.
                        Positioned(
                          left: 10,
                          right: 10,
                          bottom: 0,
                          child: SmoothProgressBar(
                            isLoading: tab.isLoading,
                            progress: tab.progress,
                            color: OxideColors.accentPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Lock (or open lock) at the left of the resting pill. Opens site information.
  /// An address-bar icon that swaps with a 150 ms fade and scale when the bar gains or loses focus.
  Widget _pillIconSlot(Widget? icon, String slot) {
    return AnimatedSwitcher(
      duration: OxideMotion.d(const Duration(milliseconds: 150)),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.9, end: 1).animate(anim),
          child: child,
        ),
      ),
      child: icon == null
          ? SizedBox.shrink(key: ValueKey('$slot-none'))
          : KeyedSubtree(key: ValueKey(slot), child: icon),
    );
  }

  Widget _pillLock(TabModel tab) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _openSiteInfo,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: OxideIcon(
          tab.isSecure ? 'lock' : 'lock_open',
          size: 16,
          color: tab.isSecure
              ? OxideColors.statusSuccess
              : OxideColors.textMuted,
        ),
      ),
    );
  }

  /// The resting URL text: scheme, host and path, with the host in full weight.
  Widget _pillUrl(TabModel tab) {
    if (OxideUrlMapper.isExtensionUrl(tab.url)) return _pillExtension(tab);
    return RichText(
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      text: TextSpan(
        children: [
          if (tab.displayHost.isNotEmpty &&
              UrlFieldController.schemeOf(tab.url).isNotEmpty)
            TextSpan(
              text: UrlFieldController.schemeOf(tab.url),
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 14,
                color: OxideColors.textMuted,
              ),
            ),
          TextSpan(
            text: tab.displayHost.isEmpty
                ? 'Search or type URL'
                : tab.displayHost,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: tab.displayHost.isEmpty
                  ? OxideColors.textMuted
                  : OxideColors.textPrimary,
            ),
          ),
          if (tab.displayPath.isNotEmpty)
            TextSpan(
              text: tab.displayPath,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 14,
                color: OxideColors.textSecondary,
              ),
            ),
        ],
      ),
    );
  }

  /// An extension page shows a puzzle icon and "<Name> · Settings". The label never shows
  /// the moz-extension address or the publisher text. The directory is read once when a page first needs it.
  Widget _pillExtension(TabModel tab) {
    if (!_askedExtensionDirectory) {
      _askedExtensionDirectory = true;
      unawaited(OxideUrlMapper.refreshDirectory());
    }
    return ValueListenableBuilder<List<OxideExtensionEntry>>(
      valueListenable: OxideUrlMapper.directory,
      builder: (context, entries, _) {
        final label = OxideUrlMapper.labelFor(tab.url, entries: entries);
        return Row(
          children: [
            OxideIcon('extensions', size: 16, color: OxideColors.textSecondary),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label.tr,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: OxideColors.textPrimary,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// The editable field of the focused pill. It opens empty with the "Search or type URL" hint.
  Widget _pillField() {
    return TextField(
      controller: _urlController,
      focusNode: _urlFocus,
      style: TextStyle(
        fontFamily: OxideTypography.ui,
        fontSize: 14,
        color: OxideColors.textPrimary,
      ),
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        hintText: 'Search or type URL'.tr,
        hintStyle: TextStyle(color: OxideColors.textMuted, fontSize: 14),
      ),
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.go,
      onSubmitted: _submitUrl,
    );
  }

  /// Orange browser logo with the live blocked-count badge, at the inner right of the pill.
  /// Tapping it opens the compact shield popup.
  /// Resting trailing icons: the Reader icon on article pages, then the shield.
  Widget _pillRestingTrailing(TabModel tab, bool isOnion) {
    // Extension pages have no Shield badge and no Reader button.
    if (OxideUrlMapper.isExtensionUrl(tab.url)) return const SizedBox.shrink();
    final showReader =
        ref.watch(settingsProvider.select((s) => s.showReaderButton)) &&
        ref.watch(articleTabsProvider).contains(tab.id);
    if (!showReader) return _pillShield(tab, isOnion);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          label: 'Reader Mode'.tr,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              HapticFeedback.selectionClick();
              _toggleReader();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: OxideIcon(
                'reader',
                size: 18,
                color: _readerMode
                    ? OxideColors.accentPrimary
                    : OxideColors.textSecondary,
              ),
            ),
          ),
        ),
        _pillShield(tab, isOnion),
      ],
    );
  }

  Widget _pillShield(TabModel tab, bool isOnion) {
    final badgeColor = isOnion
        ? OxideColors.statusOnion
        : OxideColors.accentPrimary;
    return GestureDetector(
      key: _shieldKey,
      behavior: HitTestBehavior.opaque,
      onTap: _openShieldPopover,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: SizedBox(
          width: 20,
          height: 20,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              isOnion
                  ? OxideIcon(
                      'onion_circuit',
                      size: 20,
                      color: OxideColors.statusOnion,
                    )
                  : SvgPicture.asset(
                      'assets/icons/ic_oxide_logo.svg',
                      width: 20,
                      height: 20,
                    ),
              Positioned(
                right: -8,
                bottom: -5,
                child: Container(
                  constraints: const BoxConstraints(minWidth: 13),
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: badgeColor,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: OxideColors.surfaceElevated,
                      width: 1.2,
                    ),
                  ),
                  child: Text(
                    '${tab.blockedCount}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 8,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Focused pill, right side: the QR scanner while the field is empty, and a clear X once the user types.
  Widget _pillTrailing() {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: _urlController,
      builder: (context, value, _) {
        if (value.text.isEmpty) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              HapticFeedback.selectionClick();
              _openQrScanner();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: OxideIcon('qr', size: 18, color: OxideColors.textPrimary),
            ),
          );
        }
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            _urlController.clear();
            _urlFocus.requestFocus();
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: OxideIcon(
              'close',
              size: 16,
              color: OxideColors.textSecondary,
            ),
          ),
        );
      },
    );
  }

  /// Scans a QR code and opens the link in a private tab. Moved here from the tools row.
  void _openQrScanner() {
    Navigator.of(context)
        .push<String>(
          OxidePageRoute(
            builder: (_) => QrScanScreen(
              caption: 'Scan a link to open it in a private tab'.tr,
            ),
          ),
        )
        .then((code) {
          if (code == null || !mounted) return;
          final uri = Uri.tryParse(code.trim());
          if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http')) {
            return;
          }
          ref
              .read(browserProvider.notifier)
              .createTab(kind: TabKind.privateTab, url: uri.toString());
        });
  }

  /// Current Page Card under the active address bar. The identity area is
  /// itself useful: tapping it edits the full address, so there is no
  /// separate Edit button. Share/Copy are labelled actions, not
  /// unexplained glyphs.
  Widget _buildCurrentPageCard(TabModel tab) {
    final title = tab.title.trim().isEmpty ? tab.displayHost : tab.title.trim();
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 6, 8),
      decoration: OxideGlass.decoration(
        context,
        radius: 18,
        overWeb: true,
        active: true,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              label: 'Current page: $title, ${tab.displayHost}. Edit address',
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  HapticFeedback.selectionClick();
                  _editCurrentUrl(tab);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 3,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: OxideColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(color: OxideColors.borderSubtle),
                        ),
                        child: TabIcon(
                          tab: tab,
                          size: 20,
                          color: OxideColors.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title.tr,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: OxideTypography.ui,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: OxideColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${tab.displayHost}  ·  Tap to edit',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: OxideTypography.ui,
                                fontSize: 11,
                                color: OxideColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          if (!OxideUrlMapper.hidesWebsiteActions(tab.url))
            _cardAction(
              icon: 'share',
              label: 'Share'.tr,
              onTap: () => _shareUrlAndRecoverSurface(tab, tab.url),
            ),
          _cardAction(
            icon: 'copy',
            label: 'Copy'.tr,
            tooltip: 'Copy URL'.tr,
            onTap: () => _copyCurrentUrl(tab),
          ),
        ],
      ),
    );
  }

  Widget _cardAction({
    required String icon,
    required String label,
    String? tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip ?? label,
      child: Semantics(
        button: true,
        label: tooltip ?? label,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: SizedBox(
            width: 44,
            height: 46,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OxideIcon(icon, size: 18, color: OxideColors.textSecondary),
                const SizedBox(height: 3),
                Text(
                  label.tr,
                  maxLines: 1,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    color: OxideColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The card is for a real page only. The new-tab page has no address to share.
  bool _hasPageForCard(TabModel tab) =>
      tab.url.isNotEmpty && !tab.url.startsWith('oxide://');

  Future<void> _copyCurrentUrl(TabModel tab) async {
    // An extension page copies its oxide:// address. Other pages copy the URL.
    await Clipboard.setData(
      ClipboardData(text: OxideUrlMapper.toOxide(tab.url)),
    );
    if (mounted) OxideToast.show(context, 'Link copied.');
  }

  /// Edit URL: opens the bar, fills it with the full current address and puts the caret at the end.
  void _editCurrentUrl(TabModel tab) {
    _focusOmnibox();
    final url = _fieldTextFor(tab.url);
    _urlController.value = TextEditingValue(
      text: url,
      selection: TextSelection.collapsed(offset: url.length),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _urlController.selection = TextSelection.collapsed(offset: url.length);
    });
  }

  /// The address-field text for a tab URL: empty for Home and for the blank page.
  String _fieldTextFor(String url) =>
      url == 'oxide://newtab' ? '' : addressFieldTextFor(url);

  Widget _buildOmniboxTools(SettingsState settings, TabModel tab) {
    return PredictiveBackPreview(
      actions: const {RootBackAction.closeTopLayer},
      shrink: false,
      fade: true,
      child: Container(
        color: OxideColors.bgCanvas,
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Current Page Card directly under the active address bar.
            if (_hasPageForCard(tab)) ...[
              _buildCurrentPageCard(tab),
              const SizedBox(height: 10),
            ],
            // Copied-link row: generic, clipboard read only on tap, and
            // never in private/Tor tabs (isPrivate covers onion).
            if (_omniboxEmpty && !tab.isPrivate) ...[
              CopiedLinkRow(onOpen: _submitUrl),
              const SizedBox(height: 10),
            ],
            if (_commandEntries.isNotEmpty || _commandNotice != null) ...[
              CommandEntryRows(
                entries: _commandEntries,
                notice: _commandNotice,
                onTap: _activateInlineCommand,
              ),
              const SizedBox(height: 10),
            ] else if (_omniboxEmpty) ...[
              CommandScopeChips(
                kind: commandKindOf(tab.kind),
                onOpenPalette: () => _openCommandPalette(),
                onScope: _insertScope,
              ),
              const SizedBox(height: 10),
            ],
            if (settings.showLocalSuggestions &&
                !tab.isPrivate &&
                _localSuggestions.isNotEmpty) ...[
              LocalSuggestionRows(
                suggestions: _localSuggestions,
                onTap: (s) => _submitUrl(s.url),
              ),
              const SizedBox(height: 10),
            ],
            if (settings.showSearchSuggestions &&
                !tab.isPrivate &&
                _suggestions.isNotEmpty) ...[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final s in _suggestions)
                    ActionChip(
                      onPressed: () {
                        HapticFeedback.selectionClick();
                        _submitUrl(s);
                      },
                      backgroundColor: OxideColors.surfaceCard,
                      side: BorderSide(color: OxideColors.borderSubtle),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(999),
                      ),
                      label: Text(
                        s,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 12,
                          color: OxideColors.textPrimary,
                        ),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 0,
                      ),
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                    ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            const SizedBox(height: 6),
            // One-tap engines: a one-off search, the default engine stays unchanged.
            if (_showEnginePills)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final e in settings.quickSearchEngines)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            final q = _urlController.text.trim();
                            if (q.isEmpty) return;
                            _submitUrl(q, engine: e);
                          },
                          backgroundColor: OxideColors.surfaceCard,
                          side: BorderSide(color: OxideColors.borderSubtle),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(999),
                          ),
                          avatar: EngineMark(engine: e, size: 13), // 15.2
                          label: Text(
                            e.name,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: OxideColors.textPrimary,
                            ),
                          ),
                          labelPadding: const EdgeInsets.only(right: 2),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 0,
                          ),
                          materialTapTargetSize: MaterialTapTargetSize.padded,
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

  Widget _buildFindInPageBar() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: glassBlur(
        sigma: 10,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: OxideColors.surfaceMenu,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: OxideColors.borderSubtle),
            boxShadow: const [
              BoxShadow(
                color: Color(0x66000000),
                blurRadius: 16,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: [
              OxideIcon('find', color: OxideColors.textSecondary, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _findController,
                  autofocus: true,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                    color: OxideColors.textPrimary,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    hintText: 'Find in page'.tr,
                    hintStyle: TextStyle(color: OxideColors.textMuted),
                  ),
                  onChanged: (v) => _runFind(v),
                ),
              ),
              Text(
                '$_findIndex/$_findCount',
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 11,
                  color: OxideColors.textSecondary,
                ),
              ),
              const SizedBox(width: 4),
              // Native find honours `backwards` now.
              IconButton(
                tooltip: 'Previous match'.tr,
                onPressed: _findFound
                    ? () => _runFind(_findController.text, backwards: true)
                    : null,
                icon: OxideIcon(
                  'chevron_up',
                  color: _findFound
                      ? OxideColors.textPrimary
                      : OxideColors.textMuted,
                  size: 20,
                ),
              ),
              IconButton(
                tooltip: 'Next match'.tr,
                onPressed: _findFound
                    ? () => _runFind(_findController.text)
                    : null,
                icon: OxideIcon(
                  'chevron_down',
                  color: _findFound
                      ? OxideColors.textPrimary
                      : OxideColors.textMuted,
                  size: 20,
                ),
              ),
              IconButton(
                onPressed: _closeFind,
                icon: OxideIcon(
                  'close',
                  color: OxideColors.textSecondary,
                  size: 18,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Add to Oxide: installs an add-on from the store's file link. The permission prompt is
  /// answered by the app shell. Refused in private and onion tabs, and while Tor is on.
  Future<void> _installAddonFromLink(TabModel tab, String url) async {
    if (tab.isPrivate || tab.isOnion) {
      OxideToast.show(
        context,
        'Add-ons cannot be added from a private or onion tab. Use a normal tab.',
      );
      return;
    }
    if (ref.read(torProvider).isActive) {
      OxideToast.show(
        context,
        'Turn Tor off to add an add-on. Nothing was changed.',
      );
      return;
    }
    final refusal = AddonService.urlRefusal(url);
    if (refusal != null) {
      OxideToast.show(context, refusal);
      return;
    }
    final res = await AddonService.install(url);
    if (!mounted) return;
    if (res['ok'] == true) {
      OxideToast.show(
        context,
        'Add-on added. Private and onion tabs follow the Extensions switch.',
      );
    } else {
      OxideToast.show(
        context,
        AddonService.explain(
          res['error'] as String?,
          detail: res['error'] as String?,
        ),
      );
    }
  }

  /// Routes GeckoView page events to the same callbacks as before, so the
  /// download and long-press rules stay in one place (private and onion downloads refused).
  /// Arms the skeleton fallback for a transition that is already
  /// current for this tab (screen mounted / tab switched after it began, so
  /// ref.listen never fired for it). No-op if already armed for that token.
  void _armHomeFallbackIfNeeded() {
    if (!mounted) return;
    final t = ref.read(homeTransitionProvider);
    if (t == null ||
        t.tabId != widget.tab.id ||
        t.phase == HomeTransitionPhase.fading ||
        t.token == _homeFallbackToken) {
      return;
    }
    _onHomeTransitionChanged(null, t);
  }

  /// Home-to-site transition. A new transition starts its safety timer. Any earlier timer is cancelled.
  /// (Tor): the timer is 3500 ms for an onion tab and 2000 ms for a standard or private tab. It is an
  /// unconditional backstop only. The normal end is the page's own fcp, stop, error, or progress (see below).
  void _onHomeTransitionChanged(HomeTransition? prev, HomeTransition? next) {
    if (next == null || next.token == prev?.token) return;
    _homeFallbackTimer?.cancel();
    _homeFadeTimer?.cancel();
    final token = next.token;
    _homeFallbackToken = token;
    final onion = ref
        .read(browserProvider)
        .tabs
        .any((t) => t.id == next.tabId && t.isOnion);
    final ms = onion ? 3500 : 2000;
    _homeFallbackTimer = Timer(
      Duration(milliseconds: ms),
      () => _dismissHomeTransition(token),
    );
  }

  /// ends the Home cover once its tab has stopped loading, or its progress has reached 0.80.
  /// Called on every browser state change, so the cover never outlives its page.
  void _endHomeCoverIfDone(BrowserState browser) {
    final t = ref.read(homeTransitionProvider);
    if (t == null || t.phase == HomeTransitionPhase.fading) return;
    TabModel? tab;
    for (final x in browser.tabs) {
      if (x.id == t.tabId) tab = x;
    }
    if (tab == null) return;
    // Only this navigation's progress may end the cover. Before its start
    // event, isLoading/progress still describe the previous page and would
    // dismiss the skeleton over its stale frame.
    if (t.phase != HomeTransitionPhase.loading) return;
    if (!tab.isLoading || tab.progress >= 0.80) _dismissHomeTransition(t.token);
  }

  /// Fades the cover out over 150 ms, then removes it. It only acts on the transition that is still current.
  void _dismissHomeTransition(int token) {
    final t = ref.read(homeTransitionProvider);
    if (t == null ||
        t.token != token ||
        t.phase == HomeTransitionPhase.fading) {
      return;
    }
    ref.read(homeTransitionProvider.notifier).fade();
    _homeFadeTimer?.cancel();
    _homeFadeTimer = Timer(
      OxideMotion.d(const Duration(milliseconds: 150)),
      () {
        if (!mounted) return;
        final cur = ref.read(homeTransitionProvider);
        if (cur != null && cur.token == token) {
          ref.read(homeTransitionProvider.notifier).clear();
        }
      },
    );
  }

  /// Reads the events that end the cover: the start of this navigation, then its fcp, stop, or error.
  /// Events from earlier loads never end it, because the start has to come first.
  void _onHomeTransitionEvent(TabModel tab, GeckoPageEvent e) {
    final t = ref.read(homeTransitionProvider);
    if (t == null || t.tabId != tab.id) return;
    switch (e.type) {
      case 'start':
        ref.read(homeTransitionProvider.notifier).started(e.nav);
      case 'fcp':
      case 'stop':
      case 'error':
        // Only the started navigation's own paint/stop/error ends the
        // cover. Late events from the previous page (before this load's
        // start, or with another nav number) must not reveal its stale
        // frame; the fallback timer still bounds a missing end event.
        if (t.phase == HomeTransitionPhase.loading &&
            (t.nav == null || e.nav == t.nav)) {
          _dismissHomeTransition(t.token);
        }
    }
  }

  void _routeGeckoEvent(
    TabModel tab,
    GeckoPageEvent e, {
    bool secondary = false,
  }) {
    _onHomeTransitionEvent(tab, e);
    final manager = ref.read(webViewManagerProvider);
    switch (e.type) {
      case 'addonInstall':
        unawaited(_installAddonFromLink(tab, e.url ?? ''));
      case 'download':
        final url = e.url ?? '';
        if (url.isEmpty) return;
        // "Add to Firefox" on the store: Oxide installs the add-on instead of saving the file.
        if (AddonService.isStoreInstallLink(url)) {
          unawaited(_installAddonFromLink(tab, url));
          return;
        }
        // Onion tabs are private too, but their downloads go through Tor (see webview_provider).
        if (tab.isPrivate && !tab.isOnion) {
          manager.onDownloadBlocked?.call(tab.id);
        } else {
          manager.onDownloadRequest?.call(tab.id, url, geckoFileNameFor(url));
        }
      case 'longpress':
        manager.onPageContextMenu?.call(tab.id, PageContextTarget.fromEvent(e));
      case 'scroll':
        // Same callback as the old WebView path: the toolbar hides and shows on scroll.
        // Split view: only the primary pane drives the chrome.
        if (!secondary) {
          manager.onScroll?.call(
            tab.id,
            e.y ?? 0,
            e.dy ?? 0,
            e.pinned ?? false,
          );
        }
      case 'loginSubmit':
        // Same callback as the old WebView path: Dart saves or asks, per the Save Passwords setting.
        manager.onLoginSubmit?.call(tab.id, e.url ?? '', e.json ?? '');
      case 'start':
        // Start the timing clock for this load (logged as OxideTiming when the page is ready).
        manager.markNavStart(tab.id);
        // Per-site JavaScript follows the host of each navigation, not the tab (the Shield chip).
        manager.setSiteJavaScript(
          tab.id,
          siteJavaScriptAllowed(
            ref.read(settingsProvider),
            siteHostOf(e.url ?? tab.url),
          ),
        );
        // Split view: desktop/autofill viewport state belongs to the primary pane.
        if (!secondary) _applySiteViewportPolicies(tab, e.url ?? tab.url);
      case 'slow':
        // No GeckoView activity for a while. The load keeps running: it is not reloaded or completed.
        ref.read(browserProvider.notifier).setTabSlow(tab.id, true);
      case 'stop':
        // The page has finished loading: clear the cover and run auto sign-in.
        manager.pageSettled(tab.id);
        // A successful stop clears the Tor retrying card (the onion page
        // loaded behind it and the card stayed on top).
        if (e.ok == true && _loadErrors.containsKey(tab.id)) {
          setState(() => _loadErrors.remove(tab.id));
        }
        // The switcher snapshot after a load is taken once, by WebViewProvider (onPageFinished). It was
        // also taken here, so every load captured the same page twice.
        manager.onPageFinished?.call(tab.id);
      case 'nav_state':
        // Back and forward availability from GeckoView (drives the Back button and gesture).
        manager.onPageState?.call(
          tab.id,
          canGoBack: e.canBack,
          canGoForward: e.canForward,
        );
      case 'navigation':
        // A page asked for a new address through an app link fallback: load it through the request policy.
        if (e.url != null) unawaited(manager.load(tab.id, e.url!));
      case 'containerRoute':
        // A link or redirect in this tab belongs to another container (auto-assign). It opens there.
        if (e.url != null && e.slot != null) {
          final slot = e.slot!;
          ref
              .read(browserProvider.notifier)
              .createTab(
                kind: TabKind.standard,
                containerSlot: slot,
                url: e.url,
              );
          if (mounted) {
            final name = ref.read(settingsProvider).containerNames[slot];
            OxideToast.show(
              context,
              'Opened in ${name.isEmpty ? 'another container' : name}.',
            );
          }
        }
      case 'blocked_scheme':
        // Deep link or app scheme refused.
        if (mounted) OxideToast.show(context, 'Blocked an app link.');
      case 'phishing_warning':
        // Phishing.Database hit: warn, never silently block. Proceed loads
        // through the app path, which bypasses the warning once.
        if (mounted && e.url != null) {
          final url = e.url!;
          showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: OxideColors.surfaceElevated,
              shape: oxideDialogShape,
              icon: const OxideIcon(
                'triangle_alert',
                size: 28,
                color: OxideColors.statusBurn,
              ),
              title: Text(
                'Possible phishing site'.tr,
                style: OxideTypography.screenHeader,
              ),
              content: Text(
                '{0} is on the Phishing.Database list of active phishing domains. It may try to steal your password or payment details.'
                    .trf([Uri.tryParse(url)?.host ?? url]),
                style: OxideTypography.settingSubtitle,
              ),
              actions: [
                dialogActionButton('Proceed anyway', () {
                  Navigator.pop(ctx);
                  unawaited(manager.load(tab.id, url));
                }, danger: true),
                dialogActionButton('Go back', () => Navigator.pop(ctx)),
              ],
            ),
          );
        }
      case 'https_only':
        // Strict HTTPS: a redirect to a plain http address was refused.
        if (mounted) {
          OxideToast.show(
            context,
            'Blocked an insecure page (HTTPS-only is on).',
          );
        }
      case 'onion_location':
        // Ask the user, never open it by itself. Private and onion tabs never ask.
        if (!tab.isPrivate && !tab.isOnion && e.url != null) {
          manager.onOnionLocation?.call(tab.id, e.url!);
        }
      case 'tor_retrying':
        // Native auto-retrying a transient Tor first-load failure: show
        // connecting state, not the error card.
        ref.read(browserProvider.notifier).setTabLoadingProgress(tab.id, 0.15);
        setState(
          () => _loadErrors[tab.id] = _LoadErrorInfo(
            'Tor is connecting to this site. Retrying automatically…',
            e.url ?? tab.url,
            retrying: true,
          ),
        );
      case 'error':
        // Error card. Wording comes from the error category.
        manager.pageSettled(tab.id);
        // A failed page is not loading any more, whatever GeckoView sends after the error.
        ref.read(browserProvider.notifier).setTabLoadingProgress(tab.id, 1.0);
        final failedUrl = e.url ?? tab.url;
        // A .onion address in a standard tab is not routed through Tor, so it fails. Say why.
        final onionHere = !tab.isOnion && isOnionUrl(failedUrl);
        setState(
          () => _loadErrors[tab.id] = _LoadErrorInfo(
            onionHere
                ? onionInStandardTabMessage()
                : geckoErrorMessage(
                    e.category,
                    onion: isOnionUrl(failedUrl),
                    tor: tab.isOnion,
                  ),
            failedUrl,
            // Tor tabs show the short code under the message. Standard and private tabs show none.
            code: tab.isOnion ? torErrorCaption(e.code ?? e.category) : null,
            offline: e.category == 'offline',
          ),
        );
        // A DNS/network failure may just mean the phone is offline (the
        // common case when the app opens with no connection): check the
        // network state before the card blames the site. A .onion address
        // in a standard tab keeps its own notice either way.
        if (e.category == 'offline') _ensureOfflineWatch();
        if (!onionHere && loadErrorMayBeOffline(e.category)) {
          unawaited(
            _markOfflineIfNoConnection(tab.id, failedUrl, tor: tab.isOnion),
          );
        }
      case 'fullscreen':
        // Split view: a secondary fullscreen request does not hide the chrome
        // (and both panes) out from under the primary tab.
        if (!secondary) _setFullscreen(e.fullscreen == true);
      default:
        // start, url, stop: handled by onUpdate.
        break;
    }
  }

  /// The page for [tab], or both live panes in split view. An onion tab gets the Tor Connecting
  /// card over it until Tor is connected.
  Widget _buildWebOrMockContent(TabModel tab, SplitViewState? split) {
    Widget page = _buildPageContent(tab);
    if (split != null) {
      final browser = ref.watch(browserProvider);
      TabModel? secondary;
      for (final t in browser.tabs) {
        if (t.id == split.secondaryId) secondary = t;
      }
      if (secondary != null) {
        final secondaryTab = secondary;
        page = SplitViewPanes(
          primaryTab: tab,
          secondaryTab: secondaryTab,
          primary: page,
          secondary: _buildPageContent(secondaryTab, pane: 'secondary'),
          ratio: split.ratio,
          onRatioChanged: (r) =>
              ref.read(splitViewProvider.notifier).setRatio(r),
          onFocusSecondary: () => _focusSplitSecondary(split),
          onCloseSplit: _closeSplit,
        );
      }
    }
    if (!tab.isOnion) return page;
    final tor = ref.watch(torProvider);
    // Always a Stack for onion tabs, so the page keeps its place in the tree and does not reload when the card goes.
    final showCard =
        tor.phase == TorPhase.off || tor.phase == TorPhase.starting;
    return Stack(
      children: [
        page,
        if (showCard)
          Positioned.fill(
            child: TorConnectingOverlay(
              percent: tor.bootstrap,
              summary: tor.summary,
              status: tor,
              onCancel: () =>
                  ref.read(browserProvider.notifier).closeTab(tab.id),
              onConfigureBridges: () => Navigator.of(context).push(
                OxidePageRoute<void>(
                  builder: (_) => const TorBridgeSettingsPage(),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildPageContent(TabModel tab, {String pane = 'primary'}) {
    // While Home covers this page (parked) the GeckoPage stays mounted, so its platform view and session are
    // not torn down on Home and rebuilt on the next address. Home is drawn above it.
    if (tab.url != 'oxide://newtab' || widget.parked) {
      final manager = ref.read(webViewManagerProvider);
      manager.ensureTab(tab);
      // The tab's page (GeckoView, the only engine since).
      final Widget page = GeckoPage(
        tabId: tab.id,
        pane: pane,
        initialUrl: manager.startUrlFor(tab),
        // A parked page (Home is showing) sends no changes.
        onUpdate: (u) {
          if (widget.parked) return;
          ref
              .read(browserProvider.notifier)
              .updateTabFromWebView(
                tab.id,
                url: u.url,
                title: u.title,
                isLoading: u.isLoading,
                progress: u.progress,
              );
        },
        onEvent: (e) {
          if (!widget.parked) {
            _routeGeckoEvent(tab, e, secondary: pane == 'secondary');
          }
        },
        textZoomPercent: (ref.read(settingsProvider).textScale * 100)
            .round()
            .clamp(50, 300),
        isTor: tab.isOnion,
        isPrivate: tab.kind == TabKind.privateTab,
        containerSlot: tab.containerSlot,
        routable: tab.kind == TabKind.standard,
        // GeckoPage applies the global zoom itself; record it so the
        // per-site override check does not think a stale zoom is applied.
        onZoomApplied: pane == 'primary'
            ? (pct) => _appliedZoomPct = pct
            : null,
        onCreated: () => manager.onViewCreated(tab.id),
        onActivated: pane == 'primary' ? _endHandoff : null,
        onDisposed: () => manager.onViewDisposed(tab.id),
      );
      // The page is shown at once. No cover waits for a first paint; the 2 dp top bar
      // shows the loading progress.
      final Widget web = page;
      final err = _loadErrors[tab.id];
      // A slow load is not a failed one. The page keeps loading, and Stop and Retry are offered.
      if (err == null) {
        return tab.isSlow ? _withSlowBanner(web, tab, manager) : web;
      }
      return Stack(
        children: [
          web,
          Positioned.fill(
            child: LoadErrorCard(
              message: err.message,
              url: err.url,
              code: err.code,
              offline: err.offline,
              retrying: err.retrying,
              onRetry: () => unawaited(_retryLoadError(tab, err, manager)),
              // Local surfaces that work offline. Home acts on the active
              // tab, so it is only offered there (not a split secondary).
              onOpenHome: ref.read(browserProvider).activeTab?.id == tab.id
                  ? () {
                      setState(() => _loadErrors.remove(tab.id));
                      goHomeActiveTab(ref);
                    }
                  : null,
              onOpenReadingList: () => Navigator.of(context).push(
                OxidePageRoute(
                  builder: (_) => const HistoryBookmarksScreen(initialTab: 2),
                ),
              ),
              onOpenDownloads: _openDownloads,
              onOpenTorTab: _canOpenInTorTab(tab, err.url)
                  ? () => ref
                        .read(browserProvider.notifier)
                        .createTab(kind: TabKind.onion, url: err.url)
                  : null,
            ),
          ),
        ],
      );
    }
    return widget.parked ? const SizedBox.shrink() : _buildMockWebContent(tab);
  }

  /// No activity for a while. The page keeps loading (nothing is reloaded or completed on a timer).
  /// Stop ends the load; Retry reloads it. Both are the user's choice.
  Widget _withSlowBanner(Widget web, TabModel tab, WebViewManager manager) {
    return Stack(
      children: [
        web,
        Positioned(
          left: 12,
          right: 12,
          top: 8,
          child: Material(
            key: const ValueKey('slow-banner'),
            color: const Color(0xEE202024),
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
              child: Row(
                children: [
                  // "Slow connection" card. Onion tabs can also build a new Tor circuit.
                  Expanded(
                    child: Text(
                      tab.isOnion
                          ? 'Slow connection. Retry, or try a new Tor connection.'
                          : 'Slow connection. Retry the page.',
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('slow-stop'),
                    onPressed: () => manager.stop(tab.id),
                    child: Text('Stop'.tr),
                  ),
                  if (tab.isOnion)
                    TextButton(
                      key: const ValueKey('slow-new-circuit'),
                      onPressed: () async {
                        await ref.read(torProvider.notifier).newCircuit();
                        await manager.reload(tab.id);
                        if (mounted) {
                          OxideToast.show(
                            context,
                            'New Tor connection requested',
                          );
                        }
                      },
                      child: Text('New circuit'.tr),
                    ),
                  TextButton(
                    key: const ValueKey('slow-retry'),
                    onPressed: () => manager.reload(tab.id),
                    child: Text('Retry'.tr),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Error card: offers a Tor tab for a plain web address, never for a Tor tab itself.
  bool _canOpenInTorTab(TabModel tab, String url) {
    if (tab.kind == TabKind.onion) return false;
    final uri = Uri.tryParse(url);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  /// If the phone has no internet connection, turns the error card for
  /// [tabId]/[url] into the offline card. Unknown state (null) changes
  /// nothing, and a card that was replaced or cleared meanwhile (the user
  /// navigated or retried) is left alone.
  Future<void> _markOfflineIfNoConnection(
    String tabId,
    String url, {
    required bool tor,
  }) async {
    if (await networkOnline() != false || !mounted) return;
    final current = _loadErrors[tabId];
    if (current == null || current.url != url || current.offline) return;
    _ensureOfflineWatch();
    setState(
      () => _loadErrors[tabId] = _LoadErrorInfo(
        offlineLoadMessage(tor: tor),
        url,
        code: current.code,
        offline: true,
      ),
    );
  }

  /// While an offline card is showing, check for the connection coming
  /// back and reload automatically — no tap needed. Polling only runs
  /// while an offline card exists.
  void _ensureOfflineWatch() {
    _offlineRetryTimer ??= Timer.periodic(const Duration(seconds: 4), (
      _,
    ) async {
      if (!mounted || !_loadErrors.values.any((e) => e.offline)) {
        _offlineRetryTimer?.cancel();
        _offlineRetryTimer = null;
        return;
      }
      if (await networkOnline() != true || !mounted) return;
      final ids = _loadErrors.entries
          .where((e) => e.value.offline)
          .map((e) => e.key)
          .toList();
      if (ids.isEmpty) return;
      setState(() => ids.forEach(_loadErrors.remove));
      final manager = ref.read(webViewManagerProvider);
      for (final id in ids) {
        unawaited(manager.reload(id));
      }
      OxideToast.show(context, 'Back online. Reloading…');
    });
  }

  /// Try again on the error card. While still offline the card stays (no
  /// blank page, no blind reload) and says so; once a connection is back
  /// (or its state is unknown) the page reloads as before.
  Future<void> _retryLoadError(
    TabModel tab,
    _LoadErrorInfo err,
    WebViewManager manager,
  ) async {
    if (err.offline && await networkOnline() == false) {
      if (mounted) {
        OxideToast.show(context, 'Still offline. Reconnect, then try again.');
      }
      return;
    }
    if (!mounted) return;
    // Only clear the card this tap belonged to; a newer error stays.
    if (_loadErrors[tab.id]?.url == err.url) {
      setState(() => _loadErrors.remove(tab.id));
    }
    manager.reload(tab.id);
  }

  Widget _buildMockWebContent(TabModel tab) {
    final host = tab.displayHost.replaceFirst('www.', '');
    final isOxide = host.contains('oxidebrowser');
    final isDdg = host.contains('duckduckgo');
    final isGithub = host.contains('github');

    return NotificationListener<ScrollNotification>(
      onNotification: (_) => false,
      child: SingleChildScrollView(
        controller: _scrollController,
        padding: const EdgeInsets.only(bottom: 120),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Mock page chrome / hero
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [tab.thumbColorA, OxideColors.bgCanvas],
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                ),
              ),
              padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: OxideColors.surfaceCard.withValues(alpha: 0.8),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: OxideColors.borderSubtle),
                        ),
                        child: TabIcon(
                          tab: tab,
                          color: OxideColors.accentPrimary,
                          size: 18,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              host,
                              style: TextStyle(
                                fontFamily: OxideTypography.ui,
                                fontSize: 12,
                                color: OxideColors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _desktopSite
                                  ? 'Desktop site requested'
                                  : 'Mobile site',
                              style: TextStyle(
                                fontFamily: OxideTypography.ui,
                                fontSize: 10,
                                color: _desktopSite
                                    ? OxideColors.accentPrimary
                                    : OxideColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (tab.kind == TabKind.onion)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: OxideColors.statusOnionBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            'ONION'.tr,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              color: OxideColors.statusOnion,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Text(
                    tab.title,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                      color: OxideColors.textPrimary,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _subtitleForHost(host),
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 15,
                      height: 1.6,
                      color: OxideColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      _mockTag(isOxide ? 'Private by default' : 'Encrypted'),
                      const SizedBox(width: 8),
                      _mockTag(isDdg ? 'No tracking' : 'Tracker-free'),
                    ],
                  ),
                ],
              ),
            ),

            if (isDdg)
              _buildDdgMock()
            else if (isGithub)
              _buildGithubMock()
            else
              _buildArticleMock(tab),

            const SizedBox(height: 28),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'MORE FROM THE WEB'.tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.1,
                      color: OxideColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 12),
                  _linkCard(
                    'oxidebrowser.org',
                    'Oxide Browser — Pure Privacy',
                    'https://oxidebrowser.org/features',
                  ),
                  const SizedBox(height: 10),
                  _linkCard(
                    'wikipedia.org',
                    'Privacy browser — Wikipedia',
                    'https://en.wikipedia.org/wiki/Privacy-focused_browser',
                  ),
                  const SizedBox(height: 10),
                  _linkCard(
                    'duckduckgo.com',
                    'DuckDuckGo — Privacy, simplified.',
                    'https://duckduckgo.com/',
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mockTag(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: OxideColors.accentTint,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: OxideColors.accentPrimary.withValues(alpha: 0.35),
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: OxideColors.accentPrimary,
        ),
      ),
    );
  }

  Widget _buildArticleMock(TabModel tab) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _mockParagraph(1.0),
          const SizedBox(height: 14),
          _mockParagraph(0.92),
          const SizedBox(height: 18),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: OxideColors.surfaceCard,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: OxideColors.borderSubtle),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                OxideIcon(
                  'oxide_shield',
                  size: 20,
                  color: OxideColors.accentPrimary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Protected by Oxide Shields'.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: OxideColors.textPrimary,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Trackers and cross-site scripts on this page were blocked automatically.'
                            .tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 12,
                          height: 1.5,
                          color: OxideColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _mockParagraph(0.85),
          const SizedBox(height: 14),
          _mockParagraph(0.96),
          const SizedBox(height: 14),
          _mockParagraph(0.6),
        ],
      ),
    );
  }

  Widget _buildDdgMock() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            decoration: BoxDecoration(
              color: OxideColors.surfaceCard,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: OxideColors.borderSubtle),
            ),
            child: Row(
              children: [
                OxideIcon('search', color: OxideColors.textSecondary, size: 20),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Search the web without being tracked'.tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 14,
                      color: OxideColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _mockParagraph(0.95),
          const SizedBox(height: 14),
          _mockParagraph(0.7),
        ],
      ),
    );
  }

  Widget _buildGithubMock() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: OxideColors.surfaceCard,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: OxideColors.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'oxide-browser / oxide'.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 13,
                    color: OxideColors.accentPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                SizedBox(height: 8),
                Text(
                  'A private Android browser that tracks nothing and saves as little as possible.'
                      .tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 13,
                    height: 1.5,
                    color: OxideColors.textSecondary,
                  ),
                ),
                SizedBox(height: 12),
                Row(
                  children: [
                    OxideIcon(
                      'star_small',
                      size: 14,
                      color: OxideColors.textMuted,
                    ),
                    SizedBox(width: 4),
                    Text(
                      '12.4k',
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 11,
                        color: OxideColors.textMuted,
                      ),
                    ),
                    SizedBox(width: 14),
                    OxideIcon(
                      'git_fork',
                      size: 14,
                      color: OxideColors.textMuted,
                    ),
                    SizedBox(width: 4),
                    Text(
                      '842',
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 11,
                        color: OxideColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _mockParagraph(0.88),
          const SizedBox(height: 12),
          _mockParagraph(0.75),
        ],
      ),
    );
  }

  Widget _mockParagraph(double widthFactor) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (int i = 0; i < 3; i++) ...[
          FractionallySizedBox(
            widthFactor: i == 2 ? widthFactor : 1.0,
            child: Container(
              height: 10,
              decoration: BoxDecoration(
                color: const Color(0xFF2A2A2F),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _linkCard(String host, String title, String url) {
    return InkWell(
      onTap: () =>
          ref.read(browserProvider.notifier).navigateTab(widget.tab.id, url),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: OxideColors.surfaceCard,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: OxideColors.borderSubtle),
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: OxideColors.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
              ),
              child: OxideIcon(
                'globe',
                color: OxideColors.textSecondary,
                size: 18,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    host,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 10,
                      color: OxideColors.textMuted,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    title.tr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: OxideColors.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
            OxideIcon('arrow_up_right', size: 16, color: OxideColors.textMuted),
          ],
        ),
      ),
    );
  }

  Widget _buildReaderMode(TabModel tab) {
    return ReaderView(
      article: _readerArticle,
      loading: _readerLoading,
      fallbackTitle: tab.title,
      fallbackHost: tab.displayHost,
      prefs: _readerPrefs,
      scrollController: _scrollController,
      onPrefsChanged: (p) {
        setState(() => _readerPrefs = p);
        p.save();
      },
      onBackToPage: () => setState(() => _readerMode = false),
      // Site-declared AMP/print/feed or library link: same tab, same
      // kind, so a Private/Tor article never leaves its mode.
      onOpenUrl: (url) {
        setState(() => _readerMode = false);
        ref.read(browserProvider.notifier).navigateTab(tab.id, url);
      },
      // Fresh free preview where the site allows one. Standard tabs
      // only: clearing data from Private/Tor would touch the shared
      // store those modes must not write to.
      onClearSiteData: tab.kind == TabKind.standard
          ? () => _confirmClearSiteData(tab)
          : null,
    );
  }

  Future<void> _confirmClearSiteData(TabModel tab) async {
    final host = Uri.tryParse(tab.url)?.host ?? '';
    if (host.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        title: Text(
          'Clear site data'.tr,
          style: TextStyle(color: OxideColors.textPrimary),
        ),
        content: Text(
          'Cookies and saved data for {0} will be cleared and the page '
                  'will reload. You will be signed out of this site. '
                  'Some sites then show a fresh free preview.'
              .trf([host]),
          style: TextStyle(color: OxideColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Clear'.tr),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final domain = autoShredEntry(host) ?? host;
    await PlatformService.instance.clearSiteData(domain);
    await PlatformService.instance.clearSiteCookies(host);
    if (!mounted) return;
    setState(() => _readerMode = false);
    await ref.read(webViewManagerProvider).reload(tab.id);
    if (mounted) {
      OxideToast.show(context, 'Site data for {0} cleared.'.trf([host]));
    }
  }

  /// Translated pages by tab, so the bar/menu can offer "Show original"
  /// without asking the user to pick a language again.
  final _translatedTabs = <String, _TranslatedPageState>{};

  String _preferredTranslateTarget(SettingsState settings) =>
      preferredTranslateLanguage(
        preferred: settings.translateTargetLanguage,
        deviceLocales: WidgetsBinding.instance.platformDispatcher.locales.map(
          (locale) => locale.toLanguageTag(),
        ),
      );

  bool _isTranslateWebPage(TabModel tab) {
    final uri = Uri.tryParse(tab.url);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  String _translateDismissKey(TabModel tab, String source, String target) =>
      '${tab.id}|${_urlWithoutFragment(tab.url)}|$source>$target';

  /// Schedules local language detection once per loaded standard page.
  /// Google Translate must be enabled (on by default); private/Tor tabs
  /// are never checked, and detection sends nothing to Google.
  void _scheduleTranslateOfferCheck(
    TabModel tab,
    SettingsState settings, {
    required bool hideChrome,
  }) {
    if (hideChrome || widget.parked || _readerMode || _translateBusy) return;
    if (!settings.googleTranslateEnabled ||
        tab.isPrivate ||
        tab.kind != TabKind.standard ||
        !_isTranslateWebPage(tab) ||
        tab.isLoading) {
      return;
    }
    final target = _preferredTranslateTarget(settings);
    final translated = _translatedTabs[tab.id];
    if (translated != null &&
        _urlWithoutFragment(translated.url) == _urlWithoutFragment(tab.url)) {
      return;
    }
    final key =
        '${tab.id}|${_urlWithoutFragment(tab.url)}|${settings.translateTargetLanguage}|$target';
    if (_translateCheckKey == key) return;
    _translateCheckKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Let late page text settle; navigation changes the key and cancels.
      await Future<void>.delayed(const Duration(milliseconds: 700));
      if (!mounted || _translateCheckKey != key) return;
      await _checkTranslateOffer(tab, key, target);
    });
  }

  Future<void> _checkTranslateOffer(
    TabModel tab,
    String key,
    String target,
  ) async {
    final res = await GeckoPageChannel.detectPageLanguage(tab.id);
    if (!mounted || _translateCheckKey != key || res['ok'] != true) return;
    final settings = ref.read(settingsProvider);
    final current = ref
        .read(browserProvider)
        .tabs
        .where((t) => t.id == tab.id)
        .firstOrNull;
    if (current == null ||
        current.isPrivate ||
        current.kind != TabKind.standard ||
        _urlWithoutFragment(current.url) != _urlWithoutFragment(tab.url) ||
        widget.parked) {
      return;
    }
    final source = normalizeTranslateLanguage(res['lang'] as String?);
    final confidence = (res['confidence'] as num?)?.toDouble() ?? 0;
    final dismissKey = _translateDismissKey(current, source, target);
    if (!shouldOfferGoogleTranslation(
      enabled: settings.googleTranslateEnabled,
      isPrivate: current.isPrivate,
      isWebPage: _isTranslateWebPage(current),
      alreadyTranslated: _translatedTabs.containsKey(current.id),
      dismissed: _translateDismissed.contains(dismissKey),
      pageLanguage: source,
      targetLanguage: target,
      confidence: confidence,
    )) {
      if (_translateOffer?.tabId == current.id) {
        setState(() => _translateOffer = null);
      }
      return;
    }
    setState(() {
      _translateOffer = _TranslateOfferState(
        tabId: current.id,
        url: current.url,
        source: source,
        target: target,
      );
    });
  }

  Widget? _translateBarFor(
    TabModel tab,
    SettingsState settings, {
    required bool hideChrome,
  }) {
    if (hideChrome || widget.parked || _readerMode || _omniboxExpanded) {
      return null;
    }
    if (!settings.googleTranslateEnabled ||
        tab.isPrivate ||
        tab.kind != TabKind.standard ||
        !_isTranslateWebPage(tab)) {
      return null;
    }
    final translated = _translatedTabs[tab.id];
    if (translated != null &&
        _urlWithoutFragment(translated.url) == _urlWithoutFragment(tab.url)) {
      final hideKey = _translateDismissKey(
        tab,
        translated.source,
        translated.target,
      );
      if (_translateBarHidden.contains(hideKey)) return null;
      return TranslateOfferBar(
        sourceLanguageName: translateLanguageName(translated.source),
        targetLanguageName: translateLanguageName(translated.target),
        translated: true,
        busy: _translateBusy,
        onTranslate: () {},
        onShowOriginal: () => unawaited(_restoreTranslatedPage(tab)),
        onDismiss: () => setState(() => _translateBarHidden.add(hideKey)),
      );
    }
    final offer = _translateOffer;
    if (offer == null ||
        offer.tabId != tab.id ||
        _urlWithoutFragment(offer.url) != _urlWithoutFragment(tab.url)) {
      return null;
    }
    return TranslateOfferBar(
      sourceLanguageName: translateLanguageName(offer.source),
      targetLanguageName: translateLanguageName(offer.target),
      translated: false,
      busy: _translateBusy,
      onTranslate: () => unawaited(
        _runGoogleTranslation(tab, source: offer.source, target: offer.target),
      ),
      onShowOriginal: () {},
      onDismiss: () {
        setState(() {
          _translateDismissed.add(
            _translateDismissKey(tab, offer.source, offer.target),
          );
          _translateOffer = null;
        });
      },
    );
  }

  /// Menu entry. With Google Translate enabled this is one tap, exactly
  /// like Chrome/Brave: auto-detect the page and translate into the
  /// preferred/device language. Tapping again shows the original. With
  /// Google off (or in private/Tor, where Google is never offered), the
  /// offline Bergamot direction picker is used instead.
  Future<void> _translatePage(dynamic tab) async {
    final settings = ref.read(settingsProvider);
    final TabModel tabModel = tab;
    final googleAllowed =
        settings.googleTranslateEnabled &&
        !(tab.isPrivate as bool) &&
        tabModel.kind == TabKind.standard &&
        !tabModel.isOnion &&
        !isOnionUrl(tabModel.url) &&
        _isTranslateWebPage(tabModel);
    if (googleAllowed) {
      if (_translatedTabs.containsKey(tab.id as String)) {
        await _restoreTranslatedPage(tab as TabModel);
        return;
      }
      final offer = _translateOffer;
      await _runGoogleTranslation(
        tab as TabModel,
        source: offer?.tabId == tab.id ? offer!.source : 'auto',
        target: _preferredTranslateTarget(settings),
      );
      return;
    }
    await _translatePageOffline(tab);
  }

  Future<void> _runGoogleTranslation(
    TabModel tab, {
    required String source,
    required String target,
  }) async {
    final settings = ref.read(settingsProvider);
    if (!settings.googleTranslateEnabled || tab.isPrivate || _translateBusy) {
      return;
    }
    final knownSource = normalizeTranslateLanguage(source);
    setState(() {
      _translateBusy = true;
      _translateOffer = _TranslateOfferState(
        tabId: tab.id,
        url: tab.url,
        source: knownSource.isEmpty ? 'auto' : knownSource,
        target: target,
      );
    });
    // Race guard, immediately before page text is sent to Google:
    // the passed-in tab may be stale (the offer/menu was built for an
    // earlier state), so re-resolve the CURRENT tab and re-verify it
    // is still the same standard, non-private, non-onion web page
    // with Google Translate still enabled. Nothing asynchronous runs
    // between this check and the translatePage call below, so the
    // verified tab cannot change in between.
    final currentTab = ref
        .read(browserProvider)
        .tabs
        .where((t) => t.id == tab.id)
        .firstOrNull;
    if (!ref.read(settingsProvider).googleTranslateEnabled ||
        currentTab == null ||
        currentTab.kind != TabKind.standard ||
        currentTab.isPrivate ||
        currentTab.isOnion ||
        isOnionUrl(currentTab.url) ||
        !_isTranslateWebPage(currentTab) ||
        _urlWithoutFragment(currentTab.url) != _urlWithoutFragment(tab.url)) {
      if (mounted) {
        setState(() {
          _translateBusy = false;
          _translateOffer = null;
        });
      }
      return;
    }
    final res = await GeckoPageChannel.translatePage(
      currentTab.id,
      from: 'auto',
      to: target,
      packsRoot: BergamotModelManager().rootPath,
      engine: 'google',
    );
    if (!mounted) return;
    setState(() => _translateBusy = false);
    final current = ref
        .read(browserProvider)
        .tabs
        .where((t) => t.id == tab.id)
        .firstOrNull;
    if (current == null ||
        _urlWithoutFragment(current.url) != _urlWithoutFragment(tab.url)) {
      return;
    }
    if (res['ok'] == true) {
      final detected = normalizeTranslateLanguage(res['from'] as String?);
      final effectiveSource = detected.isNotEmpty ? detected : knownSource;
      setState(() {
        _translatedTabs[tab.id] = _TranslatedPageState(
          url: tab.url,
          source: effectiveSource,
          target: target,
          engine: 'google',
        );
        _translateOffer = null;
        _translateBarHidden.remove(
          _translateDismissKey(tab, effectiveSource, target),
        );
      });
      OxideToast.show(
        context,
        'Translated ${translateLanguageName(effectiveSource)} → '
        '${translateLanguageName(target)} with Google.',
      );
    } else {
      final error = res['error'] as String?;
      if (error == 'same_language') {
        setState(() {
          if (knownSource.isNotEmpty) {
            _translateDismissed.add(
              _translateDismissKey(tab, knownSource, target),
            );
          }
          _translateOffer = null;
        });
      }
      OxideToast.show(context, _translateErrorText(error));
    }
  }

  Future<void> _restoreTranslatedPage(TabModel tab) async {
    if (_translateBusy) return;
    final translated = _translatedTabs[tab.id];
    setState(() => _translateBusy = true);
    final res = await GeckoPageChannel.restoreOriginal(tab.id);
    if (!mounted) return;
    setState(() => _translateBusy = false);
    if (res['ok'] == true) {
      setState(() {
        _translatedTabs.remove(tab.id);
        if (translated != null && translated.engine == 'google') {
          _translateOffer = _TranslateOfferState(
            tabId: tab.id,
            url: tab.url,
            source: translated.source,
            target: translated.target,
          );
        }
      });
      OxideToast.show(context, 'Showing original page.');
    } else {
      OxideToast.show(context, 'Could not restore the original text.');
    }
  }

  /// Offline Bergamot picker. Page text never leaves the phone: the
  /// bundled WASM engine translates in the oxide_translate extension
  /// with the user's downloaded packs.
  Future<void> _translatePageOffline(dynamic tab) async {
    final manager = BergamotModelManager();
    final installed = await manager.installed();
    if (!mounted) return;
    // Directions the user can actually run: every installed pack, plus
    // auto-detect into English when any *-en pack is present.
    final directions = <(String, String, String)>[
      if (installed.any((pair) => pair.endsWith('-en')))
        ('auto', 'en', 'Auto-detect → English'.tr),
      // Packs are English-anchored; split on the English side so codes
      // like zh-Hans survive (en-zh-Hans, zh-Hans-en).
      for (final pair in installed.toList()..sort())
        if (pair.startsWith('en-'))
          (
            'en',
            pair.substring(3),
            'English → {0}'.trf([bergamotLanguageName(pair.substring(3)).tr]),
          )
        else if (pair.endsWith('-en'))
          (
            pair.substring(0, pair.length - 3),
            'en',
            '{0} → English'.trf([
              bergamotLanguageName(pair.substring(0, pair.length - 3)).tr,
            ]),
          ),
    ];
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text('Translate page'.tr, style: OxideTypography.screenHeader),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                installed.isEmpty
                    ? 'Offline translation uses downloadable language packs (22–37 MB per direction). No pack is downloaded yet. Pages are translated on this phone and never sent to a server.'
                          .tr
                    : 'Translated on this phone. Page text is never sent to a server.'
                          .tr,
                style: OxideTypography.settingSubtitle,
              ),
              if (_translatedTabs.containsKey(tab.id as String))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: OxideIcon(
                    'languages',
                    size: 20,
                    color: OxideColors.textSecondary,
                  ),
                  title: Text(
                    'Show original'.tr,
                    style: OxideTypography.settingTitle,
                  ),
                  onTap: () => Navigator.pop(ctx, 'restore'),
                ),
              for (final (from, to, label) in directions)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: OxideIcon(
                    'languages',
                    size: 20,
                    color: OxideColors.textSecondary,
                  ),
                  title: Text(label, style: OxideTypography.settingTitle),
                  trailing: OxideIcon(
                    'chevron_right',
                    size: 20,
                    color: OxideColors.textMuted,
                  ),
                  onTap: () => Navigator.pop(ctx, '$from>$to'),
                ),
            ],
          ),
        ),
        actions: [
          dialogCancelButton(ctx),
          dialogActionButton(
            'Language packs',
            () => Navigator.pop(ctx, 'packs'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'packs') {
      await Navigator.of(
        context,
      ).push(OxidePageRoute(builder: (_) => const TranslationSettingsScreen()));
      return;
    }
    if (choice == 'restore') {
      await _restoreTranslatedPage(tab as TabModel);
      return;
    }
    final parts = choice.split('>');
    // Progress indicator: large pages can take a while (Bergamot pack
    // streaming + WASM); never leave the user guessing.
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: oxideDialogShape,
        title: Text('Translating…'.tr, style: OxideTypography.screenHeader),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(color: OxideColors.accentPrimary),
            const SizedBox(height: 12),
            Text(
              'Translating on this phone…'.tr,
              style: OxideTypography.settingSubtitle,
            ),
          ],
        ),
      ),
    );
    final res = await GeckoPageChannel.translatePage(
      tab.id as String,
      from: parts[0],
      to: parts[1],
      packsRoot: manager.rootPath,
      engine: 'bergamot',
    );
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop(); // progress dialog
    if (res['ok'] == true) {
      final from = res['from'] as String? ?? parts[0];
      setState(() {
        _translatedTabs[tab.id as String] = _TranslatedPageState(
          url: tab.url as String,
          source: normalizeTranslateLanguage(from),
          target: parts[1],
          engine: 'bergamot',
        );
      });
      OxideToast.show(
        context,
        'Translated {0} → {1} on this phone. Translate page → Show original to undo.'
            .trf([
              bergamotLanguageName(from).tr,
              bergamotLanguageName(parts[1]).tr,
            ]),
      );
    } else {
      OxideToast.show(context, _translateErrorText(res['error'] as String?));
    }
  }

  String _translateErrorText(String? error) {
    final e = error ?? '';
    if (e.startsWith('missing_pack:')) {
      final pair = e.substring('missing_pack:'.length);
      return 'Download the {0} language pack first (Translate page → Language packs).'
          .trf([pair]);
    }
    return switch (e) {
      'unknown_source_language' =>
        "Could not detect this page's language. Pick a direction instead of Auto-detect."
            .tr,
      'same_language' => 'This page is already in that language.'.tr,
      'no_text' => 'No readable text found on this page.'.tr,
      'pack_corrupt' || 'pack_stream_failed' =>
        'A language pack is damaged. Delete and download it again.'.tr,
      'timeout' => 'Translation timed out. Try again.'.tr,
      _ when e.startsWith('google_') =>
        'Google Translate could not be reached. Check your connection, or turn Google Translate off to use offline language packs.'
            .tr,
      'superseded' => 'Translation cancelled.'.tr,
      _ => 'Translation failed. Try again.'.tr,
    };
  }

  /// Save to Reading List with an offline copy: the URL/title save lands
  /// at once, then Reader extraction attaches the article text so the
  /// item opens offline from the Reading tab. Extraction is best-effort
  /// a page with no article still saves as a plain link. Never called
  /// for private/onion tabs (the menu entry is hidden there, and
  /// DataStore refuses onion URLs regardless).
  Future<void> _saveToReadingList(TabModel tab) async {
    if (tab.isPrivate || !ReadingItem.isSaveableUrl(tab.url)) return;
    final url = tab.url;
    // Already extracted for this page in Reader Mode: attach instantly.
    final ready = (_readerMode && widget.tab.id == tab.id)
        ? _readerArticle?.encode(maxChars: ReadingItem.maxArticleChars)
        : null;
    final saved = await DataStore.addReadingItem(
      url: url,
      title: tab.title,
      articleJson: ready,
    );
    if (!mounted) return;
    OxideToast.show(
      context,
      saved
          ? (ready != null
                ? 'Saved to Reading List for offline reading.'
                : 'Saved to Reading List.')
          : 'Already in your Reading List.',
    );
    if (ready != null) return;
    // Extract in the background (one retry, as in Reader Mode, for a
    // reader port that reconnects late) and attach to the saved item.
    var r = await ref.read(webViewManagerProvider).extractReader(tab.id);
    if (r?['json'] == null && mounted) {
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (!mounted) return;
      r = await ref.read(webViewManagerProvider).extractReader(tab.id);
    }
    if (!mounted) return;
    // The tab moved on while extracting: the article would not be the
    // saved page's, so drop it rather than attach the wrong text.
    final current = ref
        .read(browserProvider)
        .tabs
        .where((t) => t.id == tab.id)
        .firstOrNull;
    if (current == null ||
        _urlWithoutFragment(current.url) != _urlWithoutFragment(url)) {
      return;
    }
    final json = r?['json'];
    final article = json is String ? ReaderArticle.fromJson(json) : null;
    if (article == null) return;
    final chars = article.blocks.fold<int>(0, (n, b) => n + b.text.length);
    if (chars < 50) return; // nav junk, not an article worth storing
    final encoded = article.encode(maxChars: ReadingItem.maxArticleChars);
    if (encoded == null) return;
    final attached = await DataStore.attachReadingArticle(url, encoded);
    if (attached && mounted) {
      OxideToast.show(context, 'Offline copy saved to Reading List.');
    }
  }

  Future<void> _toggleReader() async {
    if (_readerMode) {
      _readerSeq++; // Drop any extraction still in flight.
      setState(() => _readerMode = false);
      return;
    }
    if (widget.tab.url == 'oxide://newtab') {
      OxideToast.show(
        context,
        'Open a page first. Reader Mode needs an article.',
      );
      return;
    }
    final tabId = widget.tab.id;
    final url = widget.tab.url;
    final seq = ++_readerSeq;
    setState(() {
      _readerMode = true;
      _readerLoading = true;
      _readerArticle = null;
    });
    var r = await ref.read(webViewManagerProvider).extractReader(tabId);
    if (r?['json'] == null && mounted && seq == _readerSeq) {
      // The reader port can be stale right after a reload/desktop toggle;
      // one retry after the new document's content script reconnects.
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (mounted && seq == _readerSeq && _readerMode) {
        r = await ref.read(webViewManagerProvider).extractReader(tabId);
      }
    }
    // Navigation during extraction (even back to the same URL) drops
    // the stale article instead of showing it over the new page.
    if (!mounted ||
        seq != _readerSeq ||
        !_readerMode ||
        widget.tab.id != tabId ||
        _urlWithoutFragment(widget.tab.url) != _urlWithoutFragment(url)) {
      return;
    }
    final json = r?['json'];
    var article = json is String ? ReaderArticle.fromJson(json) : null;
    if (article == null) {
      // Fallback: the reader content-script port does not always connect
      // (seen on GeckoView 162); the logins port's fixed readText action
      // returns the page text, split into paragraph blocks here.
      final text = await ref
          .read(webViewManagerProvider)
          .runPageAction(tabId, 'readText');
      if (!mounted || seq != _readerSeq || !_readerMode) return;
      if (text != null && text.trim().length >= 600) {
        // Raw page text includes overlay copy; drop gate CTAs the
        // same way extraction does (see readerFallbackBlocks).
        final fallback = readerFallbackBlocks(text);
        if (fallback.blocks.length >= 3) {
          article = ReaderArticle(
            title: widget.tab.title,
            byline: '',
            host: Uri.tryParse(url)?.host ?? '',
            blocks: fallback.blocks,
            gated: fallback.gated,
          );
        }
      }
    }
    if (!mounted || seq != _readerSeq) return;
    setState(() {
      _readerLoading = false;
      _readerArticle = article;
    });
  }

  /// Long-press menu for the page: links, images, or both. Haptic on open.
  /// A link on its own gets the Peek card (title/domain/shield, Open /
  /// Open in split / Save / Copy clean, same-kind rules, no prefetch);
  /// link+image and media keep the full sheet with their extra actions.
  void _showPageContext(PageContextTarget target) {
    // Plain text / empty page area: no sheet (GeckoView selection owns it).
    if (!target.hasActions) return;
    HapticFeedback.mediumImpact();
    if (target.hasLink && !target.hasImage && !target.hasMedia) {
      final shown = showPeekPreview(
        context,
        target: target,
        source: widget.tab.kind,
        shieldOffHosts: ref.read(siteShieldOffProvider),
        containerNames: ref.read(settingsProvider).containerNames,
        extensionPage: OxideUrlMapper.hidesWebsiteActions(widget.tab.url),
        onAction: (action, slot) => _runPeekAction(action, target, slot),
      );
      if (shown) return;
    }
    showPageContextSheet(
      context,
      target: target,
      source: widget.tab.kind,
      containerNames: ref.read(settingsProvider).containerNames,
      onAction: (action, slot) => _runPageContextAction(action, target, slot),
      // no Share on an add-on page, in the long-press sheet as in the overflow menu.
      extensionPage: OxideUrlMapper.hidesWebsiteActions(widget.tab.url),
    );
  }

  Future<void> _runPageContextAction(
    PageAction action,
    PageContextTarget target,
    int? slot,
  ) async {
    final tab = widget.tab;
    final notifier = ref.read(browserProvider.notifier);
    switch (action) {
      case PageAction.openNewTab:
        // Background tab, so the page the user is reading stays on screen.
        // Keep the source tab's container (provider nulls it for
        // private/onion kinds, where containers do not apply).
        notifier.createTab(
          kind: tab.kind,
          url: target.linkUrl,
          containerSlot: tab.containerSlot,
          activate: false,
        );
        if (mounted) OxideToast.show(context, 'Opened in a background tab.');
      case PageAction.openPrivateTab:
        notifier.createTab(kind: TabKind.privateTab, url: target.linkUrl);
      case PageAction.openTorTab:
        notifier.createTab(kind: TabKind.onion, url: target.linkUrl);
      case PageAction.openContainer:
        notifier.createTab(
          kind: TabKind.standard,
          url: target.linkUrl,
          containerSlot: slot,
        );
      case PageAction.copyCleanLink:
        await Clipboard.setData(
          ClipboardData(text: cleanPageUrl(target.linkUrl)),
        );
        if (mounted) OxideToast.show(context, 'Clean link copied.');
      case PageAction.downloadLink:
        await _downloadFromPage(target.linkUrl, stripExif: false);
      case PageAction.shareLink:
        await Share.share(cleanPageUrl(target.linkUrl));
      case PageAction.openImageNewTab:
        notifier.createTab(
          kind: tab.kind,
          url: target.srcUrl,
          containerSlot: tab.containerSlot,
          activate: false,
        );
        if (mounted) {
          OxideToast.show(context, 'Opened image in a background tab.');
        }
      case PageAction.saveImage:
        await _downloadFromPage(target.srcUrl, stripExif: true);
      case PageAction.copyImageUrl:
        await Clipboard.setData(ClipboardData(text: target.srcUrl));
        if (mounted) OxideToast.show(context, 'Copied.');
      case PageAction.shareImage:
        await Share.share(target.srcUrl);
      case PageAction.openMediaNewTab:
        notifier.createTab(
          kind: tab.kind,
          url: target.srcUrl,
          containerSlot: tab.containerSlot,
          activate: false,
        );
        if (mounted) {
          OxideToast.show(context, 'Opened media in a background tab.');
        }
      case PageAction.saveMedia:
        await _downloadFromPage(target.srcUrl, stripExif: false);
      case PageAction.shareMedia:
        await Share.share(target.srcUrl);
      case PageAction.copyUrl:
        final text = target.hasLink
            ? cleanPageUrl(target.linkUrl)
            : target.srcUrl;
        await Clipboard.setData(ClipboardData(text: text));
        if (mounted) OxideToast.show(context, 'Copied.');
    }
  }

  /// Peek card actions. Open / Open in split always keep the source
  /// tab's kind (and container for standard tabs): a private or Tor link
  /// is never opened as a standard tab. Save is standard-only; the card
  /// does not offer it elsewhere and this guard refuses it anyway.
  Future<void> _runPeekAction(
    PeekAction action,
    PageContextTarget target,
    int? slot,
  ) async {
    final tab = widget.tab;
    final notifier = ref.read(browserProvider.notifier);
    final kind = peekOpenKind(tab.kind);
    switch (action) {
      case PeekAction.open:
        notifier.createTab(
          kind: kind,
          url: target.linkUrl,
          containerSlot: tab.containerSlot,
        );
      case PeekAction.openInSplit:
        if (!splitEligible(tab) ||
            !splitViewSupported(MediaQuery.sizeOf(context).width)) {
          // Nothing live to split against: a plain same-kind open.
          notifier.createTab(
            kind: kind,
            url: target.linkUrl,
            containerSlot: tab.containerSlot,
          );
          return;
        }
        final secondaryId = notifier.createTab(
          kind: kind,
          url: target.linkUrl,
          containerSlot: tab.containerSlot,
          activate: false,
        );
        ref.read(splitViewProvider.notifier).open(tab.id, secondaryId);
      case PeekAction.openNewTab:
        // Chrome's first row: background tab, same kind/container, so
        // the page being read stays on screen.
        notifier.createTab(
          kind: kind,
          url: target.linkUrl,
          containerSlot: tab.containerSlot,
          activate: false,
        );
        if (mounted) OxideToast.show(context, 'Opened in a background tab.');
      case PeekAction.openPrivateTab:
        if (tab.kind != TabKind.standard) return;
        notifier.createTab(kind: TabKind.privateTab, url: target.linkUrl);
      case PeekAction.openTorTab:
        if (tab.kind == TabKind.onion) return;
        notifier.createTab(kind: TabKind.onion, url: target.linkUrl);
      case PeekAction.openContainer:
        if (tab.kind != TabKind.standard) return;
        notifier.createTab(
          kind: TabKind.standard,
          url: target.linkUrl,
          containerSlot: slot,
        );
      case PeekAction.downloadLink:
        await _downloadFromPage(target.linkUrl, stripExif: false);
      case PeekAction.shareLink:
        await Share.share(cleanPageUrl(target.linkUrl));
      case PeekAction.save:
        if (tab.kind != TabKind.standard) return;
        final saved = await DataStore.addReadingItem(
          url: cleanPageUrl(target.linkUrl),
          title: target.title.trim(),
        );
        if (mounted) {
          OxideToast.show(
            context,
            saved ? 'Saved to Reading List.' : 'Already in Reading List.',
          );
        }
      case PeekAction.copyClean:
        await Clipboard.setData(
          ClipboardData(text: cleanPageUrl(target.linkUrl)),
        );
        if (mounted) OxideToast.show(context, 'Clean link copied.');
    }
  }

  /// Downloads a link or image chosen from the page menu. Private tabs refuse. Onion tabs go through Tor.
  /// Saved images have their EXIF and GPS data stripped.
  Future<void> _downloadFromPage(String url, {required bool stripExif}) async {
    final tab = widget.tab;
    if (tab.isPrivate && !tab.isOnion) {
      if (mounted) {
        OxideToast.show(context, 'Downloads are off in private tabs.');
      }
      return;
    }
    final base = ref.read(settingsProvider);
    final settings = stripExif ? base.copyWith(stripExif: true) : base;
    final res = await DownloadStarter.start(
      settings: settings,
      url: url,
      viaTor: tab.isOnion,
    );
    if (mounted) OxideToast.show(context, res.message);
  }

  /// [ 1 ] long press > Close All Tabs. Closes the tabs of the current mode, after a confirmation.
  Future<void> _confirmCloseAllTabs() async {
    // The current mode is the mode of the tab on screen: PRIVATE, TOR (onion) or STANDARD.
    // Only those tabs close. The other modes are not touched.
    await confirmCloseAllTabsOfKind(context, ref, widget.tab.kind);
  }

  /// Print / Save as PDF. Refused in private and onion tabs, like Save Offline.
  Future<void> _printPage() async {
    final tab = widget.tab;
    final refusal = printRefusal(tab.kind, tab.url);
    if (refusal != null) {
      OxideToast.show(context, refusal);
      return;
    }
    final res = await ref.read(webViewManagerProvider).printPage(tab.id);
    if (!mounted) return;
    if (res?['ok'] != true) {
      OxideToast.show(context, 'Could not open the print dialog.');
    }
  }

  /// Save Offline: the loaded page as one .mhtml file the user picks.
  Future<void> _saveOffline() async {
    final tab = widget.tab;
    if (tab.isPrivate || tab.isOnion) {
      OxideToast.show(
        context,
        'Offline saves are off in private and onion tabs, so nothing is written to disk.',
      );
      return;
    }
    if (tab.url == 'oxide://newtab') {
      OxideToast.show(context, 'Open a page before saving it offline.');
      return;
    }
    final name = tab.title.trim().isEmpty ? tab.displayHost : tab.title.trim();
    final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|\n\r\t]+'), ' ').trim();
    final pick = await PlatformService.instance.pickDestination(
      'create',
      suggestedName: '${safe.isEmpty ? 'page' : safe}.pdf',
      mimeType: 'application/pdf',
    );
    if (!mounted) return;
    if (pick['ok'] != true || pick['uri'] is! String) {
      if (pick['reason'] != 'cancelled') {
        OxideToast.show(context, 'Could not choose a file to save to.');
      }
      return;
    }
    // GeckoView saves a PDF (owner decision), not an .mhtml archive (the old WebView path was removed).
    final ok = await GeckoPageChannel.savePdf(tab.id, pick['uri'] as String);
    if (!mounted) return;
    OxideToast.show(
      context,
      ok ? 'Saved for offline reading.' : 'Could not save this page.',
    );
  }

  String _subtitleForHost(String host) {
    if (host.contains('oxidebrowser')) {
      return 'A fast, private Android browser with built-in tracker blocking and Tor onion tabs.';
    }
    if (host.contains('duckduckgo')) {
      return 'The Internet privacy company that empowers you to seamlessly take control of your personal information online.';
    }
    if (host.contains('github')) {
      return 'Where the world builds software. Millions of developers and companies build, ship, and maintain their software on GitHub.';
    }
    if (host.contains('wikipedia')) {
      return 'The free encyclopedia that anyone can edit. Explore knowledge without tracking.';
    }
    if (host.contains('reddit')) {
      return 'Dive into your interests. Get the best of the internet in one place.';
    }
    return 'Browse privately with Oxide. Trackers, ads, and fingerprinting scripts are blocked by default.';
  }
}

/// A failed load to show on a tab.
class _LoadErrorInfo {
  const _LoadErrorInfo(
    this.message,
    this.url, {
    this.code,
    this.offline = false,
    this.retrying = false,
  });
  final String message;
  final String url;

  /// The phone had no internet connection when this failed (or GeckoView
  /// reported its offline error). The card shows offline wording and the
  /// local Home / Reading List / Downloads shortcuts.
  final bool offline;

  /// The short Tor error code (for example NET_TIMEOUT). Null for standard and private tabs.
  final String? code;
  final bool retrying;
}

class _TranslateOfferState {
  const _TranslateOfferState({
    required this.tabId,
    required this.url,
    required this.source,
    required this.target,
  });

  final String tabId;
  final String url;
  final String source;
  final String target;
}

class _TranslatedPageState {
  const _TranslatedPageState({
    required this.url,
    required this.source,
    required this.target,
    required this.engine,
  });

  final String url;
  final String source;
  final String target;
  final String engine;
}
