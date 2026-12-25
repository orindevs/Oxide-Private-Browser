import 'page_context.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/settings_model.dart';
import '../models/tab_model.dart';
import 'anti_fingerprint.dart';
import 'location_privacy.dart';
import 'gecko_engine.dart';
import 'request_policy.dart';
import 'cookie_consent.dart';
import 'site_boosts.dart';
import 'site_policy.dart';
import 'web_extensions.dart';
import 'vault_store.dart';
import 'youtube_ad_script.dart';

typedef PageStateCallback = void Function(
  String tabId, {
  String? url,
  String? title,
  bool? isLoading,
  double? progress,
  bool? canGoBack,
  bool? canGoForward,
});

/// Result of a find-in-page request. [index] is 1-based; both are 0 when nothing matched.
class FindResult {
  final int count;
  final int index;
  const FindResult(this.count, this.index);
}

class _TabState {
  final String tabId;
  bool onion;
  bool isPrivate;

  /// Container slot for a standard tab, or null. A container tab is sensitive
  /// for Undo purposes: its session must die when the tab closes.
  int? containerSlot;
  bool desktop = false;
  bool created = false;

  /// Sequence of the newest [WebViewManager.load] for this tab. A load that
  /// resumes after the http-warning dialog with an older sequence has been
  /// superseded and must not navigate.
  int loadSeq = 0;

  /// URL to load when the page is (re)created or the next load call finds no page yet.
  String? pendingUrl;

  /// Plain-http URL waiting for the user's choice (Balanced). Loaded once the page exists.
  String? pendingHttp;

  _TabState(this.tabId, this.onion, this.isPrivate);
}

/// Dart side of the web pages (one GeckoView page per tab, native `GeckoPageView`).
/// The Android WebView engine was removed, so this class now talks only to GeckoView.
/// The class keeps its name because the rest of the app uses it by that name. It keeps per-tab
/// state, sends commands on `org.oxide.browser/gecko`, and applies the privacy settings to every
/// page. Page events arrive through GeckoPageChannel and are routed by browser_screen.
class WebViewManager {
  static const String _privateNotice =
      'This device cannot isolate private tab cookies. They share storage with other tabs.';

  final Map<String, _TabState> _tabs = {};

  RequestPolicy policy = const RequestPolicy();
  AntiFingerprintConfig antiFingerprint = const AntiFingerprintConfig();

  /// Location Permission Mode (mock position) and Block Motion & Orientation Sensors.
  LocationPrivacyConfig locationPrivacy = const LocationPrivacyConfig();

  /// Desktop Site (Default) for new normal and private tabs. Tor tabs never start in desktop mode.
  bool desktopDefault = false;
  String webrtcPolicy = 'Disable Non-Proxied UDP';
  bool pullToRefresh = true;

  /// Text size for web pages, in percent. Zoom rule for pinch and viewport tags.
  int textZoomPct = 100;
  bool forceZoom = false;
  bool highContrast = false;
  bool reduceMotion = false;
  bool pageScrollbars = false;

  /// Built-in tweaks script (dark mode, cookie banner, paywall, SponsorBlock). Normal tabs only.
  String _builtIn = '';

  /// Site permission guards for clipboard, notifications and sensors.
  String siteGuard = '';

  /// Per-site Boosts script (darken/widen/sticky/images/font/zapped). '' when none stored.
  String siteBoosts = '';

  /// Cookie-consent auto-reject script (local rules, never accept-all). '' when off.
  String cookieConsent = '';
  String cookieMode = 'third_party';

  PageStateCallback? onPageState;

  /// Main-frame load failed: tab, Chromium-style error code, description, failing URL.
  void Function(String tabId, int code, String description, String url)?
  onLoadError;

  /// A page link started a download: tab, URL, file name.
  void Function(String tabId, String url, String fileName)? onDownloadRequest;

  /// A download was refused because the tab is private or onion.
  void Function(String tabId)? onDownloadBlocked;

  /// Long press on the page: link, image, or both.
  void Function(String tabId, PageContextTarget target)? onPageContextMenu;

  /// A form with a password was submitted on a standard tab: tab, page URL, raw JSON {u, p}.
  void Function(String tabId, String url, String json)? onLoginSubmit;

  /// Multiple saved logins matched the current site on a standard tab (autofill picker UI).
  void Function(String tabId, String site, List<VaultEntry> matches)?
  onMultipleLogins;

  /// A login fill finished in the page: tab, whether fields were
  /// filled, and the document origin. UI feedback ("Filled login…") should
  /// wait for this instead of assuming success.
  void Function(String tabId, bool ok, String? origin)? onFillResult;

  /// Site icon for the page at [pageUrl], as a small PNG.
  void Function(String tabId, String pageUrl, Uint8List png)? onFavicon;
  void Function(String tabId, String message)? onNotice;
  void Function(String tabId, double y, double dy, bool pinned)? onScroll;

  /// Native shield blocked a sub-resource for this tab (per-tab counter).
  void Function(String tabId, String host)? onBlocked;

  /// The request policy upgraded a plain-http load to https (HTTPS Upgraded).
  void Function(String tabId)? onHttpsUpgraded;

  /// Balanced: asks before a plain-http load. Return true to load over http, false to upgrade.
  /// Null means upgrade.
  Future<bool> Function(String tabId, String url)? onHttpWarning;

  /// A site advertised an onion address (Onion-Location). Ask the user; never auto-open.
  void Function(String tabId, String url)? onOnionLocation;

  /// A page finished loading. The tab-switcher preview is refreshed from here.
  void Function(String tabId)? onPageFinished;

  /// Shields level for the YouTube ad script.
  ShieldLevel shieldLevel = ShieldLevel.aggressive;

  /// Sites with Shields turned off for them. The YouTube ad script skips these too.
  Set<String> shieldOffHosts = <String>{};

  /// Makes navigator.globalPrivacyControl true, because the runtime setting is off on GeckoView.
  static const String _gpcNavigatorScript =
      "(function(){ try { Object.defineProperty(Navigator.prototype, 'globalPrivacyControl', "
      "{get: function(){ return true; }, configurable: true}); } catch (e) {} "
      "try { Object.defineProperty(Navigator.prototype, 'doNotTrack', "
      "{get: function(){ return '1'; }, configurable: true}); } catch (e) {} })();";

  /// True while Tor is connected. Set by the app from the Tor state (see setTorConnected).
  bool torConnected = false;

  /// Updates the Shields-off list and re-applies the page scripts to every live tab.
  void setShieldOffHosts(Set<String> hosts) {
    shieldOffHosts = {...hosts};
    applyUserscripts();
  }

  /// Re-applies privacy settings to every live tab and to every tab created afterwards.
  void applySettings(SettingsState s) {
    policy = RequestPolicy.fromSettings(s);
    siteGuard = siteGuardScript(s);
    siteBoosts = siteBoostScript(s);
    cookieConsent = cookieConsentScript(s);
    shieldLevel = s.shieldLevel;
    antiFingerprint = AntiFingerprintConfig.fromSettings(s);
    locationPrivacy = LocationPrivacyConfig.fromSettings(s);
    desktopDefault = s.siteDesktopDefault == 'Desktop';
    webrtcPolicy = s.webrtcPolicy;
    pullToRefresh = s.pullToRefresh;
    cookieMode = switch (s.cookieBlocking) {
      CookieBlocking.blockAll => 'all',
      CookieBlocking.crossSiteTrackers => 'trackers',
      CookieBlocking.blockThirdParty => 'third_party',
    };
    unawaited(GeckoPageChannel.setCookieMode(cookieMode));
    unawaited(GeckoPageChannel.setGpc(policy.globalPrivacyControl));
    unawaited(
      GeckoPageChannel.setIdentity(
        userAgent: antiFingerprint.userAgentOverride,
        locales: antiFingerprint.nativeLocales,
        fppOverrides: antiFingerprint.nativeFppOverrides(
          torConnected: torConnected,
        ),
      ),
    );
    unawaited(GeckoPageChannel.setLiteMode(s.liteMode));
    textZoomPct = textZoomPercentFor(s.textScale);
    forceZoom = s.forceEnableZoom;
    highContrast = s.highContrastFocus;
    reduceMotion = s.reduceMotion;
    pageScrollbars = s.pageScrollbars;
    _builtIn = builtInExtensionsScript(
      darkMode: s.extDarkMode,
      sponsorBlock: s.extSponsorBlock,
      cookieDismiss: s.extCookieDismiss,
      paywallBypass: s.extBypassPaywalls,
    );
    _pushPageScripts();
    unawaited(GeckoPageChannel.setTextZoom(textZoomPct));
    unawaited(GeckoPageChannel.setFontInflation(s.fontInflation));
    for (final st in _tabs.values) {
      unawaited(GeckoPageChannel.setPullToRefresh(st.tabId, pullToRefresh));
    }
  }

  /// Re-applies userscripts to every live standard tab after an install, removal or switch change.
  void applyUserscripts() {
    unawaited(GeckoPageChannel.pushUserscripts());
    _pushPageScripts();
  }

  /// Tor state from the app. Changing it re-sends the page rules.
  void setTorConnected(bool on) {
    if (torConnected == on) return;
    torConnected = on;
    // Tor workers must report UTC like Tor pages do: the native
    // JSDateTimeUTC target follows the Tor state (see
    // AntiFingerprintConfig.nativeFppOverrides).
    unawaited(
      GeckoPageChannel.setIdentity(
        userAgent: antiFingerprint.userAgentOverride,
        locales: antiFingerprint.nativeLocales,
        fppOverrides: antiFingerprint.nativeFppOverrides(
          torConnected: torConnected,
        ),
      ),
    );
    _pushPageScripts();
  }

  /// Sends the page rules and the tweaks to their built-in extensions.
  /// The rules (fingerprinting, site overrides, accessibility, WebRTC, YouTube ads) run on every tab,
  /// private included. The tweaks (dark mode, cookie banner, paywall, SponsorBlock) run on normal tabs
  /// only, because the tweaks extension is off in private browsing.
  /// While Tor is connected, every tab uses the UTC timezone (user decision, Tor Browser style).
  void _pushPageScripts() {
    final rules = [
      antiFingerprint.documentScriptFor(
        onion: false,
        webrtcPolicy: webrtcPolicy,
        pullToRefresh: false,
      ),
      siteGuard,
      siteBoosts,
      cookieConsent,
      accessibilityScript(
        forceZoom: forceZoom,
        highContrast: highContrast,
        reduceMotion: reduceMotion,
        pageScrollbars: pageScrollbars,
      ),
      youtubeAdScriptFor(level: shieldLevel, shieldOffHosts: shieldOffHosts),
      // Mock position, and motion sensors blocked. Placed before the Tor timezone, so Tor's UTC still wins.
      locationPrivacy.scriptFor(),
      // navigator.globalPrivacyControl follows the same switch as the header.
      if (policy.globalPrivacyControl) _gpcNavigatorScript,
      if (torConnected) AntiFingerprintConfig.torTimezoneScript(),
    ].where((p) => p.isNotEmpty).join('\n');
    unawaited(GeckoPageChannel.setPageRules(rules));
    unawaited(GeckoPageChannel.setPageTweaks(_builtIn));
  }

  /// Schemes a tab page may be loaded with from Dart. Everything
  /// else (`javascript:`, `file:`, `intent:`, `data:`, relative addresses…)
  /// is refused here instead of relying on native filtering alone.
  /// `moz-extension:` is allowed only as a tab's own start address (an
  /// extension options page the app itself opened), never via [load].
  static bool _isLoadable(String url, {bool allowExtensionPage = false}) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      return uri.host.isNotEmpty;
    }
    if (uri.scheme == 'about') return uri.path == 'blank';
    if (allowExtensionPage && uri.scheme == 'moz-extension') {
      return uri.host.isNotEmpty;
    }
    return false;
  }

  /// Registers a tab and, optionally, the URL it should load when its page is created.
  void ensureTab(TabModel tab, {String? initialUrl}) {
    _burned = false; // a new tab after a burn starts holds again
    final st = _stateFor(tab);
    if (initialUrl != null &&
        _isLoadable(initialUrl, allowExtensionPage: true)) {
      st.pendingUrl = initialUrl;
    }
  }

  bool hasTab(String tabId) => _tabs.containsKey(tabId);

  /// True while the native GeckoView page for this tab exists on screen.
  /// Not reliable on GeckoView: `created` is set only by the page-created callback, so it is unused.
  bool hasView(String tabId) => _tabs[tabId]?.created ?? false;

  bool isDesktop(String tabId) => _tabs[tabId]?.desktop ?? false;

  /// The address a new page starts with: the tab's URL (or the URL waiting for it) with the request
  /// policy applied (HTTPS upgrade, tracking parameters). Null for a new tab, or when plain http needs
  /// the user's choice; [onViewCreated] then asks and loads it. It does record that pending address
  /// (pendingHttp), which is harmless to repeat: the page view calls it again whenever it is rebuilt.
  String? startUrlFor(TabModel tab) {
    final st = _stateFor(tab);
    final url = st.pendingUrl ?? tab.url;
    if (!_isLoadable(url, allowExtensionPage: true)) return null;
    final p = policy.prepare(url, onion: st.onion);
    if (p.httpWarning) {
      st.pendingHttp = url;
      return null;
    }
    return p.uri.toString();
  }

  /// Called when the native page for this tab has been created. Shows the private-tab notice when the
  /// tab could not get its own cookie store, and loads a plain-http address the user still has to choose.
  Future<void> onViewCreated(String tabId) async {
    final st = _tabs[tabId];
    if (st == null) return;
    st.created = true;
    st.pendingUrl = null;
    final pending = st.pendingHttp;
    st.pendingHttp = null;
    if (pending != null) unawaited(load(tabId, pending));
    final r = await GeckoPageChannel.status(tabId);
    if (r == null) return;
    final isolated = r['isolated'] == true;
    if (st.isPrivate && !isolated) onNotice?.call(tabId, _privateNotice);
  }

  /// Called when the native page for this tab is taken off screen.
  void onViewDisposed(String tabId) {
    final st = _tabs[tabId];
    if (st != null) st.created = false;
  }

  Future<void> load(String tabId, String url) async {
    final st = _tabs[tabId];
    if (st == null) return;
    // Scheme allowlist: a page-supplied navigation fallback must
    // never reach the native loader with a non-web scheme.
    if (!_isLoadable(url)) {
      onNotice?.call(tabId, 'Blocked an app link.');
      return;
    }
    final seq = ++st.loadSeq;
    bool superseded() => _tabs[tabId] != st || st.loadSeq != seq;
    var p = policy.prepare(url, onion: st.onion);
    var upgradedNow = p.upgraded;
    if (p.httpWarning) {
      final allowHttp =
          await (onHttpWarning?.call(tabId, url) ?? Future<bool>.value(false));
      // The tab navigated elsewhere (or closed) while the dialog was up:
      // the stale answer must not hijack the newer navigation.
      if (superseded()) return;
      if (allowHttp) {
        p = policy.prepare(url, onion: st.onion, allowHttp: true);
      } else {
        p = policy.prepare(RequestPolicy.upgradeToHttps(url), onion: st.onion);
        upgradedNow = true;
      }
    }
    if (upgradedNow) onHttpsUpgraded?.call(tabId);
    try {
      await GeckoPageChannel.load(tabId, p.uri.toString());
      // Only clear the pending address this load owned; a newer load may
      // have recorded its own while this one was in flight.
      if (!superseded() && st.pendingUrl == url) st.pendingUrl = null;
    } on PlatformException catch (e) {
      if (superseded()) return;
      // Only "the tab's page is not open yet" keeps the address for later. Any other failure is
      // reported, and is not kept as a silent pending address. "no_page" already sent the tab's error event.
      if (st.pendingUrl == url) st.pendingUrl = null;
      if (e.code == 'no_tab') {
        st.pendingUrl = url;
      } else if (e.code != 'no_page') {
        onLoadError?.call(tabId, 0, e.message ?? e.code, url);
      }
    } on MissingPluginException {
      if (superseded()) return;
      // No native side (a test, or before the engine exists): the address waits for its page.
      st.pendingUrl = url;
    } catch (_) {
      if (superseded()) return;
      if (st.pendingUrl == url) st.pendingUrl = null;
      onLoadError?.call(tabId, 0, 'load failed', url);
    }
  }

  /// Start time of each page load, for the timing log. Only the time is logged, never the URL.
  final Map<String, Stopwatch> _navClock = {};

  /// Called when GeckoView reports that a page started to load.
  void markNavStart(String tabId) => _navClock[tabId] = Stopwatch()..start();

  /// Called when the page has finished or failed to load. Logs the time from the start of the load under the tag `OxideTiming` (measurement).
  void pageSettled(String tabId) {
    final clock = _navClock.remove(tabId);
    if (clock != null) {
      debugPrint('OxideTiming: page ready in ${clock.elapsedMilliseconds} ms');
    }
  }

  /// Shows a tab's page and loads [url] in it. Used when Home opens a site. Activate swaps the
  /// session in; load moves an existing page to the new address. A tab with no page yet keeps the address,
  /// and its page loads it when it is created.
  Future<void> showAndLoad(String tabId, String url) async {
    try {
      await GeckoPageChannel.activate(tabId);
    } catch (_) {
      // 'no_tab' means the page opens later and loads the address then; 'no_page' means native has
      // already sent the tab's error card. load() below always records the new address, so Retry uses it.
    }
    await load(tabId, url);
  }

  Future<void> reload(String tabId) => GeckoPageChannel.reload(tabId);

  /// Reloads every tab in [tabs] and returns how many reloads were
  /// accepted. Page-script protections (fingerprinting, site
  /// guards, mock location, userscripts) run at document start, so a
  /// settings change only reaches an already-loaded page on reload; this
  /// is the safe bulk form for the "reload open tabs to apply" affordance.
  /// Tabs are ensured first (the manager may not know background tabs);
  /// native failures are skipped, never thrown. The caller chooses the
  /// scope: private/onion tabs should only be included on an explicit
  /// user action, since a reload can lose form state (and, on Tor,
  /// re-route the page).
  Future<int> reloadTabs(Iterable<TabModel> tabs) async {
    // Sleeping tabs have no native session and must not be woken in
    // the background by a bulk reload; they reload when opened.
    final byId = <String, TabModel>{
      for (final t in tabs)
        if (!t.isSleeping) t.id: t,
    };
    var reloaded = 0;
    await Future.wait([
      for (final tab in byId.values)
        () async {
          ensureTab(tab);
          try {
            await GeckoPageChannel.reload(tab.id);
            reloaded++;
          } catch (_) {
            // A tab that closed mid-reload is not an error for the rest.
          }
        }(),
    ]);
    return reloaded;
  }

  /// Reloads every tab this manager knows about, by id. Prefer
  /// [reloadTabs] with an explicit, kind-filtered list from the tab
  /// state: the manager only knows tabs that were ensured, and
  /// it cannot tell a new-tab page from a loaded page.
  Future<int> reloadOpenTabs() async {
    var reloaded = 0;
    await Future.wait([
      for (final id in _tabs.keys.toList())
        () async {
          try {
            await GeckoPageChannel.reload(id);
            reloaded++;
          } catch (_) {}
        }(),
    ]);
    return reloaded;
  }

  /// Real stop: halts the in-flight page load.
  Future<void> stop(String tabId) => GeckoPageChannel.stop(tabId);

  Future<void> goBack(String tabId) => GeckoPageChannel.back(tabId);

  Future<void> goForward(String tabId) => GeckoPageChannel.forward(tabId);

  /// Fills a saved login into the page. Never submits. Refused on private and onion tabs.
  /// [expectedOrigin] is the origin key the credential matched on
  /// native/JS must refuse when the page's current origin
  /// differs, closing the navigation race after the Dart match.
  Future<void> fillLogin(
    String tabId,
    String user,
    String pass, {
    String? expectedOrigin,
  }) => GeckoPageChannel.fillLogin(
    tabId,
    user,
    pass,
    expectedOrigin: expectedOrigin,
  );

  Future<void> fillProfile(
    String tabId,
    Map<String, String> fields, {
    required String expectedOrigin,
  }) => GeckoPageChannel.fillProfile(
    tabId,
    fields,
    expectedOrigin: expectedOrigin,
  );

  /// Runs one fixed page action. Only names the native side knows
  /// do anything; no script text is ever sent from Dart. Returns null on
  /// failure. Standard tabs only (the logins port does not run in
  /// private/onion tabs).
  Future<String?> runPageAction(String tabId, String action, {int? arg}) async {
    final res = await GeckoPageChannel.runPageAction(tabId, action, arg: arg);
    if (res?['ok'] != true) return null;
    return res!['value'] as String?;
  }

  /// Desktop site: desktop identity and a 1280 px layout, then a reload so the change
  /// shows on the current page.
  Future<void> setDesktopMode(
    String tabId,
    bool desktop, {
    bool reloadPage = true,
  }) async {
    final st = _tabs[tabId];
    if (st != null) st.desktop = desktop;
    await GeckoPageChannel.setDesktop(tabId, desktop, reload: reloadPage);
    // Native setDesktop reloads only when reloadPage is true. A policy
    // change during a navigation must not reload: the current history
    // entry is still the previous page, so reloading bounces back to it.
  }

  /// Per-site JavaScript. Applies to the next document loaded in this tab.
  Future<void> setSiteJavaScript(String tabId, bool allowed) =>
      GeckoPageChannel.setJavaScript(tabId, allowed);

  /// Find in page. [backwards] finds the previous match; native
  /// honours it through the GeckoView Finder flag.
  Future<FindResult> findInPage(
    String tabId,
    String query, {
    bool backwards = false,
  }) async {
    final r = await GeckoPageChannel.find(
      tabId,
      query,
      backwards: backwards,
    ).timeout(const Duration(seconds: 3), onTimeout: () => null);
    if (r == null) return const FindResult(0, 0);
    return FindResult((r['count'] as int?) ?? 0, (r['index'] as int?) ?? 0);
  }

  Future<void> clearFind(String tabId) => GeckoPageChannel.clearFind(tabId);

  /// Captures the visible viewport of a tab as JPEG `bytes`. Memory only, never disk.
  Future<Map<String, dynamic>?> snapshot(String tabId) =>
      GeckoPageChannel.snapshot(tabId);

  /// Reader Mode extraction (page script). Null when it failed or timed out.
  Future<Map<String, dynamic>?> extractReader(String tabId) =>
      GeckoPageChannel.extractReader(tabId);

  /// Opens the system print dialog for the loaded page.
  /// Refused here as well as by the caller: private/onion tabs and
  /// non-web pages (`about:`, `data:`, `file:`, extension/internal pages)
  /// never print, whatever the caller checked. The result is honest: a
  /// native failure reports `ok: false` instead of unconditional success.
  /// Note the native side still cannot report PDF/activity failures after
  /// accepting the call; that needs a native result (cross-batch).
  Future<Map<String, dynamic>?> printPage(String tabId) async {
    final st = _tabs[tabId];
    if (st == null || st.isPrivate || st.onion) {
      return {'ok': false, 'reason': 'private_tab'};
    }
    try {
      final url = await GeckoPageChannel.currentUrl(tabId);
      final uri = url == null ? null : Uri.tryParse(url);
      final web =
          uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          uri.host.isNotEmpty;
      if (!web) return {'ok': false, 'reason': 'not_a_web_page'};
      // The tab may have closed or turned sensitive while the URL was read.
      if (_tabs[tabId] != st || st.isPrivate || st.onion) {
        return {'ok': false, 'reason': 'private_tab'};
      }
      await GeckoPageChannel.print(tabId);
      return {'ok': true};
    } catch (_) {
      return {'ok': false, 'reason': 'print_failed'};
    }
  }

  /// TLS details for the shield popover. Null cert means no page loaded yet.
  Future<Map<String, dynamic>?> certificate(String tabId) =>
      GeckoPageChannel.certificate(tabId);

  /// Address of the page now shown in a tab. Null when the tab has no page.
  Future<String?> currentUrl(String tabId) =>
      GeckoPageChannel.currentUrl(tabId);

  /// Closes the native page and its private state. Called when a tab is removed.
  /// How long a closed tab keeps its native page, so Undo can bring it back with its session.
  static const Duration undoHold = Duration(seconds: 10);

  final Map<String, Timer> _holds = {};

  /// True after a burn: pages are released at once, with no undo hold, until the next tab is opened.
  bool _burned = false;

  /// A tab that left the state keeps its page for [undoHold]. [then] runs when the page is released.
  /// Private, onion and container tabs are the exception: their
  /// native session closes at once, with no Undo hold. A held private/Tor
  /// session shares its storage context with the next private/Tor tab and
  /// keeps running network/media/prompts after an apparent close; a held
  /// container session can write cookies/storage back after a container
  /// clear has reported success. Undo for such a tab can therefore only
  /// restore the tab model, never its session (the UI should not offer it).
  void releaseLater(String tabId, {VoidCallback? then}) {
    final st = _tabs[tabId];
    final sensitive =
        st != null && (st.isPrivate || st.onion || st.containerSlot != null);
    // st == null: the page was already disposed (profile switch), so
    // there is nothing to hold for Undo.
    if (_burned || sensitive || st == null) {
      disposeTab(tabId);
      then?.call();
      return;
    }
    _holds[tabId]?.cancel();
    _holds[tabId] = Timer(undoHold, () {
      _holds.remove(tabId);
      disposeTab(tabId);
      then?.call();
    });
  }

  /// The tab came back (Undo): its page is kept and no release happens.
  void keepHeld(String tabId) => _holds.remove(tabId)?.cancel();

  void disposeTab(String tabId) => unawaited(disposeTabNow(tabId));

  /// Closes the native page now and waits for the native side to accept the
  /// close. Returns false when the close could not be delivered. Callers
  /// that must not run before the session is dead (container clear, scoped
  /// Burn) await this instead of [disposeTab]. Safe for an unknown tab: the
  /// native close of a missing tab is a no-op, and awaiting it also orders
  /// after any earlier fire-and-forget close on the same channel.
  /// [timeout] bounds the whole close (queue wait + native wipe reply):
  /// native answers within its own 15 s wipe timeout, so 20 s only fires
  /// when the channel reply is lost — Burn must fail honestly then, not
  /// hang on the progress sheet forever.
  Future<bool> disposeTabNow(
    String tabId, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    _holds.remove(tabId)?.cancel();
    _tabs.remove(tabId);
    _navClock.remove(tabId);
    try {
      return await GeckoPageChannel.close(tabId).timeout(timeout);
    } catch (_) {
      return false;
    }
  }

  void disposeAll() {
    _burned = true;
    for (final h in _holds.values) {
      h.cancel();
    }
    _holds.clear();
    for (final id in _tabs.keys.toList()) {
      disposeTab(id);
    }
  }

  // ---- Internals ------------------------------------------------------------

  _TabState _stateFor(TabModel tab) {
    final isNew = !_tabs.containsKey(tab.id);
    final st = _tabs.putIfAbsent(
      tab.id,
      () => _TabState(tab.id, tab.isOnion, tab.isPrivate),
    );
    if (isNew) st.desktop = desktopDefault && !tab.isOnion;
    st.onion = tab.isOnion;
    st.isPrivate = tab.isPrivate;
    st.containerSlot = tab.containerSlot;
    return st;
  }
}
