import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';

import '../services/app_language.dart';

import 'oxide_glass.dart';

import 'package:flutter/material.dart';

import '../theme/oxide_motion.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/settings_model.dart';
import '../models/tab_model.dart';
import '../state/burn_scope.dart';
import '../services/tor_exit.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'oxide_toast.dart';
import 'tor_status_notice.dart';
import '../services/gecko_engine.dart';
import '../services/platform_service.dart';
import '../services/cookie_consent.dart';
import '../services/site_boosts.dart';
import '../services/site_policy.dart';
import '../services/auto_shred.dart';
import '../state/browser_provider.dart';
import '../state/settings_provider.dart';
import '../state/webview_provider.dart';

/// Tor bootstrap progress (MOTION_SPEC and). Violet status, a 2 px linear bar at the
/// bootstrap percent, and the percent in tabular figures of the app font. The bar moves in 120 ms steps.
/// Shown only on Tor (onion) tabs. A normal or private tab is never routed
/// through Tor, so the connected bar must not appear there even while Tor is
/// connected for a Tor tab; those tabs keep only the Open in Tor button.
Widget _torProgress(BuildContext context, TorStatus tor, bool isOnion) {
  if (!isOnion) return const SizedBox.shrink();
  final String label;
  final Color color;
  final double value;
  String? detail;
  switch (tor.phase) {
    case TorPhase.starting:
      label = 'Connecting to Tor';
      color = OxideColors.statusOnion;
      value = tor.bootstrap / 100;
    case TorPhase.connected:
      label = 'Tor connected';
      color = OxideColors.statusOnion;
      value = 1;
    case TorPhase.error:
      label = 'Tor unavailable';
      color = OxideColors.statusBurn;
      value = tor.bootstrap / 100;
      detail = torErrorText(tor.error);
    case TorPhase.off:
      label = 'Tor is off. Onion pages stay blocked.';
      color = OxideColors.textMuted;
      value = 0;
  }
  final target = value.clamp(0.0, 1.0);
  return TweenAnimationBuilder<double>(
    tween: Tween<double>(begin: 0, end: target),
    duration: OxideMotion.dIn(context, const Duration(milliseconds: 120)),
    builder: (context, v, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ),
            Text(
              '${(v * 100).round()}%',
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 11,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: color,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(1),
          child: LinearProgressIndicator(
            value: v,
            minHeight: 2,
            backgroundColor: OxideColors.borderSubtle,
            color: color,
          ),
        ),
        if (detail != null) ...[
          const SizedBox(height: 6),
          Text(
            detail.tr,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 11,
              color: OxideColors.textSecondary,
            ),
          ),
        ],
        // Pending/restart-required Tor settings are said out loud
        // here too, not only on Tor Home.
        if (torConfigNoticeText(tor) != null) ...[
          const SizedBox(height: 6),
          TorConfigNotice(status: tor),
        ],
      ],
    ),
  );
}

enum _ChipTone { protective, attention, active, action, neutral }

/// Per-site Shield & Circuit popover (anchored near top-left shield button).
class ShieldPopover extends ConsumerStatefulWidget {
  final TabModel tab;

  /// The shield icon's rect on screen. The panel opens just under it. Null: top-left default.
  final Rect? anchorRect;
  final bool shieldsEnabledForSite;
  final ValueChanged<bool> onToggleShields;

  /// Asks Tor for a new circuit. Returns true when the request was made.
  final Future<bool> Function() onNewTorCircuit;
  final VoidCallback? onViewCircuit; // onion tabs only
  final VoidCallback onOpenPrivacySettings;

  /// Burns the current tab's mode (the shell's Burn, with its progress
  /// sheet). The footer Burn button always asks for confirmation first,
  /// stating the scope and the chosen history range. Null hides it.
  final VoidCallback? onBurn;

  /// Called with the zoom percent actually applied, so the caller
  /// can update its applied-zoom cache. Without it the cache goes stale and
  /// per-site zoom leaks to the next site. Optional for compatibility;
  /// the browser screen should pass `(pct) => _appliedZoomPct = pct`.
  final ValueChanged<int>? onZoomApplied;

  /// Hosts from the native shield's recent block events (real data, not per-page).
  final List<String> recentBlockedHosts;

  /// Real TLS details from the native page. Null when unavailable.
  final Future<Map<String, dynamic>?> Function()? loadCertificate;

  const ShieldPopover({
    super.key,
    this.anchorRect,
    required this.tab,
    this.loadCertificate,
    required this.shieldsEnabledForSite,
    required this.onToggleShields,
    required this.onNewTorCircuit,
    this.onViewCircuit,
    required this.onOpenPrivacySettings,
    this.onBurn,
    this.onZoomApplied,
    this.recentBlockedHosts = const [],
  });

  @override
  ConsumerState<ShieldPopover> createState() => _ShieldPopoverState();
}

class _ShieldPopoverState extends ConsumerState<ShieldPopover>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _scale;
  late final Animation<double> _fade;
  late bool _enabled;
  Future<Map<String, dynamic>?>? _certFuture;
  // New Tor Circuit shows a busy state and its result here, and the exit row reloads after it.
  bool _circuitBusy = false;
  String? _circuitMsg;
  int _exitReload = 0;
  // The TLS and Route tiles open their panels. Both start closed.
  bool _certOpen = false;
  // Segmented sheet: false = Site controls grid, true = Boosts grid.
  bool _boostsOpen = false;
  bool _routeOpen = false;

  String get _siteHost => siteHostOf(widget.tab.url);

  /// The tab may have redirected to another site while this popover is
  /// open. Per-site choices must only apply when the live tab still
  /// shows the host named here; otherwise stop and say so.
  bool _hostStillCurrent() {
    final live = ref
        .read(browserProvider)
        .tabs
        .where((t) => t.id == widget.tab.id);
    // Only a live tab that moved to a different host blocks the write.
    // No live tab (closed, or a harness) still applies to the host
    // named in this sheet.
    if (live.isEmpty || siteHostOf(live.first.url) == _siteHost) {
      return true;
    }
    if (mounted) {
      OxideToast.show(
        context,
        'This tab moved to another site, so nothing was changed.'.tr,
      );
      Navigator.of(context).maybePop();
    }
    return false;
  }

  /// Private/onion hosts must never be written to persisted
  /// settings; the persistent chips are disabled there instead.
  bool get _persistBlocked => widget.tab.isPrivate;

  Future<void> _writeOverride(String key, String? value) async {
    if (_persistBlocked) return;
    final s = ref.read(settingsProvider);
    ref
        .read(settingsProvider.notifier)
        .setSiteOverridesJson(
          siteOverrideSet(s.siteOverridesJson, _siteHost, key, value),
        );
  }

  /// JavaScript chip: writes this site's override, applies it to the tab, and reloads.
  Future<void> _toggleJavaScript() async {
    if (!_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    final allowed = siteJavaScriptAllowed(
      ref.read(settingsProvider),
      _siteHost,
    );
    final mgr = ref.read(webViewManagerProvider);
    await _writeOverride('javascript', allowed ? 'block' : 'allow');
    if (!mounted) return;
    await mgr.setSiteJavaScript(widget.tab.id, !allowed);
    await mgr.reload(widget.tab.id);
    if (mounted) setState(() {});
  }

  /// Location chip: flips this site between Blocked and Mock, then reloads.
  Future<void> _toggleLocation() async {
    if (!_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    final choice = siteLocationChoice(ref.read(settingsProvider), _siteHost);
    final mgr = ref.read(webViewManagerProvider);
    await _writeOverride('location', choice == 'spoof' ? 'block' : 'spoof');
    if (!mounted) return;
    await mgr.reload(widget.tab.id);
    if (mounted) setState(() {});
  }

  /// Autoplay chip: flips this site's autoplay override and reloads.
  Future<void> _toggleAutoplay() async {
    if (!_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    final allowed = siteAutoplayAllowed(ref.read(settingsProvider), _siteHost);
    final mgr = ref.read(webViewManagerProvider);
    await _writeOverride('autoplay', allowed ? 'block' : 'allow');
    if (!mounted) return;
    await mgr.reload(widget.tab.id);
    if (mounted) setState(() {});
  }

  /// Pop-ups chip: flips this site's popup policy override and reloads.
  Future<void> _togglePopups() async {
    if (!_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    final blocked = sitePopupsBlocked(ref.read(settingsProvider), _siteHost);
    final mgr = ref.read(webViewManagerProvider);
    await _writeOverride('popups', blocked ? 'allow' : 'block');
    if (!mounted) return;
    await mgr.reload(widget.tab.id);
    if (mounted) setState(() {});
  }

  /// Desktop chip: toggles persistent per-site Desktop UA override and applies it.
  Future<void> _toggleDesktopSite() async {
    if (!_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    final s = ref.read(settingsProvider);
    final current =
        siteDesktopOverride(s, _siteHost) ??
        ref.read(webViewManagerProvider).isDesktop(widget.tab.id);
    final next = !current;
    final mgr = ref.read(webViewManagerProvider);
    await _writeOverride('desktop', next ? 'allow' : 'block');
    if (!mounted) return;
    await mgr.setDesktopMode(widget.tab.id, next);
    if (mounted) setState(() {});
  }

  /// Text zoom chip: cycles persistent per-site text scale override (115% -> 130% -> 150% -> 85% -> default).
  Future<void> _cycleTextZoom() async {
    if (!_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    final s = ref.read(settingsProvider);
    final current = siteZoomOverride(s, _siteHost);
    const steps = <int?>[115, 130, 150, 85, null];
    final idx = steps.indexOf(current);
    final next = steps[(idx + 1) % steps.length];
    await _writeOverride('zoom', next?.toString());
    final fallback = (s.textScale * 100).round().clamp(50, 300);
    final applied = next ?? fallback;
    await GeckoPageChannel.setTextZoom(applied);
    // Keep the caller's applied-zoom cache in sync, even if this
    // popover was dismissed while the platform call was in flight.
    widget.onZoomApplied?.call(applied);
    if (mounted) setState(() {});
  }

  /// Cookies chip: clears only this host's cookies, then reloads the page.
  Future<void> _clearCookies() async {
    if (!_hostStillCurrent()) return;
    HapticFeedback.mediumImpact();
    final host = _siteHost;
    final mgr = ref.read(webViewManagerProvider);
    final res = await PlatformService.instance.clearSiteCookies(host);
    // Reload even if dismissed (cookies are already cleared); only the
    // toast needs a live context.
    await mgr.reload(widget.tab.id);
    if (mounted) {
      OxideToast.show(
        context,
        res['ok'] == true
            ? 'Cookies for {0} cleared.'.trf([host])
            : 'Could not clear cookies for {0}.'.trf([host]),
      );
    }
  }

  /// Direct Route tile: opens the current page in a Tor tab.
  void _openCurrentInTor() {
    if (!_hostStillCurrent()) return;
    HapticFeedback.mediumImpact();
    final live = ref
        .read(browserProvider)
        .tabs
        .where((t) => t.id == widget.tab.id);
    final url = live.isEmpty ? widget.tab.url : live.first.url;
    final browser = ref.read(browserProvider.notifier);
    Navigator.pop(context);
    browser.createTab(kind: TabKind.onion, url: url);
  }

  /// Per-site shred toggle: add/remove this host from Auto-Shred list.
  Future<void> _toggleShred() async {
    if (!_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    if (_persistBlocked) return;
    final entry = autoShredEntry(_siteHost);
    if (entry == null) return;
    final notifier = ref.read(settingsProvider.notifier);
    final domains = ref.read(settingsProvider).autoShredDomains;
    if (domains.contains(entry)) {
      notifier.removeAutoShredDomain(entry);
    } else {
      notifier.addAutoShredDomain(entry);
    }
    if (mounted) setState(() {});
  }

  Widget _siteChips() {
    final s = ref.watch(settingsProvider);
    final host = _siteHost;
    final js = siteJavaScriptAllowed(s, host);
    final loc = siteLocationChoice(s, host);
    final autoplay = siteAutoplayAllowed(s, host);
    final popupsBlocked = sitePopupsBlocked(s, host);
    final desktop =
        siteDesktopOverride(s, host) ??
        ref.read(webViewManagerProvider).isDesktop(widget.tab.id);
    final zoomPct = siteZoomOverride(s, host);
    final shredOn = autoShredDomainFor(host, s.autoShredDomains) != null;
    final locLabel = switch (loc) {
      'spoof' => 'Mock',
      'ask' => 'Ask',
      _ => 'Blocked',
    };
    // Persistent per-site chips are disabled in private/onion
    // tabs; clearing cookies persists nothing and stays available.
    final canPersist = host.isNotEmpty && !_persistBlocked;
    return _chipGrid([
      _siteChip(
        'JavaScript',
        js ? 'Allowed' : 'Blocked',
        _toggleJavaScript,
        icon: 'braces',
        enabled: canPersist,
        tone: js ? _ChipTone.attention : _ChipTone.protective,
      ),
      _siteChip(
        'Cookies',
        'Clear now',
        _clearCookies,
        icon: 'cookie',
        enabled: host.isNotEmpty,
        tone: _ChipTone.action,
      ),
      _siteChip(
        'Location',
        locLabel,
        _toggleLocation,
        icon: 'map_pin',
        enabled: canPersist,
        tone: loc == 'ask' ? _ChipTone.attention : _ChipTone.protective,
      ),
      _siteChip(
        'Autoplay',
        autoplay ? 'Allowed' : 'Blocked',
        _toggleAutoplay,
        icon: 'circle_play',
        enabled: canPersist,
        tone: autoplay ? _ChipTone.attention : _ChipTone.protective,
      ),
      _siteChip(
        'Pop-ups',
        popupsBlocked ? 'Blocked' : 'Allowed',
        _togglePopups,
        icon: 'app_window',
        enabled: canPersist,
        tone: popupsBlocked ? _ChipTone.protective : _ChipTone.attention,
      ),
      _siteChip(
        'Desktop site',
        desktop ? 'On' : 'Off',
        _toggleDesktopSite,
        icon: 'desktop',
        enabled: canPersist && !widget.tab.isOnion,
        tone: desktop ? _ChipTone.active : _ChipTone.neutral,
      ),
      _siteChip(
        'Shred on close',
        shredOn ? 'On' : 'Off',
        _toggleShred,
        icon: 'shredder',
        enabled: canPersist,
        tone: shredOn ? _ChipTone.protective : _ChipTone.neutral,
      ),
      _siteChip(
        'Text zoom',
        zoomPct != null ? '$zoomPct%' : 'Default',
        _cycleTextZoom,
        icon: 'a_large_small',
        enabled: canPersist,
        tone: zoomPct != null ? _ChipTone.active : _ChipTone.neutral,
      ),
    ]);
  }

  /// Boosts + cookie-consent chips: the rest of unified Site controls.
  /// Boosts are per-site and local; toggling reloads so the document-start
  /// script applies to the page in front of the user. Darken is the one
  /// exception: it force-darks the live page with no reload.
  Future<void> _applyBoost(SiteBoost boost) async {
    if (_persistBlocked || !_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    ref.read(settingsProvider.notifier).setSiteBoost(_siteHost, boost);
    await ref.read(webViewManagerProvider).reload(widget.tab.id);
    if (mounted) setState(() {});
  }

  /// Darken page: force-dark the page in front of the user right away,
  /// with no reload. The choice is still saved per site, so the
  /// document-start boost script applies it on the next load too; the
  /// live page action only flips the current document. If the live
  /// action cannot run, the saved choice still applies next load and
  /// the page is never reloaded for this tile.
  Future<void> _toggleDarken(SiteBoost boost) async {
    if (_persistBlocked || !_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    final next = !boost.darken;
    ref
        .read(settingsProvider.notifier)
        .setSiteBoost(_siteHost, boost.copyWith(darken: next));
    final applied = await ref
        .read(webViewManagerProvider)
        .runPageAction(widget.tab.id, next ? 'darkenOn' : 'darkenOff');
    if (mounted) {
      setState(() {});
      if (applied == null) {
        OxideToast.show(
          context,
          next
              ? 'Darken saved for this site. It applies on the next load.'.tr
              : 'Darken off for this site from the next load.'.tr,
        );
      }
    }
  }

  Future<void> _cycleBoostFont() async {
    final current = siteBoostFor(ref.read(settingsProvider), _siteHost);
    const steps = <int?>[110, 125, 140, 90, null];
    final next = steps[(steps.indexOf(current.fontPct) + 1) % steps.length];
    await _applyBoost(
      next == null
          ? current.copyWith(clearFontPct: true)
          : current.copyWith(fontPct: next),
    );
  }

  /// Cookie auto-reject for this site: flips the per-site exception.
  /// On = reject banners here; Off = leave this site's banner alone.
  Future<void> _toggleCookieConsent() async {
    if (_persistBlocked || !_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    final on = cookieAutoRejectFor(ref.read(settingsProvider), _siteHost);
    await _writeOverride('cookieConsent', on ? 'allow' : 'block');
    await ref.read(webViewManagerProvider).reload(widget.tab.id);
    if (mounted) setState(() {});
  }

  /// Element zapper: close the popover, let the user tap an element on the
  /// page, then persist the selector it reports. Polls the fixed page
  /// action; standard tabs only (the picker script never runs in private).
  Future<void> _startZapper() async {
    if (_persistBlocked || _siteHost.isEmpty || !_hostStillCurrent()) return;
    HapticFeedback.selectionClick();
    final host = _siteHost;
    final tabId = widget.tab.id;
    final notifier = ref.read(settingsProvider.notifier);
    final manager = ref.read(webViewManagerProvider);
    final rootContext = Navigator.of(context, rootNavigator: true).context;
    final container = ProviderScope.containerOf(context, listen: false);
    Navigator.pop(context);
    final started = await manager.runPageAction(tabId, 'zapStart');
    if (started == null) {
      if (rootContext.mounted) {
        OxideToast.show(rootContext, 'Could not start the element picker.'.tr);
      }
      return;
    }
    // Up to ~90 s to pick; the in-page bar has its own Cancel.
    for (var i = 0; i < 150; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 600));
      final raw = await manager.runPageAction(tabId, 'zapPoll');
      if (raw == null) return;
      Map<String, dynamic> result;
      try {
        result = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        return;
      }
      final state = result['state'];
      if (state == 'pending') continue;
      if (state == 'done') {
        final selector = result['selector'];
        // The page may have moved to another site while picking; only
        // save the selector for the host it was picked on.
        final live = container
            .read(browserProvider)
            .tabs
            .where((t) => t.id == tabId);
        if (live.isNotEmpty && siteHostOf(live.first.url) != host) return;
        if (selector is String && selector.isNotEmpty) {
          notifier.addBoostHiddenSelector(host, selector);
          if (rootContext.mounted) {
            OxideToast.show(
              rootContext,
              'Element hidden on {0}.'.trf([host]),
              actionLabel: 'Undo'.tr,
              onAction: () =>
                  notifier.removeBoostHiddenSelector(host, selector),
            );
          }
        }
      }
      return;
    }
    await manager.runPageAction(tabId, 'zapCancel');
  }

  /// Lists zapper-hidden selectors for this site, each removable.
  Future<void> _manageHidden() async {
    final host = _siteHost;
    final notifier = ref.read(settingsProvider.notifier);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Consumer(
        builder: (context, ref, _) {
          final boost = siteBoostFor(ref.watch(settingsProvider), host);
          return AlertDialog(
            backgroundColor: OxideColors.surfaceElevated,
            title: Text(
              'Hidden elements on {0}'.trf([host]),
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: OxideColors.textPrimary,
              ),
            ),
            content: boost.hidden.isEmpty
                ? Text(
                    'Nothing hidden here yet. Use Hide element to zap one.'.tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 13,
                      color: OxideColors.textSecondary,
                    ),
                  )
                : SizedBox(
                    width: double.maxFinite,
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final selector in boost.hidden)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              selector,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: OxideTypography.ui,
                                fontSize: 12,
                                color: OxideColors.textPrimary,
                              ),
                            ),
                            trailing: IconButton(
                              tooltip: 'Show again'.tr,
                              icon: OxideIcon(
                                'eye',
                                size: 18,
                                color: OxideColors.accentPrimary,
                              ),
                              onPressed: () => notifier
                                  .removeBoostHiddenSelector(host, selector),
                            ),
                          ),
                      ],
                    ),
                  ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text('Done'.tr),
              ),
            ],
          );
        },
      ),
    );
    if (mounted) setState(() {});
  }

  Widget _boostChips() {
    final s = ref.watch(settingsProvider);
    final host = _siteHost;
    final boost = siteBoostFor(s, host);
    final enabled = host.isNotEmpty && !_persistBlocked;
    final cookieOn = cookieAutoRejectFor(s, host);
    String onOff(bool v) => v ? 'On' : 'Off';
    final active = <String>[
      if (boost.darken) 'Darken'.tr,
      if (boost.widen) 'Widen'.tr,
      if (boost.hideSticky) 'Sticky hidden'.tr,
      if (boost.hideImages) 'Images hidden'.tr,
      if (boost.fontPct != null) 'Font {0}%'.trf([boost.fontPct]),
      if (boost.hidden.isNotEmpty)
        boost.hidden.length == 1
            ? '1 hidden'.tr
            : '{0} hidden'.trf([boost.hidden.length]),
      if (cookieOn) 'Cookies auto-rejected'.tr,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (active.isNotEmpty) ...[
          Text(
            active.join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 11,
              color: OxideColors.accentPrimary,
            ),
          ),
          const SizedBox(height: 6),
        ],
        _chipGrid([
          _siteChip(
            'Darken page',
            onOff(boost.darken),
            () => _toggleDarken(boost),
            icon: 'moon',
            enabled: enabled,
            tone: boost.darken ? _ChipTone.active : _ChipTone.neutral,
          ),
          _siteChip(
            'Widen layout',
            onOff(boost.widen),
            () => _applyBoost(boost.copyWith(widen: !boost.widen)),
            icon: 'move_horizontal',
            enabled: enabled,
            tone: boost.widen ? _ChipTone.active : _ChipTone.neutral,
          ),
          _siteChip(
            'Sticky bars',
            boost.hideSticky ? 'Hidden' : 'Shown',
            () => _applyBoost(boost.copyWith(hideSticky: !boost.hideSticky)),
            icon: 'panel_top',
            enabled: enabled,
            tone: boost.hideSticky ? _ChipTone.active : _ChipTone.neutral,
          ),
          _siteChip(
            'Images',
            boost.hideImages ? 'Hidden' : 'Shown',
            () => _applyBoost(boost.copyWith(hideImages: !boost.hideImages)),
            icon: 'image',
            enabled: enabled,
            tone: boost.hideImages ? _ChipTone.protective : _ChipTone.neutral,
          ),
          _siteChip(
            'Font size',
            boost.fontPct != null ? '${boost.fontPct}%' : 'Default',
            _cycleBoostFont,
            icon: 'type',
            enabled: enabled,
            tone: boost.fontPct != null ? _ChipTone.active : _ChipTone.neutral,
          ),
          _siteChip(
            'Hide element',
            'Pick on page',
            _startZapper,
            icon: 'mouse_pointer_click',
            enabled: enabled,
            tone: _ChipTone.action,
          ),
          _siteChip(
            'Hidden elements',
            '${boost.hidden.length}',
            _manageHidden,
            icon: 'eye_off',
            enabled: enabled,
            tone: boost.hidden.isEmpty ? _ChipTone.neutral : _ChipTone.active,
          ),
          _siteChip(
            'Cookie banners',
            cookieOn ? 'Auto-reject' : 'Leave',
            _toggleCookieConsent,
            icon: 'message_square_off',
            enabled: enabled,
            tone: cookieOn ? _ChipTone.protective : _ChipTone.attention,
          ),
        ]),
      ],
    );
  }

  /// Compact segmented switch between Site controls and Boosts, so the
  /// sheet shows one grid of tiles at a time instead of stacking both.
  /// A dot on Boosts marks that a boost is active for this site.
  Widget _controlsSegment() {
    final s = ref.watch(settingsProvider);
    final boost = siteBoostFor(s, _siteHost);
    final boostActive = !boost.isEmpty || cookieAutoRejectFor(s, _siteHost);
    Widget segment(
      String label,
      bool selected,
      VoidCallback onTap, {
      bool dot = false,
    }) {
      return Expanded(
        child: Semantics(
          button: true,
          selected: selected,
          label: label.tr,
          child: InkWell(
            borderRadius: BorderRadius.circular(9),
            onTap: () {
              HapticFeedback.selectionClick();
              onTap();
            },
            child: Container(
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: selected
                    ? OxideColors.accentPrimary.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: selected
                      ? OxideColors.accentPrimary.withValues(alpha: 0.45)
                      : Colors.transparent,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label.tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected
                          ? OxideColors.textPrimary
                          : OxideColors.textSecondary,
                    ),
                  ),
                  if (dot) ...[
                    const SizedBox(width: 5),
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: OxideColors.accentPrimary,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Row(
        children: [
          segment(
            'Site controls',
            !_boostsOpen,
            () => setState(() => _boostsOpen = false),
          ),
          segment(
            'Boosts',
            _boostsOpen,
            () => setState(() => _boostsOpen = true),
            dot: boostActive,
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) => Text(
    text.toUpperCase(),
    style: TextStyle(
      fontFamily: OxideTypography.ui,
      fontSize: 10,
      fontWeight: FontWeight.w700,
      letterSpacing: 1.1,
      color: OxideColors.textSecondary,
    ),
  );

  Widget _sectionHeader(String text, {String? hint}) => Row(
    children: [
      Expanded(child: _sectionLabel(text)),
      if (hint != null)
        Text(
          hint,
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 10,
            color: OxideColors.textSecondary,
          ),
        ),
    ],
  );

  /// Uniform two-column tile grid: every control gets the same width and
  /// height, so state is scannable instead of a ragged chip wall. One
  /// column when text scaling makes two columns cramped.
  Widget _chipGrid(List<Widget> tiles) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(1);
        final columns = (constraints.maxWidth >= 260 && scale < 1.6) ? 2 : 1;
        const gap = 6.0;
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final tile in tiles) SizedBox(width: width, child: tile),
          ],
        );
      },
    );
  }

  /// One site control: name on top, current state below with a proper icon
  /// (green = protective/blocked, amber = permissive, ember = active/action).
  Widget _siteChip(
    String title,
    String value,
    Future<void> Function() onTap, {
    required String icon,
    bool enabled = true,
    _ChipTone tone = _ChipTone.neutral,
  }) {
    final dot = switch (tone) {
      _ChipTone.protective => OxideColors.statusSuccess,
      _ChipTone.attention => OxideColors.statusSlow,
      _ChipTone.active || _ChipTone.action => OxideColors.accentPrimary,
      _ChipTone.neutral => OxideColors.textSecondary,
    };
    return Semantics(
      button: true,
      enabled: enabled,
      label: '{0}: {1}'.trf([title.tr, value.tr]),
      child: Material(
        color: OxideColors.surfaceCard.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: enabled ? () => onTap() : null,
          child: Container(
            constraints: const BoxConstraints(minHeight: 46),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: tone == _ChipTone.active || tone == _ChipTone.action
                    ? OxideColors.accentPrimary.withValues(alpha: 0.35)
                    : OxideColors.borderSubtle,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  title.tr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 10,
                    color: enabled
                        ? OxideColors.textSecondary
                        : OxideColors.textMuted,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    OxideIcon(
                      icon,
                      size: 15,
                      color: enabled ? dot : OxideColors.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        value.tr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: enabled
                              ? OxideColors.textPrimary
                              : OxideColors.textMuted,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _newCircuit() async {
    HapticFeedback.mediumImpact();
    setState(() {
      _circuitBusy = true;
      _circuitMsg = null;
    });
    final ok = await widget.onNewTorCircuit();
    if (!mounted) return;
    setState(() {
      _circuitBusy = false;
      _circuitMsg = ok
          ? 'New circuit requested. The exit can change for new connections.'
          : 'Could not renew the Tor circuit. Is Tor connected?';
      _exitReload++;
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.tab.isSecure) _certFuture = widget.loadCertificate?.call();
    _enabled = widget.shieldsEnabledForSite;
    _ctrl = AnimationController(
      vsync: this,
      duration: OxideMotion.d(const Duration(milliseconds: 180)),
    );
    _scale = Tween<double>(
      begin: 0.94,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic));
    _fade = CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic);
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final anchor = widget.anchorRect;
    // Right-aligned under the shield icon (owner spec). Without an anchor it sits under the top bar.
    final top = anchor != null
        ? anchor.bottom + 8
        : MediaQuery.of(context).padding.top + 56;
    final isOnion = widget.tab.kind == TabKind.onion;
    final accent = isOnion
        ? OxideColors.statusOnion
        : OxideColors.accentPrimary;
    final torOn = ref.watch(torProvider).isActive;

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.pop(context),
              child: const SizedBox.expand(),
            ),
          ),
          PositionedDirectional(
            top: top,
            end: 12,
            // Never wider than the screen.
            width: math.min(352.0, MediaQuery.sizeOf(context).width - 24),
            child: FadeTransition(
              opacity: _fade,
              child: ScaleTransition(
                alignment: Directionality.maybeOf(context) == TextDirection.rtl
                    ? Alignment.topLeft
                    : Alignment.topRight,
                scale: _scale,
                child: OxideGlassBox(
                  radius: 24,
                  // Faux ember glass over web: 86% tint, page text never
                  // readable through; ember edge marks the active surface.
                  overWeb: true,
                  active: true,
                  // Cap below the anchor (and clear of the dock);
                  // content scrolls between header context and the sticky
                  // footer, so Site Settings is never cut off.
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: math.max(
                        240.0,
                        math.min(
                          MediaQuery.sizeOf(context).height - top - 16,
                          MediaQuery.sizeOf(context).height * 0.88,
                        ),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          fit: FlexFit.loose,
                          child: Scrollbar(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(
                                14,
                                12,
                                14,
                                12,
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      isOnion
                                          ? const OxideIcon(
                                              'onion_circuit',
                                              size: 22,
                                              color: OxideColors.statusOnion,
                                            )
                                          : OxideIcon(
                                              'oxide_shield',
                                              size: 22,
                                              color: OxideColors.accentPrimary,
                                            ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              widget.tab.displayHost.isEmpty
                                                  ? 'New Tab'.tr
                                                  : widget.tab.displayHost,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontFamily: OxideTypography.ui,
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                                color: OxideColors.textPrimary,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              isOnion
                                                  ? 'Onion circuit active'.tr
                                                  : (_enabled
                                                        ? 'Shields up • Full protection'
                                                              .tr
                                                        : 'Shields down for this site'
                                                              .tr),
                                              style: TextStyle(
                                                fontFamily: OxideTypography.ui,
                                                fontSize: 11,
                                                color: isOnion
                                                    ? OxideColors.statusOnion
                                                    : (_enabled
                                                          ? OxideColors
                                                                .statusSuccess
                                                          : OxideColors
                                                                .textSecondary),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Switch(
                                        value: _enabled,
                                        // Explicit accent (ember; onion
                                        // purple on a Tor tab) so this
                                        // toggle can never fall back to
                                        // Material's default purple.
                                        activeTrackColor: accent,
                                        activeThumbColor: OxideColors.white,
                                        inactiveTrackColor:
                                            OxideColors.borderDashed,
                                        inactiveThumbColor:
                                            OxideColors.textSecondary,
                                        // Shields-off is persisted by host;
                                        // never write it from a private/onion tab.
                                        onChanged: _persistBlocked
                                            ? null
                                            : (v) {
                                                HapticFeedback.selectionClick();
                                                setState(() => _enabled = v);
                                                widget.onToggleShields(v);
                                              },
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      _miniStat(
                                        '${widget.tab.blockedCount}',
                                        'Blocked',
                                        accent,
                                      ),
                                      const SizedBox(width: 8),
                                      // TLS opens the certificate details. They start collapsed.
                                      Expanded(
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: () {
                                            HapticFeedback.selectionClick();
                                            setState(
                                              () => _certOpen = !_certOpen,
                                            );
                                          },
                                          child: _miniStatBox(
                                            widget.tab.isSecure
                                                ? 'Secure'
                                                : 'Not secure',
                                            widget.tab.isSecure
                                                ? 'Encrypted'
                                                : 'Insecure',
                                            widget.tab.isSecure
                                                ? OxideColors.statusSuccess
                                                : OxideColors.statusBurn,
                                            expandable: true,
                                            expanded: _certOpen,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      // Real route for THIS tab: only a Tor tab goes through Tor.
                                      // A normal/private tab stays Direct even while Tor is
                                      // connected elsewhere; tapping it offers Open Current
                                      // Page in Tor Tab, the only Tor item kept there.
                                      Expanded(
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: () {
                                            HapticFeedback.selectionClick();
                                            setState(
                                              () => _routeOpen = !_routeOpen,
                                            );
                                          },
                                          child: _miniStatBox(
                                            isOnion ? 'Tor' : 'Direct',
                                            'Route',
                                            isOnion
                                                ? OxideColors.statusOnion
                                                : OxideColors.textMuted,
                                            expandable: true,
                                            expanded: _routeOpen,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (_certOpen) ...[
                                    const SizedBox(height: 10),
                                    Row(
                                      children: [
                                        const OxideIcon(
                                          'lock',
                                          size: 14,
                                          color: OxideColors.statusSuccess,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(child: _certificateLine()),
                                      ],
                                    ),
                                  ],
                                  if (_routeOpen && !isOnion) ...[
                                    const SizedBox(height: 10),
                                    SizedBox(
                                      width: double.infinity,
                                      child: OutlinedButton.icon(
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor:
                                              OxideColors.statusOnion,
                                          side: BorderSide(
                                            color: OxideColors.statusOnion
                                                .withValues(alpha: 0.6),
                                          ),
                                        ),
                                        onPressed: _openCurrentInTor,
                                        icon: const OxideIcon(
                                          'onion_circuit',
                                          size: 16,
                                          color: OxideColors.statusOnion,
                                        ),
                                        label: Text(
                                          'Open Current Page in Tor Tab'.tr,
                                          style: TextStyle(
                                            fontFamily: OxideTypography.ui,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 10),
                                  _controlsSegment(),
                                  const SizedBox(height: 8),
                                  if (_boostsOpen)
                                    _boostChips()
                                  else
                                    _siteChips(),
                                  if (_persistBlocked) ...[
                                    const SizedBox(height: 8),
                                    Text(
                                      'Private/Tor tab: site choices are not saved here.'
                                          .tr,
                                      style: TextStyle(
                                        fontFamily: OxideTypography.ui,
                                        fontSize: 11,
                                        color: OxideColors.textMuted,
                                      ),
                                    ),
                                  ],
                                  // Tor status (connected bar + exit) belongs to Tor tabs only.
                                  if (isOnion) ...[
                                    const SizedBox(height: 14),
                                    Consumer(
                                      builder: (context, ref, _) =>
                                          _torProgress(
                                            context,
                                            ref.watch(torProvider),
                                            isOnion,
                                          ),
                                    ),
                                    if (torOn) ...[
                                      const SizedBox(height: 10),
                                      _TorExitRow(reloadKey: _exitReload),
                                    ],
                                  ],
                                  if (_circuitMsg != null) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      _circuitMsg!.tr,
                                      style: TextStyle(
                                        fontFamily: OxideTypography.ui,
                                        fontSize: 11,
                                        color: OxideColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 12),
                                  _sectionHeader(
                                    'Recently blocked'.tr,
                                    hint: widget.recentBlockedHosts.isEmpty
                                        ? null
                                        : (widget.recentBlockedHosts.length == 1
                                              ? '1 host'.tr
                                              : '{0} hosts'.trf([
                                                  widget
                                                      .recentBlockedHosts
                                                      .length,
                                                ])),
                                  ),
                                  const SizedBox(height: 6),
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: OxideColors.surfaceCard.withValues(
                                        alpha: 0.55,
                                      ),
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: OxideColors.borderSubtle,
                                      ),
                                    ),
                                    child: widget.recentBlockedHosts.isEmpty
                                        ? Row(
                                            children: [
                                              OxideIcon(
                                                'oxide_shield',
                                                size: 14,
                                                color:
                                                    OxideColors.statusSuccess,
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  'No blocked requests yet'.tr,
                                                  style: TextStyle(
                                                    fontFamily:
                                                        OxideTypography.ui,
                                                    fontSize: 11.5,
                                                    color: OxideColors
                                                        .textSecondary,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          )
                                        : Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              for (final host
                                                  in widget.recentBlockedHosts
                                                      .take(3))
                                                Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                        bottom: 7,
                                                      ),
                                                  child: Row(
                                                    children: [
                                                      OxideIcon(
                                                        'block',
                                                        size: 14,
                                                        color: accent
                                                            .withValues(
                                                              alpha: 0.9,
                                                            ),
                                                      ),
                                                      const SizedBox(width: 8),
                                                      Expanded(
                                                        child: Text(
                                                          host,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style: TextStyle(
                                                            fontFamily:
                                                                OxideTypography
                                                                    .ui,
                                                            fontSize: 11.5,
                                                            color: OxideColors
                                                                .textSecondary,
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              if (widget
                                                      .recentBlockedHosts
                                                      .length >
                                                  3)
                                                Text(
                                                  '+{0} more in Site Settings'
                                                      .trf([
                                                        widget
                                                                .recentBlockedHosts
                                                                .length -
                                                            3,
                                                      ]),
                                                  style: TextStyle(
                                                    fontFamily:
                                                        OxideTypography.ui,
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w600,
                                                    color: OxideColors
                                                        .accentPrimary,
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
                        _footer(isOnion: isOnion),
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

  /// Sticky footer: always visible however far the controls scroll, so
  /// Site Settings (and Tor actions) can never be cut off by the dock.
  /// Shield Burn: confirm first, with the exact scope and history
  /// range, then hand off to the shell's Burn (progress sheet + toast).
  /// Cancelling burns nothing and leaves the popover open.
  Future<void> _confirmBurn() async {
    final onBurn = widget.onBurn;
    if (onBurn == null) return;
    HapticFeedback.mediumImpact();
    final scope = burnScopeFor(widget.tab.kind);
    final range = ref.read(settingsProvider).burnRange;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: OxideColors.borderSubtle),
        ),
        title: Text('Burn this mode?'.tr, style: OxideTypography.screenHeader),
        content: Text(
          burnConfirmBody(scope, range),
          style: OxideTypography.settingSubtitle,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel'.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                color: OxideColors.textSecondary,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              'Burn'.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                color: OxideColors.statusBurn,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    Navigator.pop(context);
    onBurn();
  }

  Widget _footer({required bool isOnion}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard.withValues(alpha: 0.55),
        border: Border(top: BorderSide(color: OxideColors.borderSubtle)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // New Tor Circuit / View circuit are Tor-tab actions only; a normal
          // tab keeps just the Open Current Page in Tor Tab button above.
          if (isOnion) ...[
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: isOnion
                          ? OxideColors.statusOnion
                          : OxideColors.textPrimary,
                      side: BorderSide(
                        color: isOnion
                            ? OxideColors.statusOnion.withValues(alpha: 0.6)
                            : OxideColors.borderSubtle,
                      ),
                      minimumSize: const Size.fromHeight(42),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: _circuitBusy ? null : _newCircuit,
                    icon: _circuitBusy
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : OxideIcon(
                            'onion_circuit',
                            size: 16,
                            color: isOnion
                                ? OxideColors.statusOnion
                                : OxideColors.textSecondary,
                          ),
                    label: Text(
                      _circuitBusy ? 'Requesting…'.tr : 'New Tor Circuit'.tr,
                      style: const TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                if (isOnion && widget.onViewCircuit != null) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: OxideColors.statusOnion,
                        side: BorderSide(
                          color: OxideColors.statusOnion.withValues(alpha: 0.6),
                        ),
                        minimumSize: const Size.fromHeight(42),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () {
                        HapticFeedback.selectionClick();
                        Navigator.pop(context);
                        widget.onViewCircuit!();
                      },
                      child: Text(
                        'View circuit'.tr,
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              if (widget.onBurn != null) ...[
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: OxideColors.statusBurn,
                      backgroundColor: OxideColors.statusBurn.withValues(
                        alpha: 0.10,
                      ),
                      side: BorderSide(
                        color: OxideColors.statusBurn.withValues(alpha: 0.45),
                      ),
                      minimumSize: const Size.fromHeight(44),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: _confirmBurn,
                    icon: OxideIcon(
                      'burn_flame',
                      color: OxideColors.statusBurn,
                      size: 18,
                    ),
                    label: Text(
                      'Burn'.tr,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: OxideColors.textPrimary,
                    backgroundColor: OxideColors.accentPrimary.withValues(
                      alpha: 0.12,
                    ),
                    side: BorderSide(
                      color: OxideColors.accentPrimary.withValues(alpha: 0.45),
                    ),
                    minimumSize: const Size.fromHeight(44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: () {
                    Navigator.pop(context);
                    widget.onOpenPrivacySettings();
                  },
                  icon: OxideIcon(
                    'settings',
                    color: OxideColors.accentPrimary,
                    size: 18,
                  ),
                  label: Text(
                    'Site Settings'.tr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _miniStat(String value, String label, Color color) =>
      Expanded(child: _miniStatBox(value, label, color));

  Widget _miniStatBox(
    String value,
    String label,
    Color color, {
    bool expandable = false,
    bool expanded = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  value.tr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ),
              if (expandable)
                OxideIcon(
                  expanded ? 'chevron_up' : 'chevron_down',
                  size: 13,
                  color: OxideColors.textSecondary,
                ),
            ],
          ),
          const SizedBox(height: 1),
          Text(
            label.tr,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 9,
              color: OxideColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _certText(String text) => Text(
    text,
    style: TextStyle(
      fontFamily: OxideTypography.ui,
      fontSize: 11,
      color: OxideColors.textSecondary,
    ),
  );

  static String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  /// Certificate line: what the engine reported for this page. Never claims a TLS version it did not read.
  Widget _certificateLine() {
    if (!widget.tab.isSecure) {
      return _certText('Not secure (HTTP): no certificate'.tr);
    }
    if (_certFuture == null) {
      return _certText('Certificate details unavailable'.tr);
    }
    return FutureBuilder<Map<String, dynamic>?>(
      future: _certFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return _certText('Checking certificate...'.tr);
        }
        final cert = snap.data?['cert'];
        if (cert is! Map)
          return _certText('Certificate details unavailable'.tr);
        if (cert['sslError'] == true) {
          return _certText('Certificate error: the connection was blocked'.tr);
        }
        final until = cert['validUntil'];
        final expired =
            until is num &&
            DateTime.fromMillisecondsSinceEpoch(until.toInt())
                .isBefore(DateTime.now());
        final issuer = '${cert['issuedBy'] ?? ''}'.trim();
        final parts = <String>[
          if (issuer.isNotEmpty) 'Issued by {0}'.trf([issuer]),
          if (until is num)
            (expired
                ? 'expired {0}'.trf([_date(until.toInt())])
                : 'valid until {0}'.trf([_date(until.toInt())])),
        ];
        return _certText(
          parts.isEmpty
              ? 'Certificate: valid chain'.tr
              : 'Certificate: {0}'.trf([parts.join(', ')]),
        );
      },
    );
  }
}

/// Exit relay of the standard Tor circuit: IP and country. Loads when shown and after a new circuit.
class _TorExitRow extends ConsumerStatefulWidget {
  const _TorExitRow({required this.reloadKey});
  final int reloadKey;

  @override
  ConsumerState<_TorExitRow> createState() => _TorExitRowState();
}

class _TorExitRowState extends ConsumerState<_TorExitRow> {
  Future<TorExit>? _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  // The shared exit state (torExitStateProvider), the same value the Tor Home card and the circuit
  // sheet show. The row reads it after each refresh, so all three move together on New Circuit.
  Future<TorExit> _load() async {
    // Capture the notifier before awaiting: no ref use afterwards.
    final notifier = ref.read(torExitStateProvider.notifier);
    await notifier.refresh();
    if (!mounted) return const TorExit(ok: false, reason: 'control_failed');
    return ref.read(torExitStateProvider) ??
        const TorExit(ok: false, reason: 'control_failed');
  }

  @override
  void didUpdateWidget(covariant _TorExitRow old) {
    super.didUpdateWidget(old);
    if (old.reloadKey != widget.reloadKey) _reload();
  }

  void _reload() {
    setState(() {
      _future = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<TorExit>(
      future: _future,
      builder: (context, snap) {
        final done = snap.connectionState == ConnectionState.done;
        final e =
            snap.data ?? const TorExit(ok: false, reason: 'control_failed');
        final text = !done
            ? 'Checking exit…'.tr
            : (e.ok
                  ? '{0} · {1}'.trf([
                          e.ip.isEmpty ? 'IP hidden'.tr : e.ip,
                          e.countryLabel.tr,
                        ]) +
                        (e.approximate
                            ? ' · ${torApproximateExitShort.tr}'
                            : '')
                  : e.message.tr);
        return Row(
          children: [
            Text(
              'Tor exit'.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 11,
                color: OxideColors.textMuted,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 12,
                  fontWeight: done && e.ok ? FontWeight.w600 : FontWeight.w400,
                  color: done && e.ok
                      ? OxideColors.statusOnion
                      : OxideColors.textSecondary,
                ),
              ),
            ),
            InkWell(
              onTap: done ? _reload : null,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: OxideIcon(
                  'refresh',
                  size: 16,
                  color: OxideColors.textSecondary,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
