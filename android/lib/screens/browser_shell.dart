import 'dart:convert';

import '../services/app_language.dart';
import '../services/bitwarden_client.dart';

import '../widgets/oxide_glass.dart';

import 'dart:async';

import 'package:flutter/material.dart';

import '../services/boot_log.dart'; // BOOT_DEBUG (temporary)
import '../theme/oxide_motion.dart';
import '../state/burn_scope.dart';
import '../widgets/addon_install_sheet.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/update_reminder_dialog.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/settings_model.dart';
import '../models/tab_model.dart';
import '../services/vault_store.dart';
import '../services/favicon_fetcher.dart';
import '../services/addon_service.dart';
import '../widgets/floating_nav_dock.dart';
import '../widgets/oxide_icon.dart';
import '../state/browser_provider.dart';
import '../state/profile_switch_provider.dart';
import '../state/go_home.dart';
import '../state/home_transition.dart';
import '../state/login_provider.dart';
import '../state/notice_provider.dart';
import '../state/settings_provider.dart';
import '../services/platform_service.dart';
import '../services/update_reminder.dart';
import '../services/home_widgets.dart';
import '../services/media_foreground.dart';
import '../services/burn_delay.dart';
import '../services/launcher_shortcuts.dart';
import '../services/keyboard_shortcuts.dart';
import '../services/command_palette.dart';
import '../widgets/command_palette_sheet.dart';
import '../state/omnibox_focus.dart';
import '../services/thumbnail_store.dart';
import '../state/swipe_handoff.dart';
import '../widgets/motion_transitions.dart';
import '../widgets/burn_progress_sheet.dart';
import '../widgets/predictive_back_preview.dart';
import '../services/connectivity.dart';
import '../services/filter_lists.dart';
import '../services/filter_list_meta.dart';
import '../services/site_policy.dart';
import '../services/tor_bridges.dart';
import '../state/platform_bridge_provider.dart';
import '../state/tor_provider.dart';
import '../state/webview_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'home_screen.dart';
import 'browser_screen.dart';
import 'tab_grid_screen.dart';
import 'downloads_screen.dart';
import 'extensions_screen.dart';
import 'history_screen.dart';
import '../services/oxide_url_mapper.dart';
import '../state/private_session.dart';
import 'settings_screen.dart';
import '../services/container_rules.dart';
import '../services/gecko_engine.dart';
import '../theme/oxide_route.dart';

/// Root shell that switches between Home (new tab) and Active Browsing,
/// and hosts global overlays (tab grid, burn wipe).
class BrowserShell extends ConsumerStatefulWidget {
  const BrowserShell({super.key});

  @override
  ConsumerState<BrowserShell> createState() => _BrowserShellState();
}

class _BrowserShellState extends ConsumerState<BrowserShell>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  bool _showTabGrid = false;

  /// Background Play cover state last sent to native, and the shell-side
  /// part of it (Home/tab grid/lock) as of the last build. A full-screen
  /// route above the shell (Settings, …) is the other part, reported by
  /// [mediaPageRouteCovered]; either part covering the page means a
  /// playing standard tab is background audio and its media notification
  /// controls belong on screen immediately.
  bool? _mediaCoverSent;
  bool _mediaShellCovered = false;

  /// True while the app is paused/hidden. A notification Burn rebuilds the
  /// shell onto the surviving standard tab while backgrounded; reporting
  /// "uncovered" then stopped that tab's background-audio service and
  /// killed its video. While backgrounded the page is covered, period —
  /// resume re-syncs the real cover state.
  bool _appBackgrounded = false;

  void _syncMediaPageCovered() {
    final covered =
        _appBackgrounded || _mediaShellCovered || mediaPageRouteCovered.value;
    if (_mediaCoverSent == covered) return;
    _mediaCoverSent = covered;
    unawaited(PlatformService.instance.setMediaPageCovered(covered));
  }

  void _onMediaRouteCoverChanged() => _syncMediaPageCovered();

  /// The shell's own route, captured so the predictive-back observer can
  /// tell whether a pushed screen/sheet/dialog sits above the shell (its
  /// route then owns Back) or the shell itself is current.
  ModalRoute<dynamic>? _shellRoute;

  /// The root Back action the in-flight predictive gesture resolved to.
  RootBackAction? _backGestureAction;

  /// The tab whose page was shown last. Its page stays mounted while Home is showing.
  String? _lastWebTabId;
  StreamSubscription<void>? _externalLinkSub;
  StreamSubscription<void>? _shortcutSub;
  StreamSubscription<void>? _openMediaTabSub;
  StreamSubscription<Map<String, dynamic>>? _burnFinishedSub;
  StreamSubscription<void>? _playUpdateNotificationSub;
  StreamSubscription<Map<String, dynamic>>? _playUpdateStateSub;
  StreamSubscription<AddonPrompt>? _addonPromptSub;
  bool _addonPromptOpen = false;

  /// A Burn is running (or just ran). A second trigger in that window is a double-tap, not a new Burn.
  bool _burnInFlight = false;
  DateTime? _lastBurnStartedAt;

  /// Shell-side fallback for the Home-transition skeleton, armed when the transition begins so it
  /// exists even if BrowserScreen mounts afterwards (its own listener never sees the pre-existing value).
  Timer? _homeTransitionFallbackTimer;
  Timer? _homeTransitionFadeTimer;

  /// One omnibox-focus dispatch at a time, and one Home search prompt at a time.
  bool _focusDispatchQueued = false;
  bool _homeSearchPromptOpen = false;

  /// Intents and prompts that arrived while the private tabs were locked. They run after unlock,
  /// never above the lock. A queued login save is dropped if the private tabs were burned instead.
  bool _pendingExternalLink = false;
  bool _pendingShortcut = false;

  /// One intent drain at a time; a signal arriving mid-drain asks
  /// for one more pass instead of being lost.
  bool _drainingIntents = false;
  bool _intentDrainAgain = false;

  /// An intent already taken from native when the lock
  /// engaged is stashed here (head of its queue) and run after unlock,
  /// never acted on behind the lock and never dropped.
  String? _stashedMediaTab;
  String? _stashedWebSearch;
  String? _stashedExternalLink;
  String? _stashedPinnedUrl;
  LauncherShortcut? _stashedShortcut;
  LoginSaveRequest? _pendingLoginSave;

  /// Private/onion tab count as of the last count-listener pass. The
  /// mode listener is registered before the count listener, so when a
  /// switch creates the first private tab the mode listener still sees
  /// 0 here and knows there was no existing private content to lock.
  int _lastPrivateCount = 0;

  /// The shell's keyboard-shortcut focus. Kept so focus can be restored after the lock opens
  /// (ExcludeFocus in main.dart drops it while locked, and autofocus does not re-fire).
  final FocusNode _shellFocusNode = FocusNode(debugLabel: 'browser-shell');

  /// True while the Biometric Tab Lock is actually holding private tabs (same condition as the overlay).
  bool get _privateLockedNow =>
      ref.read(privateLockedProvider) &&
      ref.read(browserProvider).privateTabs.isNotEmpty;

  @override
  void initState() {
    super.initState();
    bootLog('BrowserShell.initState', tag: 'shell'); // BOOT_DEBUG (temporary)
    WidgetsBinding.instance.addObserver(this);
    mediaPageRouteCovered.addListener(_onMediaRouteCoverChanged);
    // ref.listen does not fire for the current value, so replay the startup state once.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncTorActivation();
      _pushSettingsToNative(ref.read(settingsProvider));
      _syncFlagSecure();
      unawaited(_downloadFilterListsOnce());
      _takeExternalLink(); // a link may have started the app
      _takeShortcut(); // a launcher shortcut may have started the app
      unawaited(
        _requestNotificationsOnceAtStart().then(
          (_) => _checkPlayUpdateOnLaunch(),
        ),
      );
    });
    PlatformService.instance.listenForNativeCalls();
    _externalLinkSub = PlatformService.instance.externalLinkSignal.listen(
      (_) => _takeExternalLink(),
    );
    _shortcutSub = PlatformService.instance.shortcutSignal.listen(
      (_) => _takeShortcut(),
    );
    _openMediaTabSub = PlatformService.instance.openMediaTabSignal.listen(
      (_) => _takeExternalLink(),
    );
    _burnFinishedSub = PlatformService.instance.burnFinishedSignal.listen(
      (_) => _onNativeBurnFinished(),
    );
    // Play update notification tapped while Oxide is running: run the
    // pending start/complete action. Install-state pushes cover the
    // flexible download finishing while the user keeps browsing.
    _playUpdateNotificationSub = PlatformService
        .instance
        .playUpdateNotificationSignal
        .listen(
          (_) => unawaited(_checkPlayUpdateOnLaunch(fromNotification: true)),
        );
    _playUpdateStateSub = PlatformService.instance.playUpdateState.listen(
      _onPlayUpdateState,
    );
    // Add-on permission prompts. One listener for the whole app, so every install is asked.
    _addonPromptSub = AddonService.prompts().listen(
      _onAddonPrompt,
      onError: (_) {},
    );
  }

  /// Existing users who finished onboarding before the notification
  /// prompt existed get asked once at start, so background-audio
  /// controls can show. The persisted flag prevents repeat prompts
  /// after a denial; new users are asked during onboarding instead.
  Future<void> _requestNotificationsOnceAtStart() async {
    if (!settingsReady.value) {
      final ready = Completer<void>();
      void listener() {
        if (!settingsReady.value || ready.isCompleted) return;
        settingsReady.removeListener(listener);
        ready.complete();
      }

      settingsReady.addListener(listener);
      await ready.future;
    }
    if (!mounted) return;
    final settings = ref.read(settingsProvider);
    if (!settings.hasCompletedOnboarding ||
        settings.notificationPermissionAsked) {
      return;
    }
    ref.read(settingsProvider.notifier).markNotificationPermissionAsked();
    await PlatformService.instance.requestNotificationPermission();
  }

  /// Automatic Google Play update check. Native (PlayUpdateManager)
  /// asks Google Play whether a newer Oxide is rolled out to this user
  /// — daily in the background, throttled here on launch — and posts a
  /// system notification only when Play actually reports one. This
  /// dialog is the in-app explanation; "Update now" starts Play's
  /// flexible in-app download. Non-Play installs report 'unavailable'
  /// and fall back to the monthly calendar reminder
  /// (update_reminder.dart). Runs after onboarding and after the
  /// one-time notification-permission ask, never on the splash, never
  /// above the private lock.
  bool _playUpdateChecked = false;
  bool _playUpdateDialogOpen = false;

  Future<void> _checkPlayUpdateOnLaunch({bool fromNotification = false}) async {
    if (_playUpdateChecked && !fromNotification) return;
    _playUpdateChecked = true;
    // Let the shell settle first; an update is never urgent.
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (!mounted || _privateLockedNow) return;
    final settings = ref.read(settingsProvider);
    if (!settings.hasCompletedOnboarding) return;
    if (!settings.updateReminderEnabled && !fromNotification) return;
    final r = await PlatformService.instance.checkPlayUpdate(
      force: fromNotification,
    );
    if (!mounted || _privateLockedNow) return;
    final state = r['state'] as String? ?? 'unavailable';
    final pending = r['pendingAction'] as String?;
    // Notification tap: the user already said yes by tapping — go
    // straight to Play's consent/download (or install), no dialog.
    if (pending == 'complete' && state == 'downloaded') {
      await PlatformService.instance.completePlayUpdate();
      return;
    }
    if (pending == 'start' && state == 'available') {
      await _startPlayUpdateFlow();
      return;
    }
    if (pending == 'start' && state == 'downloaded') {
      await _showPlayUpdateDialog(UpdateDialogKind.downloaded);
      return;
    }
    switch (state) {
      case 'available':
        if (r['suppressed'] != true) {
          await _showPlayUpdateDialog(UpdateDialogKind.available);
        }
      case 'downloaded':
        if (r['suppressed'] != true) {
          await _showPlayUpdateDialog(UpdateDialogKind.downloaded);
        }
      case 'unavailable':
        // Not a Play install (or Play unreachable): monthly fallback.
        await _maybeShowMonthlyReminder();
      default:
        // not_available / in_progress: Play has it covered.
        break;
    }
  }

  Future<void> _showPlayUpdateDialog(UpdateDialogKind kind) async {
    if (_playUpdateDialogOpen || !mounted || _privateLockedNow) return;
    _playUpdateDialogOpen = true;
    try {
      final choice = await showUpdateReminderDialog(context, kind: kind);
      if (!mounted) return;
      switch (choice) {
        case UpdateReminderChoice.updateNow:
          if (kind == UpdateDialogKind.downloaded) {
            await PlatformService.instance.completePlayUpdate();
          } else {
            await _startPlayUpdateFlow();
          }
        case UpdateReminderChoice.remindLater:
          await PlatformService.instance.snoozePlayUpdate();
        case UpdateReminderChoice.turnOff:
          ref.read(settingsProvider.notifier).setUpdateReminderEnabled(false);
          await PlatformService.instance.cancelUpdateReminderNotification();
        case null:
          // Dismissed: the notification stays in the shade.
          break;
      }
    } finally {
      _playUpdateDialogOpen = false;
    }
  }

  Future<void> _startPlayUpdateFlow() async {
    final r = await PlatformService.instance.startPlayUpdate();
    if (!mounted) return;
    switch (r['state']) {
      case 'started':
        OxideToast.show(
          context,
          'Downloading the Oxide update in the background.',
        );
      case 'downloaded':
        await _showPlayUpdateDialog(UpdateDialogKind.downloaded);
      case 'available':
        // Flexible flow not allowed for this release: Play listing.
        final opened = await PlatformService.instance.openPlayStoreListing();
        if (mounted && opened['ok'] != true) {
          OxideToast.show(context, 'Could not open Google Play.');
        }
      case 'not_available':
        OxideToast.show(context, 'Oxide is up to date.');
      default:
        final opened = await PlatformService.instance.openPlayStoreListing();
        if (mounted && opened['ok'] != true) {
          OxideToast.show(context, 'Could not open Google Play.');
        }
    }
  }

  /// Flexible download state pushes from native while browsing.
  void _onPlayUpdateState(Map<String, dynamic> event) {
    if (!mounted || _privateLockedNow) return;
    switch (event['state']) {
      case 'downloaded':
        unawaited(_showPlayUpdateDialog(UpdateDialogKind.downloaded));
      case 'failed':
        OxideToast.show(
          context,
          'The update could not be downloaded. Google Play will try again later.',
        );
      default:
        break;
    }
  }

  /// Monthly calendar reminder — fallback only, for installs Google
  /// Play cannot update (sideloaded APKs). Never claims an update
  /// exists; it only says a month has passed.
  Future<void> _maybeShowMonthlyReminder() async {
    final settings = ref.read(settingsProvider);
    if (!settings.updateReminderEnabled) return;
    final now = DateTime.now();
    final stored = await UpdateReminderStore.load();
    if (!mounted || _privateLockedNow) return;
    if (!updateReminderDue(
      enabled: settings.updateReminderEnabled,
      now: now,
      lastRemindedAt: stored.lastRemindedAt,
      snoozedUntil: stored.snoozedUntil,
    )) {
      return;
    }
    // Mark before showing: dismissed, killed or crashed, it must not
    // come back on the next launch.
    await UpdateReminderStore.markReminded(now);
    if (!mounted || _privateLockedNow) return;
    await PlatformService.instance.showUpdateReminderNotification(
      'Time to check for an Oxide update'.tr,
      'Oxide gets security updates about once a month. Open Google Play to see if a newer version is ready for you.'
          .tr,
    );
    if (!mounted || _privateLockedNow) return;
    final choice = await showUpdateReminderDialog(context);
    if (!mounted) return;
    switch (choice) {
      case UpdateReminderChoice.updateNow:
        await PlatformService.instance.cancelUpdateReminderNotification();
        final r = await PlatformService.instance.openPlayStoreListing();
        if (mounted && r['ok'] != true) {
          OxideToast.show(context, 'Could not open Google Play.');
        }
      case UpdateReminderChoice.remindLater:
        await UpdateReminderStore.snooze(DateTime.now());
        await PlatformService.instance.cancelUpdateReminderNotification();
      case UpdateReminderChoice.turnOff:
        ref.read(settingsProvider.notifier).setUpdateReminderEnabled(false);
        await PlatformService.instance.cancelUpdateReminderNotification();
      case null:
        break;
    }
  }

  /// First launch: download the enabled shield lists once, so Shields and
  /// their counters work out of the box instead of staying at zero until
  /// the user finds Force Update. Later updates run daily in the background
  /// (opt-out in Shield settings) or on Force Update.
  Future<void> _downloadFilterListsOnce() async {
    final meta = await FilterListMeta.load();
    if (meta.at != null || !mounted) return;
    // Offline first launch: skip without recording a run, so the one-time
    // download still happens on a later launch with a connection.
    if (await networkOnline() == false || !mounted) return;
    final items = filterDownloadItems(ref.read(settingsProvider));
    if (items.isEmpty) return;
    final r = await PlatformService.instance.downloadFilterLists(items);
    // Native `ok` only means the engine reloaded — it reloads fine on the
    // bundled baseline even when every download failed, which used to
    // record the one-time run as done and leave a fresh install with
    // baseline-only blocking until the daily worker. Record the run only
    // when at least one list actually arrived; otherwise retry next launch.
    final results = (r['results'] as List? ?? const []).whereType<Map>();
    final anyArrived = results.any((e) => e['ok'] == true);
    if (r['ok'] == true && anyArrived) {
      await FilterListMeta.recordRun(
        rulesLoaded: (r['rulesLoaded'] as num?)?.toInt() ?? 0,
      );
    }
  }

  /// Biometric Tab Lock: leaving the app locks private tabs when the setting is on.
  /// Coming back with no private tabs left clears the lock.
  /// Predictive back at the root shell. The shell route is first and its
  /// PopScope never pops, so the platform preview (which only runs for a
  /// poppable route) never fires here; without claiming the gesture, a
  /// web-history Back would preview the launcher and then go back in the
  /// page. Claiming it lets the layer Back will close preview instead.
  /// A pushed screen, sheet, or dialog makes the shell route non-current
  /// and owns Back itself, so the gesture is only claimed while current.
  /// Button presses keep the normal popRoute path into the PopScope.
  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (!mounted || backEvent.isButtonEvent) return false;
    if (_shellRoute?.isCurrent != true) return false;
    final action = _resolveBackAction();
    _backGestureAction = action;
    // Behind the lock Back does nothing, and shows no preview
    // that could hint at the locked tabs under it.
    if (action != RootBackAction.locked) {
      rootBackPreview.value = RootBackPreview(
        progress: backEvent.progress,
        edge: backEvent.swipeEdge,
        action: action,
      );
    }
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    final action = _backGestureAction;
    if (action == null || action == RootBackAction.locked) return;
    rootBackPreview.value = RootBackPreview(
      progress: backEvent.progress,
      edge: backEvent.swipeEdge,
      action: action,
    );
  }

  @override
  void handleCommitBackGesture() {
    final action = _backGestureAction;
    _backGestureAction = null;
    rootBackPreview.value = null;
    if (action == null || action == RootBackAction.locked) return;
    // Live state is re-checked inside, so a lock engaging mid-gesture
    // still swallows the commit.
    _handleRootBack();
  }

  @override
  void handleCancelBackGesture() {
    _backGestureAction = null;
    rootBackPreview.value = null;
  }

  RootBackAction _resolveBackAction() {
    final tab = ref.read(browserProvider).activeTab;
    final onWebPage = tab != null && tab.url != 'oxide://newtab';
    return resolveRootBackAction(
      locked: _privateLockedNow,
      tabGridOpen: _showTabGrid,
      onWebPage: onWebPage,
      topLayerOpen: onWebPage && (browserHasTopLayer?.call() ?? false),
      canGoBack: tab?.canGoBack ?? false,
    );
  }

  /// One root Back, shared by the PopScope (button / non-predictive) and
  /// a committed predictive gesture, so both paths behave identically.
  void _handleRootBack() {
    // Back does nothing behind the lock (no tab navigation, no backgrounding trick).
    if (_privateLockedNow) return;
    if (_showTabGrid) {
      _closeTabGrid();
      return;
    }
    final tab = ref.read(browserProvider).activeTab;
    // Back closes Reader Mode, then the find bar, before it goes back in history.
    // Only when the browser is the visible layer. On Home the parked screen may still hold
    // Reader/find state; Back there must background the app, not invisibly close that layer.
    if (tab != null &&
        tab.url != 'oxide://newtab' &&
        browserCloseTopLayer?.call() == true) {
      return;
    }
    // If in browser, go back in page history when possible (GeckoView).
    if (tab != null && tab.url != 'oxide://newtab') {
      if (tab.canGoBack) {
        // The GeckoView page owns the history; its state updates arrive as events.
        ref.read(webViewManagerProvider).goBack(tab.id);
        return;
      }
      // Refresh the snapshot first, so the Home cover is the latest page.
      unawaited(ThumbnailStore.capture(ref.read(webViewManagerProvider), tab));
      goHomeActiveTab(ref);
      return;
    }
    // On Home, Back moves the app to the background. It does not close the app.
    unawaited(PlatformService.instance.moveToBackground());
  }

  /// Biometric Tab Lock, in-app entry: switching from a standard tab
  /// into existing private/onion tabs engages the lock (the overlay
  /// auto-prompts), not only returning to the app. A short grace
  /// window after unlocking or leaving private tabs keeps quick
  /// toggles prompt-free. Creating the first private tab never locks:
  /// there is no private content yet. Leaving private tabs for a
  /// standard tab starts the grace clock.
  void _onTabModeChangedForLock(TabKind prev, TabKind next) {
    if (prev == next) return;
    final session = ref.read(privateUnlockSessionProvider);
    if (prev.isPrivate && !next.isPrivate) {
      ref.read(privateUnlockSessionProvider.notifier).state = session.copyWith(
        leftPrivateAt: DateTime.now(),
      );
      return;
    }
    if (!prev.isPrivate && next.isPrivate) {
      final hadPrivateTabs = _lastPrivateCount > 0;
      if (!hadPrivateTabs) {
        // First private tab just created: this visit is trusted, so
        // switching away and back inside the grace window is free.
        ref.read(privateUnlockSessionProvider.notifier).state =
            PrivateUnlockSession(unlockedAt: DateTime.now());
        return;
      }
      if (shouldLockOnPrivateEntry(
        lockEnabled: ref.read(settingsProvider).lockPrivateTabs,
        hadPrivateTabs: hadPrivateTabs,
        session: session,
        now: DateTime.now(),
      )) {
        ref.read(privateLockedProvider.notifier).state = true;
        FocusManager.instance.primaryFocus?.unfocus();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState appState) {
    if (appState == AppLifecycleState.paused ||
        appState == AppLifecycleState.hidden) {
      _appBackgrounded = true;
      _syncMediaPageCovered();
    } else if (appState == AppLifecycleState.resumed) {
      _appBackgrounded = false;
      _syncMediaPageCovered();
    }
    // A predictive-back preview must never survive backgrounding: if the
    // gesture backgrounds the app (or Home interrupts it) without a
    // commit/cancel callback, the shrink/translate transform would
    // still be applied on resume over a black canvas.
    if (appState == AppLifecycleState.paused ||
        appState == AppLifecycleState.resumed) {
      _backGestureAction = null;
      rootBackPreview.value = null;
    }
    final hasPrivate = ref.read(browserProvider).privateTabs.isNotEmpty;
    if (appState == AppLifecycleState.inactive ||
        appState == AppLifecycleState.paused ||
        appState == AppLifecycleState.hidden) {
      // Fresh snapshot for the resume cover: returning from Recents
      // destroys the page surface, and the cover shows this frame
      // instead of black/skeleton until Gecko repaints. Capture on
      // inactive (surface still alive; paused may be too late) and
      // keep it within 5s so the cover matches the page left behind.
      // Standard tabs only (ThumbnailStore refuses private/onion).
      final active = ref.read(browserProvider).activeTab;
      if (active != null &&
          !ThumbnailStore.isFresh(
            active.id,
            maxAge: const Duration(seconds: 5),
          )) {
        unawaited(
          ThumbnailStore.capture(ref.read(webViewManagerProvider), active),
        );
      }
    }
    // Engage on hidden as well as paused: recents/app-switch on several
    // OEM builds (Vivo included) reports hidden without a paused first,
    // which left private tabs unlocked on return. Not inactive: that
    // fires for the biometric prompt and permission dialogs themselves.
    if (appState == AppLifecycleState.paused ||
        appState == AppLifecycleState.hidden) {
      if (ref.read(settingsProvider).lockPrivateTabs && hasPrivate) {
        ref.read(privateLockedProvider.notifier).state = true;
        // Background Play: the lock overlay covers the page from now.
        // Report it before popping routes below, so the route observer
        // cannot briefly report uncovered and drop/re-post the media
        // notification while the app is backgrounded.
        _mediaShellCovered = true;
        _syncMediaPageCovered();
        // Pushed routes and dialogs live in the root Navigator, above the shell. Close them as
        // the lock engages so nothing (Settings, a login-save dialog) stays usable or visible over it;
        // the lock overlay itself is rendered above the Navigator in main.dart. Their futures complete
        // with null, which every shell dialog already treats as "cancelled / refused".
        if (mounted) {
          Navigator.of(context).popUntil((route) => route.isFirst);
          if (_showTabGrid) {
            setState(() => _showTabGrid = false);
            _syncFlagSecure();
          }
        }
        FocusManager.instance.primaryFocus?.unfocus();
      }
    } else if (appState == AppLifecycleState.resumed && !hasPrivate) {
      ref.read(privateLockedProvider.notifier).state = false;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shellRoute = ModalRoute.of(context);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_backGestureAction != null) rootBackPreview.value = null;
    _externalLinkSub?.cancel();
    _shortcutSub?.cancel();
    _openMediaTabSub?.cancel();
    _burnFinishedSub?.cancel();
    _playUpdateNotificationSub?.cancel();
    _playUpdateStateSub?.cancel();
    _addonPromptSub?.cancel();
    _homeTransitionFallbackTimer?.cancel();
    _homeTransitionFadeTimer?.cancel();
    mediaPageRouteCovered.removeListener(_onMediaRouteCoverChanged);
    // The shell is going away: never leave native thinking the page is
    // covered by a layer that no longer exists.
    if (_mediaCoverSent == true) {
      _mediaCoverSent = false;
      unawaited(PlatformService.instance.setMediaPageCovered(false));
    }
    _shellFocusNode.dispose();
    super.dispose();
  }

  /// Syncs Dart tab state when a native burn (e.g. BurnForegroundService notification) finishes.
  void _onNativeBurnFinished() {
    if (!mounted) return;
    final browser = ref.read(browserProvider);
    final privateIds = browser.privateTabs.map((t) => t.id).toList();
    final notifier = ref.read(browserProvider.notifier);
    for (final id in privateIds) {
      notifier.closeTab(id, remember: false);
    }
    // Burn from the notification with only private/onion tabs open left
    // zero tabs and a blank/splash-like shell. Always land on a standard
    // Home tab.
    if (ref.read(browserProvider).tabs.isEmpty) {
      notifier.createTab(kind: TabKind.standard);
    }
    ref.read(privateLockedProvider.notifier).state = false;
    _syncTorActivation();
  }

  /// One add-on permission prompt at a time. A second request while one is open is refused.
  Future<void> _onAddonPrompt(AddonPrompt prompt) async {
    // Never show an install prompt over the lock; refuse it (fail closed).
    if (_addonPromptOpen || !mounted || _privateLockedNow) {
      await AddonService.answerPrompt(prompt.promptId, false);
      return;
    }
    _addonPromptOpen = true;
    var answered = false;
    try {
      await showAddonPromptDialog(
        context,
        prompt,
        onAnswered: () => answered = true,
      );
    } catch (_) {
      // Fallback: the dialog threw before answering — refuse the prompt
      // so the native install does not hang until its timeout. Never answer
      // twice: [answered] is set before the answer is sent.
      if (!answered) {
        try {
          await AddonService.answerPrompt(prompt.promptId, false);
        } catch (_) {}
      }
    } finally {
      _addonPromptOpen = false;
    }
  }

  /// Drains every queued native intent until each queue reports
  /// empty (ok:false / null), in queue order, after each signal and at
  /// startup. Queued items are delivered one at a time, in order, so a
  /// second link/shortcut/search is never overwritten or lost.
  /// while locked nothing is taken — the intents stay pending in native
  /// and are drained after unlock (never drained-and-dropped).
  Future<void> _drainPendingIntents() async {
    if (_privateLockedNow) {
      _pendingExternalLink = true;
      _pendingShortcut = true;
      return;
    }
    if (_drainingIntents) {
      _intentDrainAgain = true;
      return;
    }
    _drainingIntents = true;
    try {
      do {
        _intentDrainAgain = false;
        while (mounted && !_privateLockedNow) {
          // A media notification/thumbnail tap selects the exact
          // playing tab as-is: no new tab, no navigation, no reload.
          final mediaTabId =
              _stashedMediaTab ??
              await PlatformService.instance.takeOpenMediaTab();
          _stashedMediaTab = null;
          if (mediaTabId != null) {
            if (_privateLockedNow) {
              _stashedMediaTab = mediaTabId;
              break;
            }
            if (!mounted) return;
            _openMediaTab(mediaTabId);
            continue;
          }
          if (!mounted || _privateLockedNow) break;
          // An Add to Home screen tap opens its site in a standard tab,
          // whatever the external-link setting says: the user pinned it
          // from a standard tab and expects that page, not just the app.
          final pinnedUrl =
              _stashedPinnedUrl ??
              await PlatformService.instance.takePinnedShortcut();
          _stashedPinnedUrl = null;
          if (pinnedUrl != null) {
            if (_privateLockedNow) {
              _stashedPinnedUrl = pinnedUrl;
              break;
            }
            if (!mounted) return;
            _openPinnedShortcut(pinnedUrl);
            continue;
          }
          if (!mounted || _privateLockedNow) break;
          // A WEB_SEARCH intent opens a search in a new standard tab, with
          // the default engine.
          final query =
              _stashedWebSearch ??
              await PlatformService.instance.takeWebSearch();
          _stashedWebSearch = null;
          if (query != null) {
            if (_privateLockedNow) {
              _stashedWebSearch = query;
              break;
            }
            if (!mounted) return;
            final engine = ref
                .read(settingsProvider)
                .searchEngineForTab(isOnion: false, isPrivate: false);
            final notifier = ref.read(browserProvider.notifier);
            final id = notifier.createTab(kind: TabKind.standard);
            notifier.navigateTab(id, query, engine: engine);
            continue;
          }
          if (!mounted || _privateLockedNow) break;
          final url =
              _stashedExternalLink ??
              await PlatformService.instance.takeExternalLink();
          _stashedExternalLink = null;
          if (url != null) {
            if (_privateLockedNow) {
              _stashedExternalLink = url;
              break;
            }
            await _openExternalLink(url);
            continue;
          }
          if (!mounted || _privateLockedNow) break;
          final shortcut =
              _stashedShortcut ??
              parseLauncherShortcut(
                await PlatformService.instance.takeShortcut(),
              );
          _stashedShortcut = null;
          if (shortcut != null) {
            if (_privateLockedNow) {
              _stashedShortcut = shortcut;
              break;
            }
            await _runShortcut(shortcut);
            continue;
          }
          break; // all three queues empty
        }
        if (_privateLockedNow) {
          _pendingExternalLink = true;
          _pendingShortcut = true;
        }
      } while (_intentDrainAgain && mounted && !_privateLockedNow);
    } finally {
      _drainingIntents = false;
    }
  }

  /// A launcher-shortcut signal (or startup/unlock replay): drain the queues.
  Future<void> _takeShortcut() => _drainPendingIntents();

  /// An external-link signal (or startup/unlock replay): drain the queues.
  Future<void> _takeExternalLink() => _drainPendingIntents();

  /// Runs one launcher shortcut. Burn asks first, because it wipes everything.
  Future<void> _runShortcut(LauncherShortcut shortcut) async {
    if (_privateLockedNow) {
      _stashedShortcut = shortcut;
      _pendingShortcut = true;
      return;
    }
    if (!mounted) return;
    final browser = ref.read(browserProvider.notifier);
    switch (shortcut) {
      case LauncherShortcut.newPrivateTab:
        browser.createTab(kind: TabKind.privateTab);
      case LauncherShortcut.newOnionTab:
        browser.createTab(kind: TabKind.onion);
      case LauncherShortcut.search:
        browser.createTab(kind: TabKind.privateTab);
        _requestOmniboxFocus();
      case LauncherShortcut.burn:
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: OxideColors.surfaceElevated,
            title: Text(
              'Burn this mode?'.tr,
              style: OxideTypography.screenHeader,
            ),
            content: Text(
              burnConfirmBody(
                burnScopeForState(ref.read(browserProvider)),
                ref.read(settingsProvider).burnRange,
              ),
              style: OxideTypography.settingSubtitle,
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
        if (ok == null && _privateLockedNow) {
          // The lock popped the confirmation; ask again after unlock.
          _stashedShortcut = LauncherShortcut.burn;
          _pendingShortcut = true;
          return;
        }
        if (ok == true && mounted) {
          // The scope is the mode confirmed here, captured before the wipe, not re-decided after it.
          final scope = burnScopeForState(ref.read(browserProvider));
          // No button under the finger here, so the Ember wipe starts where the Fire button sits.
          final size = MediaQuery.sizeOf(context);
          EmberWipe.play(
            context,
            Rect.fromLTWH(size.width - 60, size.height - 70, 48, 48),
            onDone: () => unawaited(_triggerBurn(scope: scope)),
          );
        }
    }
  }

  /// Thumbnail/notification tap: bring the exact playing tab forward.
  /// Selects the existing tab only — never creates, navigates or
  /// reloads it, so playback continues untouched. Unknown or
  /// non-standard ids (untrusted intent extra) are ignored.
  Future<void> _openMediaTab(String tabId) async {
    if (_privateLockedNow) {
      _stashedMediaTab = tabId;
      _pendingExternalLink = true;
      return;
    }
    if (!mounted || tabId.isEmpty) return;
    final matches = ref
        .read(browserProvider)
        .tabs
        .where((t) => t.id == tabId && t.kind == TabKind.standard)
        .toList();
    if (matches.isEmpty) return;
    // The playing page may be parked under Home (its tab model reads
    // oxide://newtab while the session plays on). Fetch the live
    // session so the model can be restored and revealed as-is.
    final live = await HomeMedia.state();
    if (!mounted || _privateLockedNow) return;
    final wasPlaying = live.tabId == tabId && live.playing;
    if (matches.first.url.contains('oxide://') && live.tabId == tabId) {
      ref
          .read(browserProvider.notifier)
          .restoreParkedMediaTab(tabId, live.url, live.title);
    }
    if (_showTabGrid) _closeTabGrid();
    Navigator.of(context).popUntil((route) => route.isFirst);
    ref.read(browserProvider.notifier).selectTab(tabId);
    if (wasPlaying) {
      // Un-parking can suspend the session for a beat; if that paused
      // a track that was playing, resume it. A deliberate pause
      // (wasPlaying false) is never overridden.
      Future<void>.delayed(const Duration(milliseconds: 600), () async {
        final now = await HomeMedia.state();
        if (now.tabId == tabId && now.hasMedia && !now.playing) {
          await HomeMedia.control('play');
        }
      });
    }
  }

  /// Opens an Add to Home screen site in a new standard tab and brings
  /// the browser surface forward: a warm tap must not leave the new tab
  /// hidden behind Settings, a sheet, or the tab grid the user left open.
  void _openPinnedShortcut(String url) {
    if (_privateLockedNow) {
      _stashedPinnedUrl = url;
      _pendingExternalLink = true;
      return;
    }
    if (!mounted) return;
    if (_showTabGrid) _closeTabGrid();
    Navigator.of(context).popUntil((route) => route.isFirst);
    ref
        .read(browserProvider.notifier)
        .createTab(kind: TabKind.standard, url: url);
  }

  /// Opens one external http(s) link in the tab kind from Settings,
  /// or asks first when the setting is "Ask Every Time".
  Future<void> _openExternalLink(String url) async {
    if (_privateLockedNow) {
      _stashedExternalLink = url;
      _pendingExternalLink = true;
      return;
    }
    if (!mounted) return;
    final behavior = ref.read(settingsProvider).externalLinkBehavior;
    TabKind kind = switch (behavior) {
      ExternalLinkBehavior.standardTab => TabKind.standard,
      ExternalLinkBehavior.newPrivateTab => TabKind.privateTab,
      ExternalLinkBehavior.newTorTab => TabKind.onion,
      ExternalLinkBehavior.askEveryTime => TabKind.privateTab,
    };
    if (behavior == ExternalLinkBehavior.askEveryTime) {
      final choice = await _askExternalTabKind(url);
      if (choice == null && _privateLockedNow) {
        // The lock popped the chooser; ask again after unlock.
        _stashedExternalLink = url;
        _pendingExternalLink = true;
        return;
      }
      if (choice == null || !mounted) return;
      kind = choice;
    }
    ref.read(browserProvider.notifier).createTab(kind: kind, url: url);
  }

  Future<TabKind?> _askExternalTabKind(String url) {
    return showDialog<TabKind>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        title: Text(
          'Open link in'.tr,
          style: TextStyle(color: OxideColors.textPrimary),
        ),
        content: Text(
          url,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: OxideColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, TabKind.privateTab),
            child: Text('Private Tab'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, TabKind.standard),
            child: Text('Standard Tab'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel'.tr),
          ),
        ],
      ),
    );
  }

  /// Settings -> native config, burn flag, and native config.
  void _pushSettingsToNative(SettingsState next) {
    ref.read(webViewManagerProvider).applySettings(next);
    ref.read(browserProvider.notifier)
      ..burnOnExit = next.burnOnExit
      ..searchBangsEnabled = next.searchBangsEnabled
      ..autoCloseTabs = next.autoCloseTabs
      ..sleepTabsAfter = next.sleepTabsAfter;
    PlatformService.instance.setNativeConfig({
      'torCircuitDirtiness': torDirtinessSeconds(next.torCircuitIdleTimeout),
      'torBridges': effectiveTorBridges(next),
      'burnOnExit': next.burnOnExit,
      'burnOnExitDelayMs': burnDelayCache,
      'cookieBlocking': next.cookieBlocking.name,
      'shieldLevel': next.shieldLevel.name,
      'httpsMode': next.httpsMode.name,
      'webrtcPolicy': next.webrtcPolicy,
      'stripTrackingParams': next.stripTrackingParams,
      'blockAppDeepLinks': next.blockAppDeepLinkHijacking,
      'cnameCloaking': next.blockCnameCloaking,
      'encryptedDns': next.encryptedDns,
      'strictDns': next.strictDns,
      'locationMode': next.locationMode.name,
      // Container auto-assign rules, host → slot, for the native router.
      'containerRules': jsonEncode(
        ContainerRules.routeMap(next.containerDomainsJson),
      ),
      'desktopDefault': next.siteDesktopDefault == 'Desktop',
      'backgroundPlay': next.backgroundPlay,
      'dnsProviderUri': resolvedEncryptedDnsUrl(
        next.encryptedDnsProvider,
        next.customDnsUrl,
      ),
      'bounceTracking': next.blockBounceTracking,
      // Block Local Network Access. Native sets the Gecko LNA settings.
      'blockLocalNetwork': next.blockLocalNetworkAccess,
      'standardDiskCache': next.standardDiskCache,
      'sitePolicy': jsonEncode(SitePolicySnapshot.fromSettings(next)),
      'filterFiles': enabledFilterFiles(next),
      // Daily auto-update: opt-out, the exact download set for the worker,
      // and the uBlock stand-down override.
      'filterAutoUpdate': next.filterAutoUpdate,
      'filterDownloadItems': filterDownloadItems(next),
      'shieldStandDownWithUblock': next.shieldStandDownWithUblock,
      'customRules': next.customRules,
      // Play update notifications: opt-out + language for the daily
      // background check's notification text.
      'updateReminderEnabled': next.updateReminderEnabled,
      'appLanguage': next.appLanguage.code,
    });
  }

  /// FLAG_SECURE: blocks screenshots and recents previews. it covers not only a private/onion
  /// active tab but also the tab grid while any private/onion tab exists — the grid can switch to the
  /// Private/Tor list (titles + hosts) while a standard tab stays active, and securing the whole grid
  /// visit closes the race between that switch and the platform flag landing.
  void _syncFlagSecure() {
    final browser = ref.read(browserProvider);
    final exposed =
        (browser.activeTab?.isPrivate ?? false) ||
        (_showTabGrid && browser.privateTabs.isNotEmpty);
    final secure =
        exposed && ref.read(settingsProvider).blockScreenshotsPrivate;
    PlatformService.instance.setPrivateFlagSecure(secure);
  }

  void _openTabGrid() {
    if (_privateLockedNow) return;
    HapticFeedback.selectionClick();
    // Refresh the preview of the tab the user is leaving, so the grid shows its latest page.
    final active = ref.read(browserProvider).activeTab;
    if (active != null) {
      unawaited(
        ThumbnailStore.capture(ref.read(webViewManagerProvider), active),
      );
    }
    // One transition system only: the AnimatedSwitcher below zooms the
    // grid in. The old guessed-centre ContainerMorph ran at the same
    // time and landed nowhere near the active card — a visible double
    // animation (animation).
    setState(() => _showTabGrid = true);
    _syncFlagSecure(); // Secure before the grid's first frame can be captured
  }

  void _closeTabGrid() {
    setState(() => _showTabGrid = false);
    _syncFlagSecure();
  }

  /// Opens a site or a search from Home. The same steps as the address bar: the tab takes the
  /// address, its page is shown, then the address is loaded. Without the load, an existing page kept the old site.
  /// Command palette (Ctrl/Cmd+K, or a @-command that reached Home
  /// routing). Never above the private lock.
  void _openCommandPalette([String initialQuery = '']) {
    if (_privateLockedNow || !mounted) return;
    final active = ref.read(browserProvider).activeTab;
    unawaited(
      showCommandPalette(
        context,
        initialQuery: initialQuery,
        host: CommandPaletteHost(
          kind: commandKindOf(active?.kind ?? TabKind.standard),
          currentTabId: active?.id,
          hasPage:
              active != null &&
              active.url.isNotEmpty &&
              !active.url.startsWith('oxide://'),
          isBookmarked: active?.isBookmarked ?? false,
          onOpenUrl: _openFromHome,
          onOpenSettings: (query) {
            final now = ref.read(browserProvider).activeTab;
            if (query == null || (now?.isPrivate ?? false)) {
              _openSettings();
            } else if (!_privateLockedNow) {
              Navigator.of(context).push(
                OxidePageRoute<void>(
                  builder: (_) => SettingsScreen(initialQuery: query),
                ),
              );
            }
          },
          onOpenTabGrid: _openTabGrid,
        ),
      ),
    );
  }

  void _openFromHome(String input) {
    if (_privateLockedNow || input.trim().isEmpty) return;
    // @-commands / >actions typed on Home (including the shell's own Home
    // search prompt) open the palette scoped; they are never searched.
    if (CommandPalette.isCommandInput(input.trim())) {
      _openCommandPalette(input.trim());
      return;
    }
    // An oxide:// address typed on Home is routed here, exactly as in the address bar.
    // It never reaches GeckoView.
    if (OxideUrlMapper.isOxideUrl(input)) {
      unawaited(_openOxideRoute(input));
      return;
    }
    final notifier = ref.read(browserProvider.notifier);
    final current = ref.read(browserProvider).activeTab;
    // The tab's own engine: a Tor or private tab searches with its engine.
    final engine = ref
        .read(settingsProvider)
        .searchEngineForTab(
          isOnion: current?.isOnion ?? false,
          isPrivate: current?.isPrivate ?? false,
        );
    final id = current?.id ?? notifier.createTab(kind: TabKind.standard);
    notifier.navigateTab(id, input, engine: engine);
    // A tab that is already gone ends here, instead of throwing.
    final matches = ref
        .read(browserProvider)
        .tabs
        .where((t) => t.id == id)
        .toList();
    if (matches.isEmpty) return;
    final tab = matches.first;
    // The Home submit starts the navigation trace here (tab id and stage only).
    unawaited(
      GeckoPageChannel.trace(
        id,
        '1_dart_submit',
        persist: !(tab.isOnion || tab.isPrivate),
      ),
    );
    final manager = ref.read(webViewManagerProvider);
    // The page skeleton covers this navigation until its first paint, stop, or error (see BrowserScreen).
    // Begin before the page is ensured/shown, and arm the fallback here in the shell. BrowserScreen
    // may mount only after this, and its ref.listen never fires for the pre-existing transition, so a
    // fallback armed only there can be missed and the skeleton would cover the page for good.
    ref.read(homeTransitionProvider.notifier).begin(id);
    _armHomeTransitionFallback(id, onion: tab.isOnion);
    manager.ensureTab(tab, initialUrl: tab.url);
    unawaited(manager.showAndLoad(id, tab.url));
  }

  /// Unconditional backstop for the Home-transition skeleton, mirroring BrowserScreen's timing
  /// (3500 ms for an onion tab, 2000 ms otherwise, then the 150 ms fade). Token-checked and idempotent,
  /// so it is harmless when BrowserScreen's own fallback also runs.
  void _armHomeTransitionFallback(String tabId, {required bool onion}) {
    _homeTransitionFallbackTimer?.cancel();
    _homeTransitionFadeTimer?.cancel();
    final token = ref.read(homeTransitionProvider)?.token;
    if (token == null) return;
    _homeTransitionFallbackTimer = Timer(
      Duration(milliseconds: onion ? 3500 : 2000),
      () {
        if (!mounted) return;
        final t = ref.read(homeTransitionProvider);
        if (t == null || t.token != token || t.tabId != tabId) return;
        if (t.phase == HomeTransitionPhase.fading) return;
        ref.read(homeTransitionProvider.notifier).fade();
        _homeTransitionFadeTimer?.cancel();
        _homeTransitionFadeTimer = Timer(
          OxideMotion.d(const Duration(milliseconds: 150)),
          () {
            if (!mounted) return;
            final cur = ref.read(homeTransitionProvider);
            if (cur != null && cur.token == token) {
              ref.read(homeTransitionProvider.notifier).clear();
            }
          },
        );
      },
    );
  }

  /// Opens an oxide:// address from Home. Same routing as BrowserScreen._openOxideRoute:
  /// native screens open as pages on top, tabs open in the mode the address names, and an extension's
  /// settings open its real options page in a standard tab.
  Future<void> _openOxideRoute(String text) async {
    final route = OxideUrlMapper.parse(text);
    final notifier = ref.read(browserProvider.notifier);
    void openPage(Widget page) {
      if (!mounted || _privateLockedNow) return;
      Navigator.of(context).push(OxidePageRoute<void>(builder: (_) => page));
    }

    // Extension page addresses reopen the real page too (see
    // BrowserScreen._openOxideRoute); list only on an unmappable address.
    if (route.kind == OxideRouteKind.extensionSettings ||
        route.kind == OxideRouteKind.extensionPage) {
      if (OxideUrlMapper.directory.value.isEmpty) {
        await OxideUrlMapper.refreshDirectory();
        if (!mounted || _privateLockedNow) return;
      }
      final url = OxideUrlMapper.engineUrlFor(text);
      if (url == null) {
        // Unknown extension, or one with no options page. The Extensions list is the graceful target.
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
        if (!_privateLockedNow) _openSettings();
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

  /// Delivers an omnibox-focus request to the layer the user can actually see. On a web page
  /// that is BrowserScreen (via the request counter); on Home the browser screen is parked/invisible
  /// (or not mounted at all), so the request must not go to it — Home's search prompt opens instead.
  /// Delivery is deferred a frame so a just-created tab has rebuilt into its visible layer first,
  /// and the visible layer is re-checked at delivery time.
  void _requestOmniboxFocus() {
    if (_privateLockedNow || _focusDispatchQueued) return;
    _focusDispatchQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusDispatchQueued = false;
      if (!mounted || _privateLockedNow) return;
      final active = ref.read(browserProvider).activeTab;
      final showHome = active == null || active.url == 'oxide://newtab';
      if (!showHome) {
        // The grid overlay is not the visible layer either.
        if (_showTabGrid) _closeTabGrid();
        ref.read(omniboxFocusRequestProvider.notifier).state++;
      } else {
        unawaited(_showHomeSearchPrompt());
      }
    });
  }

  /// The Home search prompt (same shape as HomeScreen's), opened by the shell when a focus request
  /// lands on Home. Submitting opens the address/search in the active tab via _openFromHome,
  /// so the tab's own engine and oxide:// routing apply.
  Future<void> _showHomeSearchPrompt() async {
    if (_homeSearchPromptOpen || !mounted || _privateLockedNow) return;
    if (_showTabGrid) _closeTabGrid();
    _homeSearchPromptOpen = true;
    final controller = TextEditingController();
    final current = ref.read(browserProvider).activeTab;
    final engine = ref
        .read(settingsProvider)
        .searchEngineForTab(
          isOnion: current?.isOnion ?? false,
          isPrivate: current?.isPrivate ?? false,
        );
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (context) {
          return Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(context).viewInsets.bottom,
            ),
            child: OxideGlassSheet(
              solid: current?.kind != TabKind.standard && current != null,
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
                      hintStyle: TextStyle(color: OxideColors.textMuted),
                      prefixIcon: Padding(
                        padding: const EdgeInsets.all(12),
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
                        borderSide: BorderSide(color: OxideColors.borderSubtle),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: OxideColors.accentPrimary,
                        ),
                      ),
                    ),
                    textInputAction: TextInputAction.go,
                    onSubmitted: (v) {
                      final q = v.trim();
                      if (q.isEmpty) return;
                      Navigator.pop(context);
                      _openFromHome(q);
                    },
                  ),
                ],
              ),
            ),
          );
        },
      );
    } finally {
      _homeSearchPromptOpen = false;
      controller.dispose();
    }
  }

  void _openSettings() {
    if (_privateLockedNow) return;
    // Shared Oxide route: same transition as every other secondary screen.
    Navigator.of(context)
        .push(OxidePageRoute<void>(builder: (_) => const SettingsScreen()));
  }

  /// Keyboard shortcuts. Only key-down events count.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final action = browserKeyAction(
      event.logicalKey.keyLabel,
      ctrl: HardwareKeyboard.instance.isControlPressed,
      shift: HardwareKeyboard.instance.isShiftPressed,
      meta: HardwareKeyboard.instance.isMetaPressed,
    );
    if (action == null) return KeyEventResult.ignored;
    // No browser shortcut acts behind the lock (close/reload/create/focus).
    if (_privateLockedNow) return KeyEventResult.handled;
    _runKeyAction(action);
    return KeyEventResult.handled;
  }

  void _runKeyAction(BrowserKeyAction action) {
    if (_privateLockedNow) return;
    final browser = ref.read(browserProvider.notifier);
    final activeId = ref.read(browserProvider).activeTabId;
    switch (action) {
      case BrowserKeyAction.newTab:
        // Same picker as the + button when containers are named.
        showContainerPickerSheet(
          context,
          containerNames: ref.read(settingsProvider).containerNames,
          onNewTab: () {
            browser.createTab();
            _requestOmniboxFocus();
          },
          onNewContainerTab: (slot) {
            browser.createTab(kind: TabKind.standard, containerSlot: slot);
            _requestOmniboxFocus();
          },
        );
      case BrowserKeyAction.newPrivateTab:
        browser.createTab(kind: TabKind.privateTab);
        _requestOmniboxFocus();
      case BrowserKeyAction.closeTab:
        if (activeId != null) browser.closeTab(activeId);
      case BrowserKeyAction.focusAddress:
        _requestOmniboxFocus();
      case BrowserKeyAction.reload:
        if (activeId != null) ref.read(webViewManagerProvider).reload(activeId);
      case BrowserKeyAction.commandPalette:
        _openCommandPalette();
    }
  }

  /// Burn runs now. Every burn entry plays the Ember wipe first, from its own Fire button.
  /// The active tab decides the scope. Only that mode's tabs close and only its data is wiped
  /// (state/burn_scope.dart). The other modes are not touched.
  Future<void> _triggerBurn({BurnScope? scope}) async {
    // No Burn behind the lock. The overlay's own "Close Private Tabs" does not come through here.
    if (_privateLockedNow) return;
    // Re-entrancy guard. The wipe overlays are IgnorePointer, so a double-tap plays two wipes
    // whose onDone callbacks land together; the in-flight flag plus a short cooldown (covering a fast
    // private Burn finishing before the second wipe ends) makes the second trigger a no-op.
    final now = DateTime.now();
    final last = _lastBurnStartedAt;
    if (_burnInFlight ||
        (last != null &&
            now.difference(last) < const Duration(milliseconds: 800))) {
      return;
    }
    _burnInFlight = true;
    _lastBurnStartedAt = now;
    try {
      HapticFeedback.mediumImpact();
      // [scope] is captured by the caller at tap/confirmation time (see _burnCallback and the
      // launcher shortcut), so switching mode during the wipe cannot change what gets burned.
      final effectiveScope =
          scope ?? burnScopeForState(ref.read(browserProvider));
      // History range is captured at Burn start, like the scope.
      final burnSettings = ref.read(settingsProvider);
      // Progress sheet tied to the real burn stages, so Burn visibly does
      // something even from Home with one tab. Non-dismissible while running;
      // on failure it stays with a Close button.
      final progress = ValueNotifier<BurnProgress>(
        BurnProgress(BurnStage.closingTabs, range: burnSettings.burnRange),
      );
      var sheetOpen = true;
      unawaited(
        showModalBottomSheet<void>(
          context: context,
          isDismissible: false,
          enableDrag: false,
          builder: (_) =>
              BurnProgressSheet(progress: progress, scope: effectiveScope),
        ).whenComplete(() => sheetOpen = false),
      );
      // Success toast only on true; on false runBurnScope already
      // showed the failure notice (no double toast).
      final burned = await runBurnScope(
        ref,
        effectiveScope,
        onProgress: (p) => progress.value = p,
        range: burnSettings.burnRange,
      );
      if (!mounted) return;
      if (burned) {
        // Let the check + summary land, then close and toast the counts.
        await Future<void>.delayed(
          OxideMotion.reduced
              ? const Duration(milliseconds: 350)
              : const Duration(milliseconds: 950),
        );
        if (sheetOpen && mounted) Navigator.of(context).pop();
        if (mounted) {
          OxideToast.show(
            context,
            burnSummaryFor(effectiveScope, progress.value),
          );
        }
      }
    } finally {
      _burnInFlight = false;
    }
  }

  /// The onBurn callback handed to Home / BrowserScreen / the tab grid. The scope is captured
  /// when the callback is built — i.e. for the mode on screen when the Fire button is tapped, since the
  /// caller reads widget.onBurn at tap time and holds that closure through the wipe. A mode switch
  /// during the wipe rebuilds the shell with a new callback but cannot retarget the wipe already playing.
  VoidCallback _burnCallback() {
    final scope = burnScopeForState(ref.read(browserProvider));
    return () => unawaited(_triggerBurn(scope: scope));
  }

  /// Starts or stops Tor from Settings > Tor Activation Mode.
  /// All Private Tabs: on while any private or onion tab is open. Always On: on from launch.
  /// Disabled: off, and onion tabs stay blocked (fail closed).
  /// Bridge lines sent to Tor. Empty unless custom bridges are selected.
  static List<String> effectiveTorBridges(SettingsState s) =>
      s.torBridge == TorBridge.custom
      ? BridgeLines.parse(s.torBridgeLines).lines
      : const <String>[];

  static bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _syncTorActivation() {
    final settings = ref.read(settingsProvider);
    final tor = ref.read(torProvider.notifier);
    final running = ref.read(torProvider).phase != TorPhase.off;
    final blocked = torBridgeUnavailable(settings.torBridge)
        ? torBridgeUnavailableMessage(settings.torBridge)
        : null;
    // (Private isolation): only an onion tab may start Tor. A regular Private tab never does, and
    // neither does a standard tab. The Tor Routing Mode setting no longer widens this rule. Its old labels
    // still describe the previous behaviour; the owner decides what the setting should do (see AUDIT.md).
    // The opt-in prewarm setting is the one exception — it
    // starts the daemon at launch (after onboarding) so onion tabs open
    // instantly. It does not route standard/private tabs through Tor;
    // routing stays per-tab in the route extension, fail-closed.
    final wantsTor = torWantedFor(
      ref.read(browserProvider).tabs.map((t) => t.kind),
      prewarmOnLaunch: settings.torPrewarmOnLaunch,
      onboardingComplete: settings.hasCompletedOnboarding,
    );
    if (!wantsTor) {
      if (running) tor.stop();
      return;
    }
    if (blocked != null) {
      // Stop any running Tor first, then show the error without starting it.
      if (running) {
        tor.stop().then((_) => tor.ensureRunning(blockedReason: blocked));
      } else {
        tor.ensureRunning(blockedReason: blocked);
      }
      return;
    }
    tor.ensureRunning();
  }

  /// Save-password prompt. Shown once, by the shell, whichever tab submitted the login.
  Future<void> _showLoginSave(LoginSaveRequest req) async {
    // The dialog names the site and username, so it never shows over the lock.
    // It is queued and shown after unlock instead (dropped if the private tabs are burned).
    if (_privateLockedNow) {
      _pendingLoginSave = req;
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        title: Text(
          req.updating ? 'Update saved password?'.tr : 'Save login?'.tr,
          style: OxideTypography.screenHeader,
        ),
        content: Text(
          (ref.read(settingsProvider).passwordProvider == 'Bitwarden'
                  ? '{0} · {1}\nSaved to your Bitwarden server after you enter your master password. Nothing is stored in Oxide.'
                  : '{0} · {1}\nStored in the encrypted vault after you confirm with your fingerprint or face.')
              .trf([
                _displaySiteKey(req.site),
                req.username.isEmpty ? '(no user name)'.tr : req.username,
              ]),
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Not now'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Save'.tr),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final settings = ref.read(settingsProvider);
    if (settings.passwordProvider == 'Bitwarden') {
      final masterCtrl = TextEditingController();
      final codeCtrl = TextEditingController();
      try {
        var needs2fa = false;
        int? provider2fa;
        while (true) {
          final go = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: OxideColors.surfaceElevated,
              title: Text(
                'Save to Bitwarden'.tr,
                style: OxideTypography.screenHeader,
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: masterCtrl,
                    obscureText: true,
                    autofocus: !needs2fa,
                    decoration: InputDecoration(
                      labelText: 'Master password'.tr,
                    ),
                  ),
                  if (needs2fa) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: codeCtrl,
                      keyboardType: TextInputType.number,
                      autofocus: true,
                      decoration: InputDecoration(
                        labelText: 'Two-step code'.tr,
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text('Cancel'.tr),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text('Save'.tr),
                ),
              ],
            ),
          );
          if (go != true || !mounted) return;
          int? nextProvider;
          final err = await BitwardenClient.saveLogin(
            server: settings.bitwardenServer,
            email: settings.bitwardenEmail,
            masterPassword: masterCtrl.text,
            site: req.site,
            username: req.username,
            password: req.password,
            twoFactorCode: codeCtrl.text.isEmpty ? null : codeCtrl.text,
            twoFactorProvider: provider2fa,
            onTwoFactor: (p) => nextProvider = p,
          );
          if (!mounted) return;
          if (err == 'needs_2fa') {
            needs2fa = true;
            provider2fa = nextProvider;
            continue;
          }
          OxideToast.show(
            context,
            err == null
                ? 'Login saved for {0}.'.trf([_displaySiteKey(req.site)])
                : err.tr,
          );
          return;
        }
      } finally {
        masterCtrl.clear();
        codeCtrl.clear();
        masterCtrl.dispose();
        codeCtrl.dispose();
      }
    }
    final err = await VaultStore.instance.saveLogin(
      site: req.site,
      username: req.username,
      password: req.password,
    );
    if (!mounted) return;
    OxideToast.show(
      context,
      err == null
          ? 'Login saved for {0}.'.trf([_displaySiteKey(req.site)])
          : 'Could not save the login.'.tr,
    );
  }

  @override
  Widget build(BuildContext context) {
    // ---- Wiring: native bridge, settings sync, private-session hooks ----
    ref.listen<String?>(noticeProvider, (prev, next) {
      if (next == null) return;
      ref.read(noticeProvider.notifier).state = null;
      if (_privateLockedNow) return; // No toast content over the lock
      OxideToast.show(context, next);
    });
    // Run what was queued while locked, once the lock opens. A queued login save is dropped
    // when the lock ended by burning/closing the private tabs rather than by unlocking.
    ref.listen<bool>(privateLockedProvider, (prev, next) {
      if (prev != true || next) return;
      final loginSave = _pendingLoginSave;
      _pendingLoginSave = null;
      if (loginSave != null &&
          ref.read(browserProvider).privateTabs.isNotEmpty) {
        unawaited(_showLoginSave(loginSave));
      }
      if (_pendingExternalLink) {
        _pendingExternalLink = false;
        unawaited(_takeExternalLink());
      }
      if (_pendingShortcut) {
        _pendingShortcut = false;
        unawaited(_takeShortcut());
      }
      // Restore shortcut focus if nothing else (a dialog, a field) has claimed it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && FocusManager.instance.primaryFocus == null) {
          _shellFocusNode.requestFocus();
        }
      });
    });
    ref.listen<LoginSaveRequest?>(loginSaveRequestProvider, (prev, next) {
      if (next == null) return;
      ref.read(loginSaveRequestProvider.notifier).state = null;
      unawaited(_showLoginSave(next));
    });
    ref.watch(platformBridgeProvider);

    ref.listen<SettingsState>(settingsProvider, (prev, next) {
      _pushSettingsToNative(next);
      // Turning sleeping tabs on (or shortening the timer) applies to
      // tabs already past the window at once, not a minute later.
      if (prev?.sleepTabsAfter != next.sleepTabsAfter) {
        ref.read(browserProvider.notifier).sleepDueTabsNow();
      }
      // The screenshot block applies at once, not only at the next tab switch.
      if (prev?.blockScreenshotsPrivate != next.blockScreenshotsPrivate) {
        _syncFlagSecure();
      }
      if (prev?.torActivation != next.torActivation ||
          prev?.torPrewarmOnLaunch != next.torPrewarmOnLaunch ||
          prev?.hasCompletedOnboarding != next.hasCompletedOnboarding ||
          prev?.torBridge != next.torBridge) {
        _syncTorActivation();
      }
      // Bridges are read at bootstrap, so a change while Tor runs needs a restart.
      if (prev != null &&
          !_sameList(effectiveTorBridges(prev), effectiveTorBridges(next))) {
        if (ref.read(torProvider).phase != TorPhase.off) {
          ref.read(torProvider.notifier).stop().then((_) {
            if (mounted) _syncTorActivation();
          });
        }
      }
    });

    // Tor came up: reload onion tabs that were held back while the proxy was not active.
    ref.listen<TorPhase>(torProvider.select((t) => t.phase), (prev, next) {
      if (next == TorPhase.connected && prev != TorPhase.connected) {
        final mgr = ref.read(webViewManagerProvider);
        for (final t
            in ref.read(browserProvider).tabs.where((t) => t.isOnion)) {
          mgr.reload(t.id);
        }
      }
    });

    ref.listen<TabKind?>(
      browserProvider.select((s) => s.activeTab?.kind),
      (prev, next) => _syncFlagSecure(),
    );
    // Grid mode switches and private-tab count changes while the grid is open re-sync too.
    // Registered before the private-count listener below on purpose:
    // _onTabModeChangedForLock reads _lastPrivateCount to tell
    // "switching to existing private tabs" from "creating the first".
    ref.listen<TabKind>(browserProvider.select((s) => s.tabSwitcherMode), (
      prev,
      next,
    ) {
      if (prev != null) _onTabModeChangedForLock(prev, next);
      _syncFlagSecure();
    });

    // Opening or switching to an onion tab starts Tor in the same frame, even on oxide://newtab.
    // The kind alone does not change between two onion tabs, so the active tab id is watched too.
    ref.listen<String?>(browserProvider.select((s) => s.activeTab?.id), (
      prev,
      next,
    ) {
      if (next == null) return;
      if (ref.read(browserProvider).activeTab?.isOnion == true) {
        _syncTorActivation();
      }
    });

    // Persistent burn notification while any private/onion tab exists.
    ref.listen<int>(browserProvider.select((s) => s.privateTabs.length), (
      prev,
      next,
    ) {
      _lastPrivateCount = next;
      if (next > 0) {
        final hasOnion = ref.read(browserProvider).tabs.any((t) => t.isOnion);
        final mode = hasOnion ? 'onion' : 'private';
        // The notice shows how many tabs are open. The permission is asked once, when the first tab opens.
        if ((prev ?? 0) == 0) {
          // The permission prompt can resolve after the last private tab has closed (which
          // already stopped the service). Re-read the current state instead of starting it with the
          // stale mode/count captured here.
          PlatformService.instance.requestNotificationPermission().then((_) {
            if (!mounted) return;
            final current = ref.read(browserProvider);
            final count = current.privateTabs.length;
            if (count == 0) {
              PlatformService.instance.stopBurnService();
              return;
            }
            final currentMode = current.tabs.any((t) => t.isOnion)
                ? 'onion'
                : 'private';
            PlatformService.instance.startBurnService(
              currentMode,
              count: count,
            );
          });
        } else {
          PlatformService.instance.startBurnService(mode, count: next);
        }
      } else {
        PlatformService.instance.stopBurnService();
      }
      _syncFlagSecure(); // Grid exposure follows the private-tab count
    });

    // Speed Dial and History icons are fetched only while Tor is off.
    FaviconFetcher.allowed = ref.read(torProvider).phase == TorPhase.off;
    ref.listen<TorStatus>(torProvider, (_, next) {
      FaviconFetcher.allowed = next.phase == TorPhase.off;
    });

    // (Private isolation): opening or closing a Private tab no longer touches Tor. The old listener
    // on the private tab count was a Tor trigger for regular Private tabs, so it was removed.
    // Tor Tabs Only follows onion tabs opening and closing.
    ref.listen<int>(
      browserProvider.select((s) => s.tabs.where((t) => t.isOnion).length),
      (prev, next) => _syncTorActivation(),
    );
    final browser = ref.watch(browserProvider);
    ref.watch(settingsProvider); // keep shell reactive to settings changes
    final active = browser.activeTab;

    // Ensure there is always at least one standard tab.
    // (BrowserNotifier initializes one, but guard anyway.)
    final TabModel? effective = active;

    final bool showHome =
        effective == null || effective.url == 'oxide://newtab';
    if (!showHome) _lastWebTabId = effective.id;
    // Background Play: Home (new-tab tab, page parked under it), the tab
    // grid and the private lock all cover the page without swapping its
    // Gecko surface, so native is told here; a full-screen route above
    // the shell (Settings, …) reports through mediaPageRouteCovered.
    // Covered = a playing standard tab is background audio and its media
    // notification controls show at once; uncovered back onto that page
    // stops them. Deduped inside _syncMediaPageCovered.
    _mediaShellCovered =
        showHome ||
        _showTabGrid ||
        (ref.watch(privateLockedProvider) && browser.privateTabs.isNotEmpty);
    _syncMediaPageCovered();
    TabModel? webTab = effective;
    if (showHome) {
      webTab = null;
      for (final t in browser.tabs) {
        if (t.id == _lastWebTabId) webTab = t;
      }
    }
    // Latest snapshot of the page that Home covers (transitions pass).
    final homeCover = showHome && webTab != null
        ? ThumbnailStore.bytesFor(webTab.id)
        : null;
    // A swipe handoff covers the incoming page until its session is active.
    final handoff = ref.watch(swipeHandoffProvider);
    final handoffCover =
        webTab != null && handoff != null && handoff.tabId == webTab.id
        ? handoff.bytes
        : null;

    // Captured at build time, so the grid's Fire button holds the scope of the mode on
    // screen when tapped, through its wipe (see _burnCallback).
    final gridBurn = _burnCallback();

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleRootBack();
      },
      child: Focus(
        focusNode: _shellFocusNode,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Scaffold(
          backgroundColor: OxideColors.bgCanvas,
          resizeToAvoidBottomInset: false,
          body: Stack(
            children: [
              // Home and the web page share one stack. The page is always mounted and laid
              // out, never Offstage, so its GeckoView keeps its session. Home is an opaque layer above it, present
              // only while showHome is true. Each side fades over 260 ms.
              // Not Positioned: the stack's size comes from its non-positioned children (the old IndexedStack was
              // expanded). SizedBox.expand fills the body the same way.
              PredictiveBackPreview(
                // Web-history / Home / background Back previews as the
                // whole shell shrinking, like the platform window preview.
                actions: const {
                  RootBackAction.webBack,
                  RootBackAction.goHome,
                  RootBackAction.background,
                },
                child: SizedBox.expand(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // The parked browser under Home is invisible, so it takes no touches, no
                      // focus, and no semantics — assistive tech cannot operate the wrong tab.
                      IgnorePointer(
                        ignoring: showHome,
                        child: ExcludeSemantics(
                          excluding: showHome,
                          child: ExcludeFocus(
                            excluding: showHome,
                            child: _ShellFade(
                              visible: !showHome,
                              fade: false,
                              child: webTab == null
                                  ? const SizedBox.shrink()
                                  : BrowserScreen(
                                      // One key for every tab. The page's GeckoView stays mounted; a tab change
                                      // swaps the session in that view (GeckoPage.didUpdateWidget) instead of recreating it.
                                      key: const ValueKey('browser_page'),
                                      tab: webTab,
                                      parked: showHome,
                                      handoffCover: handoffCover,
                                      onOpenSettings: _openSettings,
                                      onOpenTabGrid: _openTabGrid,
                                      onBurn: _burnCallback(),
                                    ),
                            ),
                          ),
                        ),
                      ),
                      // Home fades in over the last page's snapshot. When Home is hidden it takes no touches
                      // (IgnorePointer) and its opacity is 0, so it paints nothing over the page.
                      IgnorePointer(
                        ignoring: !showHome,
                        child: ExcludeSemantics(
                          excluding: !showHome,
                          child: ExcludeFocus(
                            excluding: !showHome,
                            child: _ShellFade(
                              visible: showHome,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  if (homeCover != null)
                                    ColoredBox(
                                      color: const Color(0xFF121212),
                                      child: Image.memory(
                                        homeCover,
                                        fit: BoxFit.cover,
                                        gaplessPlayback: true,
                                      ),
                                    ),
                                  HomeScreen(
                                    key: ValueKey(
                                      'home_${ref.watch(activeProfileIdProvider)}_${effective?.id ?? 'none'}',
                                    ),
                                    onOpenSettings: _openSettings,
                                    onOpenTabGrid: _openTabGrid,
                                    onBurn: _burnCallback(),
                                    onOpenUrl: _openFromHome,
                                    onSearch: _openFromHome,
                                    onOpenMediaTab: _openMediaTab,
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
              ),

              // Tab grid overlay. while it animates out it is already invisible chrome,
              // so it takes no touches or semantics once closed.
              IgnorePointer(
                ignoring: !_showTabGrid,
                child: ExcludeSemantics(
                  excluding: !_showTabGrid,
                  child: PredictiveBackPreview(
                    // The grid itself shrinks/fades, revealing the page
                    // or Home Back returns to.
                    actions: const {RootBackAction.closeTabGrid},
                    fade: true,
                    child: AnimatedSwitcher(
                      // The single grid transition: a 260 ms emphasized
                      // zoom-fade in, 200 ms out. Opening and picking a
                      // card both ride this — no second morph on top.
                      duration: OxideMotion.d(
                        const Duration(milliseconds: 260),
                      ),
                      reverseDuration: OxideMotion.d(
                        const Duration(milliseconds: 200),
                      ),
                      switchInCurve: OxideMotion.emphasizedDecelerate,
                      switchOutCurve: OxideMotion.emphasizedAccelerate,
                      transitionBuilder: (child, anim) {
                        return FadeTransition(
                          opacity: anim,
                          child: ScaleTransition(
                            scale: Tween<double>(
                              begin: 0.96,
                              end: 1.0,
                            ).animate(anim),
                            child: child,
                          ),
                        );
                      },
                      child: _showTabGrid
                          ? TabGridScreen(
                              key: const ValueKey('tabgrid'),
                              onClose: _closeTabGrid,
                              onOpenSettings: () {
                                _closeTabGrid();
                                _openSettings();
                              },
                              // Scope captured for the mode on screen at tap time (see _burnCallback);
                              // the grid closes first, as before.
                              onBurn: () {
                                _closeTabGrid();
                                gridBurn();
                              },
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),

              // The Biometric Tab Lock overlay is rendered in main.dart, above the root
              // Navigator, so routes and dialogs cannot sit over it. It is not part of this Stack.
            ],
          ),
        ),
      ),
    );
  }
}

/// Asks the user whether an add-on may be added, with its permissions listed.
/// The engine is always answered: allowed or refused. Shown from the app shell, so it works from
/// any screen (the Extensions screen or a store page).
Future<void> showAddonPromptDialog(
  BuildContext context,
  AddonPrompt prompt, {
  VoidCallback? onAnswered,
}) async {
  // The install sheet replaces the raw AlertDialog (see widgets/addon_install_sheet.dart).
  final allow = await showAddonInstallSheet(context, prompt);
  // Mark answered before sending, so a throw from the send itself
  // is never retried as a second (refusal) answer by the caller.
  onAnswered?.call();
  await AddonService.answerPrompt(prompt.promptId, allow);
}

/// Origin site key for display — strip only a leading `https://`;
/// `http://localhost:3000` stays fully visible. Never used for storage.
String _displaySiteKey(String site) =>
    site.startsWith('https://') ? site.substring('https://'.length) : site;

/// Fades a child in or out (260 ms, as the Home and browser switch was before). Visibility does the
/// switch; this only softens the arrival.
class _ShellFade extends StatelessWidget {
  const _ShellFade({
    required this.visible,
    required this.child,
    this.fade = true,
  });

  final bool visible;
  final Widget child;

  /// False for the layer holding the GeckoView platform view. An
  /// AnimatedOpacity ancestor can stop Flutter creating the platform view
  /// on first navigation (the session then never attaches and the load
  /// stays queued at 15%), so that layer switches with Visibility instead:
  /// no opacity layer, state and size kept while parked under Home.
  final bool fade;

  @override
  Widget build(BuildContext context) {
    // Whichever layer is hidden takes no touches and exposes no
    // semantics, in both directions (call sites also exclude focus).
    return IgnorePointer(
      ignoring: !visible,
      child: ExcludeSemantics(
        excluding: !visible,
        child: fade
            ? AnimatedOpacity(
                opacity: visible ? 1 : 0,
                duration: OxideMotion.d(const Duration(milliseconds: 260)),
                curve: Curves.easeOutCubic,
                child: child,
              )
            : Visibility(
                visible: visible,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                child: child,
              ),
      ),
    );
  }
}
