import 'dart:async';

import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';

import '../services/gecko_engine.dart';
import '../services/thumbnail_store.dart';
import 'page_skeleton.dart';
import 'oxide_toast.dart';

/// Hosts one tab's GeckoView page (native `GeckoPageView`) as a Flutter platform view.
/// Hybrid composition, and every gesture goes to the page. Page changes (address, loading,
/// progress) go to [onUpdate] while the widget is on screen.
/// How long a load may stay open after its first paint before its indicator is completed.
const Duration kPostFcpSettleDelay = Duration(milliseconds: 2000);

/// The progress a load must have reached for the post-first-paint settle to complete it.
const double kPostFcpSettleProgress = 0.80;

/// One timer for the post-first-paint settle. It is armed by a first paint;
/// later progress RE-ARMS it ( progress after first paint is the normal order, and
/// cancelling there meant the settle almost never fired). Only start/stop/error cancel.
class PostFcpSettle {
  PostFcpSettle(this._onSettle);

  final void Function() _onSettle;
  Timer? _timer;

  bool get armed => _timer != null;

  void arm() {
    _timer?.cancel();
    _timer = Timer(kPostFcpSettleDelay, () {
      _timer = null;
      _onSettle();
    });
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}

class GeckoPage extends StatefulWidget {
  final String tabId;

  /// Which native surface hosts this page: 'primary' (the active tab) or
  /// 'secondary' (the split-view second pane). Each pane is its own
  /// GeckoView platform view; a tab's session moves between them on swap.
  final String pane;

  /// Address the page starts with (already through the request policy; null for a new tab).
  final String? initialUrl;
  final ValueChanged<GeckoPageUpdate>? onUpdate;

  /// Every page event (downloads, long-press, full-screen, errors), in arrival order.
  final ValueChanged<GeckoPageEvent>? onEvent;

  /// App-wide text size in percent (Settings text scale x 100).
  final int textZoomPercent;

  /// True for an onion (Tor) tab: private mode, its own context, and routed through Tor.
  final bool isTor;

  /// A private tab (not Tor). Native side keeps it in its own private context.
  final bool isPrivate;

  /// The native page for this tab was created now (not when it is only shown again).
  final VoidCallback? onCreated;

  /// Called once this tab's session is active in the shared view (after activate finishes). Used to fade out
  /// a snapshot cover (transitions pass).
  final VoidCallback? onActivated;

  /// Kept for callers. The native page lives on after its tab leaves the screen, so this is not called.
  final VoidCallback? onDisposed;

  /// Called with the zoom percent this widget pushes to the engine,
  /// so the caller's applied-zoom cache stays in sync. Optional.
  final ValueChanged<int>? onZoomApplied;

  /// Container slot for a standard tab in a container; null otherwise.
  final int? containerSlot;

  /// True for a standard tab. Only these send links that belong to a container to another container.
  final bool routable;

  const GeckoPage({
    super.key,
    required this.tabId,
    this.pane = 'primary',
    this.initialUrl,
    this.onUpdate,
    this.onEvent,
    this.textZoomPercent = 100,
    this.isTor = false,
    this.isPrivate = false,
    this.onCreated,
    this.onActivated,
    this.onDisposed,
    this.onZoomApplied,
    this.containerSlot,
    this.routable = false,
  });

  @override
  State<GeckoPage> createState() => _GeckoPageState();
}

class _GeckoPageState extends State<GeckoPage> with WidgetsBindingObserver {
  StreamSubscription<GeckoPageEvent>? _events;

  /// The tracker of the current subscription. The settle timer reads its state.
  GeckoLoadTracker _tracker = GeckoLoadTracker();
  late final PostFcpSettle _settle = PostFcpSettle(_onSettle);

  /// True once the current load has painted; progress then re-arms the settle.
  bool _fcpSeen = false;

  /// Snapshot/skeleton cover held over the page from backgrounding until
  /// the compositor surface has repainted after return (Recents/other
  /// app). Without it the destroyed TextureView surface shows black.
  /// Standard tabs use their in-memory thumbnail; private/Tor never have
  /// one, so they get the skeleton. Null = no cover.
  Uint8List? _resumeCover;
  bool _resumeCoverArmed = false;
  bool _resumeCoverFading = false;
  Timer? _resumeCoverTimer;

  /// True between the resumed lifecycle event and the cover fading:
  /// only a paint signal in this window may end the cover (a load's
  /// fcp while backgrounded says nothing about the surface).
  bool _resumeCoverAwaitingPaint = false;

  /// A real page has been seen in this tab (initial address or a
  /// start/url event), so a resume cover is worth arming. A blank
  /// new-tab page gets no skeleton flash on return.
  bool _seenPage = false;

  /// False while the app is backgrounded (paused/hidden). Showing a tab
  /// then — Burn Now from the private-tab notification syncs Dart state
  /// and rebuilds the shell onto the surviving standard tab — swapped the
  /// Gecko surface and looked like returning to the playing tab, which
  /// stopped its background-audio service and killed the video. The show
  /// is deferred to resume instead: openTab is idempotent and activate
  /// only rebinds the live session, so reopening never reloads the page.
  bool _appResumed = true;

  /// Tab last confirmed shown on this pane, and whether a show was
  /// deferred while backgrounded. Returning from the phone Home screen
  /// must not re-open/re-activate a tab that is already shown: that
  /// extra activate restarted native surface recovery on every return
  /// and the page visibly refreshed. Native resume rebind (activity
  /// onResume / window focus) still repaints the live session; Dart
  /// only re-shows when a show was actually deferred (Burn while
  /// backgrounded) or the tab was never confirmed shown.
  String? _shownTabId;
  bool _showDeferred = false;

  /// Fallback only: native emits `painted` once the compositor frame
  /// is back (capturePixels probe), and fcp also ends the cover. The
  /// old fixed 3s hold left the skeleton up long after content had
  /// repainted; 1.2s bounds the worst case (private/Tor, dark pages
  /// the probe cannot tell from black).
  static const Duration _resumeCoverFallback = Duration(milliseconds: 1200);
  static const Duration _resumeCoverFade = Duration(milliseconds: 120);

  void _fadeResumeCover() {
    if (!_resumeCoverArmed || _resumeCoverFading) return;
    _resumeCoverAwaitingPaint = false;
    _resumeCoverTimer?.cancel();
    if (!mounted) return;
    setState(() => _resumeCoverFading = true);
    _resumeCoverTimer = Timer(_resumeCoverFade, () {
      if (!mounted) return;
      setState(() {
        _resumeCoverArmed = false;
        _resumeCoverFading = false;
        _resumeCover = null;
      });
    });
  }

  /// A fresh thumbnail landed while the cover is up: swap the
  /// skeleton for the snapshot immediately instead of waiting.
  void _onThumbnailRevision() {
    if (!mounted || !_resumeCoverArmed || _resumeCover != null) return;
    if (widget.isPrivate || widget.isTor) return;
    final bytes = ThumbnailStore.bytesFor(widget.tabId);
    if (bytes != null) setState(() => _resumeCover = bytes);
  }

  /// Completes a load that stays stuck after its first paint (blocked trackers never send its stop).
  void _onSettle() {
    if (!mounted) return;
    if (!_tracker.loading || _tracker.progress < kPostFcpSettleProgress) return;
    widget.onUpdate?.call(_tracker.settle());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appResumed =
        lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _seenPage = widget.initialUrl != null;
    ThumbnailStore.revision.addListener(_onThumbnailRevision);
    _subscribe();
    GeckoPageChannel.setTextZoom(widget.textZoomPercent);
    widget.onZoomApplied?.call(widget.textZoomPercent);
    GeckoPageChannel.pushUserscripts();
    unawaited(_showTab());
  }

  /// Opens this tab's page once in the shared view and shows it by a session swap.
  /// Switching tabs never reloads a page: its session, scroll position and history are kept.
  Future<void> _showTab({bool force = false}) async {
    if (!_appResumed) {
      _showDeferred = true; // deferred: resume re-shows (see _appResumed)
      return;
    }
    final tabId = widget.tabId;
    // Already shown and nothing was deferred: a plain return from the
    // phone Home screen. Do not touch the session at all.
    if (!force && !_showDeferred && _shownTabId == tabId) return;
    _showDeferred = false;
    try {
      final created = await GeckoPageChannel.openTab(
        tabId,
        url: widget.initialUrl,
        tor: widget.isTor,
        isPrivate: widget.isPrivate,
        containerSlot: widget.isTor ? null : widget.containerSlot,
        routable: widget.routable,
      );
      if (!mounted || tabId != widget.tabId) return;
      if (created) widget.onCreated?.call();
      final activation = await GeckoPageChannel.activate(
        tabId,
        pane: widget.pane,
      );
      // Only a confirmed showing counts: a pending activation (no
      // surface yet) must retry when the platform view is created.
      if (activation == GeckoActivation.shown) _shownTabId = tabId;
      if (mounted && tabId == widget.tabId) widget.onActivated?.call();
    } catch (_) {
      // 'no_tab' (the page is not open yet) or no native side (a test): the tab keeps its address and
      // shows when the view is created. 'no_page': native has already sent the tab's error card.
    }
    if (!mounted || tabId != widget.tabId) return;
    _showMigrationNoticeOnce();
  }

  /// One-time notice after the switch to the new engine: old WebView sign-ins were cleared.
  Future<void> _showMigrationNoticeOnce() async {
    final show = await GeckoPageChannel.takeMigrationNotice(widget.tabId);
    if (show && mounted) {
      OxideToast.show(
        context,
        'Sites will ask you to sign in again. Old sign-ins were cleared once.',
      );
    }
  }

  @override
  void didUpdateWidget(covariant GeckoPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tabId != widget.tabId || oldWidget.pane != widget.pane) {
      _shownTabId = null;
      _events?.cancel();
      _subscribe();
      unawaited(_showTab());
    }
    if (oldWidget.textZoomPercent != widget.textZoomPercent) {
      GeckoPageChannel.setTextZoom(widget.textZoomPercent);
      widget.onZoomApplied?.call(widget.textZoomPercent);
    }
  }

  /// One loading state per subscription. Events of an older navigation reach neither the
  /// tracker nor the screen, so they cannot overwrite a newer URL, progress or loading state.
  void _subscribe() {
    _settle.cancel();
    _fcpSeen = false;
    final tracker = GeckoLoadTracker();
    _tracker = tracker;
    _events = GeckoPageChannel.eventsFor(widget.tabId).listen((event) {
      if (tracker.isStale(event)) return;
      final update = tracker.apply(event);
      // First paint arms the settle; progress after it restarts the
      // quiet period instead of cancelling it outright. _onSettle still
      // requires >= kPostFcpSettleProgress before completing the load.
      if (event.type == 'start' || event.type == 'url') _seenPage = true;
      switch (event.type) {
        case 'painted':
          // Native compositor probe: the surface has a real frame
          // again after resume. End the cover now, not on a timer.
          if (_resumeCoverAwaitingPaint) _fadeResumeCover();
          break;
        case 'fcp':
          _fcpSeen = true;
          _settle.arm();
          if (_resumeCoverAwaitingPaint) _fadeResumeCover();
          break;
        case 'progress':
          if (_fcpSeen && tracker.loading) {
            _settle.arm();
          } else if (!tracker.loading) {
            _settle.cancel();
          }
          break;
        case 'start':
        case 'stop':
        case 'error':
          _fcpSeen = false;
          _settle.cancel();
          break;
      }
      if (update.url != null ||
          update.title != null ||
          update.isLoading != null ||
          update.progress != null) {
        widget.onUpdate?.call(update);
      }
      widget.onEvent?.call(event);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Resume black screen: backgrounding destroys the platform view's
    // surface while the session stays alive. Arm the snapshot cover as
    // the app leaves so it is already up on the first frame back, and
    // fade it on the native `painted` signal (or fcp), with a short
    // fallback timer only. Re-showing the tab re-activates the
    // session; the page is not reloaded.
    if (!mounted) return;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // Share chooser / permission dialogs are translucent activities:
      // on some OEM builds the app only goes inactive (never paused),
      // yet the TextureView surface is still destroyed and returning
      // showed a black page. Arm the cover on inactive too; resumed
      // fades it on the native painted signal / fallback.
      if (state != AppLifecycleState.inactive) _appResumed = false;
      if (!_seenPage) return;
      _resumeCoverTimer?.cancel();
      _resumeCoverAwaitingPaint = false;
      setState(() {
        _resumeCoverArmed = true;
        _resumeCoverFading = false;
        _resumeCover = (widget.isPrivate || widget.isTor)
            ? null
            : ThumbnailStore.bytesFor(widget.tabId);
      });
    } else if (state == AppLifecycleState.resumed) {
      _appResumed = true;
      unawaited(_showTab());
      if (!_resumeCoverArmed) return;
      // Pick up a snapshot captured while backgrounding.
      _onThumbnailRevision();
      _resumeCoverAwaitingPaint = true;
      _resumeCoverTimer?.cancel();
      _resumeCoverTimer = Timer(_resumeCoverFallback, _fadeResumeCover);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ThumbnailStore.revision.removeListener(_onThumbnailRevision);
    _resumeCoverTimer?.cancel();
    _settle.cancel();
    _events?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final page = PlatformViewLink(
      // One key per pane, never per tab. A tab change is a session swap in this
      // view, so the platform view is not recreated and no page reloads. Split view adds the
      // secondary pane's own view alongside the primary one.
      key: ValueKey('gecko_shared_view_${widget.pane}'),
      viewType: GeckoPageChannel.viewType,
      surfaceFactory: (context, controller) => AndroidViewSurface(
        controller: controller as AndroidViewController,
        gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
          Factory<OneSequenceGestureRecognizer>(() => EagerGestureRecognizer()),
        },
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      ),
      onCreatePlatformView: (params) {
        // back to initAndroidView (TLHC). initExpensiveAndroidView gave a grey #2A2A2E
        // screen after goHome teardown. The change to initExpensiveAndroidView is reverted.
        final controller = PlatformViewsService.initAndroidView(
          id: params.id,
          viewType: GeckoPageChannel.viewType,
          layoutDirection: TextDirection.ltr,
          creationParams: <String, Object?>{
            'tabId': widget.tabId,
            'pane': widget.pane,
            'url': widget.initialUrl,
            'tor': widget.isTor,
            'containerSlot': widget.isTor ? null : widget.containerSlot,
            'routable': widget.routable,
          },
          creationParamsCodec: const StandardMessageCodec(),
          onFocus: () => params.onFocusChanged(true),
        );
        controller.addOnPlatformViewCreatedListener((id) {
          params.onPlatformViewCreated(id);
          // The native surface exists now. If _showTab ran before it did,
          // activate reported "pending" and a queued first load would wait
          // forever; showing the tab again attaches the session and flushes
          // that load. Forced: a recreated platform view (activity/surface
          // teardown while backgrounded) must rebind even when this tab was
          // shown before, in case the native tab itself is gone.
          if (mounted) unawaited(_showTab(force: true));
        });
        return controller..create();
      },
    );
    if (!_resumeCoverArmed) return page;
    return Stack(
      fit: StackFit.expand,
      children: [
        page,
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: _resumeCoverFading ? 0 : 1,
              duration: _resumeCoverFade,
              child: _resumeCover != null
                  ? Image.memory(
                      _resumeCover!,
                      fit: BoxFit.cover,
                      alignment: Alignment.topCenter,
                      gaplessPlayback: true,
                    )
                  : const PageSkeleton(),
            ),
          ),
        ),
      ],
    );
  }
}
