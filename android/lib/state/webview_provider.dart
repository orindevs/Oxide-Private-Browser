import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/tab_model.dart';
import '../services/auto_shred.dart';
import '../services/download_starter.dart';
import '../services/favicon_store.dart';
import '../services/gecko_engine.dart';
import '../services/login_capture.dart';
import '../services/opensearch_discovery.dart';
import '../services/profiles.dart';
import '../services/site_policy.dart';
import '../services/userscripts.dart';
import '../services/thumbnail_store.dart';
import '../services/vault_store.dart';
import '../screens/reader_view.dart';
import '../services/app_language.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/permission_prompt.dart';
import '../services/webview_manager.dart';
import 'browser_provider.dart';
import 'login_provider.dart';
import 'notice_provider.dart';
import 'settings_provider.dart';
import 'tor_provider.dart';

/// Tabs whose current page reads as an article. Drives the address-bar Reader icon.
final articleTabsProvider = StateProvider<Set<String>>((ref) => const {});

/// Newest article check per tab, and the last address checked with its
/// result. Together they keep the auto-check from extracting full article
/// text on every page finish: a repeat finish for the same address
/// reuses the result, and only the newest check may apply its result.
final Map<String, int> _articleCheckSeq = {};
final Map<String, ({String url, bool isArticle})> _articleCheckCache = {};

/// Checks the loaded page for an article. Runs only when Show Reader View Button is on.
/// Standard web pages only: private and onion pages are never auto-extracted
/// just to decide an icon, and neither are internal/extension pages. The
/// result is applied only if the tab still exists, is still standard, and
/// still shows the address that was checked.
Future<void> _checkArticle(
  WebViewManager manager,
  Ref ref,
  String tabId,
) async {
  final tabs = ref.read(browserProvider).tabs.where((t) => t.id == tabId);
  if (tabs.isEmpty) return;
  final tab = tabs.first;
  final uri = Uri.tryParse(tab.url);
  final web =
      uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
  if (tab.isPrivate || tab.isOnion || !web) {
    _applyArticleResult(ref, tabId, false);
    return;
  }
  final cached = _articleCheckCache[tabId];
  if (cached != null && cached.url == tab.url) {
    _applyArticleResult(ref, tabId, cached.isArticle);
    return;
  }
  final seq = (_articleCheckSeq[tabId] ?? 0) + 1;
  _articleCheckSeq[tabId] = seq;
  final checkedUrl = tab.url;
  Map<String, dynamic>? r;
  try {
    r = await manager
        .extractReader(tabId)
        .timeout(const Duration(seconds: 5), onTimeout: () => null);
  } catch (_) {
    return;
  }
  // Stale-result guard: a newer check, a navigation, a kind change or a
  // close during extraction all discard this result.
  if (_articleCheckSeq[tabId] != seq) return;
  final current = ref.read(browserProvider).tabs.where((t) => t.id == tabId);
  if (current.isEmpty ||
      current.first.url != checkedUrl ||
      current.first.isPrivate) {
    return;
  }
  final json = r?['json'];
  final article = json is String ? ReaderArticle.fromJson(json) : null;
  final isArticle = article != null && article.looksLikeArticle;
  _articleCheckCache[tabId] = (url: checkedUrl, isArticle: isArticle);
  _applyArticleResult(ref, tabId, isArticle);
}

void _applyArticleResult(Ref ref, String tabId, bool isArticle) {
  final current = ref.read(articleTabsProvider);
  if (current.contains(tabId) == isArticle) return;
  final next = {...current};
  if (isArticle) {
    next.add(tabId);
  } else {
    next.remove(tabId);
  }
  ref.read(articleTabsProvider.notifier).state = next;
}

/// Auto-Shred. Runs when a tab's Undo window has ended. Clears the site only when it is on the list
/// and no other open or waiting tab shows it. The shred runs in the background and never reloads a page.
void _autoShredAfterClose(
  Ref ref, {
  required String closedHost,
  required Map<String, String> heldHosts,
}) {
  final domains = ref.read(settingsProvider).autoShredDomains;
  if (domains.isEmpty) return;
  final openHosts = [
    for (final t in ref.read(browserProvider).tabs) siteHostOf(t.url),
    ...heldHosts.values,
  ];
  final entry = autoShredTarget(
    closedHost: closedHost,
    domains: domains,
    openHosts: openHosts,
  );
  if (entry == null) return;
  unawaited(runAutoShred(entry));
}

final webViewManagerProvider = Provider<WebViewManager>((ref) {
  final manager = WebViewManager();

  manager.onBlocked = (tabId, host) => ref
      .read(browserProvider.notifier)
      .recordTabBlocked(tabId, blockedHost: host);
  manager.onHttpsUpgraded = (tabId) =>
      ref.read(browserProvider.notifier).recordHttpsUpgrade();

  // Refresh the tab-switcher preview once a page has finished loading.
  manager.onPageFinished = (tabId) {
    final tabs = ref.read(browserProvider).tabs.where((t) => t.id == tabId);
    if (tabs.isEmpty) return;
    unawaited(ThumbnailStore.capture(manager, tabs.first));
    unawaited(_autoFill(manager, ref, tabId));
    if (ref.read(settingsProvider).showReaderButton) {
      unawaited(_checkArticle(manager, ref, tabId));
    }
  };

  // Page-triggered download bound: the first download from a site in
  // a short window starts as before; repeats in that window need the
  // user's confirmation, and only a few may wait for an answer, so a
  // page cannot fill storage with automatic downloads.
  final recentPageDownloads = <String, DateTime>{};
  var pendingDownloadPrompts = 0;

  // Page-link downloads. Private tabs are refused. Onion tabs download through Tor (Download Settings).
  manager.onDownloadRequest = (tabId, url, fileName) {
    final tabs = ref.read(browserProvider).tabs.where((t) => t.id == tabId);
    final tab = tabs.isEmpty ? null : tabs.first;
    // Fail closed: a download event for an unknown or already
    // closed tab may have come from a private/onion tab, so it is refused
    // instead of starting direct with viaTor=false.
    if (tab == null) {
      ref.read(noticeProvider.notifier).state =
          'Downloads are off in private tabs.';
      return;
    }
    final viaTor = tab.isOnion;
    if (tab.isPrivate && !viaTor) {
      ref.read(noticeProvider.notifier).state =
          'Downloads are off in private tabs.';
      return;
    }
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    final now = DateTime.now();
    recentPageDownloads.removeWhere(
      (_, at) => now.difference(at) > const Duration(seconds: 30),
    );
    final repeat = host.isNotEmpty && recentPageDownloads.containsKey(host);
    recentPageDownloads[host] = now;
    Future<void> start() => DownloadStarter.start(
      settings: ref.read(settingsProvider),
      url: url,
      fileName: fileName,
      viaTor: viaTor,
    ).then((res) => ref.read(noticeProvider.notifier).state = res.message);
    if (!repeat) {
      unawaited(start());
      return;
    }
    if (pendingDownloadPrompts >= 3) {
      ref.read(noticeProvider.notifier).state = 'This site tried to start many downloads. Extra downloads were blocked.'
          .tr;
      return;
    }
    final context = oxideNavigatorKey.currentContext;
    if (context == null) {
      ref.read(noticeProvider.notifier).state =
          'Extra download from this site was blocked.'.tr;
      return;
    }
    pendingDownloadPrompts++;
    unawaited(
      showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: OxideColors.surfaceElevated,
              title: Text('Download again from {0}?'.trf([host])),
              content: Text(
                'This site is starting another download{0}. Only allow it if you asked for this file.'
                    .trf([
                      fileName.isEmpty ? '' : ' ({0})'.trf([fileName]),
                    ]),
                style: OxideTypography.settingSubtitle,
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text('Block'.tr),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text('Download'.tr),
                ),
              ],
            ),
          )
          .then((sure) {
            if (sure == true) return start();
          })
          .whenComplete(() => pendingDownloadPrompts--),
    );
  };
  manager.onDownloadBlocked = (tabId) {
    ref.read(noticeProvider.notifier).state =
        'Downloads are off in private tabs.';
  };

  // Userscripts are read from storage once; then tabs get them at page start.
  unawaited(UserscriptStore.load().then((_) => manager.applyUserscripts()));

  // A password was submitted on a standard tab. Private and onion tabs are ignored.
  manager.onLoginSubmit = (tabId, url, json) =>
      _onLoginSubmit(ref, tabId, url, json);

  // A standard tab that leaves the state keeps its native page and preview for 10 s, so Undo brings it back
  // with its session. A tab that comes back keeps them. A burn releases everything at once
  // (browser_shell). Private, onion and container tabs are the exception: their native session
  // closes immediately, with no Undo hold, so a closed private/Tor session cannot share its storage context
  // with the next one and a container clear cannot race a still-live session.
  // Auto-Shred: hosts of tabs that left the state and still wait out the Undo window (id -> host).
  // A shred runs only when that window has ended, so Undo can still bring the tab back before its data is cleared.
  // Sensitive tabs have no Undo window, so their shred runs at once.
  final heldHosts = <String, String>{};
  ref.listen<BrowserState>(browserProvider, (previous, next) {
    final before = previous?.tabs ?? const <TabModel>[];
    final beforeIds = {for (final t in before) t.id};
    final nextIds = {for (final t in next.tabs) t.id};
    for (final id in nextIds.difference(beforeIds)) {
      manager.keepHeld(id);
      heldHosts.remove(id);
    }
    // Sleeping tabs: a standard tab that just went to sleep gives up
    // its native Gecko session at once — that is the memory saving.
    // The tab model stays; opening it recreates the session and
    // reloads the address. Standard tabs have no private context to
    // wipe (native contextId is null, containers keep their storage),
    // so cookies/sign-ins survive sleep. Only the transition acts: a
    // restored sleeping tab never had a session to close.
    final beforeById = {for (final t in before) t.id: t};
    for (final t in next.tabs) {
      final was = beforeById[t.id];
      if (was != null &&
          !was.isSleeping &&
          t.isSleeping &&
          t.kind == TabKind.standard) {
        manager.disposeTab(t.id);
      }
    }
    // Reader state follows the tab: a navigated tab loses its article flag
    // until the new page is checked, and a closed tab leaves no stale id.
    final nextById = {for (final t in next.tabs) t.id: t};
    final articleTabs = ref.read(articleTabsProvider);
    if (articleTabs.isNotEmpty) {
      final kept = articleTabs.where((id) {
        final now = nextById[id];
        if (now == null) return false;
        final was = before.where((t) => t.id == id);
        return was.isEmpty || was.first.url == now.url;
      }).toSet();
      if (kept.length != articleTabs.length) {
        ref.read(articleTabsProvider.notifier).state = kept;
      }
    }
    for (final t in before) {
      if (nextIds.contains(t.id)) continue;
      _articleCheckSeq.remove(t.id);
      _articleCheckCache.remove(t.id);
      final host = siteHostOf(t.url);
      // A profile switch removes the outgoing standard tabs from state:
      // that is not a close, so no Undo hold and no auto-shred of the
      // outgoing profile's site data.
      if (Profiles.switchInFlight && t.kind == TabKind.standard) {
        heldHosts.remove(t.id);
        manager.disposeTab(t.id);
        ThumbnailStore.remove(t.id);
        continue;
      }
      final sensitive = t.isPrivate || t.isOnion || t.containerSlot != null;
      if (sensitive) {
        heldHosts.remove(t.id);
        manager.disposeTab(t.id);
        ThumbnailStore.remove(t.id);
        _autoShredAfterClose(ref, closedHost: host, heldHosts: heldHosts);
        continue;
      }
      heldHosts[t.id] = host;
      manager.releaseLater(
        t.id,
        then: () {
          ThumbnailStore.remove(t.id);
          heldHosts.remove(t.id);
          _autoShredAfterClose(ref, closedHost: host, heldHosts: heldHosts);
        },
      );
    }
  });

  // Site icons: the extension sends the icon to the app with the page address.
  // Only standard tabs whose address matches get it. Tor state decides whether icons may be fetched.
  final iconSub = GeckoPageChannel.globalEvents.listen((e) {
    final png = e.png;
    final pageUrl = e.url;
    if (png == null || pageUrl == null || pageUrl.isEmpty) return;
    // Match by host, not by exact address: a typed address and the page it lands on often differ
    // (www, redirects, trailing slash). Icons are stored per host anyway (favicon_store).
    final pageHost = FaviconStore.keyFor(Uri.tryParse(pageUrl)?.host ?? '');
    if (pageHost.isEmpty) return;
    final tabs = ref
        .read(browserProvider)
        .tabs
        .where(
          (t) =>
              FaviconStore.keyFor(Uri.tryParse(t.url)?.host ?? '') ==
                  pageHost &&
              !t.isPrivate &&
              !t.isOnion,
        );
    for (final t in tabs) {
      manager.onFavicon?.call(t.id, pageUrl, png);
    }
  });
  ref.onDispose(iconSub.cancel);
  // OpenSearch: a page's search description, recorded for the Add Custom Search Engine dialog.
  // Nothing is fetched here. Private and onion pages never send it (the icons extension is off there).
  final openSearchSub = GeckoPageChannel.openSearchEvents.listen((e) {
    final page = e.url;
    final href = e.href;
    if (page == null || href == null) return;
    OpenSearchDiscovery.record(pageUrl: page, descriptionUrl: href);
  });
  ref.onDispose(openSearchSub.cancel);
  // Blocked counter: one event per blocked request. The event names
  // only the page address, never a tab, so it is attributed only when exactly
  // one open tab can be its source: an exact address match wins,
  // otherwise a single host match. With several same-host tabs (including a
  // private + standard pair) the event is dropped rather than fanned out to
  // every tab, which inflated counts and shared blocked-host lists across
  // kinds. Closed tabs are never matched, so no dead-tab entries are made.
  final blockSub = GeckoPageChannel.blockedEvents.listen((e) {
    final pageUrl = e.url ?? '';
    final pageHost = Uri.tryParse(pageUrl)?.host ?? '';
    if (pageHost.isEmpty) return;
    final blocked = (e.blockedHost != null && e.blockedHost!.isNotEmpty)
        ? e.blockedHost!
        : pageHost;
    final tabs = ref.read(browserProvider).tabs;
    var matches = tabs.where((t) => t.url == pageUrl).toList();
    if (matches.isEmpty) {
      matches = tabs
          .where((t) => Uri.tryParse(t.url)?.host == pageHost)
          .toList();
    }
    if (matches.length != 1) return;
    manager.onBlocked?.call(matches.first.id, blocked);
  });
  ref.onDispose(blockSub.cancel);
  // Popup tabs: native created the tab (window.open the user
  // allowed) under a new id, so per-tab event routing would drop it.
  // Adopt the model under that id with the opener's kind/container and
  // show it. openTab is NOT called: the native tab already exists.
  final popupSub = GeckoPageChannel.popupEvents.listen((e) {
    final kind = switch (e.kind) {
      'normal' => TabKind.standard,
      'private' => TabKind.privateTab,
      'tor' => TabKind.onion,
      _ => null,
    };
    if (kind == null || e.tabId.isEmpty) {
      // Unknown kind: close the native orphan rather than leaving a live
      // session no tab model owns.
      if (e.tabId.isNotEmpty) manager.disposeTab(e.tabId);
      return;
    }
    final adopted = ref
        .read(browserProvider.notifier)
        .adoptPopupTab(
          tabId: e.tabId,
          kind: kind,
          containerSlot: e.slot,
          url: e.url ?? '',
        );
    if (!adopted) {
      // Refused (tab cap, kind mismatch): close the native orphan
      // rather than leaving a live session no tab model owns.
      manager.disposeTab(e.tabId);
      return;
    }
    final tabs = ref.read(browserProvider).tabs.where((t) => t.id == e.tabId);
    if (tabs.isNotEmpty) manager.ensureTab(tabs.first);
  });
  ref.onDispose(popupSub.cancel);
  // Login fill results: native forwards the page script's
  // fillResult as a loginFillResult gecko event. Results for
  // unknown/private tabs or a mismatched origin are dropped; the rest
  // go to the manager callback so UI feedback can be truthful.
  final fillSub = GeckoPageChannel.fillResultEvents.listen((e) {
    final tabs = ref.read(browserProvider).tabs.where((t) => t.id == e.tabId);
    if (tabs.isEmpty || tabs.first.isPrivate) return;
    if (e.origin != null &&
        LoginCapture.siteOf(e.origin!) != LoginCapture.siteOf(tabs.first.url)) {
      return;
    }
    manager.onFillResult?.call(e.tabId, e.ok == true, e.origin);
  });
  ref.onDispose(fillSub.cancel);
  ref.listen<TorStatus>(torProvider, (_, next) {
    unawaited(GeckoPageChannel.setIconsAllowed(next.phase == TorPhase.off));
    manager.setTorConnected(next.phase == TorPhase.connected);
  });
  unawaited(
    GeckoPageChannel.setIconsAllowed(
      ref.read(torProvider).phase == TorPhase.off,
    ),
  );
  manager.setTorConnected(ref.read(torProvider).phase == TorPhase.connected);
  ref.onDispose(manager.disposeAll);
  return manager;
});

/// Save Passwords: Never ignores the login; Always save stores it; Ask shows the prompt in the shell.
void _onLoginSubmit(Ref ref, String tabId, String url, String json) {
  final tabs = ref.read(browserProvider).tabs.where((t) => t.id == tabId);
  if (tabs.isEmpty || tabs.first.isPrivate) return;
  final parsed = LoginCapture.parseSubmit(json);
  if (parsed == null) return;
  // Key by the submitting document's origin from the
  // payload, refuse cross-origin form posts and navigation races.
  // [url] is the tab's address at receipt; it must still be on the
  // payload origin's site. Legacy payloads (no origin) key by [url].
  final site = LoginCapture.resolveSubmitSite(
    tabUrl: url.isNotEmpty ? url : tabs.first.url,
    origin: parsed.origin,
    actionOrigin: parsed.actionOrigin,
  );
  if (site == null) return;
  // Never Saved Sites: no prompt and no save. Autofill for the site is not affected.
  if (LoginCapture.isNeverSaved(
    site,
    ref.read(settingsProvider).neverSaveSites,
  )) {
    return;
  }
  final provider = ref.read(settingsProvider).passwordProvider;
  // External autofill app owns saving; Oxide never prompts or stores.
  if (provider == 'External autofill') return;
  // Bitwarden saves need the master password, so always ask first.
  final mode = provider == 'Bitwarden'
      ? 'Ask'
      : ref.read(settingsProvider).passwordSaveMode;
  final store = VaultStore.instance;
  final existing = provider == 'Oxide vault' && store.isUnlocked
      ? store.entries.toList()
      : null;
  final action = LoginCapture.decideSave(
    mode: mode,
    site: site,
    username: parsed.username,
    password: parsed.password,
    existing: existing,
  );
  if (action == 'none') return;
  if (mode == 'Always save') {
    unawaited(
      store.saveLogin(
        site: site,
        username: parsed.username,
        password: parsed.password,
      ),
    );
    return;
  }
  ref.read(loginSaveRequestProvider.notifier).state = LoginSaveRequest(
    site: site,
    username: parsed.username,
    password: parsed.password,
    updating: action == 'update',
  );
}

/// Auto sign-in: fills only when the setting is on, the tab is standard, the vault is already
/// unlocked (never a surprise fingerprint prompt on page load), and the site has exactly one login.
Future<void> _autoFill(WebViewManager manager, Ref ref, String tabId) async {
  if (ref.read(settingsProvider).passwordProvider != 'Oxide vault') return;
  if (!ref.read(settingsProvider).autoSignIn) return;
  final tabs = ref.read(browserProvider).tabs.where((t) => t.id == tabId);
  if (tabs.isEmpty || tabs.first.isPrivate) return;
  final store = VaultStore.instance;
  if (!store.isUnlocked) return;
  final site = LoginCapture.siteOf(tabs.first.url);
  if (site == null) return;
  final matches = LoginCapture.matches(store.entries, site);
  if (matches.isEmpty) return;
  if (matches.length == 1) {
    // Thread the matched origin so native/JS can refuse
    // if the page navigated away after this match.
    await manager.fillLogin(
      tabId,
      matches.first.username,
      matches.first.password,
      expectedOrigin: site,
    );
    return;
  }
  manager.onMultipleLogins?.call(tabId, site, matches);
}

/// Reloads open web tabs so page-script protection changes apply to
/// already-loaded pages. Standard tabs only by default;
/// private/onion tabs are included only when the caller explicitly asks
/// (a reload can lose form state). New-tab/internal pages are skipped.
/// Returns how many reloads were accepted.
Future<int> reloadOpenTabsFor(
  WidgetRef ref, {
  bool includePrivate = false,
  bool includeOnion = false,
}) {
  final tabs = <TabModel>[
    for (final t in ref.read(browserProvider).tabs)
      if ((t.kind == TabKind.standard ||
              (includePrivate && t.kind == TabKind.privateTab) ||
              (includeOnion && t.kind == TabKind.onion)) &&
          (t.url.startsWith('http://') || t.url.startsWith('https://')))
        t,
  ];
  return ref.read(webViewManagerProvider).reloadTabs(tabs);
}
