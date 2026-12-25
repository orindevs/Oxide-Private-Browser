import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/download_item.dart';
import 'load_error_text.dart';
import 'profiles.dart';
import 'userscripts.dart';

/// Commands and events for GeckoView pages. Native side: `GeckoPageBridge.kt`.
/// What a successful [GeckoPageChannel.activate] reports. A page that cannot be shown is an error
/// instead: it throws, and native also sends an error event for the tab.
enum GeckoActivation { shown, pending }

class GeckoPageChannel {
  GeckoPageChannel._();

  /// Calls for one tab run one after another, in the order they were made. A slow openTab is never
  /// overtaken by the activate or load that follows it, so Home -> URL -> Home keeps its order. Other tabs are not
  /// held up. A failed call does not block the calls after it.
  static final Map<String, Future<void>> _tabQueue = {};

  /// Bumped when a tab's close actually runs. A call queued before the close that only gets
  /// its turn afterwards (because close stopped waiting, see [_closeWait]) is skipped instead
  /// of resurrecting the closed tab. Tab ids are unique per session, so a later tab never
  /// inherits an old epoch; the map is pruned to the most recent closes.
  static final Map<String, int> _tabEpoch = {};

  /// How long close/stop wait for earlier queued calls before running anyway. Channel calls
  /// normally finish in milliseconds; a hung call must not keep a closed (or burned) tab's
  /// page alive, or make stop useless, forever.
  static const Duration _closeWait = Duration(seconds: 2);

  static Future<T> _inOrder<T>(
    String tabId,
    Future<T> Function() call, {
    Duration? waitTimeout,
    T Function()? ifClosed,
  }) {
    final epoch = _tabEpoch[tabId] ?? 0;
    final previous = _tabQueue[tabId] ?? Future<void>.value();
    final gate = waitTimeout == null
        ? previous
        : previous.timeout(waitTimeout, onTimeout: () {});
    final result = gate.then<T>((_) {
      if (ifClosed != null && (_tabEpoch[tabId] ?? 0) != epoch) {
        return ifClosed();
      }
      return call();
    });
    final tail = result.then<void>((_) {}, onError: (_) {});
    _tabQueue[tabId] = tail;
    unawaited(
      tail.whenComplete(() {
        if (identical(_tabQueue[tabId], tail)) _tabQueue.remove(tabId);
      }),
    );
    return result;
  }

  /// Auto-hide bottom bar: tells GeckoView how tall the bottom bar is, in device pixels.
  /// Both values are 0 when auto-hide is off. Never throws: with no native view or no channel, the call is skipped.
  static Future<void> setDynamicToolbar({
    required int maxHeightPx,
    required int bottomClipPx,
  }) async {
    try {
      await _methods.invokeMethod<Object?>('setDynamicToolbar', {
        'maxHeightPx': maxHeightPx,
        'bottomClipPx': bottomClipPx,
      });
    } catch (_) {
      // No native view yet, or no channel (tests): there is nothing to tell.
    }
  }

  static const String viewType = 'org.oxide.browser/gecko_view';
  static const MethodChannel _methods = MethodChannel(
    'org.oxide.browser/gecko',
  );
  static const EventChannel _events = EventChannel(
    'org.oxide.browser/gecko_events',
  );

  /// One broadcast hub over the single native event listener. Every getter filters this stream, so
  /// there is one EventChannel listen() no matter how many consumers subscribe.
  static StreamController<GeckoPageEvent>? _hub;
  static StreamSubscription<dynamic>? _hubSource;
  static Timer? _hubRetry;
  static Duration _hubRetryDelay = const Duration(milliseconds: 250);

  /// Opens the one native event listener. Called at install (main) and lazily by the getters. Safe to call again.
  static void installEventHub() {
    if (_hub != null) return;
    final hub = StreamController<GeckoPageEvent>.broadcast();
    _hub = hub;
    _hubRetryDelay = const Duration(milliseconds: 250);
    _listenHub(hub);
  }

  static void _listenHub(StreamController<GeckoPageEvent> hub) {
    _hubSource = _events.receiveBroadcastStream().listen(
      (raw) {
        _hubRetryDelay = const Duration(milliseconds: 250);
        final GeckoPageEvent event;
        try {
          event = GeckoPageEvent.fromRaw(raw);
        } catch (_) {
          return; // a malformed event is dropped; the rest of the stream continues
        }
        if (!hub.isClosed) hub.add(event);
      },
      onError: (Object error) {
        // A native stream error (engine restart, channel teardown) is contained here: it is
        // never forwarded to consumers (none of them handle stream errors), the hub and its
        // listeners stay alive, and the native listener is reopened after a short backoff.
        // Native sends only names; nothing from the page is logged here.
        if (!identical(_hub, hub) || hub.isClosed) return;
        final source = _hubSource;
        _hubSource = null;
        unawaited(source?.cancel() ?? Future<void>.value());
        _hubRetry?.cancel();
        final delay = _hubRetryDelay;
        _hubRetryDelay = delay * 2 > const Duration(seconds: 30)
            ? const Duration(seconds: 30)
            : delay * 2;
        _hubRetry = Timer(delay, () {
          _hubRetry = null;
          if (identical(_hub, hub) && !hub.isClosed && _hubSource == null) {
            _listenHub(hub);
          }
        });
      },
      onDone: () {
        // The native stream ended: end every consumer, and forget the hub so the next read opens a new listener.
        if (identical(_hub, hub)) {
          _hub = null;
          _hubSource = null;
          _hubRetry?.cancel();
          _hubRetry = null;
        }
        if (!hub.isClosed) hub.close();
      },
    );
  }

  /// Test-only: closes the hub so a test starts from a clean state.
  @visibleForTesting
  static Future<void> resetEventHubForTest() async {
    _hubRetry?.cancel();
    _hubRetry = null;
    await _hubSource?.cancel();
    await _hub?.close();
    _hubSource = null;
    _hub = null;
  }

  static Stream<GeckoPageEvent> get _allEvents {
    installEventHub();
    return _hub!.stream;
  }

  /// Opens a tab's page in the one shared view. Idempotent. Returns true only when the page was
  /// created by this call; [url] is loaded only then, so switching back to a tab never reloads it.
  static Future<bool> openTab(
    String tabId, {
    String? url,
    bool tor = false,
    bool isPrivate = false,
    int? containerSlot,
    bool routable = false,
    String? profileId,
  }) {
    // Capture the profile synchronously, before queueing: a profile
    // switch landing while this call waits behind a slow one for the
    // same tab must not redirect the tab into the new profile's
    // website-data context.
    final effectiveProfileId = profileId ?? Profiles.cachedActiveId;
    return _inOrder(tabId, () async {
      final r = await _methods.invokeMethod<Object?>('openTab', {
        'tabId': tabId,
        'url': url,
        'tor': tor,
        'private': isPrivate,
        'containerSlot': containerSlot,
        'routable': routable,
        // Standard tabs run in the active profile's website-data
        // context; private/Tor tabs ignore it natively.
        'profileId': effectiveProfileId,
      });
      return r == true;
    }, ifClosed: () => false);
  }

  /// Shows an opened tab in the shared view by swapping its session. Returns [GeckoActivation.pending]
  /// when the view is not on screen yet; the view then shows the active tab as soon as it is created. Throws a
  /// PlatformException with code `no_tab` (the tab is not open yet) or `no_page` (it could not be shown; native has
  /// sent an error event, so the tab shows its card with Retry).
  /// [pane] is 'primary' (the active tab's surface, the default) or
  /// 'secondary' (the split-view second surface). A secondary activation
  /// never moves the primary/active pointer.
  static Future<GeckoActivation> activate(
    String tabId, {
    String pane = 'primary',
  }) => _inOrder(tabId, () async {
    final r = await _methods.invokeMethod<Object?>('activate', {
      'tabId': tabId,
      'pane': pane,
    });
    return r == 'shown' ? GeckoActivation.shown : GeckoActivation.pending;
  }, ifClosed: () => GeckoActivation.pending);

  /// Ends split view natively: the secondary surface lets go of its session
  /// (the tab stays open as a background tab). Never throws.
  static Future<void> clearSecondary() async {
    try {
      await _methods.invokeMethod<void>('clearSecondary');
    } catch (_) {
      // No native side (a test): there is no secondary surface to clear.
    }
  }

  /// Records and loads [url] in the tab's page. Throws PlatformException `no_tab` when the tab is not open yet,
  /// and `no_page` when the page could not be created (native has sent an error event for the tab).
  static Future<void> load(String tabId, String url) => _inOrder(
    tabId,
    () => _methods.invokeMethod<void>('load', {'tabId': tabId, 'url': url}),
    ifClosed: () {},
  );

  static Future<void> reload(String tabId) => _inOrder(
    tabId,
    () => _methods.invokeMethod<void>('reload', {'tabId': tabId}),
    ifClosed: () {},
  );

  /// The tab goes to Home. Its native page is released, so no old content can show under the next
  /// address. Errors are ignored: without a native side there is nothing to release.
  static Future<void> goHome(String tabId) => _inOrder(tabId, () async {
    try {
      await _methods.invokeMethod<void>('goHome', {'tabId': tabId});
    } catch (_) {}
  }, ifClosed: () {});

  /// One line of the navigation trace ([nav-trace]) in the native Debug logs. Carries the tab id and a
  /// fixed stage name only, never an address. [persist] is false for private and Tor tabs, so their lines stay in
  /// memory. Not queued behind other calls, so tracing never delays a navigation.
  static Future<void> trace(
    String tabId,
    String stage, {
    bool persist = true,
  }) async {
    try {
      await _methods.invokeMethod<void>('trace', {
        'tabId': tabId,
        'stage': stage,
        'persist': persist,
      });
    } catch (_) {}
  }

  static Future<void> back(String tabId) => _inOrder(
    tabId,
    () => _methods.invokeMethod<void>('back', {'tabId': tabId}),
  );

  static Future<void> forward(String tabId) => _inOrder(
    tabId,
    () => _methods.invokeMethod<void>('forward', {'tabId': tabId}),
  );

  /// Edge-swipe preview: the last picture of [url] in this tab, or null if none was kept.
  static Future<Uint8List?> snapshotFor(String tabId, String url) => _methods
      .invokeMethod<Uint8List>('snapshotFor', {'tabId': tabId, 'url': url});

  /// Addresses one step back and one step forward in this tab's session history.
  static Future<({String? back, String? forward})> historyTargets(
    String tabId,
  ) async {
    final m = await _methods.invokeMapMethod<String, dynamic>(
      'historyTargets',
      {'tabId': tabId},
    );
    return (back: m?['back'] as String?, forward: m?['forward'] as String?);
  }

  /// Queued behind earlier calls for the tab, but never waits longer than [_closeWait]:
  /// a hung earlier call must not keep the closed tab's page (and its private state) alive.
  /// When close runs, the tab epoch moves on, so earlier calls still stuck in the queue are
  /// skipped when their turn finally comes instead of recreating the page.
  /// True only when native reports the session disposed and its context
  /// wipe issued ({ok: true}). The reply used to be discarded
  /// (invokeMethod<void>), so a wipe_timeout still read as success and
  /// Burn claimed private/Tor data was wiped when it may not have been.
  static Future<bool> close(String tabId) => _inOrder(tabId, () async {
    _tabEpoch[tabId] = (_tabEpoch[tabId] ?? 0) + 1;
    while (_tabEpoch.length > 256) {
      _tabEpoch.remove(_tabEpoch.keys.first);
    }
    final r = await _methods.invokeMapMethod<String, dynamic>('close', {
      'tabId': tabId,
    });
    return r?['ok'] == true;
  }, waitTimeout: _closeWait);

  static Future<void> stop(String tabId) => _inOrder(
    tabId,
    () => _methods.invokeMethod<void>('stop', {'tabId': tabId}),
    waitTimeout: _closeWait,
  );

  /// App-wide text size in percent (applies to every GeckoView page).
  static Future<void> setTextZoom(int percent) =>
      _methods.invokeMethod<void>('setTextZoom', {'percent': percent});

  /// Automatic Font Size Boost: GeckoView font inflation on desktop-formatted pages.
  static Future<void> setFontInflation(bool on) =>
      _methods.invokeMethod<void>('setFontInflation', {'on': on});

  /// Find in page: {count, index} with the match counts. An empty query
  /// clears the highlight. [backwards] searches for the previous match
  /// (; native passes GeckoSession.FINDER_FIND_BACKWARDS).
  static Future<Map<String, dynamic>?> find(
    String tabId,
    String query, {
    bool backwards = false,
  }) => _methods.invokeMapMethod<String, dynamic>('find', {
    'tabId': tabId,
    'query': query,
    'backwards': backwards,
  });

  /// Global Privacy Control from Settings: sent to the shield extension, which adds the header on page loads.
  /// Identity Shield: chosen phone identity and languages for the
  /// native side. Null values restore the phone's real ones.
  static Future<void> setIdentity({
    String? userAgent,
    List<String>? locales,
    String? fppOverrides,
  }) => _methods.invokeMethod<void>('setIdentity', {
    'userAgent': userAgent,
    'locales': locales,
    'fppOverrides': fppOverrides,
  });
  static Future<void> setGpc(bool on) =>
      _methods.invokeMethod<void>('setGpc', {'on': on});
  static Future<void> setLiteMode(bool on) =>
      _methods.invokeMethod<void>('setLiteMode', {'on': on});

  static Future<void> clearFind(String tabId) =>
      _methods.invokeMethod<void>('clearFind', {'tabId': tabId});

  /// Reader Mode extraction. Returns {json: <article JSON>} or null.
  static Future<Map<String, dynamic>?> extractReader(String tabId) async {
    final res = await _methods.invokeMapMethod<String, dynamic>(
      'extractReader',
      {'tabId': tabId},
    );
    return res;
  }

  /// Translation of the active tab. [engine] defaults to 'bergamot'
  /// (offline; page text never leaves the phone, [packsRoot] is the
  /// downloaded-pack directory). Pass 'google' ONLY when the user opted
  /// in: page text is then sent to Google and [packsRoot] is unused.
  /// [from] may be 'auto' (page lang). Returns {ok, count, from, to} or
  /// {ok: false, error} where error may be 'missing_pack:<pair>',
  /// 'unknown_source_language', 'same_language', 'google_http_<status>',
  /// 'google_network', …
  static Future<Map<String, dynamic>> translatePage(
    String tabId, {
    required String from,
    required String to,
    required String packsRoot,
    String engine = 'bergamot',
  }) async {
    final res = await _methods.invokeMapMethod<String, dynamic>(
      'translatePage',
      {
        'tabId': tabId,
        'from': from,
        'to': to,
        'packsRoot': packsRoot,
        'engine': engine,
      },
    );
    return res ?? {'ok': false, 'error': 'engine_unavailable'};
  }

  /// Local page-language detection for the translation offer bar.
  /// Returns {ok, lang, confidence}; page text stays in the extension
  /// and is not sent to Google merely to decide whether to offer.
  static Future<Map<String, dynamic>> detectPageLanguage(String tabId) async {
    final res = await _methods.invokeMapMethod<String, dynamic>(
      'detectPageLanguage',
      {'tabId': tabId},
    );
    return res ?? {'ok': false, 'error': 'engine_unavailable'};
  }

  /// "Show original": restore the active tab's original text.
  static Future<Map<String, dynamic>> restoreOriginal(String tabId) async {
    final res = await _methods.invokeMapMethod<String, dynamic>(
      'restoreOriginal',
      {'tabId': tabId},
    );
    return res ?? {'ok': false, 'error': 'engine_unavailable'};
  }

  /// True once, after the first switch to this engine. Reading it clears it.
  static Future<bool> takeMigrationNotice(String tabId) async =>
      await _methods.invokeMethod<bool>('takeMigrationNotice', {
        'tabId': tabId,
      }) ??
      false;

  /// Prints the loaded page through Android's print service. Callers refuse private and onion tabs first.
  static Future<void> print(String tabId) =>
      _methods.invokeMethod<void>('print', {'tabId': tabId});

  /// Desktop site on or off (.13). Reloads the page.
  /// Fills a vault login into the page (login item). The page script finds the fields.
  /// [expectedOrigin] is the origin key Dart matched the credential on
  /// it is sent through so native/JS can refuse the fill
  /// when the page has navigated to a different origin since the match.
  /// Null keeps the legacy call shape (native derives the origin itself).
  static Future<void> fillLogin(
    String tabId,
    String user,
    String pass, {
    String? expectedOrigin,
  }) => _methods.invokeMethod<void>('fillLogin', {
    'tabId': tabId,
    'user': user,
    'pass': pass,
    if (expectedOrigin != null) 'expectedOrigin': expectedOrigin,
  });

  static Future<void> fillProfile(
    String tabId,
    Map<String, String> fields, {
    required String expectedOrigin,
  }) => _methods.invokeMethod<void>('fillProfile', {
    'tabId': tabId,
    'fields': fields,
    'expectedOrigin': expectedOrigin,
  });

  /// Events with no tab (site icons). Each event carries its page address in [GeckoPageEvent.url].
  static Stream<GeckoPageEvent> get globalEvents => _allEvents.where(
    (event) => event.tabId.isEmpty && event.type == 'favicon',
  );

  /// Pages that advertise an OpenSearch engine. Each event carries the page in [GeckoPageEvent.url]
  /// and the description address in [GeckoPageEvent.href]. Sent only while Tor is off.
  static Stream<GeckoPageEvent> get openSearchEvents => _allEvents.where(
    (event) => event.tabId.isEmpty && event.type == 'opensearch',
  );

  /// Tor off means site icons may be fetched. Any other Tor state (starting, on, error) turns them off.
  static Future<void> setIconsAllowed(bool on) =>
      _methods.invokeMethod<void>('setIconsAllowed', {'on': on});

  /// Popup tabs native already created: the event's tabId is new,
  /// so per-tab routing ([eventsFor]) would drop it. Consumers adopt the tab
  /// model under that id and show it; they must not call [openTab] for it
  /// (the native tab exists, so openTab returns false). [GeckoPageEvent.kind]
  /// is 'normal'|'private'|'tor', [GeckoPageEvent.slot] the container slot.
  static Stream<GeckoPageEvent> get popupEvents =>
      _allEvents.where((event) => event.type == 'popupTab');

  /// Login fill results: native forwards the page script's
  /// fillResult as {type: loginFillResult, ok, origin, reason}; the raw
  /// JS type name is accepted too, defensively.
  static Stream<GeckoPageEvent> get fillResultEvents => _allEvents.where(
    (event) => event.type == 'loginFillResult' || event.type == 'fillResult',
  );

  /// Blocked-request events (shield, on GeckoView). `url` is the page address the request was
  /// made for. The app matches it to open tabs, because the extension cannot name a tab.
  static Stream<GeckoPageEvent> get blockedEvents => _allEvents.where(
    (event) => event.tabId.isEmpty && event.type == 'blocked',
  );

  /// Load-lifecycle events for the local network log / data meter:
  /// page start/stop/error, shield blocks (any tab id: native now names the
  /// owning tab when it can) and HTTPS-Only redirect refusals. Consumers must
  /// apply the private/onion/container rules before recording anything.
  static Stream<GeckoPageEvent> get networkEvents => _allEvents.where(
    (event) => const {
      'start',
      'stop',
      'error',
      'blocked',
      'https_only',
    }.contains(event.type),
  );

  /// Page rules script: fingerprinting, site overrides, accessibility, WebRTC. Empty turns it off.
  static Future<void> setPageRules(String code) =>
      _methods.invokeMethod<void>('setPageRules', {'code': code});

  /// Page tweaks script: dark mode, cookie banner, paywall, SponsorBlock. Normal tabs only.
  static Future<void> setPageTweaks(String code) =>
      _methods.invokeMethod<void>('setPageTweaks', {'code': code});

  /// Address of the page now shown in a tab. Null when the tab has no page.
  static Future<String?> currentUrl(String tabId) async {
    final r = await _methods.invokeMapMethod<String, dynamic>('currentUrl', {
      'tabId': tabId,
    });
    return r?['url'] as String?;
  }

  /// Tab status: {exists, isolated}. `isolated` is true only for a Tor tab (its own context).
  static Future<Map<String, dynamic>?> status(String tabId) =>
      _methods.invokeMapMethod<String, dynamic>('status', {'tabId': tabId});

  /// Fixed page action: {ok, value}. Names are allowlisted natively
  /// (readText, scrollTop, scrollBottom, pageMetrics, scrollToY,
  /// pageArchive, fingerprintProbe, zapStart, zapPoll, zapCancel,
  /// darkenOn, darkenOff);
  /// [arg] is scrollToY's offset.
  static Future<Map<String, dynamic>?> runPageAction(
    String tabId,
    String action, {
    int? arg,
  }) => _methods.invokeMapMethod<String, dynamic>('runPageAction', {
    'tabId': tabId,
    'action': action,
    if (arg != null) 'arg': arg,
  });

  /// Full-page screenshot: scroll-stitched JPEG written
  /// natively to the user-picked [uri]. {ok, width, height, shots,
  /// truncated, reason}. Standard tabs only; native refuses isolated
  /// (private/Tor) sessions.
  static Future<Map<String, dynamic>> fullPageScreenshot(
    String tabId,
    String uri,
  ) async {
    final res = await _methods.invokeMapMethod<String, dynamic>(
      'fullPageScreenshot',
      {'tabId': tabId, 'uri': uri},
    );
    return res ?? {'ok': false, 'reason': 'engine_unavailable'};
  }

  /// Pull-to-refresh on or off for one tab.
  static Future<void> setPullToRefresh(String tabId, bool enabled) =>
      _methods.invokeMethod<void>('setPullToRefresh', {
        'tabId': tabId,
        'enabled': enabled,
      });

  /// Cookie mode for the whole engine: 'all' or 'third_party' (the cookie rule is app-wide in GeckoView).
  static Future<void> setCookieMode(String mode) =>
      _methods.invokeMethod<void>('setCookieMode', {'mode': mode});

  /// Viewport thumbnail for the tab switcher: {ok, bytes}.
  static Future<Map<String, dynamic>?> snapshot(String tabId) =>
      _methods.invokeMapMethod<String, dynamic>('snapshot', {'tabId': tabId});

  /// Certificate details: {ok, cert}.
  static Future<Map<String, dynamic>?> certificate(String tabId) => _methods
      .invokeMapMethod<String, dynamic>('certificate', {'tabId': tabId});

  /// Save Offline on GeckoView (owner decision: as a PDF). [uri] is the file the user picked.
  static Future<bool> savePdf(String tabId, String uri) async {
    final res = await _methods.invokeMapMethod<String, dynamic>('savePdf', {
      'tabId': tabId,
      'uri': uri,
    });
    return res?['ok'] == true;
  }

  /// Sends the enabled userscripts to the sandboxed extension.
  static Future<void> pushUserscripts() async {
    try {
      await _methods.invokeMethod<void>('setUserscripts', {
        'code': UserscriptBundle.build(UserscriptStore.current),
      });
    } catch (_) {
      // The engine side is not ready yet. The next change or page start sends it again.
    }
  }

  static Future<void> setDesktop(String tabId, bool on, {bool reload = true}) =>
      _inOrder(
        tabId,
        () => _methods.invokeMethod<void>('setDesktop', {
          'tabId': tabId,
          'on': on,
          'reload': reload,
        }),
      );

  /// Per-site JavaScript for the next page loaded in this tab.
  static Future<void> setJavaScript(String tabId, bool on) => _inOrder(
    tabId,
    () => _methods.invokeMethod<void>('setJavaScript', {
      'tabId': tabId,
      'on': on,
    }),
  );

  /// Tab-state updates for one tab (address, loading flag, progress), in the same shape the
  /// Sent to `updateTabFromWebView` (name kept from the old WebView engine).
  static Stream<GeckoPageUpdate> updatesFor(String tabId) {
    final tracker = GeckoLoadTracker();
    return eventsFor(tabId)
        .map(tracker.apply)
        .where((u) => u.url != null || u.isLoading != null);
  }

  /// Events for one tab. Other tabs' events are dropped here.
  static Stream<GeckoPageEvent> eventsFor(String tabId) =>
      _allEvents.where((event) => event.tabId == tabId);
}

/// One event from a GeckoView page. [type] is `url` (address changed) or `stop` (load finished).
class GeckoPageEvent {
  final String tabId;
  final String type;
  final String? url;
  final bool? ok;

  /// Error category for `error` events (see `geckoErrorCategory` in native code).
  final String? category;

  /// Short error code for `error` events on Tor tabs, such as NET_TIMEOUT. It names the code only.
  final String? code;

  /// Page title for `title` events.
  final String? title;

  /// Scroll offset from the top and change since the last scroll event (`scroll` events).
  final double? y;
  final double? dy;

  /// Whether the page asks for the toolbar to stay on screen (`scroll` events; GeckoDisplay.shouldPinOnScreen).
  final bool? pinned;

  /// Login submit payload (`loginSubmit` events): {"u": user, "p": password}.
  final String? json;

  /// Container slot the link belongs to (`containerRoute` events).
  final int? slot;

  /// Site icon PNG (`favicon` events, 32 px).
  final Uint8List? png;

  /// OpenSearch description address (`opensearch` events, https only).
  final String? href;

  /// Back and forward availability (`nav_state` events). Null when the event does not carry it.
  final bool? canBack;
  final bool? canForward;

  /// Long-press details (`longpress` events): image or media source, alt text, and element kind.
  final String? src;
  final String? alt;
  final String? kind;

  /// Load progress 0.100 for `progress` events.
  final double? value;

  /// Fullscreen toggle (`fullscreen` events from GeckoSession.ContentDelegate.onFullScreen).
  final bool? fullscreen;

  /// Blocked subresource host (`blocked` events from ShieldExtension).
  final String? blockedHost;

  /// Opener tab (`popupTab` events). Null for other events.
  final String? openerTabId;

  /// Document origin (`fillResult` events). Null for other events.
  final String? origin;

  /// Owning tab kind label (`blocked` events, batch A): 'standard', 'private',
  /// 'tor' or 'container' when native could name the session, else null.
  final String? tabKind;

  /// Navigation counter from native. It moves on at each page start. Events of an older
  /// navigation carry a smaller number and are ignored by [GeckoLoadTracker]. 0 when not sent.
  final int nav;

  const GeckoPageEvent({
    required this.tabId,
    required this.type,
    this.nav = 0,
    this.url,
    this.ok,
    this.category,
    this.code,
    this.title,
    this.y,
    this.dy,
    this.pinned,
    this.json,
    this.slot,
    this.png,
    this.href,
    this.canBack,
    this.canForward,
    this.value,
    this.src,
    this.alt,
    this.kind,
    this.fullscreen,
    this.blockedHost,
    this.openerTabId,
    this.origin,
    this.tabKind,
  });

  factory GeckoPageEvent.fromRaw(Object? raw) {
    final map = Map<Object?, Object?>.from(raw as Map);
    return GeckoPageEvent(
      tabId: map['tabId'] as String? ?? '',
      type: map['type'] as String? ?? '',
      nav: (map['nav'] as num?)?.toInt() ?? 0,
      url: map['url'] as String?,
      ok: map['ok'] as bool?,
      category: map['category'] as String?,
      code: map['code'] as String?,
      title: map['title'] as String?,
      y: (map['y'] as num?)?.toDouble(),
      dy: (map['dy'] as num?)?.toDouble(),
      pinned: map['pinned'] as bool?,
      json: map['json'] as String?,
      // popupTab names it containerSlot; containerRoute names it slot.
      slot: ((map['slot'] ?? map['containerSlot']) as num?)?.toInt(),
      png: map['png'] is Uint8List ? map['png'] as Uint8List : null,
      href: map['href'] as String?,
      canBack: map['canBack'] as bool?,
      canForward: map['canForward'] as bool?,
      value: (map['value'] as num?)?.toDouble(),
      src: map['src'] as String?,
      alt: map['alt'] as String?,
      kind: map['kind'] as String?,
      fullscreen: map['on'] as bool?,
      blockedHost: map['blockedHost'] as String?,
      openerTabId: map['openerTabId'] as String?,
      origin: map['origin'] as String?,
      tabKind: map['tabKind'] as String?,
    );
  }
}

/// Turns one tab's native load events into loading state (extended).
/// One tracker per tab subscription, so there is one loading state. A navigation is identified by [GeckoPageEvent.nav]:
/// events of an older navigation are ignored ([isStale]), so a late stop or progress cannot change the newer load.
/// Progress only rises within a navigation. A load ends only at a real `stop` or `error`. Progress reaching 100
/// does not end it (the page's own stop does). A `slow` event does not end it either.
class GeckoLoadTracker {
  bool _loading = false;
  double _progress = 0;
  int _nav = 0;

  /// True when [event] belongs to an older navigation than the newest one already seen for this tab.
  bool isStale(GeckoPageEvent event) => event.nav < _nav;

  GeckoPageUpdate apply(GeckoPageEvent event) {
    if (isStale(event)) return const GeckoPageUpdate();
    if (event.nav > _nav) _nav = event.nav;
    switch (event.type) {
      case 'start':
        _loading = true;
        // 0.05, not 0. The bar is visible from the first frame of a load (the top bar shows it
        // as indeterminate while below 0.08).
        _progress = 0.05;
        return GeckoPageUpdate(
          url: event.url,
          isLoading: true,
          progress: _progress,
        );
      case 'progress':
        if (!_loading) return const GeckoPageUpdate();
        final raw = (event.value ?? 0.0) / 100;
        // 100 is the end of the page's load. The load finishes here; a stop after it is a no-op.
        if (raw >= 1) return _finish();
        final fraction = raw < 0 ? 0.0 : raw;
        if (fraction > _progress) _progress = fraction;
        return GeckoPageUpdate(isLoading: true, progress: _progress);
      case 'stop':
      case 'error':
        return _finish();
      case 'slow':
        return const GeckoPageUpdate();
      default:
        return GeckoPageUpdate.fromEvent(event);
    }
  }

  bool get loading => _loading;
  double get progress => _progress;

  /// Completes the loading state without a stop event (the post-first-paint settle in GeckoPage).
  GeckoPageUpdate settle() => _loading ? _finish() : const GeckoPageUpdate();

  GeckoPageUpdate _finish() {
    _loading = false;
    _progress = 1.0;
    return const GeckoPageUpdate(isLoading: false, progress: 1.0);
  }
}

/// Tab-state change from a GeckoView page. Null fields mean "no change".
class GeckoPageUpdate {
  final String? url;
  final String? title;
  final bool? isLoading;
  final double? progress;

  const GeckoPageUpdate({this.url, this.title, this.isLoading, this.progress});

  factory GeckoPageUpdate.fromEvent(GeckoPageEvent event) {
    switch (event.type) {
      case 'start':
        return GeckoPageUpdate(url: event.url, isLoading: true, progress: 0.0);
      case 'url':
        return GeckoPageUpdate(url: event.url);
      case 'title':
        return GeckoPageUpdate(title: event.title);
      case 'stop':
        return const GeckoPageUpdate(isLoading: false, progress: 1.0);
      default:
        return const GeckoPageUpdate();
    }
  }
}

/// File name for a download from [url]: the last path part, or `download` when there is none.
String geckoFileNameFor(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasScheme) return 'download';
  final last = uri.pathSegments.isEmpty ? '' : uri.pathSegments.last;
  if (last.isEmpty) return 'download';
  // pathSegments are already percent-decoded once; decoding again would turn a crafted
  // %252e%252e%252f into ./ so the segment is only sanitised, never re-decoded.
  return sanitizeDownloadFileName(last);
}

/// Error card text for a GeckoView error category.
String geckoErrorMessage(
  String? category, {
  bool onion = false,
  bool tor = false,
  bool offline = false,
}) {
  // GeckoView's own offline error (and a connectivity check that found no
  // connection) gets the clear offline wording, never "site did not respond".
  if (offline || category == 'offline') {
    return offlineLoadMessage(tor: tor || onion);
  }
  // The tab's page could not be created or shown. Retry rebuilds it from the tab's address.
  if (category == 'view') {
    return onion
        ? 'Tor could not show this page. Try again.'
        : 'This page could not be shown. Try again.';
  }
  // The page kept redirecting between addresses the policy refuses
  // (or in a loop), so the load was stopped instead of bouncing forever.
  if (category == 'policy_loop') {
    return onion
        ? 'Tor stopped this page because it kept redirecting in a loop. Try again, or get a new circuit.'
        : 'This page kept redirecting in a loop, so it was stopped. Check the address and try again.';
  }
  // The page stopped making progress after its automatic retry. Retry or a new circuit.
  if (category == 'stalled') {
    return onion
        ? 'Tor stopped loading this page. Try again, or get a new circuit.'
        : 'This page stopped loading. Try again.';
  }
  // Map each category to the Chromium-style error code that already has that wording.
  final code = switch (category) {
    'host' => -2,
    'network' => -6,
    'scheme' => -10,
    'certificate' => -11,
    _ => 0,
  };
  return loadErrorMessage(code, onion: onion, tor: tor);
}
