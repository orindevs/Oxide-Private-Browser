import 'dart:io';

import '../services/app_language.dart';

import '../widgets/oxide_glass.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/tab_model.dart';
import '../services/addon_service.dart';
import '../services/ublock_state.dart';
import '../services/oxide_url_mapper.dart';
import '../services/platform_service.dart';
import '../state/browser_provider.dart';
import '../state/webview_provider.dart';
import '../state/settings_provider.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/oxide_progress.dart';
import '../widgets/settings_kit.dart';
import 'userscripts_screen.dart';
import '../theme/oxide_route.dart';

/// Extensions & Add-ons (rebuilt as a GeckoView extension manager).
/// 1. Installed extensions: each real WebExtension as a card (on/off switch). Tap a card for its detail sheet:
/// private access, its settings page, and Remove (user-installed only).
/// 2. Install: a .xpi from storage, a store link, and userscripts (.user.js).
/// 3. Built-in modules: the four Oxide tweaks. Built-in system helpers are never listed.
/// Private access for an extension = the master switch "Extensions in private tabs" AND its own choice.
class ExtensionsScreen extends ConsumerStatefulWidget {
  const ExtensionsScreen({super.key});

  @override
  ConsumerState<ExtensionsScreen> createState() => _ExtensionsScreenState();
}

class _CuratedAddon {
  const _CuratedAddon({
    required this.id,
    required this.name,
    required this.summary,
    required this.iconAsset,
    required this.amoUrl,
  });
  final String id;
  final String name;
  final String summary;
  final String iconAsset;
  final String amoUrl;
}

const List<_CuratedAddon> _kCuratedAddons = [
  _CuratedAddon(
    id: 'addon@darkreader.org',
    name: 'Dark Reader',
    summary: 'Dark theme for websites with per-site brightness controls.',
    iconAsset: 'assets/icons/ext_dark_reader_64.png',
    amoUrl: 'https://addons.mozilla.org/firefox/addon/darkreader/',
  ),
  _CuratedAddon(
    id: 'gdpr@cavi.au.dk',
    name: 'Consent-O-Matic',
    summary: 'Automatically answers CMP cookie popups with minimal tracking.',
    iconAsset: 'assets/icons/ext_consent_o_matic_64.png',
    amoUrl: 'https://addons.mozilla.org/firefox/addon/consent-o-matic/',
  ),
  _CuratedAddon(
    id: 'jid1-BoFifL9Vbdl2zQ@jetpack',
    name: 'Decentraleyes',
    summary:
        'Protects against CDN tracking by serving common libraries locally.',
    iconAsset: 'assets/icons/ext_decentraleyes_64.png',
    amoUrl: 'https://addons.mozilla.org/firefox/addon/decentraleyes/',
  ),
  _CuratedAddon(
    id: 'sponsorBlocker@ajay.app',
    name: 'SponsorBlock',
    summary: 'Skip sponsored segments and intros on YouTube videos.',
    iconAsset: 'assets/icons/ext_sponsorblock_64.png',
    amoUrl: 'https://addons.mozilla.org/firefox/addon/sponsorblock/',
  ),
];

/// uBlock Origin's id. Its icon ships with the app (64 px), so the card can show it.
const String _ublockId = 'uBlock0@raymondhill.net';

// No UI-side filter for Oxide-internal ids. Native decides what
// list() returns; filtering here also hid a spoofed oxide-*@oxide.browser
// add-on that the user needed to see (and remove).

/// The scope badge text. uBlock runs in every mode. Other add-ons run in Standard tabs only.
String addonScopeBadge(String id) =>
    id == _ublockId ? 'Standard · Private · Tor' : 'Standard only';

class _ExtensionsScreenState extends ConsumerState<ExtensionsScreen> {
  final TextEditingController _url = TextEditingController();
  List<AddonInfo> _addons = const [];
  bool _loading = true;
  bool _loadFailed = false;
  bool _busy = false;
  String _busyLabel = 'Working…';
  bool _privateOn = true;

  /// Explicit uBlock opt-out (Dart mirror for the missing card's switch;
  /// native holds the real choice). Default-on: starts false.
  bool _ublockOptedOut = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final List<AddonInfo> list;
    final bool priv;
    try {
      list = await AddonService.list();
      priv = await AddonService.privateAllowed();
    } on PlatformException catch (e) {
      // List() can fail (list_failed). Keep the previous list and
      // directory rather than blanking the screen or crashing the reload.
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadFailed = _addons.isEmpty;
      });
      OxideToast.show(
        context,
        e.code == 'list_failed'
            ? 'Could not read the installed extensions. Showing the last known list.'
            : AddonService.explain(e.code),
      );
      return;
    }
    if (!mounted) return;
    // The address layer learns the names and options pages from the same list.
    OxideUrlMapper.setDirectory(list);
    final optedOut = await ublockOptedOutMirror();
    if (!mounted) return;
    setState(() {
      _ublockOptedOut = optedOut;
      _addons = list;
      _privateOn = priv;
      _loading = false;
      _loadFailed = false;
    });
  }

  /// Built-in page-script modules cannot be injected into pages that
  /// are already open, so offer to reload them instead of implying the
  /// toggle is live everywhere.
  void _appliesOnReload(String message) {
    final tabs = ref
        .read(browserProvider)
        .tabs
        .where(
          (t) => t.url.startsWith('http://') || t.url.startsWith('https://'),
        )
        .toList();
    if (tabs.isEmpty) return;
    OxideToast.show(
      context,
      '$message Applies on reload.',
      actionLabel: 'Reload tabs',
      onAction: () {
        final manager = ref.read(webViewManagerProvider);
        for (final t in tabs) {
          manager.reload(t.id).ignore();
        }
      },
    );
  }

  AddonInfo? _find(String id) {
    for (final a in _addons) {
      if (a.id == id) return a;
    }
    return null;
  }

  Future<void> _setEnabled(AddonInfo a, bool on) async {
    if (a.id == _ublockId) {
      // An explicit toggle is the choice that overrides default-on; keep
      // the missing-card mirror in step with native's recorded choice.
      _ublockOptedOut = !on;
      await setUblockOptedOutMirror(!on);
    }
    final ok = await AddonService.setEnabled(a.id, on);
    if (!mounted) return;
    if (!ok) {
      OxideToast.show(
        context,
        'Could not ${on ? 'turn on' : 'turn off'} ${a.name}.',
      );
    }
    await _reload();
  }

  Future<void> _setPrivateMaster(bool on) async {
    setState(() => _privateOn = on);
    await AddonService.setPrivateAllowed(on);
    await _reload();
  }

  Future<void> _setExtPrivate(AddonInfo a, bool on) async {
    final ok = await AddonService.setExtPrivate(a.id, on);
    if (!mounted) return;
    if (!ok) {
      OxideToast.show(
        context,
        'Could not change private access for ${a.name}.',
      );
    }
    await _reload();
  }

  /// Opens the extension's settings page in a new tab, then goes back to the browser.
  void _openSettings(AddonInfo a) {
    final url = a.optionsUrl;
    if (url == null) return;
    // Extension settings always open in a standard (normal) tab: in a
    // private session the moz-extension options page renders dark/blank
    // (the add-on does not run there), even when allowed in private.
    ref
        .read(browserProvider.notifier)
        .createTab(kind: TabKind.standard, url: url);
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  /// Asks first, then removes. Returns true when the extension was removed.
  Future<bool> _remove(AddonInfo a) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        title: Text(
          'Remove {0}?'.trf([a.name]),
          style: OxideTypography.screenHeader,
        ),
        content: Text(
          'Its settings and data are deleted. This cannot be undone.'.tr,
          style: OxideTypography.settingSubtitle,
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
    if (sure != true || !mounted) return false;
    final done = await AddonService.uninstall(a.id);
    if (!mounted) return false;
    OxideToast.show(
      context,
      done ? '${a.name} removed.' : 'Could not remove ${a.name}.',
    );
    await _reload();
    return done;
  }

  /// Installs a .xpi picked from storage. Gecko still asks for permission first.
  Future<void> _installLocal() async {
    // Claim _busy synchronously, before the picker, so a double-tap cannot open
    // two pickers and race two installs. A local file makes no network request, so this
    // stays available while Tor is on.
    if (_busy) return;
    setState(() {
      _busy = true;
      _busyLabel = 'Installing extension from file…';
    });
    try {
      final pick = await PlatformService.instance.pickDestination(
        'open',
        mimeType: '*/*',
      );
      if (pick['ok'] != true || pick['uri'] is! String || !mounted) return;
      final res = await AddonService.installLocal(pick['uri'] as String);
      if (!mounted) return;
      if (res['ok'] == true) {
        OxideToast.show(context, 'Extension installed.');
        await _reload();
      } else {
        OxideToast.show(
          context,
          AddonService.explain(
            res['error'] as String?,
            detail: res['error'] as String?,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Installs from an addons.mozilla.org link (store page or file link).
  Future<void> _installFromLink() =>
      _installAddonUrl(_url.text.trim(), clearInput: true);

  Future<void> _installAddonUrl(
    String url, {
    bool clearInput = false,
    String? expectedId,
  }) async {
    // One install at a time, claimed before the first await.
    if (_busy) return;
    final refusal = AddonService.urlRefusal(url);
    if (refusal != null) {
      OxideToast.show(context, refusal);
      return;
    }
    // Both the store-page lookup and the .xpi download itself are
    // plain requests with no Tor route, so every link install is refused while Tor is on
    // (starting, connected, or errored — anything but off), not just the store-page branch.
    // A direct file link previously skipped the check and revealed the real IP to AMO.
    // Installing a .xpi file already on this phone makes no request and stays available.
    if (ref.read(torProvider).phase != TorPhase.off) {
      OxideToast.show(
        context,
        'Turn Tor off to add an extension from a link. Installing a .xpi file on this phone still works.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _busyLabel = 'Finding the extension on addons.mozilla.org…';
    });
    try {
      var installUrl = url;
      var expect = expectedId;
      final slug = AddonService.storePageSlug(url);
      if (slug != null) {
        final lookup = await AddonService.lookupInstallUrl(slug);
        if (!mounted) return;
        if (lookup.url == null) {
          OxideToast.show(context, AddonService.explain(lookup.error));
          return;
        }
        installUrl = lookup.url!;
        // Bind the install to the add-on AMO says this slug is, so a
        // substituted file with a different id is refused (and removed).
        expect ??= lookup.guid;
      }
      if (mounted) {
        setState(() => _busyLabel = 'Downloading and installing extension…');
      }
      final res = await AddonService.install(installUrl, expectedId: expect);
      if (!mounted) return;
      if (res['ok'] == true) {
        OxideToast.show(context, 'Extension installed.');
        if (clearInput) _url.clear();
        await _reload();
      } else {
        OxideToast.show(
          context,
          AddonService.explain(
            res['error'] as String?,
            detail: res['error'] as String?,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Detail sheet for one extension. It reads the latest state after every change.
  void _openDetail(String id) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheet) {
          final a = _find(id);
          if (a == null) {
            return OxideGlassSheet(
              child: SizedBox(
                height: 120,
                child: Center(
                  child: Text('This extension is no longer installed.'.tr),
                ),
              ),
            );
          }
          Future<void> refresh(Future<void> Function() act) async {
            await act();
            if (sheetCtx.mounted) setSheet(() {});
          }

          final masterOn = _privateOn;
          return OxideGlassSheet(
            child: SafeArea(
              top: false,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        _iconFor(a),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(a.name, style: OxideTypography.screenHeader),
                              if (a.version.isNotEmpty)
                                Text(
                                  'Version {0}'.trf([a.version]),
                                  style: OxideTypography.settingSubtitle,
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (a.description.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        a.description,
                        style: OxideTypography.settingSubtitle,
                      ),
                    ],
                    const SizedBox(height: 16),
                    CardBlock(
                      children: [
                        _switchRow(
                          title: 'Allow in Private & Tor Tabs',
                          subtitle: masterOn
                              ? 'Runs in private and onion tabs.'
                              : 'Off while "Extensions in private tabs" is off.',
                          value: a.privateChoice,
                          onChanged: masterOn
                              ? (v) => refresh(() => _setExtPrivate(a, v))
                              : null,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    if (a.optionsUrl != null)
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () => _openSettings(a),
                          icon: OxideIcon(
                            'settings',
                            size: 18,
                            color: OxideColors.textPrimary,
                          ),
                          label: Text('Open Extension Settings'.tr),
                        ),
                      )
                    else
                      Text(
                        'This extension has no settings page.'.tr,
                        style: OxideTypography.settingSubtitle,
                      ),
                    const SizedBox(height: 12),
                    if (a.removable)
                      SizedBox(
                        width: double.infinity,
                        child: TextButton.icon(
                          onPressed: () async {
                            final removed = await _remove(a);
                            if (removed && sheetCtx.mounted) {
                              Navigator.of(sheetCtx).pop();
                            }
                          },
                          icon: OxideIcon(
                            'trash',
                            size: 18,
                            color: OxideColors.statusBurn,
                          ),
                          label: Text(
                            'Remove extension'.tr,
                            style: TextStyle(color: OxideColors.statusBurn),
                          ),
                        ),
                      )
                    else
                      Text(
                        'Oxide ships this extension. You can turn it off, but it cannot be removed.'
                            .tr,
                        style: OxideTypography.settingSubtitle,
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// The 40x40 rounded icon. The engine's 96 px icon (cached natively) is shown when it exists.
  /// Otherwise a letter monogram. uBlock keeps its bundled 64 px icon as its own fallback.
  Widget _iconFor(AddonInfo a) {
    final letter = a.name.trim().isEmpty ? '?' : a.name.trim()[0].toUpperCase();
    final Widget monogram = a.id == _ublockId
        ? Image.asset('assets/icons/ext_ublock_64.png', width: 28, height: 28)
        : Text(
            letter,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: OxideColors.accentPrimary,
            ),
          );
    final Widget glyph = a.iconPath == null
        ? monogram
        : Image.file(
            File(a.iconPath!),
            key: ValueKey('ext-icon-${a.id}'),
            width: 40,
            height: 40,
            fit: BoxFit.cover,
            errorBuilder: (context, error, stack) => monogram,
          );
    return Container(
      key: ValueKey('ext-icon-tile-${a.id}'),
      width: 40,
      height: 40,
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: OxideColors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
      ),
      child: glyph,
    );
  }

  Widget _switchRow({
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title.tr, style: OxideTypography.settingTitle),
                if (subtitle != null) ...[
                  const SizedBox(height: 3),
                  Text(subtitle.tr, style: OxideTypography.settingSubtitle),
                ],
              ],
            ),
          ),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  /// uBlock is on by default and installs in the background (native
  /// ensure); this card shows while it is still missing — first launch,
  /// offline, or opted out. The switch starts on; turning it off is the
  /// explicit opt-out native records and respects, turning it on (or Try
  /// again) installs from addons.mozilla.org on the user's tap.
  Widget _missingUblockCard() {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
      decoration: OxideGlass.cardDecoration(context, radius: 14),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: OxideColors.surfaceElevated,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Image.asset(
              'assets/icons/ext_ublock_64.png',
              width: 28,
              height: 28,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'uBlock Origin'.tr,
                  style: OxideTypography.settingTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  _ublockNote ?? ublockStateLine(UblockState.missing),
                  style: OxideTypography.settingSubtitle,
                ),
                if (!_ublockOptedOut && !_busy)
                  TextButton(
                    onPressed: () => _turnOnMissingUblock(true),
                    child: Text('Install now'.tr),
                  ),
              ],
            ),
          ),
          Switch(
            value: !_ublockOptedOut,
            onChanged: (on) => _turnOnMissingUblock(on),
          ),
        ],
      ),
    );
  }

  /// The switch and the retry share one path. Native list() runs first, inside retryUblockInstall.
  String? _ublockNote;

  Future<void> _turnOnMissingUblock(bool on) async {
    if (_busy) return;
    if (!on) {
      // Explicit opt-out while the default install is pending/offline:
      // native records OFF and cancels the background install/retry.
      setState(() {
        _ublockOptedOut = true;
        _ublockNote =
            'Turned off. Oxide Shield blocks ads instead. '
            'Turn this on anytime to install uBlock Origin.';
      });
      await setUblockOptedOutMirror(true);
      await AddonService.setEnabled(_ublockId, false);
      return;
    }
    _ublockOptedOut = false;
    await setUblockOptedOutMirror(false);
    // The retry downloads uBlock from addons.mozilla.org with no Tor route, so it
    // is refused while Tor is on, like every other link install above.
    if (ref.read(torProvider).phase != TorPhase.off) {
      OxideToast.show(
        context,
        'Turn Tor off to install uBlock Origin from addons.mozilla.org.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _busyLabel = 'Downloading and installing uBlock Origin…';
    });
    final state = await retryUblockInstall();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _ublockNote = state == UblockState.installed
          ? null
          : ublockStateLine(state);
    });
    if (state != UblockState.installed) {
      OxideToast.show(context, ublockStateLine(state));
    }
    await _reload();
  }

  Widget _extensionCard(AddonInfo a) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: OxideGlass.cardDecoration(context, radius: 14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _openDetail(a.id),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 6, 12),
          child: Row(
            children: [
              _iconFor(a),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      a.name,
                      style: OxideTypography.settingTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (a.creatorName.isNotEmpty || a.version.isNotEmpty)
                      Text(
                        [
                          if (a.creatorName.isNotEmpty) 'by ${a.creatorName}',
                          if (a.version.isNotEmpty) 'v${a.version}',
                        ].join(' · '),
                        style: OxideTypography.settingSubtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    const SizedBox(height: 4),
                    Container(
                      key: ValueKey('ext-scope-${a.id}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: OxideColors.accentTint,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        addonScopeBadge(a.id),
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: OxideColors.accentPrimary,
                        ),
                      ),
                    ),
                    if (a.description.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        a.description,
                        style: OxideTypography.settingSubtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              Switch(value: a.enabled, onChanged: (on) => _setEnabled(a, on)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _curatedRow(_CuratedAddon item) {
    final installed = _addons.any((a) => a.id == item.id);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: OxideColors.surfaceElevated,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Image.asset(item.iconAsset, width: 24, height: 24),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.name, style: OxideTypography.settingTitle),
                const SizedBox(height: 2),
                Text(item.summary, style: OxideTypography.settingSubtitle),
              ],
            ),
          ),
          const SizedBox(width: 8),
          installed
              ? Text(
                  'Installed'.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: OxideColors.accentPrimary,
                  ),
                )
              : OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () =>
                            _installAddonUrl(item.amoUrl, expectedId: item.id),
                  child: Text('Add'.tr),
                ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    return SubScreen(
      title: 'Extensions & Add-ons',
      children: _loading
          ? const [
              CardBlock(
                children: [
                  OxideLoadingState(
                    compact: true,
                    label: 'Loading installed extensions…',
                  ),
                ],
              ),
            ]
          : _loadFailed
          ? [
              CardBlock(
                children: [
                  OxideErrorState(
                    compact: true,
                    title: 'Could not read installed extensions',
                    message:
                        'Oxide could not read your extensions. '
                        'Nothing was changed.',
                    onRetry: _reload,
                  ),
                ],
              ),
            ]
          : [
              if (_busy)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: CardBlock(
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(14),
                        // Gecko installs expose no byte count and no
                        // cancel, so this stays indeterminate with the
                        // current stage named — no invented percent.
                        child: OxideProgress(
                          label: _busyLabel,
                          detail:
                              'No percentage is available for installs, '
                              'and this step cannot be cancelled.',
                        ),
                      ),
                    ],
                  ),
                ),
              CardBlock(
                children: [
                  ToggleRow(
                    title: 'Extensions in private tabs',
                    subtitle:
                        'Covers uBlock and every extension you installed. Onion (Tor) tabs are private tabs too, '
                        'so this switch covers them. An extension runs in private tabs only when this is on and its own '
                        'switch below is on.',
                    value: _privateOn,
                    onChanged: _setPrivateMaster,
                  ),
                ],
              ),
              const GroupLabel('Installed extensions'),
              if (_addons.isEmpty)
                const CardBlock(
                  children: [
                    OxideEmptyState(
                      compact: true,
                      icon: 'extensions',
                      title: 'No extensions installed yet',
                      message:
                          'Install an extension file, or add one from '
                          'addons.mozilla.org below.',
                    ),
                  ],
                )
              else
                for (final a in _addons) _extensionCard(a),
              // Default-on: native installs uBlock in the background; this
              // card is its pending/opted-out state until it lands.
              if (!_addons.any((a) => a.id == _ublockId)) _missingUblockCard(),
              const GroupLabel('Recommended directory (addons.mozilla.org)'),
              CardBlock(
                children: [
                  for (var i = 0; i < _kCuratedAddons.length; i++) ...[
                    if (i > 0) const DividerLine(),
                    _curatedRow(_kCuratedAddons[i]),
                  ],
                ],
              ),
              const GroupLabel('Install'),
              CardBlock(
                children: [
                  ActionRow(
                    title: 'Install Extension (.xpi)',
                    subtitle: 'Pick an extension file from this phone.',
                    iconName: 'download',
                    onTap: _installLocal,
                  ),
                  const DividerLine(),
                  ActionRow(
                    title: 'Userscripts (.user.js)',
                    subtitle: 'Install from a file on this phone. Oxide never downloads scripts.',
                    iconName: 'code',
                    onTap: () => Navigator.of(context).push(
                      OxidePageRoute(builder: (_) => const UserscriptsScreen()),
                    ),
                  ),
                  const DividerLine(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _url,
                          keyboardType: TextInputType.url,
                          decoration: InputDecoration(
                            labelText:
                                'Add-on link (addons.mozilla.org page or file)'
                                    .tr,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: _busy ? null : _installFromLink,
                            icon: OxideIcon(
                              'globe',
                              size: 18,
                              color: OxideColors.textPrimary,
                            ),
                            label: Text('Add from link'.tr),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const GroupLabel('Built-in modules'),
              CardBlock(
                children: [
                  ToggleRow(
                    title: 'Auto Dark Mode for Web Content',
                    value: s.extDarkMode,
                    onChanged: (v) {
                      n.setExtDarkMode(v);
                      _appliesOnReload('Auto Dark Mode ${v ? 'on' : 'off'}.');
                    },
                  ),
                  const DividerLine(),
                  ToggleRow(
                    title: 'SponsorBlock for YouTube',
                    value: s.extSponsorBlock,
                    onChanged: (v) {
                      n.setExtSponsorBlock(v);
                      _appliesOnReload('SponsorBlock ${v ? 'on' : 'off'}.');
                    },
                  ),
                  const DividerLine(),
                  ToggleRow(
                    title: 'Cookie Notice Hider',
                    subtitle:
                        'Hides common cookie banners. Does not click buttons.',
                    value: s.extCookieDismiss,
                    onChanged: (v) {
                      n.setExtCookieDismiss(v);
                      _appliesOnReload(
                        'Cookie Notice Hider ${v ? 'on' : 'off'}.',
                      );
                    },
                  ),
                  const DividerLine(),
                  ToggleRow(
                    title: 'Bypass Paywalls Clean',
                    subtitle:
                        'Hides paywall overlays on the page. Reader Mode '
                        'extracts the article already loaded; neither '
                        'unlocks content the site has not loaded.',
                    value: s.extBypassPaywalls,
                    onChanged: (v) {
                      n.setExtBypassPaywalls(v);
                      _appliesOnReload(
                        'Bypass Paywalls Clean ${v ? 'on' : 'off'}.',
                      );
                    },
                  ),
                ],
              ),
            ],
    );
  }
}
