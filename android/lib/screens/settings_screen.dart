import 'package:flutter/material.dart';

import '../widgets/oxide_glass.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/oxide_progress.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/batch_b_models.dart';
import '../models/settings_model.dart';
import '../models/tab_model.dart';
import '../services/burn_delay.dart';
import '../services/app_language.dart';
import '../services/ublock_state.dart';
import '../services/opensearch_discovery.dart';
import '../state/settings_provider.dart';
import '../state/tor_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/add_site_dialog.dart';
import '../widgets/drm_settings.dart';
import '../services/data_store.dart';
import '../services/local_store_crypto.dart';
import '../services/profiles.dart';
import '../services/favicon_store.dart';
import '../services/clear_range.dart';
import '../services/platform_service.dart';
import '../services/filter_lists.dart';
import '../services/filter_list_meta.dart';
import '../services/tracker_report.dart';
import '../state/webview_provider.dart';
import '../state/site_shield_provider.dart';
import '../widgets/shield_widgets.dart';
import 'burn_settings_screen.dart';
import 'container_sheets.dart';
import 'customise_screen.dart';
import 'p2_screens.dart';
import 'translation_settings_screen.dart';
import '../services/site_policy.dart';
import '../services/bitwarden_client.dart';
import '../services/vault_store.dart';
import '../services/tor_bridges.dart';
import '../services/location_privacy.dart';
import '../services/identity_shield.dart';
import '../state/browser_provider.dart';
import 'download_settings_screen.dart';
import 'import_wizard_screen.dart';
import 'qr_scan_screen.dart';
import 'vault_screen.dart';
import 'extensions_screen.dart';
import 'vault_transfer.dart';
import 'backup_transfer.dart';
import 'auto_shred_screen.dart';
import 'batch_b_screens.dart';
import 'never_save_screen.dart';
import 'password_generator_sheet.dart';
import '../services/home_wallpaper.dart';
import '../widgets/wallpaper_picker.dart';
import '../services/sync_service.dart';
import '../widgets/settings_kit.dart';
import '../widgets/appearance_widgets.dart';
import '../widgets/app_icon_picker.dart';
import '../state/system_accent_provider.dart';
import '../widgets/engine_mark.dart';
import '../state/private_session.dart';
import '../services/engine_icons.dart';
import '../widgets/dialog_controllers.dart';
import 'network_insights_screen.dart';
import 'nas_backup_screen.dart';
import 'notes_screen.dart';
import 'privacy_policy_screen.dart';
import 'profiles_screen.dart';
import 'extension_permissions_screen.dart';
import '../theme/oxide_route.dart';

/// Page-script protections cannot be injected into pages that are
/// already open. After a protection/Tor toggle, say so and offer to reload
/// the open web tabs instead of implying the change is live everywhere.
/// No-op when no web tab is open.
void _appliesOnReload(BuildContext context, WidgetRef ref, String message) {
  final tabs = ref
      .read(browserProvider)
      .tabs
      .where((t) => t.url.startsWith('http://') || t.url.startsWith('https://'))
      .toList();
  if (tabs.isEmpty) return;
  OxideToast.show(
    context,
    '{0} Applies on reload.'.trf([message.tr]),
    actionLabel: 'Reload tabs',
    onAction: () {
      final manager = ref.read(webViewManagerProvider);
      for (final t in tabs) {
        manager.reload(t.id).ignore();
      }
    },
  );
}

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.initialQuery});

  /// Prefilled settings search (command palette / `@settings` rows), so a
  /// chosen setting's section is already filtered on open.
  final String? initialQuery;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late final TextEditingController _searchController = TextEditingController(
    text: widget.initialQuery ?? '',
  );
  late String _query = (widget.initialQuery ?? '').trim();

  /// uBlock counts as activated only when installed AND enabled. Until that
  /// is known (and whenever it is off/absent) its Shield rows stay out of
  /// settings search; Extensions shows its default-on pending/opted-out state.
  bool _ublockActivated = false;

  @override
  void initState() {
    super.initState();
    _refreshUblock();
  }

  Future<void> _refreshUblock() async {
    final state = await readUblockState();
    if (!mounted || state.isActivated == _ublockActivated) return;
    setState(() => _ublockActivated = state.isActivated);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matches(String text, [String? extra]) {
    if (_query.isEmpty) return true;
    final q = _query.toLowerCase();
    return text.toLowerCase().contains(q) ||
        text.tr.toLowerCase().contains(q) ||
        (extra?.toLowerCase().contains(q) ?? false) ||
        (extra?.tr.toLowerCase().contains(q) ?? false);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    // Tile visibility is computed once here, so the "no match" message below
    // can never disagree with the tiles actually shown (keywords included).
    final showSearchEngine = _matches(
      'Search engine',
      'DuckDuckGo Startpage Qwant Mojeek Ecosia Google Kagi SearXNG Wikipedia suggestions bangs',
    );
    final showPasswords = _matches(
      'Passwords & Autofill',
      'Saved passwords payment info biometric',
    );
    final showAppearance = _matches(
      'Appearance & Themes',
      'Dark mode tab layout accent color custom accent hue wallpaper home background address bar dock animation glass app icon launcher icon white black ember',
    );
    final showTabs = _matches(
      'Tabs & Navigation',
      'Grid view tab behavior swipe pull to refresh external links card stack edge back forward swipe down long-press address copy paste share two-finger history double-tap zoom background new tab blank speed dial tor deep link qr',
    );
    final showShields = _matches(
      'Oxide Shields',
      'Tracker script blocking filter lists cookies bounce tracking',
    );
    final showPrivacy = _matches(
      'Privacy & Security',
      'Clear browsing data HTTPS-Only DNS Tor Onion WebRTC GPC network log data meter TLS certificate warnings permission auto-revoke',
    );
    final showAntiFingerprinting = _matches(
      'Identity Shield',
      'Anti-fingerprinting mock device model screen language fonts canvas WebGL battery hide extensions fake location timezone',
    );
    final showBurn = _matches(
      'Burn Session on Exit',
      'Burn flame fire centre button settings history range 24 hours 7 14 21 days everything automatically wipe cache cookies storage exit',
    );
    final showSiteSettings = _matches(
      'Site settings',
      'Permissions cookies pop-ups location camera microphone notifications javascript clipboard sensors motion autoplay drm desktop downloads',
    );
    final showExtensions = _matches(
      'Extensions & Add-ons',
      'Manage browser extensions dark mode sponsorblock cookie userscript ublock uBlock Origin default on',
    );
    final showContainers = _matches(
      'Containers',
      'container tabs cookies logins separate accounts isolate',
    );
    final showDownloads = _matches(
      'Downloads',
      'Download location ask before saving EXIF Wi-Fi parallel Tor proxy',
    );
    final showDataTransfer = _matches(
      'Data & Transfer',
      'import from another browser bookmarks passwords brave chrome firefox csv html migrate backup restore encrypted export file passphrase sync transfer send to device received tabs',
    );
    final showAccessibility = _matches(
      'Accessibility',
      'zoom reader view high contrast text size font motion scrollbars tab list',
    );
    final showAbout = _matches(
      'About Oxide Browser',
      'Version 1.2.10 build 22 privacy policy open-source private licenses uBlock Origin attribution Google Sans font SIL Open Font License default browser set as default update updates automatic update notifications check for updates google play',
    );
    final anyTileVisible = [
      showSearchEngine,
      showPasswords,
      showAppearance,
      showTabs,
      showShields,
      showPrivacy,
      showAntiFingerprinting,
      showBurn,
      showSiteSettings,
      showExtensions,
      showContainers,
      showDownloads,
      showDataTransfer,
      showAccessibility,
      showAbout,
    ].any((v) => v);

    return Scaffold(
      backgroundColor: OxideColors.bgCanvas,
      body: SettingsGlassBackground(
        child: SafeArea(
          bottom: false,
          child: OxideContentWidth(
            child: Column(
              children: [
                _buildAppBar(),
                _buildSearchBar(),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
                    children: [
                      if (_query.isEmpty) _buildSyncCard(),
                      if (_query.isEmpty) const SizedBox(height: 18),
                      _sectionHeader('BASICS'),
                      _settingsTile(
                        iconName: 'search',
                        title: 'Search engine',
                        subtitle: s.defaultSearchEngine.name,
                        onTap: () => _push(const _SearchEngineSettings()),
                        visible: showSearchEngine,
                      ),
                      _settingsTile(
                        iconName: 'key',
                        title: 'Passwords & Autofill',
                        subtitle: 'Saved passwords, payment info',
                        onTap: () => _push(const _PasswordsSettings()),
                        visible: showPasswords,
                      ),
                      _settingsTile(
                        iconName: 'palette',
                        title: 'Appearance & Themes',
                        subtitle: 'Dark mode, tab layout',
                        onTap: () => _push(const _AppearanceSettings()),
                        visible: showAppearance,
                      ),
                      _settingsTile(
                        iconName: 'tabs',
                        title: 'Tabs & Navigation',
                        subtitle: 'Grid view, tab behavior',
                        onTap: () => _push(const TabsNavSettings()),
                        visible: showTabs,
                      ),
                      const SizedBox(height: 10),
                      _sectionHeader(
                        'PRIVACY & PROTECTION',
                        color: OxideColors.accentPrimary,
                      ),
                      _settingsTile(
                        iconWidget: OxideIcon(
                          'oxide_shield',
                          size: 20,
                          color: OxideColors.accentPrimary,
                        ),
                        title: 'Oxide Shields',
                        subtitle: 'Built-in tracker & script blocking',
                        onTap: () => _push(const _ShieldsSettings()),
                        visible: showShields,
                      ),
                      _settingsTile(
                        iconName: 'shield_lock',
                        title: 'Privacy & Security',
                        subtitle: 'Clear browsing data, HTTPS-Only, DNS',
                        onTap: () => _push(const _PrivacySecuritySettings()),
                        visible: showPrivacy,
                      ),
                      _toggleTile(
                        iconName: 'fingerprint_off',
                        title: 'Identity Shield',
                        subtitle: 'Sites see a chosen phone, not yours',
                        value: s.antiFingerprinting,
                        onChanged: (v) {
                          notifier.setAntiFingerprinting(v);
                          _appliesOnReload(
                            context,
                            ref,
                            'Identity Shield {0}.'.trf([(v ? 'on' : 'off').tr]),
                          );
                        },
                        onTap: () => _push(const _IdentityShieldSettings()),
                        visible: showAntiFingerprinting,
                      ),
                      _toggleTile(
                        iconName: 'burn_flame',
                        iconColor: OxideColors.statusBurn,
                        title: 'Burn Session on Exit',
                        subtitle: 'History range and wipe on exit',
                        value: s.burnOnExit,
                        onChanged: (v) => notifier.setBurnOnExit(v),
                        onTap: () => _showBurnInfo(),
                        visible: showBurn,
                      ),
                      _settingsTile(
                        iconName: 'tune',
                        title: 'Site settings',
                        subtitle: 'Permissions, cookies, pop-ups',
                        onTap: () => _push(const _SiteSettings()),
                        visible: showSiteSettings,
                      ),
                      const SizedBox(height: 10),
                      _sectionHeader('ADVANCED'),
                      _settingsTile(
                        iconName: 'extensions',
                        title: 'Extensions & Add-ons',
                        subtitle: 'Manage browser extensions',
                        onTap: () => _push(const ExtensionsScreen()),
                        visible: showExtensions,
                      ),
                      _settingsTile(
                        iconName: 'tabs',
                        title: 'Containers',
                        subtitle: 'Up to five named groups of tabs, each with its own logins',
                        onTap: () => _push(const _ContainerSettings()),
                        visible: showContainers,
                      ),
                      _settingsTile(
                        iconName: 'download',
                        title: 'Downloads',
                        subtitle:
                            'Download location, ask before saving, Tor routing',
                        onTap: () => _push(const DownloadSettingsScreen()),
                        visible: showDownloads,
                      ),
                      _settingsTile(
                        iconName: 'sync',
                        title: 'Data & Transfer',
                        subtitle: 'Import, encrypted backup, restore and sync',
                        onTap: () => _push(const _DataTransferSettings()),
                        visible: showDataTransfer,
                      ),
                      _settingsTile(
                        iconName: 'a11y',
                        title: 'Accessibility',
                        subtitle: 'Zoom, reader view, contrast',
                        onTap: () => _push(const _AccessibilitySettings()),
                        visible: showAccessibility,
                      ),
                      const SizedBox(height: 10),
                      _sectionHeader('ABOUT'),
                      _settingsTile(
                        iconWidget: SvgPicture.asset(
                          'assets/icons/ic_oxide_logo.svg',
                          width: 20,
                          height: 20,
                        ),
                        title: 'About Oxide Browser',
                        subtitle: 'Version 1.2.10 • Open-source & private',
                        onTap: () => _push(const _AboutSettings()),
                        visible: showAbout,
                      ),
                      if (_query.isNotEmpty) ..._indexResults(),
                      if (_query.isNotEmpty &&
                          !anyTileVisible &&
                          _indexMatches().isEmpty)
                        OxideEmptyState(
                          compact: true,
                          icon: 'search',
                          title: 'No settings match your search.',
                          message:
                              'Try a shorter search, or clear it to see '
                              'every setting.',
                          actionLabel: 'Clear search',
                          onAction: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        ),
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

  /// Every row whose title or screen name matches the query. The index is generated.
  List<_IndexEntry> _indexMatches() {
    if (_query.isEmpty) return const [];
    final q = _query.toLowerCase();
    return _settingsIndex()
        .where(
          (e) =>
              (_ublockActivated || !_isUblockShieldIndexEntry(e)) &&
              (e.title.toLowerCase().contains(q) ||
                  e.title.tr.toLowerCase().contains(q) ||
                  e.section.toLowerCase().contains(q) ||
                  e.section.tr.toLowerCase().contains(q)),
        )
        .toList();
  }

  List<Widget> _indexResults() {
    final hits = _indexMatches();
    if (hits.isEmpty) return const [];
    return [
      const GroupLabel('Rows'),
      CardBlock(
        children: [
          for (int i = 0; i < hits.length; i++) ...[
            if (i > 0) const DividerLine(),
            ActionRow(
              title: hits[i].title,
              subtitle: hits[i].section,
              onTap: () {
                // Deep-link: the section page scrolls to and pulses this row.
                SettingsHighlight.set(hits[i].title);
                _push(hits[i].page());
              },
            ),
          ],
        ],
      ),
      const SizedBox(height: 12),
    ];
  }

  void _push(Widget page) {
    // Shared Oxide route: same transition as every other secondary screen.
    Navigator.of(context)
        .push(OxidePageRoute<void>(builder: (_) => page))
        .then((_) => _refreshUblock());
  }

  Widget _buildAppBar() {
    // Same ember-glass heading pill as every settings subpage.
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 0),
      child: OxideGlassBox(
        radius: 20,
        padding: const EdgeInsetsDirectional.fromSTEB(4, 2, 12, 2),
        child: Row(
          children: [
            IconButton(
              tooltip: 'Back'.tr,
              onPressed: () => Navigator.of(context).maybePop(),
              icon: OxideIcon('back', color: OxideColors.textPrimary, size: 22),
            ),
            const SizedBox(width: 4),
            Text('Settings'.tr, style: OxideTypography.screenHeader),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: TextField(
        controller: _searchController,
        onChanged: (v) => setState(() => _query = v.trim()),
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 14,
          color: OxideColors.textPrimary,
        ),
        decoration: InputDecoration(
          hintText: 'Search settings'.tr,
          hintStyle: TextStyle(color: OxideColors.textMuted),
          prefixIcon: Padding(
            padding: EdgeInsets.all(12),
            child: OxideIcon(
              'search',
              color: OxideColors.textSecondary,
              size: 20,
            ),
          ),
          suffixIcon: _query.isNotEmpty
              ? IconButton(
                  icon: OxideIcon(
                    'close',
                    color: OxideColors.textSecondary,
                    size: 18,
                  ),
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _query = '');
                  },
                )
              : null,
          filled: true,
          fillColor: OxideColors.surfaceCard.withValues(alpha: 0.55),
          contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(
              color: OxideColors.accentPrimary.withValues(alpha: 0.20),
            ),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: OxideColors.accentPrimary),
          ),
        ),
      ),
    );
  }

  Widget _buildSyncCard() {
    return Container(
      padding: EdgeInsets.all(16),
      decoration: OxideGlass.cardDecoration(context, radius: 16),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: OxideColors.accentTint,
              borderRadius: BorderRadius.circular(12),
            ),
            child: OxideIcon(
              'sync',
              color: OxideColors.accentPrimary,
              size: 22,
            ),
          ),
          SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Oxide Sync'.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: OxideColors.textPrimary,
                  ),
                ),
                SizedBox(height: 3),
                Text(
                  'Set up anonymous encrypted sync'.tr,
                  style: OxideTypography.settingSubtitle,
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => _push(_SyncSettings()),
            child: Text(
              'Set up'.tr,
              style: TextStyle(
                color: OxideColors.accentPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionHeader(String title, {Color? color}) {
    color ??= OxideColors.textMuted;
    if (_query.isNotEmpty) return SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 10),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 12,
            decoration: BoxDecoration(
              color: OxideColors.accentPrimary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title.tr,
              style: OxideTypography.sectionHeader.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }

  Widget _settingsTile({
    String? iconName,
    Widget? iconWidget,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    bool visible = true,
  }) {
    if (!visible) return SizedBox.shrink();
    return Padding(
      padding: EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: OxideGlass.cardDecoration(context, radius: 14),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child:
                    iconWidget ??
                    OxideIcon(
                      iconName!,
                      color: OxideColors.textSecondary,
                      size: 20,
                    ),
              ),
              SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title.tr, style: OxideTypography.settingTitle),
                    SizedBox(height: 3),
                    Text(subtitle.tr, style: OxideTypography.settingSubtitle),
                  ],
                ),
              ),
              OxideIcon(
                'chevron_right',
                color: OxideColors.textMuted,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toggleTile({
    required String iconName,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    required VoidCallback onTap,
    Color? iconColor,
    bool visible = true,
  }) {
    iconColor ??= OxideColors.textSecondary;
    if (!visible) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: OxideGlass.cardDecoration(context, radius: 14),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: OxideIcon(iconName, color: iconColor, size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title.tr, style: OxideTypography.settingTitle),
                    const SizedBox(height: 3),
                    Text(subtitle.tr, style: OxideTypography.settingSubtitle),
                  ],
                ),
              ),
              Switch(
                value: value,
                onChanged: (v) {
                  HapticFeedback.selectionClick();
                  onChanged(v);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showBurnInfo() {
    _push(const BurnSettingsScreen());
  }
}

// ---------------------------------------------------------------------------
// Shared sub-screen scaffold + helpers
// ---------------------------------------------------------------------------

// Data & Transfer: import/backup/restore grouped so Settings root stays compact.
/// Phase-1 encrypted local store status. A fixed badge, not a
/// switch: history, bookmarks and settings are encrypted under a
/// hardware Keystore key automatically, and the row reports the real
/// native key level plus whether this profile's documents have
/// finished migrating — never a claim the device did not back.
class LocalEncryptionRow extends StatelessWidget {
  const LocalEncryptionRow();

  Future<({LocalCryptoStatus status, bool migrated})> _load() async {
    final status = await LocalStoreCrypto.status();
    var migrated = true;
    for (final base in LocalStoreCrypto.protectedBaseKeys) {
      final key = Profiles.keyFor(base, profileId: Profiles.cachedActiveId);
      final state = await LocalStoreCrypto.storedState(key);
      if (state == 'legacy' || state == 'damaged') migrated = false;
    }
    return (status: status, migrated: migrated);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<({LocalCryptoStatus status, bool migrated})>(
      future: _load(),
      builder: (context, snap) {
        final data = snap.data;
        final subtitle = data == null
            ? 'Checking on-device encryption…'
            : !data.migrated && data.status.available
            ? 'Encrypting history, bookmarks and settings on this '
                  'phone. Anything not migrated yet stays as it was '
                  'and is retried on the next launch.'
            : data.status.summary;
        final active = data != null && data.status.available && data.migrated;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: OxideIcon(
                  'lock',
                  size: 20,
                  color: OxideColors.textSecondary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'On-device encryption'.tr,
                      style: OxideTypography.settingTitle,
                    ),
                    const SizedBox(height: 3),
                    Text(subtitle.tr, style: OxideTypography.settingSubtitle),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: active
                            ? OxideColors.statusSuccessBg
                            : OxideColors.surfaceElevated,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          OxideIcon(
                            active ? 'shield_check' : 'lock',
                            size: 14,
                            color: active
                                ? OxideColors.statusSuccess
                                : OxideColors.textSecondary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            (active
                                    ? 'Secure storage active'
                                    : data == null
                                    ? 'Checking…'
                                    : 'Migration pending')
                                .tr,
                            style: TextStyle(
                              color: active
                                  ? OxideColors.statusSuccess
                                  : OxideColors.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DataTransferSettings extends ConsumerWidget {
  const _DataTransferSettings();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SubScreen(
      title: 'Data & Transfer',
      subtitle: 'Move your data on this phone only. No account, no server.',
      children: [
        CardBlock(
          children: [
            const LocalEncryptionRow(),
            const DividerLine(),
            ActionRow(
              title: 'Import from another browser',
              subtitle: 'Bookmarks, history and passwords from Brave, Chrome or Firefox',
              iconName: 'download',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(
                  builder: (_) => ImportWizardScreen(
                    onExportEncrypted: () => exportBackup(context, ref),
                  ),
                ),
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Back up Oxide (encrypted)',
              subtitle: 'One passphrase-locked file, no account',
              iconName: 'archive',
              onTap: () => exportBackup(context, ref),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Restore from backup',
              subtitle: 'Preview first, merges with current data',
              iconName: 'history',
              onTap: () => restoreBackup(context, ref),
            ),
            const DividerLine(),
            ActionRow(
              title: 'NAS Backup (WebDAV)',
              subtitle: 'Encrypted backup to your own NAS, no account',
              iconName: 'hard_drive',
              onTap: () => Navigator.of(
                context,
              ).push(OxidePageRoute(builder: (_) => const NasBackupScreen())),
            ),
          ],
        ),
        const GroupLabel('Library'),
        CardBlock(
          children: [
            ActionRow(
              title: 'RSS Reader',
              subtitle: 'Your feeds, fetched on this phone only',
              iconName: 'rss',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(
                  builder: (_) => RssScreen(
                    onOpen: (u) {
                      // Library links open in their own standard tab
                      // (Tor tab for onion links), never by replacing
                      // whatever tab happens to be first.
                      ref
                          .read(browserProvider.notifier)
                          .createTab(
                            kind: isOnionAddress(u)
                                ? TabKind.onion
                                : TabKind.standard,
                            url: u,
                          );
                      Navigator.of(context).popUntil((r) => r.isFirst);
                    },
                  ),
                ),
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Translation',
              subtitle:
                  'Google Translate on by default · offline language packs '
                  'stay on this phone',
              iconName: 'languages',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(
                  builder: (_) => const TranslationSettingsScreen(),
                ),
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Media Playlist',
              subtitle: 'Saved video and audio links',
              iconName: 'circle_play',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(
                  builder: (_) => MediaPlaylistScreen(
                    onOpen: (u) {
                      // Library links open in their own standard tab
                      // (Tor tab for onion links), never by replacing
                      // whatever tab happens to be first.
                      ref
                          .read(browserProvider.notifier)
                          .createTab(
                            kind: isOnionAddress(u)
                                ? TabKind.onion
                                : TabKind.standard,
                            url: u,
                          );
                      Navigator.of(context).popUntil((r) => r.isFirst);
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
        const GroupLabel('Notes & profiles'),
        CardBlock(
          children: [
            ActionRow(
              title: 'Notes & Clippings',
              subtitle: 'Local notes, saved on this phone only',
              iconName: 'file_text',
              onTap: () => Navigator.of(context)
                  .push(OxidePageRoute(builder: (_) => const NotesScreen())),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Profiles',
              subtitle: 'Separate bookmarks, history and notes',
              iconName: 'users',
              onTap: () => Navigator.of(context)
                  .push(OxidePageRoute(builder: (_) => const ProfilesScreen())),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Extension Permissions',
              subtitle: 'Review what each add-on can access',
              iconName: 'extensions',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(
                  builder: (_) => const ExtensionPermissionsScreen(),
                ),
              ),
            ),
          ],
        ),
        const GroupLabel('Sync'),
        CardBlock(
          children: [
            ActionRow(
              title: 'Oxide Sync',
              subtitle: 'Same Wi-Fi only, 24-word phrase, no server',
              iconName: 'sync',
              onTap: () => Navigator.of(context)
                  .push(OxidePageRoute(builder: (_) => const _SyncSettings())),
            ),
          ],
        ),
      ],
    );
  }
}

// 0. Sync
// ---------------------------------------------------------------------------
class _SyncSettings extends ConsumerStatefulWidget {
  const _SyncSettings();
  @override
  ConsumerState<_SyncSettings> createState() => _SyncSettingsState();
}

class _SyncSettingsState extends ConsumerState<_SyncSettings> {
  static String get _typesKey => SyncService.typesKey;
  bool _syncing = false;
  String? _syncStatus;
  // True while a chain start/join/leave is in flight, so a double-tap (or
  // tapping the other row) cannot silently overwrite the stored sync phrase.
  bool _chainBusy = false;

  /// One Sync now round. Both devices must tap it on the same Wi-Fi within about a minute.
  Future<void> _syncNow() async {
    if (_syncing || _chainBusy) return;
    setState(() {
      _syncing = true;
      _syncStatus = null;
    });
    // _syncing must reset even when the round throws, or Sync Now
    // stays wedged on "Syncing…" for the life of the screen.
    try {
      final out = await SyncService.run(ref);
      if (!mounted) return;
      setState(() => _syncStatus = _describeSync(out));
      if (out.sentReceived > 0) {
        _snack(
          out.sentReceived == 1
              ? 'A tab was sent to this device. See Received tabs below.'
              : '${out.sentReceived} tabs were sent to this device. See Received tabs below.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _syncStatus =
            'Sync failed. Check that both devices are on the same Wi-Fi.',
      );
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  String _describeSync(SyncOutcome o) {
    // Some merges were applied before the failure; do not claim
    // nothing happened, and do not claim a clean sync either.
    if (o.partial || o.reason == 'partial') {
      return 'Sync partly failed; some data was added.';
    }
    if (!o.ok) {
      switch (o.reason) {
        case 'no_chain':
          return 'Start or join a sync chain first.';
        case 'no_types':
          return 'Turn on at least one data type.';
        default:
          return 'Sync failed. Check that both devices are on the same Wi-Fi.';
      }
    }
    if (!o.discoveryOk) {
      return 'Nearby discovery could not start on this device. Check Wi-Fi and try again.';
    }
    if (o.peers == 0) {
      final skipped = o.peersRejected > 0
          ? ' ${o.peersRejected} device${o.peersRejected == 1 ? ' was' : 's were'} skipped: not on this sync chain.'
          : '';
      return 'No other device found. Tap Sync Now on the other device, on the same Wi-Fi.$skipped';
    }
    final skippedNote = o.peersRejected > 0
        ? ' ${o.peersRejected} other device${o.peersRejected == 1 ? ' was' : 's were'} skipped: not on this sync chain.'
        : '';
    final parts = <String>[
      if (o.bookmarksAdded > 0) '${o.bookmarksAdded} bookmarks',
      if (o.speedDialsAdded > 0) '${o.speedDialsAdded} speed dials',
      if (o.readingAdded > 0) '${o.readingAdded} reading list items',
      if (o.shieldExceptionsAdded > 0)
        '${o.shieldExceptionsAdded} shield exceptions',
      if (o.historyAdded > 0) '${o.historyAdded} history entries',
      if (o.sentReceived > 0)
        '${o.sentReceived} sent tab${o.sentReceived == 1 ? '' : 's'}',
      if (o.settingsApplied) 'settings',
    ];
    final head = 'Synced with ${o.peers} device${o.peers == 1 ? '' : 's'}.';
    return (parts.isEmpty
            ? '$head Nothing new.'
            : '$head Added ${parts.join(', ')}.') +
        skippedNote;
  }

  bool _syncBookmarks = true;
  bool _syncTabs = true;
  bool _syncSettings = true;
  bool _syncSpeedDial = true;
  bool _syncReading = true;
  bool _syncSendToDevice = true;
  // Privacy-sensitive types default off (see SyncTypes.defaultOn).
  bool _syncShieldExceptions = false;
  bool _syncHistory = false;
  bool _chainActive = false;
  bool _chainLoaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    await SyncService.refreshSentTabsInbox(ref);
    // effectiveTypes applies the send-to-device default-on migration for
    // stored lists that predate it.
    final types = (await SyncService.effectiveTypes(prefs)).toList();
    final status = await PlatformService.instance.syncStatus();
    if (!mounted) return;
    setState(() {
      _syncBookmarks = types.contains('bookmarks');
      _syncTabs = types.contains('tabs');
      _syncSettings = types.contains('settings');
      _syncSpeedDial = types.contains('speed_dial');
      _syncReading = types.contains('reading_list');
      _syncSendToDevice = types.contains('send_to_device');
      _syncShieldExceptions = types.contains('shield_exceptions');
      _syncHistory = types.contains('history');
      // Only trust the answer when native actually replied; otherwise the
      // start/join guard re-checks (and fails closed) before overwriting.
      if (status['ok'] == true) _chainActive = status['active'] == true;
      _chainLoaded = true;
    });
  }

  Future<void> _saveTypes() async {
    final key = _typesKey;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(key, [
      if (_syncBookmarks) 'bookmarks',
      if (_syncTabs) 'tabs',
      if (_syncSettings) 'settings',
      if (_syncSpeedDial) 'speed_dial',
      if (_syncReading) 'reading_list',
      if (_syncSendToDevice) 'send_to_device',
      if (_syncShieldExceptions) 'shield_exceptions',
      if (_syncHistory) 'history',
    ]);
  }

  void _snack(String text) => OxideToast.show(context, text);

  /// Re-checks the chain state with native right before a start/join, and
  /// asks before replacing an existing chain. Fails closed: if the state cannot
  /// be read, nothing is overwritten. Returns true when it is safe to proceed.
  Future<bool> _confirmReplaceChain(String action) async {
    final status = await PlatformService.instance.syncStatus();
    if (!mounted) return false;
    if (status['ok'] != true) {
      _snack('Could not check the current sync chain. Nothing was changed.');
      return false;
    }
    final active = status['active'] == true;
    if (active != _chainActive) setState(() => _chainActive = active);
    if (!active) return true;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: OxideColors.borderSubtle),
        ),
        title: Text(
          'Replace current sync chain?'.tr,
          style: OxideTypography.screenHeader,
        ),
        content: Text(
          'This device already belongs to a sync chain. {0} replaces it: the other devices on the current chain will no longer sync with this one, and the current chain cannot be recovered unless you have its 24 words written down.'
              .trf([action.tr]),
          style: TextStyle(
            color: OxideColors.textSecondary,
            fontSize: 13,
            height: 1.45,
            fontFamily: OxideTypography.ui,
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
              'Replace chain'.tr,
              style: TextStyle(
                color: OxideColors.statusBurn,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    return go == true && mounted;
  }

  Future<void> _startChain() async {
    if (_chainBusy || _syncing) return;
    setState(() => _chainBusy = true);
    try {
      if (!await _confirmReplaceChain('Starting a new chain')) return;
      final res = await PlatformService.instance.syncCreateChain();
      final words = (res['words'] as List?)?.cast<String>();
      if (!mounted) return;
      if (res['ok'] != true || words == null || words.length != 24) {
        _snack('Could not create a sync chain.');
        return;
      }
      setState(() => _chainActive = true);
      final phrase = words.join(' ');
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: OxideColors.borderSubtle),
          ),
          title: Text('New Sync Chain'.tr, style: OxideTypography.screenHeader),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Your 24-word recovery phrase. Write it down. It is the only way to restore this chain.'
                      .tr,
                  style: TextStyle(
                    color: OxideColors.textSecondary,
                    fontSize: 13,
                    fontFamily: OxideTypography.ui,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < words.length; i++)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: OxideColors.surfaceCard,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: OxideColors.borderSubtle),
                        ),
                        child: Text(
                          '${i + 1}. ${words[i]}',
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 11,
                            color: OxideColors.textPrimary,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: QrImageView(
                      data: 'oxide-sync:$phrase',
                      version: QrVersions.auto,
                      size: 170,
                      backgroundColor: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Center(
                  child: Text(
                    'Scan on another Oxide device. Anyone with this code can join the chain.'
                        .tr,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: OxideColors.textMuted,
                      fontSize: 11,
                      fontFamily: OxideTypography.ui,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(
                'Done'.tr,
                style: TextStyle(
                  color: OxideColors.accentPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _chainBusy = false);
    }
  }

  Future<void> _scanToJoin() async {
    if (_chainBusy || _syncing) return;
    setState(() => _chainBusy = true);
    try {
      // Confirm before scanning, so an accidental scan can never replace the chain.
      if (!await _confirmReplaceChain('Joining another chain')) return;
      if (!mounted) return;
      final code = await Navigator.of(context).push<String>(
        OxidePageRoute(
          builder: (_) => const QrScanScreen(
            caption: 'Scan the sync QR shown on your other device',
          ),
        ),
      );
      if (!mounted || code == null) return;
      if (!code.startsWith('oxide-sync:')) {
        _snack('That QR code is not an Oxide sync code.');
        return;
      }
      final res = await PlatformService.instance.syncJoinChain(
        code.substring('oxide-sync:'.length),
      );
      if (!mounted) return;
      if (res['ok'] == true) {
        setState(() => _chainActive = true);
        _snack('Linked to sync chain.');
      } else {
        _snack('Invalid sync code. Check the QR and try again.');
      }
    } finally {
      if (mounted) setState(() => _chainBusy = false);
    }
  }

  Future<void> _leave() async {
    if (_chainBusy || _syncing) return;
    setState(() => _chainBusy = true);
    try {
      await PlatformService.instance.syncLeave();
      if (!mounted) return;
      setState(() => _chainActive = false);
      _snack('Left sync chain. Local keys wiped.');
    } finally {
      if (mounted) setState(() => _chainBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: 'Oxide Sync',
      subtitle:
          'End-to-end encrypted. No accounts. No servers storing plaintext.',
      children: [
        CardBlock(
          children: [
            ActionRow(
              title: 'Start New Sync Chain',
              subtitle: 'Generate 24-word BIP-39 phrase + QR code',
              iconName: 'plus',
              titleColor: _chainBusy ? OxideColors.textMuted : null,
              trailing: _chainBusy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: _startChain,
            ),
            const DividerLine(),
            ActionRow(
              title: 'Scan Sync QR Code',
              subtitle: 'Link a second device',
              iconName: 'qr',
              titleColor: _chainBusy ? OxideColors.textMuted : null,
              trailing: _chainBusy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: _scanToJoin,
            ),
          ],
        ),
        if (_chainLoaded && !_chainActive) ...[
          const SizedBox(height: 16),
          const CardBlock(
            children: [
              OxideEmptyState(
                compact: true,
                icon: 'sync',
                title: 'No active sync chain',
                message:
                    'Start a chain above, or scan the QR code from '
                    'your other device. Sync stays on your Wi-Fi — '
                    'no account, no server.',
              ),
            ],
          ),
        ],
        const GroupLabel('Sync now'),
        CardBlock(
          children: [
            ActionRow(
              title: _syncing ? 'Syncing…' : 'Sync Now',
              subtitle:
                  _syncStatus ??
                  'Same Wi-Fi only. Tap on both devices within about a minute. '
                      'Both devices must be updated to the current Oxide version to sync.',
              iconName: 'sync',
              onTap: () {
                if (!_syncing) _syncNow();
              },
            ),
          ],
        ),
        const GroupLabel('Data types to sync'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'Bookmarks',
              value: _syncBookmarks,
              onChanged: (v) {
                setState(() => _syncBookmarks = v);
                _saveTypes();
              },
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Open Tabs',
              value: _syncTabs,
              onChanged: (v) {
                setState(() => _syncTabs = v);
                _saveTypes();
              },
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Settings',
              value: _syncSettings,
              onChanged: (v) {
                setState(() => _syncSettings = v);
                _saveTypes();
              },
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Speed Dial',
              value: _syncSpeedDial,
              onChanged: (v) {
                setState(() => _syncSpeedDial = v);
                _saveTypes();
              },
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Reading List',
              subtitle: 'Saved articles and read state. Article text stays on this device.',
              value: _syncReading,
              onChanged: (v) {
                setState(() => _syncReading = v);
                _saveTypes();
              },
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Send to Device',
              subtitle: 'Tabs you send to your other devices, and tabs they send here. Delivered at sync.',
              value: _syncSendToDevice,
              onChanged: (v) {
                setState(() => _syncSendToDevice = v);
                _saveTypes();
              },
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Shield Exceptions',
              subtitle: 'Sites where you turned shields off. Off by default.',
              value: _syncShieldExceptions,
              onChanged: (v) {
                setState(() => _syncShieldExceptions = v);
                _saveTypes();
              },
            ),
            const DividerLine(),
            ToggleRow(
              title: 'History',
              subtitle: 'Your browsing history. Off by default.',
              value: _syncHistory,
              onChanged: (v) {
                setState(() => _syncHistory = v);
                _saveTypes();
              },
            ),
          ],
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Text(
            'Passwords and extensions never sync. Container names and colours sync with Settings; container site rules stay on this device.'
                .tr,
            style: TextStyle(fontSize: 12, height: 1.4),
          ),
        ),
        if (ref.watch(sentTabsInboxProvider).isNotEmpty) ...[
          const GroupLabel('Received tabs'),
          CardBlock(
            children: [
              for (final (i, t)
                  in ref.watch(sentTabsInboxProvider).take(20).indexed) ...[
                if (i > 0) const DividerLine(),
                ActionRow(
                  title: (t['title'] as String?)?.isNotEmpty == true
                      ? t['title'] as String
                      : (t['url'] as String? ?? ''),
                  subtitle: [
                    t['url'] as String? ?? '',
                    if ((t['from'] as String?)?.isNotEmpty == true)
                      'from ${t['from']}',
                  ].join(' · '),
                  iconName: 'send',
                  onTap: () {
                    final url = t['url'] as String? ?? '';
                    if (url.isEmpty) return;
                    ref
                        .read(browserProvider.notifier)
                        .createTab(
                          kind: isOnionAddress(url)
                              ? TabKind.onion
                              : TabKind.standard,
                          url: url,
                        );
                    Navigator.of(context).popUntil((r) => r.isFirst);
                  },
                ),
              ],
            ],
          ),
        ],
        if (ref.watch(syncedTabsProvider).isNotEmpty) ...[
          const GroupLabel('Open tabs on other devices'),
          CardBlock(
            children: [
              for (final (i, t)
                  in ref.watch(syncedTabsProvider).take(20).indexed) ...[
                if (i > 0) const DividerLine(),
                ActionRow(
                  title: (t['title'] as String?)?.isNotEmpty == true
                      ? t['title'] as String
                      : (t['url'] as String? ?? ''),
                  subtitle: t['url'] as String? ?? '',
                  iconName: 'globe',
                  onTap: () {
                    Clipboard.setData(
                      ClipboardData(text: t['url'] as String? ?? ''),
                    );
                    OxideToast.show(context, 'Link copied.');
                  },
                ),
              ],
            ],
          ),
        ],
        const SizedBox(height: 16),
        CardBlock(
          children: [
            ActionRow(
              title: 'Leave Sync Chain',
              subtitle: _chainActive
                  ? 'Wipes local sync keys'
                  : 'No active sync chain',
              iconName: 'close',
              titleColor: OxideColors.statusBurn,
              onTap: _leave,
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Search engine
// ---------------------------------------------------------------------------
class _SearchEngineSettings extends ConsumerStatefulWidget {
  const _SearchEngineSettings();

  @override
  ConsumerState<_SearchEngineSettings> createState() =>
      _SearchEngineSettingsState();
}

class _SearchEngineSettingsState extends ConsumerState<_SearchEngineSettings> {
  @override
  void initState() {
    super.initState();
    // Fetch each built-in engine's own logo once (never while Tor is on, never from Google).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final torOn = ref.read(torProvider).phase != TorPhase.off;
      EngineIcons.ensureAll(
        ref.read(settingsProvider).standardEngines,
        torOn: torOn,
      ).then((_) {
        if (mounted) setState(() {});
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    final standard = s.standardEngines;
    final searxHost = searchHostOf(
      s.engineFor(SearchEngineId.searxng).templateUrl,
    );

    return SubScreen(
      title: 'Search engine',
      children: [
        const GroupLabel('Standard tab engine'),
        CardBlock(
          children: [
            for (int i = 0; i < standard.length; i++) ...[
              SelectRow<SearchEngineId>(
                leading: EngineMark(
                  engine: standard[i],
                  size: 32,
                ), // 32 dp logo, same in every list
                title: standard[i].name,
                subtitle: i == 0
                    ? 'Default • Privacy-focused search'
                    : standard[i].id == SearchEngineId.searxng
                    ? '${standard[i].subtitle} • $searxHost'
                    : standard[i].subtitle,
                value: standard[i].id,
                groupValue: s.defaultEngine,
                onChanged: (v) => n.setDefaultEngine(v),
              ),
              if (i != standard.length - 1) const DividerLine(),
            ],
          ],
        ),
        const SizedBox(height: 10),
        CardBlock(
          children: [
            ActionRow(
              title: 'Configure Instance',
              subtitle:
                  'SearXNG: $searxHost. Paste your own, or pick a public one.',
              iconName: 'settings',
              onTap: () => _showConfigureSearxng(context, n, s),
            ),
          ],
        ),
        if (s.hasCustomSearch) ...[
          const GroupLabel('Custom engine'),
          CardBlock(
            children: [
              SelectRow<SearchEngineId>(
                leading: EngineMark(
                  engine: s.engineFor(SearchEngineId.custom),
                  size: 32,
                ),
                title: s.customSearchName,
                subtitle: s.customSearchUrl,
                value: SearchEngineId.custom,
                groupValue: s.defaultEngine,
                onChanged: (v) => n.setDefaultEngine(v),
              ),
            ],
          ),
        ],
        const GroupLabel('Private tab engine'),
        CardBlock(
          children: [
            for (int i = 0; i < standard.length; i++) ...[
              SelectRow<SearchEngineId>(
                leading: EngineMark(engine: standard[i], size: 32),
                title: standard[i].name,
                subtitle: standard[i].id == SearchEngineId.duckduckgo
                    ? 'Default for private tabs • HTTPS only'
                    : 'HTTPS only',
                value: standard[i].id,
                groupValue: s.privateEngine,
                onChanged: (v) => n.setPrivateEngine(v),
              ),
              if (i != standard.length - 1) const DividerLine(),
            ],
          ],
        ),
        const GroupLabel('Tor (onion) tab engine'),
        CardBlock(
          children: [
            SelectRow<SearchEngineId>(
              leading: const EngineMark(engine: kDdgOnionEngine, size: 32),
              title: kDdgOnionEngine.name,
              subtitle: 'Default for Tor tabs • .onion',
              value: SearchEngineId.ddgOnion,
              groupValue: s.torEngine,
              onChanged: (v) => n.setTorEngine(v),
            ),
            for (final e in standard) ...[
              const DividerLine(),
              SelectRow<SearchEngineId>(
                leading: EngineMark(engine: e, size: 32),
                title: e.name,
                subtitle: 'Through Tor • ${e.subtitle}',
                value: e.id,
                groupValue: s.torEngine,
                onChanged: (v) => n.setTorEngine(v),
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),
        CardBlock(
          children: [
            ActionRow(
              title: 'Add Custom Search Engine',
              subtitle: 'Name + Search URL with %s placeholder, or one tap from a site you visited',
              iconName: 'plus',
              onTap: () => _showAddCustomEngine(context, n, s),
            ),
          ],
        ),
        const GroupLabel('Search behavior'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'Suggestions from History & Bookmarks',
              subtitle: 'On-device only. Never in Private or Tor tabs',
              value: s.showLocalSuggestions,
              onChanged: n.setShowLocalSuggestions,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Search-Engine Suggestions',
              subtitle: 'Off by default. Sends each keystroke to the search engine of the tab',
              value: s.showSearchSuggestions,
              onChanged: n.setShowSearchSuggestions,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Top Sites on Home',
              subtitle: 'Most-visited sites from history. On-device only',
              value: s.showTopSites,
              onChanged: n.setShowTopSites,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Search Shortcuts / Bangs (!ddg, !w, !gh)',
              subtitle: 'Quickly jump to another search engine',
              value: s.searchBangsEnabled,
              onChanged: n.setSearchBangsEnabled,
            ),
          ],
        ),
      ],
    );
  }

  /// SearXNG instance picker: a self-hosted address, or one of the curated public instances.
  void _showConfigureSearxng(
    BuildContext context,
    SettingsNotifier n,
    SettingsState s,
  ) {
    final ctrl = TextEditingController(text: s.searxngUrl);
    String? error;
    final route = showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: OxideColors.borderSubtle),
          ),
          title: Text(
            'SearXNG instance'.tr,
            style: OxideTypography.screenHeader,
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Every SearXNG search goes to this instance, and its operator can read it. Use your own self-hosted address, or pick a public one.'
                      .tr,
                  style: TextStyle(
                    color: OxideColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: ctrl,
                  style: TextStyle(color: OxideColors.textPrimary),
                  decoration: dialogDeco('Instance address (https://)'),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      error!.tr,
                      style: const TextStyle(
                        color: OxideColors.statusBurn,
                        fontSize: 12,
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  'Public instances'.tr,
                  style: TextStyle(
                    color: OxideColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                for (final base in kSearxngCurated)
                  TextButton(
                    onPressed: () {
                      ctrl.text = base;
                      setD(() => error = null);
                    },
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        searchHostOf(base),
                        style: TextStyle(color: OxideColors.textPrimary),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                n.setSearxngUrl(kSearxngPresetUrl);
                Navigator.pop(ctx);
                OxideToast.show(context, 'SearXNG is back to priv.au.');
              },
              child: Text(
                'Reset'.tr,
                style: TextStyle(color: OxideColors.textSecondary),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(
                'Cancel'.tr,
                style: TextStyle(color: OxideColors.textSecondary),
              ),
            ),
            TextButton(
              onPressed: () {
                final template = searxngTemplateFrom(ctrl.text);
                if (template == null) {
                  setD(
                    () => error = 'Enter an https address, for example https://searx.example.org',
                  );
                  return;
                }
                n.setSearxngUrl(template);
                Navigator.pop(ctx);
                OxideToast.show(
                  context,
                  'SearXNG now uses {0}.'.trf([searchHostOf(template)]),
                );
              },
              child: Text(
                'Use this instance'.tr,
                style: TextStyle(
                  color: OxideColors.accentPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    disposeWhenDone(route, [ctrl]);
  }

  void _showAddCustomEngine(
    BuildContext context,
    SettingsNotifier n,
    SettingsState s,
  ) {
    final nameCtrl = TextEditingController(text: s.customSearchName);
    final urlCtrl = TextEditingController(text: s.customSearchUrl);
    final torOn = ref.read(torProvider).phase != TorPhase.off;
    String? error;
    String? busyHost;
    final route = showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          // One tap on a site from the list: fetch its OpenSearch description and save it.
          // Only on the user's tap, and only while Tor is off, so the request goes out directly.
          Future<void> addFromSite(OpenSearchSite site) async {
            if (torOn) {
              setD(
                () =>
                    error = 'Turn Tor off to add a search engine from a site.',
              );
              return;
            }
            setD(() {
              busyHost = site.host;
              error = null;
            });
            final found = await OpenSearchDiscovery.fetch(site);
            if (!mounted || !ctx.mounted) {
              return; // the dialog may have been closed while fetching
            }
            if (found == null) {
              setD(() {
                busyHost = null;
                error = '{0} does not offer a search engine this app can use.'
                    .trf([site.host]);
              });
              return;
            }
            n.setCustomSearch(name: found.name, url: found.template);
            Navigator.of(ctx).pop();
            OxideToast.show(
              context,
              '{0} saved as your custom search engine. Choose it above to use it.'
                  .trf([found.name]),
            );
          }

          return AlertDialog(
            backgroundColor: OxideColors.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: OxideColors.borderSubtle),
            ),
            title: Text(
              'Custom search engine'.tr,
              style: OxideTypography.screenHeader,
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: nameCtrl,
                    style: TextStyle(color: OxideColors.textPrimary),
                    decoration: dialogDeco('Name'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: urlCtrl,
                    style: TextStyle(color: OxideColors.textPrimary),
                    decoration: dialogDeco(
                      'Search URL (https, one %s for the query)',
                    ),
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        error!.tr,
                        style: TextStyle(
                          color: OxideColors.statusBurn,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                  Text(
                    'Found on sites you visited'.tr,
                    style: TextStyle(
                      color: OxideColors.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    torOn
                        ? 'Tor is on. Turn it off to add a search engine from a site.'
                              .tr
                        : s.hasCustomSearch
                        ? 'Adding one replaces "{0}".'.trf([s.customSearchName])
                        : 'Sites that offer a search engine appear here. One tap adds it.'
                              .tr,
                    style: TextStyle(
                      color: OxideColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                  ValueListenableBuilder<List<OpenSearchSite>>(
                    valueListenable: OpenSearchDiscovery.sites,
                    builder: (ctx2, sites, _) {
                      if (sites.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'None yet. Open a site that offers a search engine, then come back here.'
                                .tr,
                            style: TextStyle(
                              color: OxideColors.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        );
                      }
                      return Column(
                        children: [
                          for (final site in sites)
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    site.host,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: OxideColors.textPrimary,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: busyHost != null
                                      ? null
                                      : () => addFromSite(site),
                                  child: Text(
                                    busyHost == site.host
                                        ? 'Adding…'.tr
                                        : (s.hasCustomSearch
                                              ? 'Replace'.tr
                                              : 'Add'.tr),
                                    style: TextStyle(
                                      color: OxideColors.accentPrimary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
            actions: [
              if (s.hasCustomSearch)
                TextButton(
                  onPressed: () {
                    n.setCustomSearch(name: '', url: '');
                    if (s.defaultEngine == SearchEngineId.custom) {
                      n.setDefaultEngine(SearchEngineId.duckduckgo);
                    }
                    Navigator.pop(ctx);
                  },
                  child: Text(
                    'Remove'.tr,
                    style: TextStyle(color: OxideColors.statusBurn),
                  ),
                ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(
                  'Cancel'.tr,
                  style: TextStyle(color: OxideColors.textSecondary),
                ),
              ),
              TextButton(
                onPressed: () {
                  final err = customSearchError(nameCtrl.text, urlCtrl.text);
                  if (err != null) {
                    setD(() => error = err);
                    return;
                  }
                  n.setCustomSearch(name: nameCtrl.text, url: urlCtrl.text);
                  Navigator.pop(ctx);
                  OxideToast.show(
                    context,
                    'Custom search engine saved. Choose it above to use it.',
                  );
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
      ),
    );
    disposeWhenDone(route, [nameCtrl, urlCtrl]);
  }
}

// Passwords & Autofill
// ---------------------------------------------------------------------------
class _PasswordsSettings extends ConsumerStatefulWidget {
  const _PasswordsSettings();
  @override
  ConsumerState<_PasswordsSettings> createState() => _PasswordsSettingsState();
}

class _PasswordsSettingsState extends ConsumerState<_PasswordsSettings>
    with WidgetsBindingObserver {
  // The active autofill provider. Read again when the app comes back from system settings.
  late Future<Map<String, dynamic>> _autofill = PlatformService.instance
      .autofillStatus();
  // One vault export/import at a time; a double-tap must not stack flows.
  bool _vaultTransferBusy = false;

  /// Runs one vault export/import flow. If the flow had to unlock
  /// the vault, it is locked again when the flow ends — however it ends — instead
  /// of staying unlocked for the rest of the process. A vault that was already
  /// unlocked before the tap keeps its previous state.
  Future<void> _runVaultTransfer(
    Future<void> Function(BuildContext) flow,
  ) async {
    if (_vaultTransferBusy) return;
    setState(() => _vaultTransferBusy = true);
    final wasUnlocked = VaultStore.instance.isUnlocked;
    try {
      await flow(context);
    } finally {
      if (!wasUnlocked) VaultStore.instance.lock();
      if (mounted) setState(() => _vaultTransferBusy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      setState(() => _autofill = PlatformService.instance.autofillStatus());
    }
  }


  void _showBitwardenCustomServer(
    BuildContext context,
    SettingsNotifier n,
    SettingsState s,
  ) {
    final ctrl = TextEditingController(
      text: s.bitwardenServer.startsWith('https://vault.bitwarden')
          ? 'https://'
          : s.bitwardenServer,
    );
    String? error;
    final route = showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: OxideColors.borderSubtle),
          ),
          title: Text(
            'Vaultwarden server'.tr,
            style: OxideTypography.screenHeader,
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Your self-hosted Vaultwarden address. Logins are fetched from it on tap; nothing is stored in Oxide.'
                    .tr,
                style: TextStyle(
                  color: OxideColors.textSecondary,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                keyboardType: TextInputType.url,
                autocorrect: false,
                style: TextStyle(color: OxideColors.textPrimary),
                decoration: dialogDeco('https://vault.example.org'),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    error!.tr,
                    style: const TextStyle(
                      color: OxideColors.statusBurn,
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(
                'Cancel'.tr,
                style: TextStyle(color: OxideColors.textSecondary),
              ),
            ),
            TextButton(
              onPressed: () {
                if (!BitwardenClient.isValidServer(ctrl.text)) {
                  setD(
                    () => error =
                        'Enter an https address, for example https://vault.example.org',
                  );
                  return;
                }
                n.setBitwardenServer(ctrl.text);
                Navigator.pop(ctx);
              },
              child: Text(
                'Use this server'.tr,
                style: TextStyle(
                  color: OxideColors.accentPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    disposeWhenDone(route, [ctrl]);
  }

  void _showBitwardenEmail(
    BuildContext context,
    SettingsNotifier n,
    SettingsState s,
  ) {
    final ctrl = TextEditingController(text: s.bitwardenEmail);
    final route = showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: OxideColors.borderSubtle),
        ),
        title: Text('Account email'.tr, style: OxideTypography.screenHeader),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          style: TextStyle(color: OxideColors.textPrimary),
          decoration: dialogDeco('you@example.org'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'Cancel'.tr,
              style: TextStyle(color: OxideColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () {
              n.setBitwardenEmail(ctrl.text);
              Navigator.pop(ctx);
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
      ),
    );
    disposeWhenDone(route, [ctrl]);
  }

  Future<void> _openAutofillChooser() async {
    final res = await PlatformService.instance.openAutofillPicker();
    if (!mounted) return;
    if (res['ok'] != true) {
      OxideToast.show(context, 'Could not open Android autofill settings.');
    }
  }

  String _autofillSubtitle(Map<String, dynamic>? r) {
    if (r == null) return 'Checking…';
    final provider = r['provider'] as String?;
    if (provider != null) {
      return 'Active: {0}. The Oxide vault fills logins, cards and addresses itself.'
          .trf([provider]);
    }
    if (r['enabled'] == true) return 'Enabled. Tap to change the autofill app.';
    return 'None set. Tap to choose Android System, Bitwarden, Proton Pass, KeePassDX or another.';
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    return SubScreen(
      title: 'Passwords & Autofill',
      children: [
        const GroupLabel('Password provider'),
        CardBlock(
          children: [
            for (final (name, desc, icon) in [
              (
                'Oxide vault',
                'Logins stay on this phone, locked with biometrics. Works offline.',
                'lock',
              ),
              (
                'Bitwarden',
                'Bitwarden cloud or your Vaultwarden server. Fetched on tap, nothing stored in Oxide.',
                'key',
              ),
              (
                'External autofill',
                'Another app fills logins. Oxide stores and fills nothing.',
                'external_link',
              ),
            ]) ...[
              ActionRow(
                title: name,
                subtitle: desc,
                iconName: icon,
                trailing: s.passwordProvider == name
                    ? OxideIcon(
                        'check',
                        size: 20,
                        color: OxideColors.accentPrimary,
                      )
                    : const SizedBox(width: 20),
                onTap: () => n.setPasswordProvider(name),
              ),
              if (name != 'External autofill') const DividerLine(),
            ],
          ],
        ),
        if (s.passwordProvider == 'Bitwarden') ...[
          const GroupLabel('Bitwarden / Vaultwarden'),
          CardBlock(
            children: [
              ActionRow(
                title: 'Server',
                subtitle: s.bitwardenServer,
                iconName: 'globe',
                onTap: () => pickOption(
                  context,
                  'Server',
                  const [
                    'https://vault.bitwarden.com',
                    'https://vault.bitwarden.eu',
                    'Custom (Vaultwarden)',
                  ],
                  s.bitwardenServer,
                  (v) {
                    if (v == 'Custom (Vaultwarden)') {
                      _showBitwardenCustomServer(context, n, s);
                    } else {
                      n.setBitwardenServer(v);
                    }
                  },
                ),
              ),
              const DividerLine(),
              ActionRow(
                title: 'Account email',
                subtitle: s.bitwardenEmail.isEmpty
                    ? 'Not set. Tap to add the email you sign in with.'
                    : s.bitwardenEmail,
                iconName: 'mail',
                onTap: () => _showBitwardenEmail(context, n, s),
              ),
              const DividerLine(),
              ActionRow(
                title: 'How it works',
                subtitle:
                    'Tap Fetch login on a site, enter your master password (and 2FA code if asked), pick the login. It fills once and is wiped. The master password is never stored.',
                iconName: 'shield_check',
                onTap: () {},
              ),
            ],
          ),
        ],
        const GroupLabel('Saving'),
        CardBlock(
          children: [
            ActionRow(
              title: 'Save Passwords',
              subtitle: 'Current: ${s.passwordSaveMode}',
              onTap: () => pickOption(
                context,
                'Save Passwords',
                ['Ask', 'Always save', 'Never'],
                s.passwordSaveMode,
                n.setPasswordSaveMode,
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Never Saved Sites',
              subtitle: s.neverSaveSites.isEmpty
                  ? 'None. Add sites where Oxide should never offer to save a login.'
                  : '${s.neverSaveSites.length} ${s.neverSaveSites.length == 1 ? 'site' : 'sites'}. No save prompt on these sites.',
              iconName: 'ban',
              onTap: () => Navigator.of(
                context,
              ).push(OxidePageRoute(builder: (_) => const NeverSaveScreen())),
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Auto Sign-in',
              subtitle: 'Fills a site only when it has exactly one saved login. Never on private or onion tabs. Never submits a form.',
              value: s.autoSignIn,
              onChanged: n.setAutoSignIn,
            ),
            const DividerLine(),
            const _KeystoreBadgeRow(
              title: 'Biometric Lock for Passwords',
              subtitle: 'Every read and write of the vault needs your fingerprint or face. The vault key lives in your phone\'s secure storage and cannot be switched off.',
            ),
            const DividerLine(),
            // The same setting as the Private Home row. Turning it on needs a fingerprint or face lock.
            ToggleRow(
              title: 'Biometric Tab Lock',
              subtitle: 'Locks private tabs when Oxide leaves the screen or you switch into them. Unlock with your fingerprint, face, or device PIN.',
              value: s.lockPrivateTabs,
              onChanged: (v) async {
                if (v && !await biometricTabLockAvailable()) {
                  if (context.mounted) {
                    OxideToast.show(
                      context,
                      'Set up a fingerprint, face, or device PIN lock on this device first.',
                    );
                  }
                  return;
                }
                if (!v) {
                  // Turning the lock off needs the same authentication
                  // as unlocking. Anyone holding the unlocked phone must not be
                  // able to quietly disable it. Fail closed on any refusal.
                  // privateUnlock only prompts; it does not clear the engaged
                  // lock state (that stays until a real unlock/close).
                  var authed = false;
                  try {
                    final r = await PlatformService.instance.privateUnlock();
                    authed = r['ok'] == true;
                  } catch (_) {
                    authed = false;
                  }
                  if (!authed) {
                    if (context.mounted) {
                      OxideToast.show(
                        context,
                        'Authentication is needed to turn Biometric Tab Lock off. It stays on.',
                      );
                    }
                    return;
                  }
                }
                n.setLockPrivateTabs(v);
              },
            ),
          ],
        ),
        const GroupLabel('Vault'),
        CardBlock(
          children: [
            ValueListenableBuilder<int?>(
              valueListenable: VaultStore.instance.count,
              builder: (context, count, _) => ActionRow(
                title: count == null ? 'Saved Logins' : 'Saved Logins ($count)',
                subtitle: count == null
                    ? 'Locked. Unlock with biometrics to see the count, show, copy, edit, or delete logins.'
                    : 'Logins, payment cards and addresses. Never synced.',
                iconName: 'lock',
                // While an export/import is in flight the vault may be
                // unlocked by that flow; do not open it (or the generator) from
                // here until the flow has re-locked it.
                onTap: _vaultTransferBusy
                    ? () {}
                    : () => Navigator.of(context).push(
                        OxidePageRoute(builder: (_) => const VaultScreen()),
                      ),
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Passkeys',
              subtitle: 'Websites can sign you in with passkeys using Android. Your passkeys stay with your chosen provider, never in Oxide sync.',
              iconName: 'key',
              onTap: () => showPasskeyInfoSheet(context),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Password Generator',
              subtitle: 'Random passwords with length and character options. Clipboard cleared after 30 seconds.',
              iconName: 'wand',
              titleColor: _vaultTransferBusy ? OxideColors.textMuted : null,
              onTap: _vaultTransferBusy
                  ? () {}
                  : () => showPasswordGenerator(context),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Export Logins (Encrypted)',
              subtitle: 'One file, locked with a passphrase you choose',
              iconName: 'upload',
              titleColor: _vaultTransferBusy ? OxideColors.textMuted : null,
              trailing: _vaultTransferBusy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: () => _runVaultTransfer(exportVault),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Import Logins (Encrypted)',
              subtitle: 'Open a file made by Oxide, with its passphrase',
              iconName: 'download',
              titleColor: _vaultTransferBusy ? OxideColors.textMuted : null,
              trailing: _vaultTransferBusy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: () => _runVaultTransfer(importVault),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Import Logins from CSV',
              subtitle: 'Chrome, Brave, Firefox, Bitwarden. The CSV is not encrypted, so delete it afterwards.',
              iconName: 'file_text',
              titleColor: _vaultTransferBusy ? OxideColors.textMuted : null,
              trailing: _vaultTransferBusy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: () => _runVaultTransfer(importCsvLogins),
            ),
          ],
        ),
        const GroupLabel('Autofill service'),
        CardBlock(
          children: [
            FutureBuilder<Map<String, dynamic>>(
              future: _autofill,
              builder: (context, snap) => ActionRow(
                title: 'Autofill Service',
                subtitle: _autofillSubtitle(snap.data),
                iconName: 'key',
                onTap: () => _openAutofillChooser(),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Passkey explainer (Settings > Passwords & Autofill > Passkeys).
/// Honest about the allowlist limit: some relying parties only accept
/// passkey ceremonies from browsers they have approved, and no embedder
/// setting can override that.
Future<void> showPasskeyInfoSheet(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x99000000),
      builder: (_) => const PasskeyInfoSheet(),
    );

class PasskeyInfoSheet extends StatelessWidget {
  const PasskeyInfoSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).padding.bottom;
    Widget para(String icon, String text) => Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OxideIcon(icon, size: 18, color: OxideColors.accentPrimary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 14,
                height: 1.45,
                color: OxideColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      padding: EdgeInsets.fromLTRB(20, 18, 20, 18 + bottom),
      decoration: BoxDecoration(
        color: OxideColors.surfaceElevated,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: OxideSheetDragHandle(
              onDismiss: () => Navigator.of(context).pop(),
            ),
          ),
          Row(
            children: [
              OxideIcon('key', size: 20, color: OxideColors.accentPrimary),
              const SizedBox(width: 10),
              Text('Passkeys'.tr, style: OxideTypography.screenHeader),
            ],
          ),
          para(
            'shield_check',
            'Passkeys are handled by Android and your chosen provider (for example Google Password Manager or another passkey app). Oxide never sees or stores your passkeys, and they are never in Oxide sync.',
          ),
          para(
            'fingerprint',
            'When a website offers a passkey, Android shows the system prompt. Approve it with your fingerprint, face or PIN to sign in or create one.',
          ),
          para(
            'info',
            'Some websites only allow passkeys in browsers they have approved. If a site says passkeys are not supported here, Oxide cannot override that list — sign in with your password instead, or create the passkey in an approved browser.',
          ),
        ],
      ),
    );
  }
}

/// Biometric status. A fixed badge, not a switch: the vault key is created in the
/// hardware Keystore with biometric authentication required, so there is nothing to turn off.
class _KeystoreBadgeRow extends StatelessWidget {
  final String title;
  final String subtitle;
  const _KeystoreBadgeRow({required this.title, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: OxideIcon(
              'fingerprint',
              size: 20,
              color: OxideColors.textSecondary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title.tr, style: OxideTypography.settingTitle),
                const SizedBox(height: 3),
                Text(subtitle.tr, style: OxideTypography.settingSubtitle),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: OxideColors.statusSuccessBg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      OxideIcon(
                        'shield_check',
                        size: 14,
                        color: OxideColors.statusSuccess,
                      ),
                      SizedBox(width: 6),
                      Text(
                        'Secure storage active'.tr,
                        style: TextStyle(
                          color: OxideColors.statusSuccess,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Appearance & Themes
// ---------------------------------------------------------------------------
class _AppearanceSettings extends ConsumerWidget {
  const _AppearanceSettings();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    final systemColors = ref.watch(systemAccentProvider).valueOrNull;
    HomeWallpaper.ensureLoaded();
    return SubScreen(
      title: 'Appearance & Themes',
      children: [
        // Live mini-browser at the top. It follows Theme Mode, Accent and Address Bar.
        const AppearancePreviewCard(),
        const GroupLabel('Language'),
        CardBlock(
          children: [
            ActionRow(
              iconName: 'globe',
              title: 'App language',
              subtitle: s.appLanguage.nativeName,
              onTap: () =>
                  _pickLanguage(context, s.appLanguage, n.setAppLanguage),
            ),
          ],
        ),
        const GroupLabel('Theme mode'),
        ThemeModeSegments(value: s.themeMode, onChanged: n.setThemeMode),
        AccentSectionLabel(name: accentLabel(s.accentColor)),
        AccentSwatchRow(
          selected: s.accentColor,
          onChanged: n.setAccentColor,
          systemColors: systemColors,
          customAccentHex: s.customAccentHex,
        ),
        if (s.accentColor == AccentColorSetting.custom) ...[
          const SizedBox(height: 10),
          CustomAccentHueSlider(
            hex: s.customAccentHex,
            onChanged: n.setCustomAccentHex,
          ),
        ],
        const GroupLabel('App icon'),
        const CardBlock(children: [AppIconPicker()]),
        const GroupLabel('Home wallpaper'),
        // Local image behind standard Home only. Copied into
        // app-private storage; never synced or backed up.
        ValueListenableBuilder(
          valueListenable: HomeWallpaper.state,
          builder: (context, wp, _) => CardBlock(
            children: [
              ActionRow(
                iconName: 'image',
                title: 'Home wallpaper',
                subtitle: wp.path == null
                    ? '${HomeWallpaper.presetLabel(wp.preset)}. Tap to pick a wallpaper.'
                    : 'Your photo. Tap to pick a wallpaper.',
                onTap: () => showWallpaperPickerSheet(context),
              ),
              const DividerLine(),
              ActionRow(
                iconName: 'image',
                title: 'Your photo wallpaper',
                subtitle: wp.path == null
                    ? 'Pick a local image for standard Home.'
                    : 'On. Private and Tor Home stay flat.',
                onTap: () => _pickWallpaper(context),
              ),
              const DividerLine(),
              ToggleRow(
                iconName: 'clock',
                title: 'Clock & greeting on Home',
                subtitle: wp.showClock ? 'Shown' : 'Hidden',
                value: wp.showClock,
                onChanged: HomeWallpaper.setShowClock,
              ),
              if (wp.path != null) ...[
                const DividerLine(),
                ActionRow(
                  title: 'Wallpaper dim',
                  subtitle: HomeWallpaper.dimLabel(wp.dim),
                  onTap: () {
                    final i = HomeWallpaper.dimChoices.indexOf(
                      HomeWallpaper.clampDim(wp.dim),
                    );
                    HomeWallpaper.setDim(
                      HomeWallpaper.dimChoices[(i + 1) %
                          HomeWallpaper.dimChoices.length],
                    );
                  },
                ),
                const DividerLine(),
                ActionRow(
                  title: 'Remove wallpaper',
                  subtitle: 'Deletes the copied image from Oxide.',
                  onTap: () async {
                    await HomeWallpaper.clear();
                    if (context.mounted) {
                      OxideToast.show(context, 'Wallpaper removed.');
                    }
                  },
                ),
              ],
            ],
          ),
        ),
        const GroupLabel('Address bar position'),
        AddressBarChoice(
          value: s.addressBarPosition,
          onChanged: n.setAddressBarPosition,
        ),
        // The bottom bar look. Floating pill or edge-to-edge bar, with live previews.
        const GroupLabel('Bottom bar style'),
        DockStylePicker(
          value: s.dockStyle,
          onChanged: n.setDockStyle,
          compact: s.dockMode == DockMode.minimalist,
          barAtBottom: s.addressBarPosition == AddressBarPosition.bottom,
        ),
        const GroupLabel('Layout / Display'),
        CardBlock(
          children: [
            PageTextSizeControl(value: s.textScale, onChanged: n.setTextScale),
          ],
        ),
        const SizedBox(height: 10),
        CardBlock(
          children: [
            ActionRow(
              title: 'Floating Bottom Dock',
              subtitle: _dockLabel(s.dockMode),
              onTap: () => pickEnumOption<DockMode>(
                context,
                'Floating Bottom Dock',
                DockMode.values,
                s.dockMode,
                _dockLabel,
                n.setDockMode,
              ),
            ),
            const DividerLine(),
            // Optional extra bottom-bar button. None keeps the five-button dock.
            ActionRow(
              title: 'Toolbar Shortcut',
              subtitle: s.toolbarShortcut == ToolbarShortcut.none
                  ? 'None (Default)'
                  : toolbarShortcutLabel(s.toolbarShortcut),
              onTap: () => pickEnumOption<ToolbarShortcut>(
                context,
                'Toolbar Shortcut',
                ToolbarShortcut.values,
                s.toolbarShortcut,
                (v) => v == ToolbarShortcut.none
                    ? 'None (Default)'
                    : toolbarShortcutLabel(v),
                n.setToolbarShortcut,
              ),
            ),
            const DividerLine(),
            ActionRow(
              iconName: 'sliders',
              title: 'Customise Toolbar & Menu',
              subtitle: 'Reorder or hide toolbar buttons and menu rows.',
              onTap: () => Navigator.of(
                context,
              ).push(OxidePageRoute(builder: (_) => const CustomiseScreen())),
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Show Home Button',
              subtitle: 'Home button beside the address bar. Long-press it to remove.',
              value: s.showHomeButton,
              onChanged: n.setShowHomeButton,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Show Privacy Shield Stats on Home',
              value: s.showShieldStatsOnHome,
              onChanged: n.setShowShieldStatsOnHome,
            ),
            const DividerLine(),
            ActionRow(
              title: 'Glass',
              subtitle:
                  '${_glassLabel(s.glassStyle)} · Goes solid automatically '
                  'on Battery Saver or reduce transparency',
              onTap: () => pickEnumOption<GlassStyle>(
                context,
                'Glass',
                GlassStyle.values,
                s.glassStyle,
                _glassLabel,
                n.setGlassStyle,
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Animation Speed',
              subtitle: _animLabel(s.animationSpeed),
              onTap: () => pickEnumOption<AnimationSpeed>(
                context,
                'Animation Speed',
                AnimationSpeed.values,
                s.animationSpeed,
                _animLabel,
                n.setAnimationSpeed,
              ),
            ),
          ],
        ),
      ],
    );
  }

  static void _pickLanguage(
    BuildContext context,
    AppLanguage current,
    ValueChanged<AppLanguage> onChanged,
  ) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: OxideColors.surfaceElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: OxideSheetDragHandle(
                    onDismiss: () => Navigator.of(sheetContext).pop(),
                  ),
                ),
                Text('App language'.tr, style: OxideTypography.screenHeader),
                const SizedBox(height: 10),
                for (final lang in AppLanguage.values)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    selected: lang == current,
                    title: Text(
                      lang.nativeName,
                      style: OxideTypography.settingTitle,
                    ),
                    trailing: lang == current
                        ? OxideIcon(
                            'check',
                            color: OxideColors.accentPrimary,
                            size: 20,
                          )
                        : null,
                    onTap: () {
                      onChanged(lang);
                      Navigator.of(sheetContext).pop();
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static Future<void> _pickWallpaper(BuildContext context) async {
    await HomeWallpaper.ensureLoaded();
    final error = await HomeWallpaper.pickAndSet();
    if (!context.mounted) return;
    OxideToast.show(
      context,
      error ?? 'Wallpaper set. It stays on this phone only.',
    );
  }

  static String _dockLabel(DockMode v) {
    switch (v) {
      case DockMode.alwaysVisible:
        return 'Always Visible';
      case DockMode.autoHideOnScroll:
        return 'Auto-Hide on Scroll (Default)';
      case DockMode.minimalist:
        return 'Minimalist';
    }
  }

  static String _glassLabel(GlassStyle v) {
    switch (v) {
      case GlassStyle.solid:
        return 'Solid';
      case GlassStyle.subtle:
        return 'Subtle (Default)';
      case GlassStyle.vivid:
        return 'Vivid';
    }
  }

  static String _animLabel(AnimationSpeed v) {
    switch (v) {
      case AnimationSpeed.full:
        return 'Full 60/120fps Spring (Default)';
      case AnimationSpeed.fast:
        return 'Fast (0.5x)';
      case AnimationSpeed.reduced:
        return 'Reduced Motion';
    }
  }
}

// ---------------------------------------------------------------------------
// Tabs & Navigation
// ---------------------------------------------------------------------------
/// Tabs & Navigation, in three grouped sections. Every row has a leading 20 dp icon.
class TabsNavSettings extends ConsumerWidget {
  const TabsNavSettings({super.key});
  // Same 12 dp row padding as ActionRow, so every row in the three cards has one height.
  static const double _tabsRowPad = 12;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    return SubScreen(
      title: 'Tabs & Navigation',
      children: [
        const GroupLabel('Tab management'),
        CardBlock(
          children: [
            ActionRow(
              iconName: 'layout_grid',
              title: 'Tab Switcher Layout',
              subtitle: _layoutLabel(s.tabLayout),
              onTap: () => pickEnumOption<TabLayout>(
                context,
                'Tab Switcher Layout',
                TabLayout.values,
                s.tabLayout,
                _layoutLabel,
                n.setTabLayout,
              ),
            ),
            const DividerLine(),
            ActionRow(
              iconName: 'clock',
              title: 'Move Unused Tabs to Inactive',
              subtitle: _inactiveLabel(s.inactiveTabsAfter),
              onTap: () => pickEnumOption<InactiveTabsAfter>(
                context,
                'Move Unused Tabs to Inactive',
                InactiveTabsAfter.values,
                s.inactiveTabsAfter,
                _inactiveLabel,
                n.setInactiveTabsAfter,
              ),
            ),
            const DividerLine(),
            ActionRow(
              iconName: 'timer',
              title: 'Auto-Close Inactive Tabs',
              subtitle: _autoCloseLabel(s.autoCloseTabs),
              onTap: () => pickEnumOption<AutoCloseTabs>(
                context,
                'Auto-Close Inactive Tabs',
                AutoCloseTabs.values,
                s.autoCloseTabs,
                _autoCloseLabel,
                n.setAutoCloseTabs,
              ),
            ),
            const DividerLine(),
            ActionRow(
              iconName: 'moon',
              title: 'Sleep Unused Tabs',
              subtitle: _sleepLabel(s.sleepTabsAfter),
              onTap: () => pickEnumOption<SleepTabsAfter>(
                context,
                'Sleep Unused Tabs',
                SleepTabsAfter.values,
                s.sleepTabsAfter,
                _sleepLabel,
                n.setSleepTabsAfter,
              ),
            ),
            const DividerLine(),
            ActionRow(
              iconName: 'house',
              title: 'New Tab Opens',
              subtitle: _newTabLabel(s.newTabOpens),
              onTap: () => pickEnumOption<NewTabOpens>(
                context,
                'New Tab Opens',
                NewTabOpens.values,
                s.newTabOpens,
                _newTabLabel,
                n.setNewTabOpens,
              ),
            ),
          ],
        ),
        const GroupLabel('Gestures'),
        CardBlock(
          children: [
            ToggleRow(
              verticalPadding: _tabsRowPad,
              iconName: 'move_horizontal',
              title: 'Swipe URL Bar to Switch Tabs',
              value: s.swipeToSwitchTabs,
              onChanged: n.setSwipeToSwitchTabs,
            ),
            const DividerLine(),
            ToggleRow(
              verticalPadding: _tabsRowPad,
              iconName: 'move_vertical',
              title: 'Swipe Down URL Bar for Tab Grid',
              subtitle:
                  'Drag follows your finger. Top bar: down. Bottom bar: up.',
              value: s.swipeDownOpensTabGrid,
              onChanged: n.setSwipeDownOpensTabGrid,
            ),
            const DividerLine(),
            ToggleRow(
              verticalPadding: _tabsRowPad,
              iconName: 'arrow_left_right',
              title: 'Edge Swipe Back / Forward',
              subtitle: 'Swipe in from a page edge, or two-finger swipe on the URL bar',
              value: s.edgeSwipeNavigation,
              onChanged: n.setEdgeSwipeNavigation,
            ),
            const DividerLine(),
            ToggleRow(
              verticalPadding: _tabsRowPad,
              iconName: 'rotate_cw',
              title: 'Pull-to-Refresh Web Pages',
              subtitle: 'Pull down at the top of a page to reload it',
              value: s.pullToRefresh,
              onChanged: n.setPullToRefresh,
            ),
          ],
        ),
        const GroupLabel('External links & sharing'),
        CardBlock(
          children: [
            ActionRow(
              iconName: 'external_link',
              title: 'Open External App Links in',
              subtitle: _externalLabel(s.externalLinkBehavior),
              onTap: () => pickEnumOption<ExternalLinkBehavior>(
                context,
                'Open External App Links in',
                ExternalLinkBehavior.values,
                s.externalLinkBehavior,
                _externalLabel,
                n.setExternalLinkBehavior,
              ),
            ),
            const DividerLine(),
            ToggleRow(
              verticalPadding: _tabsRowPad,
              iconName: 'shield_check',
              title: 'Block App Deep-Link Hijacking',
              subtitle:
                  'Prevents sites from forcing Play Store / external app opens',
              trailingExtra: const _RecommendedBadge(),
              value: s.blockAppDeepLinkHijacking,
              onChanged: n.setBlockAppDeepLinkHijacking,
            ),
            const DividerLine(),
            ToggleRow(
              verticalPadding: _tabsRowPad,
              iconName: 'layers',
              title: 'Open Long-Pressed Links in Background',
              subtitle: 'Opens the new tab without switching to it',
              value: s.openLinksInBackground,
              onChanged: n.setOpenLinksInBackground,
            ),
            const DividerLine(),
            ToggleRow(
              verticalPadding: _tabsRowPad,
              iconName: 'qr_code',
              title: 'Show QR Code in Clean Share',
              subtitle: 'Off hides the QR code in the share sheet',
              value: s.cleanShareQr,
              onChanged: n.setCleanShareQr,
            ),
          ],
        ),
      ],
    );
  }

  static String _layoutLabel(TabLayout v) => switch (v) {
    TabLayout.grid2 => '2-Column Grid (Default)',
    TabLayout.compactList => 'Compact List',
    TabLayout.cardStack => 'Card Stack',
  };
  static String _autoCloseLabel(AutoCloseTabs v) {
    switch (v) {
      case AutoCloseTabs.never:
        return 'Never';
      case AutoCloseTabs.after1Day:
        return '1 Day';
      case AutoCloseTabs.after7Days:
        return '7 Days';
      case AutoCloseTabs.after30Days:
        return '30 Days';
      case AutoCloseTabs.after90Days:
        return '3 Months (Default)';
    }
  }

  // Sleeping frees the tab's memory; it reloads when opened again.
  // Pinned, Private and Tor tabs never sleep (see canSleepTab).
  static String _sleepLabel(SleepTabsAfter v) => switch (v) {
    SleepTabsAfter.never => 'Off (Default) — unused tabs stay loaded',
    SleepTabsAfter.after30Minutes => 'After 30 Minutes — reloads when opened',
    SleepTabsAfter.after1Hour => 'After 1 Hour — reloads when opened',
    SleepTabsAfter.after6Hours => 'After 6 Hours — reloads when opened',
    SleepTabsAfter.after24Hours => 'After 24 Hours — reloads when opened',
  };

  static String _inactiveLabel(InactiveTabsAfter v) => switch (v) {
    InactiveTabsAfter.never => 'Never',
    InactiveTabsAfter.after7Days => 'After 7 Days',
    InactiveTabsAfter.after21Days => 'After 21 Days (Default)',
    InactiveTabsAfter.after30Days => 'After 30 Days',
  };

  static String _newTabLabel(NewTabOpens v) => switch (v) {
    NewTabOpens.speedDialHome => 'Speed Dial Home (Default)',
    NewTabOpens.blankPage => 'Blank Page',
  };
  static String _externalLabel(ExternalLinkBehavior v) {
    switch (v) {
      case ExternalLinkBehavior.newPrivateTab:
        return 'New Private Tab (Default)';
      case ExternalLinkBehavior.standardTab:
        return 'Standard Tab';
      case ExternalLinkBehavior.newTorTab:
        return 'New Tor Tab';
      case ExternalLinkBehavior.askEveryTime:
        return 'Ask Every Time';
    }
  }
}

/// Small "Recommended" tag beside Block App Deep-Link Hijacking.
class _RecommendedBadge extends StatelessWidget {
  const _RecommendedBadge();
  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(right: 8),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: OxideColors.accentTint,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        'Recommended'.tr,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: OxideColors.accentPrimary,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tracker report: today's counts, the last seven days, and the top domains. Stored on the phone only.
class _TrackerReportScreen extends StatefulWidget {
  const _TrackerReportScreen();
  @override
  State<_TrackerReportScreen> createState() => _TrackerReportScreenState();
}

class _TrackerReportScreenState extends State<_TrackerReportScreen> {
  late Future<Map<String, dynamic>> _store = TrackerReport.load();

  Widget _line(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      children: [
        Expanded(child: Text(label.tr, style: OxideTypography.settingTitle)),
        Text(value, style: OxideTypography.settingTitle),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: 'Tracker report',
      children: [
        FutureBuilder<Map<String, dynamic>>(
          future: _store,
          builder: (context, snap) {
            final store = snap.data ?? const <String, dynamic>{};
            final now = DateTime.now();
            final today = TrackerReport.countsFor(store, now);
            var week = (trackers: 0, ads: 0);
            for (int i = 0; i < TrackerReport.keepDays; i++) {
              final c = TrackerReport.countsFor(
                store,
                DateTime(now.year, now.month, now.day - i),
              );
              week = (
                trackers: week.trackers + c.trackers,
                ads: week.ads + c.ads,
              );
            }
            final top = TrackerReport.topDomains(store, now);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const GroupLabel('Today'),
                CardBlock(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        children: [
                          _line(
                            'Trackers blocked',
                            FilterListMeta.groupDigits(today.trackers),
                          ),
                          const DividerLine(),
                          _line(
                            'Ads blocked',
                            FilterListMeta.groupDigits(today.ads),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const GroupLabel('Last 7 days'),
                CardBlock(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        children: [
                          _line(
                            'Trackers blocked',
                            FilterListMeta.groupDigits(week.trackers),
                          ),
                          const DividerLine(),
                          _line(
                            'Ads blocked',
                            FilterListMeta.groupDigits(week.ads),
                          ),
                          const DividerLine(),
                          _line(
                            'Est. data saved',
                            formatBytesShort(
                              TrackerReport.weekEstimates(
                                store,
                                now,
                              ).bytesSaved,
                            ),
                          ),
                          const DividerLine(),
                          _line(
                            'Est. time saved',
                            formatDurationShort(
                              TrackerReport.weekEstimates(
                                store,
                                now,
                              ).secondsSaved,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                const GroupLabel('Most blocked today'),
                CardBlock(
                  children: [
                    if (top.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Text(
                          'No domain names yet. Domain names are kept only while no private or onion tab is open.'
                              .tr,
                          style: OxideTypography.settingSubtitle,
                        ),
                      )
                    else
                      for (int i = 0; i < top.length; i++) ...[
                        if (i > 0) const DividerLine(),
                        Padding(
                          padding: const EdgeInsets.all(14),
                          child: _line(
                            top[i].key,
                            FilterListMeta.groupDigits(top[i].value),
                          ),
                        ),
                      ],
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  'This report is stored on this phone only. Nothing is sent anywhere.'
                      .tr,
                  style: OxideTypography.settingSubtitle,
                ),
                const SizedBox(height: 14),
                TextButton(
                  onPressed: () async {
                    final cleared = await TrackerReport.clear();
                    if (!context.mounted) return;
                    setState(() => _store = TrackerReport.load());
                    if (!cleared) {
                      OxideToast.show(
                        context,
                        'Could not clear the tracker report.',
                      );
                    }
                  },
                  child: Text('Clear report'.tr),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

// Oxide Shields: summary card, one-pill level picker, filter lists, advanced blocking.
class _ShieldsSettings extends ConsumerStatefulWidget {
  const _ShieldsSettings();
  @override
  ConsumerState<_ShieldsSettings> createState() => _ShieldsSettingsState();
}

class _ShieldsSettingsState extends ConsumerState<_ShieldsSettings> {
  late Future<Map<String, dynamic>> _report = TrackerReport.load();
  late Future<({int? rules, DateTime? at})> _listMeta = FilterListMeta.load();
  late Future<Set<String>> _shieldOff = DataStore.siteShieldOff();
  bool _updating = false;
  double? _updateFraction;
  String? _updateDetail;
  bool _updateCancelling = false;
  late Future<UblockState> _ublock = readUblockState();
  // Native may report installFailed / lastLoadFailed here; read
  // defensively (absent keys = no warning) until it always sends them.
  late Future<Map<String, dynamic>> _shieldStats = PlatformService.instance
      .getShieldStats();

  Future<void> _openReport() async {
    await Navigator.of(context)
        .push(OxidePageRoute(builder: (_) => const _TrackerReportScreen()));
    if (!mounted) return;
    setState(() => _report = TrackerReport.load());
  }

  Future<void> _openExceptions() async {
    await Navigator.of(context)
        .push(OxidePageRoute(builder: (_) => const _SiteExceptionsScreen()));
    if (!mounted) return;
    setState(() => _shieldOff = DataStore.siteShieldOff());
  }

  Future<void> _forceUpdate() async {
    if (_updating) return;
    setState(() {
      _updating = true;
      _updateFraction = null;
      _updateDetail = null;
      _updateCancelling = false;
    });
    final sub = PlatformService.instance.filterUpdateProgress.listen((e) {
      if (!mounted) return;
      final index = (e['index'] as num?)?.toInt() ?? 0;
      final total = (e['total'] as num?)?.toInt() ?? 0;
      final bytes = (e['bytes'] as num?)?.toInt() ?? 0;
      final totalBytes = (e['totalBytes'] as num?)?.toInt() ?? -1;
      if (total <= 0) return;
      // Determinate across lists; within a list only when the server
      // sent a length — otherwise that list counts when it finishes.
      final within = totalBytes > 0
          ? (bytes / totalBytes).clamp(0.0, 1.0)
          : 0.0;
      setState(() {
        _updateFraction = ((index + within) / total).clamp(0.0, 1.0);
        _updateDetail =
            'List ${index + 1} of $total'
            '${totalBytes > 0 ? ' · ${(bytes / 1048576).toStringAsFixed(1)} of ${(totalBytes / 1048576).toStringAsFixed(1)} MB' : ''}';
      });
    });
    try {
      await _forceUpdateLists(context, ref);
    } finally {
      await sub.cancel();
    }
    if (!mounted) return;
    setState(() {
      _updating = false;
      _updateFraction = null;
      _updateDetail = null;
      _updateCancelling = false;
      _listMeta = FilterListMeta.load();
      _shieldStats = PlatformService.instance.getShieldStats();
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    final regional = enabledRegionalLists(s);
    final customLines = customRuleLines(s.customRules);
    return SubScreen(
      title: 'Oxide Shields',
      children: [
        const GroupLabel('Last 7 days'),
        FutureBuilder<Map<String, dynamic>>(
          future: _report,
          builder: (context, snap) {
            final store = snap.data ?? const <String, dynamic>{};
            final now = DateTime.now();
            final est = TrackerReport.weekEstimates(store, now);
            return ShieldSummaryCard(
              daily: TrackerReport.weekDaily(store, now),
              blocked: est.blocked,
              bytesSaved: est.bytesSaved,
              secondsSaved: est.secondsSaved,
              onTap: _openReport,
            );
          },
        ),
        FutureBuilder<Map<String, dynamic>>(
          future: _shieldStats,
          builder: (context, snap) {
            final stats = snap.data;
            final installFailed = stats?['installFailed'] == true;
            final lastLoadFailed = stats?['lastLoadFailed'] == true;
            if (!installFailed && !lastLoadFailed) {
              return const SizedBox.shrink();
            }
            return Padding(
              padding: const EdgeInsets.only(top: 10),
              child: CardBlock(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(
                      installFailed
                          ? 'Warning: the shield extension failed to install, so Shields are not enforcing. '
                                'Restart Oxide, then check here again.'
                          : 'Warning: the last filter-list reload failed, so Shields are running on the previous lists. '
                                'Tap Force Update All Lists to try again.',
                      style: const TextStyle(
                        color: OxideColors.statusBurn,
                        fontSize: 13,
                        height: 1.45,
                        fontFamily: OxideTypography.ui,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        const GroupLabel('Global shield level'),
        CardBlock(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  OxideSegmentedPill<ShieldLevel>(
                    values: const [
                      ShieldLevel.aggressive,
                      ShieldLevel.standard,
                      ShieldLevel.disabled,
                    ],
                    labelOf: (v) => switch (v) {
                      ShieldLevel.aggressive => 'Aggressive',
                      ShieldLevel.standard => 'Standard',
                      ShieldLevel.disabled => 'Disabled',
                    },
                    value: s.shieldLevel,
                    onChanged: (v) {
                      n.setShieldLevel(v);
                      _appliesOnReload(context, ref, 'Shield level changed.');
                    },
                  ),
                  const SizedBox(height: 8),
                  Text(
                    shieldLevelHint(s.shieldLevel),
                    style: OxideTypography.settingSubtitle,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        CardBlock(
          children: [
            FutureBuilder<Set<String>>(
              future: _shieldOff,
              builder: (context, snap) {
                final count = snap.data?.length ?? 0;
                return ActionRow(
                  iconName: 'shield_off',
                  title: 'Site exceptions (Shields down)',
                  subtitle: count == 0
                      ? 'None. Turn Shields off for a site from the shield button.'
                      : '$count ${count == 1 ? 'site has' : 'sites have'} Shields off. Tap to review or reset.',
                  onTap: _openExceptions,
                );
              },
            ),
          ],
        ),
        // The uBlock group exists only while uBlock is activated (installed
        // and enabled). Missing (default install still pending), turned off,
        // still checking, or unreadable: no group, no stand-down toggle —
        // its pending/opted-out state lives in Extensions.
        FutureBuilder<UblockState>(
          future: _ublock,
          builder: (context, snap) {
            final state = snap.data ?? UblockState.checking;
            if (!state.isActivated) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const GroupLabel('uBlock Origin'),
                CardBlock(
                  children: [
                    ActionRow(
                      title: 'uBlock Origin',
                      subtitle: ublockStateLine(state),
                      iconName: 'extensions',
                      onTap: () => Navigator.of(context).push(
                        OxidePageRoute(
                          builder: (_) => const ExtensionsScreen(),
                        ),
                      ),
                    ),
                    const DividerLine(),
                    ToggleRow(
                      title: 'Let uBlock Origin handle blocking',
                      subtitle:
                          'While uBlock Origin is on, Oxide Shield stands down so '
                          'requests are not blocked or counted twice. Phishing '
                          'warnings stay on.',
                      value: s.shieldStandDownWithUblock,
                      onChanged: n.setShieldStandDownWithUblock,
                    ),
                  ],
                ),
              ],
            );
          },
        ),
        const GroupLabel('Filter lists'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'EasyList',
              subtitle: 'Blocks most ads and banners on websites.',
              value: s.filterEasyList,
              onChanged: n.toggleFilterEasyList,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'EasyPrivacy',
              subtitle: 'Blocks trackers that follow you between sites.',
              value: s.filterEasyPrivacy,
              onChanged: n.toggleFilterEasyPrivacy,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'uBlock Origin – Filters & Badware',
              value: s.filterUboBadware,
              onChanged: n.toggleFilterUboBadware,
            ),
            const DividerLine(),
            ToggleRow(
              title: "Fanboy's Annoyance & Cookie Banner Blocker",
              value: s.filterFanboyAnnoyance,
              onChanged: n.toggleFilterFanboyAnnoyance,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Phishing.Database – Active Phishing Domains',
              subtitle:
                  'Warns before opening known phishing sites. '
                  'Checked on this phone only.',
              value: s.filterPhishingDatabase,
              onChanged: n.toggleFilterPhishingDatabase,
            ),
            const DividerLine(),
            ToggleRow(
              title: "Peter Lowe's Ad & Tracking Server List",
              value: s.filterPeterLowe,
              onChanged: n.toggleFilterPeterLowe,
            ),
            for (final id in kCoreFilterListIds) ...[
              const DividerLine(),
              ToggleRow(
                title: coreFilterListById(id).name,
                subtitle: [
                  coreFilterListById(id).subtitle,
                  if (coreFilterListById(id).license.isNotEmpty)
                    'Licence: ${coreFilterListById(id).license}',
                ].where((e) => e.isNotEmpty).join(' '),
                value: coreFilterIds(s).contains(id),
                onChanged: (v) => n.toggleCoreFilterList(id, v),
              ),
            ],
            const DividerLine(),
            FutureBuilder<Map<String, dynamic>>(
              future: _shieldStats,
              builder: (context, snap) {
                final ms =
                    (snap.data?['lastFilterUpdateMs'] as num?)?.toInt() ?? 0;
                final last = ms > 0
                    ? ' Last updated ${FilterListMeta.stamp(DateTime.fromMillisecondsSinceEpoch(ms))}.'
                    : '';
                return ToggleRow(
                  title: 'Update filter lists daily',
                  subtitle:
                      'Downloads the enabled lists once a day in the '
                      'background (unchanged lists are skipped). Paused '
                      'while Tor is on.$last',
                  value: s.filterAutoUpdate,
                  onChanged: n.setFilterAutoUpdate,
                );
              },
            ),
            const DividerLine(),
            ActionRow(
              title: 'Regional & language lists',
              subtitle: regional.isEmpty
                  ? 'None on. Updated daily or on Force Update.'
                  : regional.map((r) => r.name).join(', '),
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(builder: (_) => const _RegionalListsScreen()),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        CardBlock(
          children: [
            ActionRow(
              title: '+ Add Custom Filter List URL',
              subtitle: 'https:// only. Updated daily or on Force Update.',
              onTap: () => _addCustomFilterList(context, ref),
            ),
            for (final u in customFilterUrls(s)) ...[
              const DividerLine(),
              ActionRow(
                title: u,
                subtitle: 'Tap to remove',
                onTap: () => _removeCustomFilterList(context, ref, u),
              ),
            ],
            const DividerLine(),
            ActionRow(
              title: 'Custom rules',
              subtitle: customLines == 0
                  ? 'None. Write Adblock-style rules, one per line.'
                  : '$customLines ${customLines == 1 ? 'rule line' : 'rule lines'}. Applied on save.',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(builder: (_) => const _CustomRulesScreen()),
              ),
            ),
            const DividerLine(),
            FutureBuilder<({int? rules, DateTime? at})>(
              future: _listMeta,
              builder: (context, snap) {
                final meta = snap.data ?? (rules: null, at: null);
                return ActionRow(
                  title: 'Force Update All Lists',
                  subtitle: _updating
                      ? 'Downloading the enabled lists. Keep the app open.'
                      : FilterListMeta.summary(rules: meta.rules, at: meta.at),
                  trailing: _updating && _updateFraction != null
                      ? Text(
                          '${(_updateFraction! * 100).floor()}%',
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: OxideColors.accentPrimary,
                          ),
                        )
                      : null,
                  onTap: _forceUpdate,
                );
              },
            ),
            if (_updating) ...[
              const DividerLine(),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: OxideProgress(
                  label: 'Updating filter lists…',
                  fraction: _updateFraction,
                  detail: _updateDetail,
                  cancelling: _updateCancelling,
                  onCancel: () {
                    setState(() => _updateCancelling = true);
                    PlatformService.instance.cancelFilterDownload();
                  },
                ),
              ),
            ],
            const DividerLine(),
            ActionRow(
              title: 'Reload Bundled Filter Lists',
              subtitle: 'Local lists only. Nothing is downloaded.',
              onTap: () async {
                final r = await PlatformService.instance.updateShieldRules();
                if (!context.mounted) return;
                setState(
                  () =>
                      _shieldStats = PlatformService.instance.getShieldStats(),
                );
                OxideToast.show(
                  context,
                  r['ok'] == true
                      ? 'Filter lists reloaded: ${r['rulesLoaded']} rules.'
                      : 'Could not reload filter lists.',
                );
              },
            ),
          ],
        ),
        const GroupLabel('Cookie blocking'),
        CardBlock(
          children: [
            SelectRow<CookieBlocking>(
              title: 'Block All Third-Party Cookies',
              subtitle: 'Default',
              value: CookieBlocking.blockThirdParty,
              groupValue: s.cookieBlocking,
              onChanged: n.setCookieBlocking,
            ),
            const DividerLine(),
            SelectRow<CookieBlocking>(
              title: 'Block All Cookies',
              value: CookieBlocking.blockAll,
              groupValue: s.cookieBlocking,
              onChanged: n.setCookieBlocking,
            ),
            const DividerLine(),
            SelectRow<CookieBlocking>(
              title: 'Only Cross-Site Trackers',
              value: CookieBlocking.crossSiteTrackers,
              groupValue: s.cookieBlocking,
              onChanged: n.setCookieBlocking,
            ),
            const DividerLine(),
            ToggleRow(
              iconName: 'oxide_shield',
              title: 'Auto-Reject Cookie Banners',
              subtitle:
                  'Answers consent banners with Reject / necessary-only, '
                  'using local rules. Never accepts all. Per-site exceptions '
                  'live in Site controls.',
              value: s.cookieAutoReject,
              onChanged: n.setCookieAutoReject,
            ),
          ],
        ),
        const GroupLabel('Advanced blocking'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'Strip Tracking URL Parameters (Query Stripping)',
              subtitle: 'Removes tracking tags such as utm_source from links.',
              value: s.stripTrackingParams,
              onChanged: n.setStripTrackingParams,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Block CNAME Cloaked Trackers',
              subtitle:
                  'Checks CNAME aliases using encrypted DNS, so it needs encrypted DNS on '
                  '(Privacy & Security). It does not run in private or Tor tabs, and falls back safely if the check times out.',
              value: s.blockCnameCloaking,
              onChanged: n.setBlockCnameCloaking,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Block Bounce Tracking',
              subtitle: 'Clears storage of listed redirect trackers when you leave them. Cookies are not cleared.',
              value: s.blockBounceTracking,
              onChanged: n.setBlockBounceTracking,
            ),
            const DividerLine(),
            // Web pages cannot reach devices on your local network. Oxide's own phone sync is not affected.
            ToggleRow(
              title: 'Block Local Network Access',
              subtitle: s.blockLocalNetworkAccess
                  ? 'Web pages cannot reach devices on your home network. Oxide sync between your phones still works.'
                  : 'Off. Web pages can reach devices on your home network, such as routers and printers.',
              value: s.blockLocalNetworkAccess,
              onChanged: n.setBlockLocalNetworkAccess,
            ),
            const DividerLine(),
            ActionRow(
              title: 'Auto-Shred Sites',
              subtitle: s.autoShredDomains.isEmpty
                  ? 'Off. Add sites to clear their cookies and saved data when their last tab closes.'
                  : '${s.autoShredDomains.length} ${s.autoShredDomains.length == 1 ? 'site' : 'sites'}. Cleared when the last tab on the site closes.',
              iconName: 'trash',
              onTap: () => Navigator.of(
                context,
              ).push(OxidePageRoute(builder: (_) => const AutoShredScreen())),
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Identity Shield',
              subtitle: s.antiFingerprinting
                  ? 'Sites see a chosen phone instead of yours.'
                  : 'Off. Sites can read device details that identify you.',
              value: s.antiFingerprinting,
              onChanged: (v) {
                n.setAntiFingerprinting(v);
                _appliesOnReload(
                  context,
                  ref,
                  'Identity Shield {0}.'.trf([(v ? 'on' : 'off').tr]),
                );
              },
            ),
            if (s.antiFingerprinting)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    OxideSegmentedPill<IdentityPreset>(
                      values: IdentityPreset.values,
                      labelOf: identityPresetLabel,
                      value: identityPresetFromName(s.identityPreset),
                      onChanged: (v) {
                        n.setIdentityPreset(v);
                        _appliesOnReload(
                          context,
                          ref,
                          'Identity Shield {0}.'.trf([
                            identityPresetLabel(v).tr,
                          ]),
                        );
                      },
                    ),
                    const SizedBox(height: 8),
                    Text(switch (identityPresetFromName(s.identityPreset)) {
                      IdentityPreset.maximum => 'Mocks everything, including language and UTC time. Some sites may behave differently.',
                      IdentityPreset.custom =>
                        'Your own mix. Change switches in Identity Shield.',
                      IdentityPreset.balanced => 'Mocks phone, screen, graphics, fonts and battery. Language and time stay yours.',
                    }, style: OxideTypography.settingSubtitle),
                  ],
                ),
              ),
            const DividerLine(),
            ActionRow(
              title: 'HTTPS-Only Mode',
              subtitle: s.httpsMode == HttpsMode.off
                  ? 'Off. Change it in Privacy & Security.'
                  : '${s.httpsMode == HttpsMode.strict ? 'Strict' : 'Balanced'}. Change it in Privacy & Security.',
              iconName: 'lock',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(
                  builder: (_) => const _PrivacySecuritySettings(),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// HTTPS-Only labels and hints: the three-way pill at the top of Privacy & Security.
String _httpsLabel(HttpsMode m) => switch (m) {
  HttpsMode.strict => 'Strict',
  HttpsMode.balanced => 'Balanced',
  HttpsMode.off => 'Off',
};

String _httpsHint(HttpsMode m) => switch (m) {
  HttpsMode.strict => 'Blocks plain HTTP pages outright.',
  HttpsMode.balanced => 'Default. Warns before loading plain HTTP pages.',
  HttpsMode.off => 'Plain HTTP pages load without a warning.',
};

/// One-line summary of the spoofed place for the Privacy & Security row.
String _mockSummary(SettingsState s) {
  final name = presetById(s.mockPlace)?.displayLabel ?? 'Custom';
  final coords =
      '${s.mockLatitude.toStringAsFixed(3)}, ${s.mockLongitude.toStringAsFixed(3)}';
  final jitter = s.mockJitterKm > 0 ? ' · ±${s.mockJitterKm.round()} km' : '';
  return '$name · $coords$jitter';
}

const List<String> _jitterOptions = [
  'Off (exact point)',
  '1 km',
  '2 km',
  '3 km',
  '4 km',
  '5 km',
];

String _jitterLabel(double km) =>
    km <= 0 ? 'Off (exact point)' : '${km.round()} km';

double _jitterFromLabel(String label) => label.startsWith('Off')
    ? 0
    : (double.tryParse(label.split(' ').first) ?? 0);

/// Mock Location details: a preset city or typed coordinates, the time zone, and the jitter radius.
class _MockLocationSettings extends ConsumerStatefulWidget {
  const _MockLocationSettings();
  @override
  ConsumerState<_MockLocationSettings> createState() =>
      _MockLocationSettingsState();
}

class _MockLocationSettingsState extends ConsumerState<_MockLocationSettings> {
  late final TextEditingController _lat;
  late final TextEditingController _lon;
  late final TextEditingController _tz;
  final TextEditingController _citySearch = TextEditingController();
  String _cityQuery = '';

  @override
  void initState() {
    super.initState();
    final s = ref.read(settingsProvider);
    _lat = TextEditingController(text: s.mockLatitude.toStringAsFixed(4));
    _lon = TextEditingController(text: s.mockLongitude.toStringAsFixed(4));
    _tz = TextEditingController(text: s.mockTimezone);
    // Rebuild the nearest-city time-zone suggestion as coordinates change.
    _lat.addListener(_refreshCustomHint);
    _lon.addListener(_refreshCustomHint);
  }

  void _refreshCustomHint() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _lat.removeListener(_refreshCustomHint);
    _lon.removeListener(_refreshCustomHint);
    _lat.dispose();
    _lon.dispose();
    _tz.dispose();
    _citySearch.dispose();
    super.dispose();
  }

  void _pickPlace(String id) {
    final n = ref.read(settingsProvider.notifier);
    final preset = presetById(id);
    if (preset == null) {
      // Custom: keep the values already stored, and let the user edit them below.
      final s = ref.read(settingsProvider);
      n.setMockLocation(
        place: kMockCustomPlace,
        latitude: s.mockLatitude,
        longitude: s.mockLongitude,
        timezone: s.mockTimezone,
      );
      return;
    }
    n.setMockLocation(
      place: preset.id,
      latitude: preset.latitude,
      longitude: preset.longitude,
      timezone: preset.timezone,
    );
    _lat.text = preset.latitude.toStringAsFixed(4);
    _lon.text = preset.longitude.toStringAsFixed(4);
    _tz.text = preset.timezone;
  }

  void _saveCustom() {
    final c = parseCoordinates(_lat.text, _lon.text);
    if (c == null) {
      OxideToast.show(
        context,
        'Latitude must be -90 to 90, and longitude -180 to 180.',
      );
      return;
    }
    final tz = _tz.text.trim();
    if (!looksLikeTimezone(tz)) {
      OxideToast.show(
        context,
        'Time zone must look like Europe/Zurich, or UTC.',
      );
      return;
    }
    ref
        .read(settingsProvider.notifier)
        .setMockLocation(
          place: kMockCustomPlace,
          latitude: c.latitude,
          longitude: c.longitude,
          timezone: tz,
        );
    OxideToast.show(context, 'Fake location saved.');
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    final custom = s.mockPlace == kMockCustomPlace;
    final selectedPreset = presetById(s.mockPlace);
    final cityResults = searchMockLocationPresets(_cityQuery);
    // Keep the current city visible at the top when browsing the full list.
    final orderedCities = _cityQuery.trim().isEmpty && selectedPreset != null
        ? [
            selectedPreset,
            ...cityResults.where((p) => p.id != selectedPreset.id),
          ]
        : cityResults;
    final typed = parseCoordinates(_lat.text, _lon.text);
    final nearest = typed == null
        ? null
        : nearestMockLocationPreset(typed.latitude, typed.longitude);
    final fieldStyle = TextStyle(
      color: OxideColors.textPrimary,
      fontFamily: OxideTypography.ui,
      fontSize: 14,
    );
    return SubScreen(
      title: 'Fake location',
      children: [
        GroupLabel(
          'Place · ${kMockLocationPresets.length} cities bundled offline',
        ),
        CardBlock(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: TextField(
                controller: _citySearch,
                style: fieldStyle,
                textInputAction: TextInputAction.search,
                decoration: dialogDeco('Search city or country').copyWith(
                  prefixIcon: OxideIcon(
                    'search',
                    size: 18,
                    color: OxideColors.textMuted,
                  ),
                  suffixIcon: _cityQuery.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear city search'.tr,
                          onPressed: () {
                            _citySearch.clear();
                            setState(() => _cityQuery = '');
                          },
                          icon: OxideIcon(
                            'close',
                            size: 18,
                            color: OxideColors.textMuted,
                          ),
                        ),
                ),
                onChanged: (value) => setState(() => _cityQuery = value),
              ),
            ),
            const DividerLine(),
            SelectRow<String>(
              title: 'Custom coordinates',
              subtitle: 'Type any latitude, longitude and time zone',
              value: kMockCustomPlace,
              groupValue: s.mockPlace,
              onChanged: _pickPlace,
            ),
            if (orderedCities.isEmpty) ...[
              const DividerLine(),
              Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 14),
                child: Text(
                  'No bundled city matches that search. Try a country, or use Custom coordinates.'
                      .tr,
                ),
              ),
            ],
            for (final preset in orderedCities) ...[
              const DividerLine(),
              SelectRow<String>(
                title: preset.displayLabel,
                subtitle:
                    '${preset.latitude.toStringAsFixed(4)}, ${preset.longitude.toStringAsFixed(4)} · ${preset.timezone}',
                value: preset.id,
                groupValue: s.mockPlace,
                onChanged: _pickPlace,
              ),
            ],
          ],
        ),
        if (custom) ...[
          const GroupLabel('Custom coordinates'),
          CardBlock(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: TextField(
                  controller: _lat,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  style: fieldStyle,
                  decoration: dialogDeco('Latitude, -90 to 90'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                child: TextField(
                  controller: _lon,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  style: fieldStyle,
                  decoration: dialogDeco('Longitude, -180 to 180'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: TextField(
                  controller: _tz,
                  style: fieldStyle,
                  decoration: dialogDeco(
                    'Time zone, for example Europe/Zurich',
                  ),
                ),
              ),
              if (nearest != null && _tz.text.trim() != nearest.timezone) ...[
                const DividerLine(),
                ActionRow(
                  title: 'Use ${nearest.displayLabel} time zone',
                  subtitle:
                      'Nearest bundled city · ${nearest.timezone}. Keeps date and time consistent with these coordinates.',
                  iconName: 'map_pin',
                  onTap: () => setState(() => _tz.text = nearest.timezone),
                ),
              ],
              const DividerLine(),
              ActionRow(
                title: 'Save custom location',
                subtitle: 'Checks the coordinates and time zone before saving',
                iconName: 'check',
                onTap: _saveCustom,
              ),
            ],
          ),
        ],
        const GroupLabel('Time zone'),
        CardBlock(
          children: [
            ToggleRow(
              title: "Match the place's time zone",
              subtitle: "Date and time formatting follow the fake place. Off keeps the phone's time zone. Tor always uses UTC.",
              value: s.mockTimezoneMatch,
              onChanged: n.setMockTimezoneMatch,
            ),
          ],
        ),
        const GroupLabel('Accuracy jitter'),
        CardBlock(
          children: [
            ActionRow(
              title: 'Random offset',
              subtitle:
                  '${_jitterLabel(s.mockJitterKm)}. Each page gets one random point within this radius.',
              onTap: () => pickOption(
                context,
                'Random offset',
                _jitterOptions,
                _jitterLabel(s.mockJitterKm),
                (picked) => n.setMockJitterKm(_jitterFromLabel(picked)),
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: Text(
            "Pages get this position from their own scripts. The phone's GPS is not used, and Developer Options are not changed. Apps on the phone that read location are not affected."
                .tr,
            style: OxideTypography.settingSubtitle,
          ),
        ),
      ],
    );
  }
}

/// Sites where the shield button turned Shields off. Reset turns protection back on for that site.
class _SiteExceptionsScreen extends ConsumerStatefulWidget {
  const _SiteExceptionsScreen();
  @override
  ConsumerState<_SiteExceptionsScreen> createState() =>
      _SiteExceptionsScreenState();
}

class _SiteExceptionsScreenState extends ConsumerState<_SiteExceptionsScreen> {
  late Future<Set<String>> _hosts = DataStore.siteShieldOff();

  Future<void> _reset(Set<String> hosts) async {
    final cur = await DataStore.siteShieldOff();
    cur.removeAll(hosts);
    final saved = await DataStore.saveSiteShieldOff(cur);
    for (final h in hosts) {
      await PlatformService.instance.setSiteShield(h, true);
    }
    ref.read(webViewManagerProvider).setShieldOffHosts(Set<String>.of(cur));
    ref.read(siteShieldOffProvider.notifier).state = Set<String>.of(cur);
    if (!mounted) return;
    setState(() => _hosts = DataStore.siteShieldOff());
    OxideToast.show(
      context,
      !saved
          ? 'Shields are back on now, but the exception could not be removed and may return.'
          : hosts.length == 1
          ? 'Shields are back on for ${hosts.first}.'
          : 'Shields are back on for ${hosts.length} sites.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: 'Site exceptions',
      subtitle: 'Sites where Shields are off. Reset turns protection back on for that site.',
      children: [
        FutureBuilder<Set<String>>(
          future: _hosts,
          builder: (context, snap) {
            final hosts = (snap.data ?? const <String>{}).toList()..sort();
            if (hosts.isEmpty) {
              return CardBlock(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(
                      'No exceptions. Shields are on for every site.'.tr,
                      style: OxideTypography.settingSubtitle,
                    ),
                  ),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CardBlock(
                  children: [
                    for (int i = 0; i < hosts.length; i++) ...[
                      if (i > 0) const DividerLine(),
                      ActionRow(
                        iconName: 'shield_off',
                        title: hosts[i],
                        subtitle: 'Shields off',
                        trailing: TextButton(
                          onPressed: () => _reset({hosts[i]}),
                          child: Text(
                            'Reset'.tr,
                            style: TextStyle(
                              color: OxideColors.accentPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        onTap: () => _reset({hosts[i]}),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 12),
                Center(
                  child: TextButton(
                    onPressed: () => _reset(hosts.toSet()),
                    child: Text(
                      'Reset all sites'.tr,
                      style: TextStyle(
                        color: OxideColors.accentPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// Regional and language lists. Turning a list on only saves the choice. Force Update downloads it.
class _RegionalListsScreen extends ConsumerWidget {
  const _RegionalListsScreen();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    final on = regionalFilterIds(s).toSet();
    return SubScreen(
      title: 'Regional & language lists',
      subtitle: 'Extra lists for one language or region. Turning one on does not download it. Use Force Update All Lists.',
      children: [
        CardBlock(
          children: [
            for (int i = 0; i < kRegionalFilterLists.length; i++) ...[
              if (i > 0) const DividerLine(),
              Builder(
                builder: (_) {
                  final r = kRegionalFilterLists[i];
                  return ToggleRow(
                    title: r.name,
                    value: on.contains(r.id),
                    onChanged: (v) {
                      final next = {...on};
                      if (v) {
                        next.add(r.id);
                      } else {
                        next.remove(r.id);
                      }
                      n.setRegionalFilterLists(
                        kRegionalFilterLists
                            .map((e) => e.id)
                            .where(next.contains)
                            .join(','),
                      );
                    },
                  );
                },
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// Custom rules: Adblock-style network rules. The native engine applies them at every shield level.
class _CustomRulesScreen extends ConsumerStatefulWidget {
  const _CustomRulesScreen();
  @override
  ConsumerState<_CustomRulesScreen> createState() => _CustomRulesScreenState();
}

class _CustomRulesScreenState extends ConsumerState<_CustomRulesScreen> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: ref.read(settingsProvider).customRules);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _save() {
    final text = _ctrl.text;
    if (text.length > kCustomRulesMaxChars) {
      OxideToast.show(context, 'Too long. Keep custom rules under 256 KB.');
      return;
    }
    ref.read(settingsProvider.notifier).setCustomRules(text);
    OxideToast.show(
      context,
      'Custom rules saved. ${customRuleLines(text)} lines.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = _ctrl.text;
    return SubScreen(
      title: 'Custom rules',
      subtitle: 'One rule per line. Applied at every shield level.',
      children: [
        CardBlock(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: TextField(
                controller: _ctrl,
                minLines: 10,
                maxLines: null,
                keyboardType: TextInputType.multiline,
                onChanged: (_) => setState(() {}),
                style: TextStyle(color: OxideColors.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  border: InputBorder.none,
                  hintText: '||ads.example^\n@@||cdn.example^\nbanner_fragment',
                  hintStyle: TextStyle(color: OxideColors.textMuted),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Supported: ||domain^ blocks a site and its subdomains. @@||domain^ lets a site through. '
          'Plain text of 6 or more characters blocks any address that contains it. Lines starting with ! are comments. '
          'Rules that hide page elements (##) are skipped.',
          style: OxideTypography.settingSubtitle,
        ),
        const SizedBox(height: 8),
        Text(
          '${customRuleLines(text)} rule lines · ${text.length} of $kCustomRulesMaxChars characters',
          style: OxideTypography.settingSubtitle,
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: _save,
            style: FilledButton.styleFrom(
              backgroundColor: OxideColors.accentPrimary,
            ),
            child: Text('Save rules'.tr),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Privacy & Security
// ---------------------------------------------------------------------------
class _PrivacySecuritySettings extends ConsumerWidget {
  const _PrivacySecuritySettings();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    // Live Tor state for the status row below.
    final tor = ref.watch(torProvider);
    final torExit = ref.watch(torExitStateProvider);
    final torStatusLabel = switch (tor.phase) {
      TorPhase.off => 'Off',
      TorPhase.starting => 'Starting (${tor.bootstrap}%)',
      TorPhase.connected => 'Active',
      TorPhase.error => 'Error',
    };
    final torStatusNotes = <String>[
      if (tor.phase == TorPhase.error) torErrorText(tor.error),
      // A circuit setting was saved but Tor has not acknowledged it yet.
      if (tor.configPending)
        'Tor setting pending — Tor has not confirmed it yet.',
      // Bridge changes only take effect on the next Tor start.
      if (tor.restartRequired)
        'Bridges apply after restart. Turn Tor off and on to use them.',
      if (tor.phase == TorPhase.connected && torExit != null && torExit.ok)
        'Exit: ${torExit.countryLabel}'
            '${torExit.approximate ? ' (approximate)' : ''}'
            '${torExit.nick.isEmpty ? '' : ' · ${torExit.nick}'}',
    ];
    return SubScreen(
      title: 'Privacy & Security',
      children: [
        const GroupLabel('HTTPS-Only Mode'),
        CardBlock(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              child: OxideSegmentedPill<HttpsMode>(
                values: const [
                  HttpsMode.strict,
                  HttpsMode.balanced,
                  HttpsMode.off,
                ],
                labelOf: _httpsLabel,
                value: s.httpsMode,
                onChanged: n.setHttpsMode,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Text(
                _httpsHint(s.httpsMode),
                style: OxideTypography.settingSubtitle,
              ),
            ),
          ],
        ),
        const GroupLabel('Encrypted DNS'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'Use encrypted DNS (DNS over HTTPS)',
              subtitle: 'On by default. Name lookups go to the provider below over HTTPS. If it fails, Oxide uses the normal DNS. Paused while Tor is running, including in Tor tabs.',
              value: s.encryptedDns,
              onChanged: n.setEncryptedDns,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Strict encrypted DNS (fail closed)',
              subtitle: 'When on alongside encrypted DNS, name lookups never fall back to plain system DNS if the HTTPS resolver fails.',
              value: s.strictDns,
              onChanged: n.setStrictDns,
            ),
            const DividerLine(),
            ActionRow(
              title: 'DNS provider',
              subtitle:
                  '${_dnsLabel(s.encryptedDnsProvider)} — ${encryptedDnsNote(s.encryptedDnsProvider)}',
              onTap: () => pickEnumOption<EncryptedDnsProvider>(
                context,
                'DNS provider',
                EncryptedDnsProvider.values,
                s.encryptedDnsProvider,
                _dnsLabel,
                n.setEncryptedDnsProvider,
              ),
            ),
            if (s.encryptedDnsProvider == EncryptedDnsProvider.custom) ...[
              const DividerLine(),
              ActionRow(
                title: 'Custom DNS address',
                subtitle: s.customDnsUrl.isEmpty
                    ? 'Not set — Cloudflare is used until you add one. HTTPS only, e.g. https://dns.nextdns.io/your-id'
                    : s.customDnsUrl,
                onTap: () => _showCustomDnsDialog(context, n, s),
              ),
            ],
            const DividerLine(),
            ActionRow(
              title: 'Open Android Private DNS settings',
              subtitle: 'Oxide does not change DNS. Choose a Private DNS provider in Android settings.',
              onTap: () async {
                final r = await PlatformService.instance
                    .openPrivateDnsSettings();
                if (!context.mounted) return;
                if (r['ok'] != true) {
                  OxideToast.show(
                    context,
                    'Could not open Android DNS settings.',
                  );
                }
              },
            ),
          ],
        ),
        const GroupLabel('Domain lookup'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'Domain registration lookup (RDAP)',
              subtitle:
                  'Off by default. When on, tapping Look up in the site '
                  'sheet sends only the domain name to rdap.org and the '
                  'registry to show who registered it. Never runs in '
                  'Private or Tor tabs.',
              value: s.rdapWhoisEnabled,
              onChanged: n.setRdapWhoisEnabled,
            ),
          ],
        ),
        const GroupLabel('Identity Shield'),
        CardBlock(
          children: [
            ActionRow(
              title: 'Fake location & device identity',
              subtitle:
                  'Moved to Identity Shield, with phone model, screen, '
                  'language and battery mocking.',
              iconName: 'mask',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(builder: (_) => const _IdentityShieldSettings()),
              ),
            ),
          ],
        ),
        const GroupLabel('Onion Routing (Tor Network)'),
        CardBlock(
          children: [
            StatusRow(
              title: 'Tor Status',
              subtitle: torStatusNotes.isEmpty
                  ? null
                  : torStatusNotes.join(' '),
              iconName: 'onion_circuit',
              status: torStatusLabel,
            ),
            const DividerLine(),
            ActionRow(
              title: 'Tor Routing Mode',
              subtitle:
                  '${_torModeLabel(s.torActivation)} — Onion tabs route via Tor; Private tabs remain direct',
              onTap: () => pickEnumOption<TorActivation>(
                context,
                'Tor Routing Mode',
                TorActivation.values,
                s.torActivation,
                _torModeLabel,
                (v) {
                  n.setTorActivation(v);
                  _appliesOnReload(context, ref, 'Tor routing mode changed.');
                },
              ),
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Start Tor in Background on Launch',
              subtitle:
                  'Onion tabs open instantly, without waiting to connect. '
                  'Tor connects every time Oxide opens, even if you never '
                  'open an onion tab — your network can see Tor is being '
                  'used, and it uses some battery and data. Standard and '
                  'Private tabs still browse directly.',
              value: s.torPrewarmOnLaunch,
              onChanged: n.setTorPrewarmOnLaunch,
            ),
            const DividerLine(),
            ActionRow(
              title: 'Tor Bridge Configuration',
              subtitle: _bridgeLabel(s.torBridge),
              onTap: () => _pickBridgeMode(context, n, s),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Custom Bridge Lines',
              subtitle: _bridgeLinesSummary(s.torBridgeLines),
              onTap: () => _showBridgeLinesDialog(context, n, s),
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Auto-Redirect .onion Sites',
              value: s.autoRedirectOnion,
              onChanged: n.setAutoRedirectOnion,
            ),
            const DividerLine(),
            ActionRow(
              title: 'Circuit Reuse Limit',
              subtitle: s.torCircuitIdleTimeout,
              onTap: () => pickOption(
                context,
                'Circuit Idle Timeout',
                ['60 seconds', '5 minutes', 'Never'],
                s.torCircuitIdleTimeout,
                n.setTorCircuitIdleTimeout,
              ),
            ),
          ],
        ),
        const GroupLabel('Leak protection'),
        CardBlock(
          children: [
            ActionRow(
              title: 'Video-call IP leak protection',
              subtitle: s.webrtcPolicy,
              onTap: () => pickOption(
                context,
                'Video-call IP leak protection',
                ['Disable Non-Proxied UDP', 'Force Proxy Only', 'Default'],
                s.webrtcPolicy,
                n.setWebrtcPolicy,
              ),
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Block Screenshots & Recents Preview in Private Tabs',
              value: s.blockScreenshotsPrivate,
              onChanged: n.setBlockScreenshotsPrivate,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Global Privacy Control & Do-Not-Track',
              value: s.globalPrivacyControl,
              onChanged: n.setGlobalPrivacyControl,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Lite Mode (Data Saver)',
              subtitle:
                  'Blocks images and media to save data. Applies on reload.',
              value: s.liteMode,
              onChanged: n.setLiteMode,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Open the Original Page Instead of AMP',
              subtitle: 'Opens the publisher\'s own page instead of a stripped-down AMP copy',
              value: s.deAmpLinks,
              onChanged: n.setDeAmpLinks,
            ),
          ],
        ),
        const GroupLabel('Data'),
        CardBlock(
          children: [
            // Meter, local network log, TLS warnings and permission
            // auto-revoke live on one grouped page (no new top-level row).
            ActionRow(
              title: 'Network, security & permissions',
              subtitle: 'Data meter, network log, security warnings, permission expiry',
              iconName: 'gauge',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(builder: (_) => const NetworkInsightsScreen()),
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Clear Browsing Data',
              subtitle: 'History, cookies, cache, permissions, passwords',
              iconName: 'trash',
              onTap: () => _showClearDataDialog(context),
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Disk Cache for Standard Tabs',
              subtitle: 'Private and Tor tabs never use disk cache. Turning this off keeps standard tabs in memory only and clears the saved cache.',
              value: s.standardDiskCache,
              onChanged: n.setStandardDiskCache,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Auto-Clear Data on Exit',
              subtitle: 'Wipes web data and open tabs when Oxide closes. This is the same setting as Burn on Exit.',
              value: s.burnOnExit,
              onChanged: (v) => n.setBurnOnExit(v),
            ),
            // When the wipe runs after the app goes to the background. Coming back cancels it.
            if (s.burnOnExit) ...[
              const DividerLine(),
              // The delay lives in a plain global, not the settings provider,
              // so rebuild this row after the picker closes to show the new value.
              StatefulBuilder(
                builder: (rowContext, setRowState) => ActionRow(
                  title: 'Clear After',
                  subtitle: burnDelayLabel(burnDelayCache),
                  onTap: () async {
                    Future<bool>? delaySave;
                    await pickOption(
                      rowContext,
                      'Clear After',
                      burnDelayChoices.keys.toList(),
                      burnDelayLabel(burnDelayCache),
                      (picked) {
                        delaySave = setBurnDelayLabel(picked);
                      },
                    );
                    if (delaySave != null &&
                        !await delaySave! &&
                        rowContext.mounted) {
                      OxideToast.show(
                        rowContext,
                        'Could not save the clear-after delay.',
                      );
                    }
                    if (rowContext.mounted) setRowState(() {});
                  },
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  /// Tor Routing Mode: the names match the Standard | Private | Tor switcher.
  static String _torModeLabel(TorActivation v) {
    switch (v) {
      case TorActivation.torTabsOnly:
        return 'Tor Tabs Only (Default)';
      case TorActivation.allPrivateTabs:
        return 'All Private Tabs';
      case TorActivation.alwaysOn:
        return 'All Tabs';
    }
  }

  /// obfs4 and Snowflake need pluggable-transport binaries that this build does not ship.
  static String _bridgeLabel(TorBridge v) {
    switch (v) {
      case TorBridge.none:
        return 'None (Direct)';
      case TorBridge.obfs4:
        return 'obfs4 (unavailable)';
      case TorBridge.snowflake:
        return 'Snowflake (unavailable)';
      case TorBridge.custom:
        return 'Custom Bridge Lines';
    }
  }

  static String _bridgeLinesSummary(String text) {
    final count = BridgeLines.parse(text).lines.length;
    if (count == 0) return 'None added';
    return count == 1 ? '1 bridge line' : '$count bridge lines';
  }

  static void _pickBridgeMode(
    BuildContext context,
    SettingsNotifier n,
    SettingsState s,
  ) {
    pickOption(
      context,
      'Tor Bridge Configuration',
      [
        'None (Direct)',
        'Custom Bridge Lines',
        'obfs4 (unavailable)',
        'Snowflake (unavailable)',
      ],
      _bridgeLabel(s.torBridge),
      (picked) {
        switch (picked) {
          case 'None (Direct)':
            n.setTorBridge(TorBridge.none);
          case 'Custom Bridge Lines':
            if (BridgeLines.parse(s.torBridgeLines).isValid) {
              n.setTorBridge(TorBridge.custom);
            } else {
              _showBridgeLinesDialog(context, n, s);
            }
          default:
            OxideToast.show(
              context,
              '{0} is not available in this build. Use custom bridge lines instead.'
                  .trf([picked.split(' ').first]),
            );
        }
      },
    );
  }

  static void _showBridgeLinesDialog(
    BuildContext context,
    SettingsNotifier n,
    SettingsState s,
  ) {
    final ctrl = TextEditingController(text: s.torBridgeLines);
    List<String> errors = const [];
    // BridgeLines errors arrive as English composites ('Line 3: ...');
    // translate the known problem texts and re-wrap with the line number.
    String translateBridgeError(String e) {
      final m = RegExp(r'^Line (\d+): (.*)$', dotAll: true).firstMatch(e);
      if (m == null) return e.tr;
      return 'Line {0}: {1}'.trf([m.group(1), m.group(2)!.tr]);
    }

    final route = showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: OxideColors.borderSubtle),
          ),
          title: Text(
            'Custom bridge lines'.tr,
            style: OxideTypography.screenHeader,
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'One plain bridge per line, for example 192.0.2.10:443 FINGERPRINT. Bridges are applied before Tor connects. obfs4 and Snowflake are not available in this build.'
                    .tr,
                style: TextStyle(
                  color: OxideColors.textSecondary,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                minLines: 3,
                maxLines: 6,
                style: TextStyle(
                  color: OxideColors.textPrimary,
                  fontFamily: OxideTypography.ui,
                  fontSize: 13,
                ),
                decoration: dialogDeco('Bridge lines'),
              ),
              for (final e in errors)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    translateBridgeError(e),
                    style: TextStyle(
                      color: OxideColors.statusBurn,
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(
                'Cancel'.tr,
                style: TextStyle(color: OxideColors.textSecondary),
              ),
            ),
            TextButton(
              onPressed: () {
                final parsed = BridgeLines.parse(ctrl.text);
                if (parsed.errors.isNotEmpty) {
                  setD(() => errors = parsed.errors);
                  return;
                }
                n.setTorBridgeLines(parsed.lines.join('\n'));
                if (parsed.lines.isEmpty) {
                  if (s.torBridge == TorBridge.custom) {
                    n.setTorBridge(TorBridge.none);
                  }
                } else {
                  n.setTorBridge(TorBridge.custom);
                }
                Navigator.pop(ctx);
                OxideToast.show(
                  context,
                  parsed.lines.isEmpty
                      ? 'Bridge lines cleared.'
                      : 'Custom bridges on. Tor restarts to use them.',
                );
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
        ),
      ),
    );
    disposeWhenDone(route, [ctrl]);
  }
}

void _showClearDataDialog(BuildContext context) {
  final pageContext = context; // the dialog context is gone after Navigator.pop
  bool history = true;
  bool cookies = true;
  bool cache = true;
  bool permissions = false;
  bool passwords = false;
  ClearRange range = ClearRange.allTime; // All time is the old behaviour
  showDialog<void>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final limited = scopeLimitedToAllTime(range);
        // Picking a shorter range must not destroy the all-time-only
        // selections. They stay stored (scope() shows them off and disabled for
        // a limited range, and the Clear action below gates on the range), so
        // returning to All time restores exactly what the user had picked.
        void pickRange(ClearRange r) {
          setState(() => range = r);
        }

        Widget rangeChip(ClearRange r) {
          final selected = r == range;
          return GestureDetector(
            onTap: () => pickRange(r),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: selected
                    ? OxideColors.accentPrimary.withValues(alpha: 0.18)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: selected
                      ? OxideColors.accentPrimary
                      : OxideColors.borderSubtle,
                ),
              ),
              child: Text(
                r.label.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 13,
                  color: selected
                      ? OxideColors.accentPrimary
                      : OxideColors.textSecondary,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          );
        }

        CheckboxListTile scope(
          bool value,
          String title,
          ValueChanged<bool> onChanged, {
          bool allTimeOnly = false,
        }) {
          final off = allTimeOnly && limited;
          return CheckboxListTile(
            value: off ? false : value,
            onChanged: off
                ? null
                : (v) => setState(() => onChanged(v ?? false)),
            title: Text(
              title.tr,
              style: TextStyle(
                color: off
                    ? OxideColors.textSecondary
                    : OxideColors.textPrimary,
              ),
            ),
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: OxideColors.accentPrimary,
          );
        }

        return AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: OxideColors.borderSubtle),
          ),
          title: Text(
            'Clear browsing data'.tr,
            style: OxideTypography.screenHeader,
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Time range'.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 12,
                    color: OxideColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [for (final r in ClearRange.values) rangeChip(r)],
                ),
                const SizedBox(height: 8),
                scope(history, 'Browsing History', (v) => history = v),
                scope(
                  cookies,
                  'Cookies & Site Data',
                  (v) => cookies = v,
                  allTimeOnly: true,
                ),
                scope(
                  cache,
                  'Cached Images & Files',
                  (v) => cache = v,
                  allTimeOnly: true,
                ),
                scope(
                  permissions,
                  'Site Permissions',
                  (v) => permissions = v,
                  allTimeOnly: true,
                ),
                scope(
                  passwords,
                  'Saved Passwords',
                  (v) => passwords = v,
                  allTimeOnly: true,
                ),
                if (limited)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, left: 4, right: 4),
                    child: Text(
                      'Cookies, cache, site permissions and saved passwords are only cleared for All time.'
                          .tr,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 12,
                        height: 1.4,
                        color: OxideColors.textSecondary,
                      ),
                    ),
                  ),
              ],
            ),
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
              onPressed: () async {
                // Read the container before any await, so no BuildContext is used across a gap.
                final container = ProviderScope.containerOf(pageContext);
                final chosen = range;
                final since = chosen.since(DateTime.now());
                // All-time-only choices never run for a limited range, even though
                // their (preserved) checkboxes may still be on underneath.
                final allTime = !scopeLimitedToAllTime(chosen);
                final clearCookies = allTime && cookies;
                final clearCache = allTime && cache;
                final clearPermissions = allTime && permissions;
                final clearPasswords = allTime && passwords;
                Navigator.pop(context);
                final failed = <String>[];
                // Saved passwords need a biometric confirmation before anything is deleted.
                var passwordsConfirmed = true;
                if (clearPasswords) {
                  final gate = await PlatformService.instance
                      .vaultConfirmClear();
                  passwordsConfirmed = gate['ok'] == true;
                  if (!passwordsConfirmed) {
                    failed.add(
                      gate['reason'] == 'biometrics_unavailable'
                          ? 'saved passwords (set up a fingerprint or face lock first)'
                                .tr
                          : 'saved passwords (not confirmed)'.tr,
                    );
                  }
                }
                if (history) {
                  // Only report history cleared when it persisted.
                  if (!await DataStore.clearHistory(since: since)) {
                    failed.add('history'.tr);
                  }
                  container
                      .read(browserProvider.notifier)
                      .forgetClosedTabs(since: since); // 11.2
                  container
                      .read(browserProvider.notifier)
                      .forgetSavedGroupTabs(since: since); // 13.1
                }
                if (clearCookies || clearCache) {
                  final res = await PlatformService.instance.clearBrowsingData({
                    'cookies': clearCookies,
                    'cache': clearCache,
                    'siteData': clearCookies,
                  });
                  if (res['ok'] != true) failed.add('browsing data'.tr);
                }
                if (clearCache && !history) {
                  // Site icons are cached images too. Clearing history
                  // already clears them; clearing only the cache must too.
                  if (!await FaviconStore.clear()) {
                    failed.add('cache'.tr);
                  }
                }
                if (clearPermissions) {
                  // Site permission overrides are stored in settings; the native policy follows the push.
                  container
                      .read(settingsProvider.notifier)
                      .setSiteOverridesJson('{}');
                }
                if (clearPasswords && passwordsConfirmed) {
                  final vaultErr = await VaultStore.instance.clearAll();
                  if (vaultErr != null) failed.add('saved passwords'.tr);
                }
                final cleared = <String>[
                  if (history) 'history'.tr,
                  if (clearCookies) 'cookies & site data'.tr,
                  if (clearCache) 'cache'.tr,
                  if (clearPermissions) 'site permissions'.tr,
                  if (clearPasswords && passwordsConfirmed)
                    'saved passwords'.tr,
                ];
                final what = cleared.isEmpty
                    ? 'nothing selected'.tr
                    : cleared.join(', ');
                final text = failed.isEmpty
                    ? 'Cleared ({0}), {1}.'.trf([
                        what,
                        chosen.label.toLowerCase().tr,
                      ])
                    : 'Partial clear, could not clear: {0}.'.trf([
                        failed.join(', '),
                      ]);
                if (pageContext.mounted) OxideToast.show(pageContext, text);
              },
              child: Text(
                'Clear data'.tr,
                style: TextStyle(
                  color: OxideColors.statusBurn,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// Identity Shield
// ---------------------------------------------------------------------------
/// Mock everything a site can read about the phone — device model,
/// screen, language, fonts, drawing, graphics, battery, extensions —
/// except cookies, IP address, network details and mouse movement.
/// Fake location lives here too.
class _IdentityShieldSettings extends ConsumerWidget {
  const _IdentityShieldSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    final preset = identityPresetFromName(s.identityPreset);
    final device = identityDeviceById(s.identityDeviceId);
    final language = identityLanguageByCode(s.identityLanguage);
    final screenLabel = s.identityScreenWidth > 0
        ? 'Custom · ${s.identityScreenWidth} × ${s.identityScreenHeight}'
              '${s.identityScreenDpr > 0 ? ' · ${s.identityScreenDpr}×' : ''}'
        : '${device.label} · ${device.screenWidth} × ${device.screenHeight}';

    ToggleRow toggle(
      String title,
      String? subtitle,
      bool value,
      ValueChanged<bool> set,
    ) => ToggleRow(
      title: title,
      subtitle: subtitle,
      value: value,
      onChanged: (v) {
        set(v);
        _appliesOnReload(context, ref, '{0} changed.'.trf([title.tr]));
      },
    );

    return SubScreen(
      title: 'Identity Shield',
      subtitle:
          'Sites see a chosen phone instead of yours. Cookies, your IP '
          'address, network details and mouse movement are never mocked.',
      children: [
        CardBlock(
          children: [
            ToggleRow(
              title: 'Identity Shield',
              subtitle: 'Mock the device details below',
              value: s.antiFingerprinting,
              onChanged: (v) {
                n.setAntiFingerprinting(v);
                _appliesOnReload(
                  context,
                  ref,
                  'Identity Shield {0}.'.trf([(v ? 'on' : 'off').tr]),
                );
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  OxideSegmentedPill<IdentityPreset>(
                    values: IdentityPreset.values,
                    labelOf: identityPresetLabel,
                    value: preset,
                    onChanged: (v) {
                      n.setIdentityPreset(v);
                      _appliesOnReload(
                        context,
                        ref,
                        'Identity Shield {0}.'.trf([identityPresetLabel(v).tr]),
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  Text(switch (preset) {
                    IdentityPreset.balanced =>
                      'Balanced mocks the phone, screen, drawing, '
                          'graphics, fonts and battery. Language and '
                          'time stay yours.',
                    IdentityPreset.maximum =>
                      'Maximum mocks everything Oxide can, including '
                          'language, UTC time and motion sensors. Some '
                          'sites may look or behave differently.',
                    IdentityPreset.custom =>
                      'Custom follows the switches below. Changing '
                          'any switch makes the preset Custom.',
                  }, style: OxideTypography.settingSubtitle),
                ],
              ),
            ),
          ],
        ),
        const GroupLabel('Phone identity'),
        CardBlock(
          children: [
            toggle(
              'Device model',
              'Sites see the chosen phone, not yours',
              s.fpDeviceModel,
              n.setFpDeviceModel,
            ),
            const DividerLine(),
            ActionRow(
              title: 'Phone model',
              subtitle: device.label,
              iconName: 'mask',
              onTap: () async {
                final picked = await _pickIdentityOption<IdentityDevice>(
                  context,
                  title: 'Phone model',
                  options: kIdentityDevices,
                  labelOf: (d) => d.label,
                  subtitleOf: (d) => 'Android {0} · {1} × {2}'.trf([
                    d.androidVersion,
                    d.screenWidth,
                    d.screenHeight,
                  ]),
                  selected: device,
                );
                if (picked != null && context.mounted) {
                  n.setIdentityDevice(picked.id);
                  _appliesOnReload(context, ref, 'Phone model changed.');
                }
              },
            ),
            const DividerLine(),
            ActionRow(
              title: 'Browser identity',
              subtitle: s.identityUaStyle == 'chrome'
                  ? 'Chrome style · names the model'
                  : 'Firefox style · Android version only, model hidden',
              onTap: () => pickEnumOption<String>(
                context,
                'Browser identity',
                const ['firefox', 'chrome'],
                s.identityUaStyle,
                (v) => v == 'chrome'
                    ? 'Chrome style (names the model)'
                    : 'Firefox style (model hidden)',
                (v) {
                  n.setIdentityUaStyle(v);
                  _appliesOnReload(context, ref, 'Browser identity changed.');
                },
              ),
            ),
            const DividerLine(),
            toggle(
              'Screen size',
              'Reported screen matches the chosen phone',
              s.fpScreen,
              n.setFpScreen,
            ),
            const DividerLine(),
            ActionRow(
              title: 'Custom screen',
              subtitle: screenLabel,
              onTap: () => _showCustomScreenDialog(context, ref, s),
            ),
            const DividerLine(),
            toggle(
              'Language',
              'Sites see the chosen language',
              s.fpLanguage,
              n.setFpLanguage,
            ),
            const DividerLine(),
            ActionRow(
              title: 'Language',
              subtitle: language.label,
              onTap: () async {
                final picked = await _pickIdentityOption<IdentityLanguage>(
                  context,
                  title: 'Language',
                  options: kIdentityLanguages,
                  labelOf: (l) => l.label,
                  subtitleOf: (l) => l.code,
                  selected: language,
                );
                if (picked != null && context.mounted) {
                  n.setIdentityLanguage(picked.code);
                  _appliesOnReload(context, ref, 'Language changed.');
                }
              },
            ),
          ],
        ),
        const GroupLabel('Mocked details'),
        CardBlock(
          children: [
            toggle(
              'Screen drawing',
              'Canvas reads get quiet noise',
              s.fpCanvasNoise,
              n.setFpCanvasNoise,
            ),
            const DividerLine(),
            toggle(
              'Graphics card',
              'Matches the chosen phone',
              s.fpWebglSpoof,
              n.setFpWebglSpoof,
            ),
            const DividerLine(),
            toggle('Audio details', null, s.fpAudioNoise, n.setFpAudioNoise),
            const DividerLine(),
            toggle(
              'Font list',
              'Installed fonts stay hidden',
              s.fpFontProtection,
              n.setFpFontProtection,
            ),
            const DividerLine(),
            toggle(
              'Processor & memory',
              'Matches the chosen phone',
              s.fpHardwareNormalize,
              n.setFpHardwareNormalize,
            ),
            const DividerLine(),
            toggle(
              'Browser details',
              'Platform, plugins and touch points',
              s.fpNavigator,
              n.setFpNavigator,
            ),
            const DividerLine(),
            toggle(
              'Battery',
              'Already hidden by the browser engine; '
                  'Chrome-style identity shows plugged in and full',
              s.fpBattery,
              n.setFpBattery,
            ),
            const DividerLine(),
            toggle(
              'Hide extensions',
              'Sites cannot list or name your extensions. '
                  'What an extension draws on the page can still be noticed.',
              s.fpHideExtensions,
              n.setFpHideExtensions,
            ),
            const DividerLine(),
            toggle(
              'Camera & microphone list',
              'One generic camera, microphone and speaker',
              s.fpMediaDevices,
              n.setFpMediaDevices,
            ),
            const DividerLine(),
            toggle(
              'Speech voices',
              'One generic voice',
              s.fpSpeechVoices,
              n.setFpSpeechVoices,
            ),
            const DividerLine(),
            toggle(
              'Show timezone as UTC',
              'Always on in Onion tabs',
              s.fpTimezoneUtc,
              n.setFpTimezoneUtc,
            ),
          ],
        ),
        const GroupLabel('Fake location & sensors'),
        CardBlock(
          children: [
            SelectRow<LocationMode>(
              title: 'Block location',
              subtitle: 'Location requests are refused without a prompt.',
              value: LocationMode.blockAll,
              groupValue: s.locationMode,
              onChanged: n.setLocationMode,
            ),
            const DividerLine(),
            SelectRow<LocationMode>(
              title: 'Ask every time',
              subtitle: 'Each site asks, as usual. Saved choices still apply.',
              value: LocationMode.askEveryTime,
              groupValue: s.locationMode,
              onChanged: n.setLocationMode,
            ),
            const DividerLine(),
            SelectRow<LocationMode>(
              title: 'Fake location',
              subtitle:
                  'Sites receive a chosen place. The phone GPS is never used.',
              value: LocationMode.mock,
              groupValue: s.locationMode,
              onChanged: n.setLocationMode,
            ),
            if (s.locationMode == LocationMode.mock) ...[
              const DividerLine(),
              ActionRow(
                title: 'Fake location',
                subtitle: _mockSummary(s),
                iconName: 'map_pin',
                onTap: () => Navigator.of(context).push(
                  OxidePageRoute(builder: (_) => const _MockLocationSettings()),
                ),
              ),
            ],
            const DividerLine(),
            ToggleRow(
              title: 'Block motion & orientation sensors',
              subtitle:
                  'Stops websites reading tilt and motion. Tilt controls '
                  'on websites will stop working.',
              value: s.blockMotionSensors,
              onChanged: n.setBlockMotionSensors,
            ),
          ],
        ),
        const GroupLabel('Check'),
        CardBlock(
          children: [
            ActionRow(
              title: 'Identity Self-Test',
              subtitle: 'See what a website can detect, on this device',
              iconName: 'fingerprint',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute(
                  builder: (_) => const FingerprintSelfTestScreen(),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Searchable picker for phone models and languages. Keyboard-aware:
/// the list shrinks and scrolls, actions stay pinned.
Future<T?> _pickIdentityOption<T>(
  BuildContext context, {
  required String title,
  required List<T> options,
  required String Function(T) labelOf,
  required String Function(T) subtitleOf,
  required T selected,
}) {
  final search = TextEditingController();
  return showDialog<T>(
    context: context,
    builder: (dialogContext) {
      var query = '';
      return StatefulBuilder(
        builder: (context, setState) {
          final keyboard = MediaQuery.viewInsetsOf(context).bottom;
          final screenHeight = MediaQuery.sizeOf(context).height;
          final filtered = options
              .where(
                (o) =>
                    query.isEmpty ||
                    labelOf(o).toLowerCase().contains(query) ||
                    subtitleOf(o).toLowerCase().contains(query),
              )
              .toList();
          return AlertDialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 24,
            ),
            title: Text(title.tr),
            content: SizedBox(
              width: double.maxFinite,
              height: (screenHeight - keyboard - 230).clamp(200.0, 520.0),
              child: Column(
                children: [
                  TextField(
                    controller: search,
                    autofocus: false,
                    decoration: dialogDeco('Search').copyWith(
                      prefixIcon: Padding(
                        padding: const EdgeInsets.all(12),
                        child: OxideIcon(
                          'search',
                          size: 18,
                          color: OxideColors.textSecondary,
                        ),
                      ),
                    ),
                    onChanged: (v) =>
                        setState(() => query = v.trim().toLowerCase()),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: filtered.isEmpty
                        ? Center(child: Text('Nothing matches.'.tr))
                        : ListView.builder(
                            itemCount: filtered.length,
                            itemBuilder: (context, i) {
                              final option = filtered[i];
                              return ListTile(
                                title: Text(labelOf(option).tr),
                                subtitle: Text(subtitleOf(option).tr),
                                trailing: option == selected
                                    ? OxideIcon(
                                        'check',
                                        size: 18,
                                        color: OxideColors.accentPrimary,
                                      )
                                    : null,
                                onTap: () =>
                                    Navigator.of(dialogContext).pop(option),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text('Cancel'.tr),
              ),
            ],
          );
        },
      );
    },
  ).whenComplete(search.dispose);
}

/// Custom screen size in CSS pixels. Empty or zero means the chosen
/// phone's screen.
Future<void> _showCustomScreenDialog(
  BuildContext context,
  WidgetRef ref,
  SettingsState s,
) async {
  final device = identityDeviceById(s.identityDeviceId);
  final width = TextEditingController(
    text: s.identityScreenWidth > 0 ? '${s.identityScreenWidth}' : '',
  );
  final height = TextEditingController(
    text: s.identityScreenHeight > 0 ? '${s.identityScreenHeight}' : '',
  );
  final dpr = TextEditingController(
    text: s.identityScreenDpr > 0 ? '${s.identityScreenDpr}' : '',
  );
  final n = ref.read(settingsProvider.notifier);
  await showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final keyboard = MediaQuery.viewInsetsOf(dialogContext).bottom;
      return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        title: Text('Custom screen'.tr),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (keyboard == 0)
                  Text(
                    'Leave a field empty to use the {0} screen ({1} × {2}, {3}×). Pages still lay out for your real phone; only the reported size changes.'
                        .trf([
                          device.label,
                          device.screenWidth,
                          device.screenHeight,
                          device.devicePixelRatio,
                        ]),
                    style: OxideTypography.settingSubtitle,
                  ),
                const SizedBox(height: 12),
                TextField(
                  controller: width,
                  keyboardType: TextInputType.number,
                  decoration: dialogDeco('Width'),
                ),
                TextField(
                  controller: height,
                  keyboardType: TextInputType.number,
                  decoration: dialogDeco('Height'),
                ),
                TextField(
                  controller: dpr,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: dialogDeco('Pixel ratio'),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              n.setIdentityScreen(width: 0, height: 0, dpr: 0);
              Navigator.of(dialogContext).pop();
              _appliesOnReload(context, ref, 'Screen size changed.');
            },
            child: Text('Use phone screen'.tr),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text('Cancel'.tr),
          ),
          FilledButton(
            onPressed: () {
              n.setIdentityScreen(
                width: int.tryParse(width.text.trim()) ?? 0,
                height: int.tryParse(height.text.trim()) ?? 0,
                dpr: double.tryParse(dpr.text.trim()) ?? 0,
              );
              Navigator.of(dialogContext).pop();
              _appliesOnReload(context, ref, 'Screen size changed.');
            },
            child: Text('Save'.tr),
          ),
        ],
      );
    },
  );
  width.dispose();
  height.dispose();
  dpr.dispose();
}

// ---------------------------------------------------------------------------
// Burn Session on Exit detail
// ---------------------------------------------------------------------------
/// Up to five named containers. Each keeps its own cookies and logins.
/// Colour, icon, live stats and auto-assign sites. The sheets are in container_sheets.dart.
class _ContainerSettings extends ConsumerWidget {
  const _ContainerSettings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final tabs = ref.watch(browserProvider).tabs;
    return SubScreen(
      title: 'Containers',
      subtitle: 'Up to five named groups of standard tabs',
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: OxideGlass.cardDecoration(context, radius: 14),
          child: Text(
            'Each container keeps its own cookies, logins and saved site data. You can be signed in to two accounts '
            'of the same site at once, one per container. Pick a container with the + button. '
            'Private and onion tabs never join a container.',
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              height: 1.5,
              color: OxideColors.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 14),
        const GroupLabel('Containers'),
        CardBlock(
          children: [
            for (int slot = 0; slot < kContainerSlots; slot++) ...[
              if (slot > 0) const DividerLine(),
              ContainerRow(
                slot: slot,
                name: s.containerNames[slot],
                colorKey: s.containerColors[slot],
                iconKey: s.containerIcons[slot],
                openTabs: countOpenContainerTabs(tabs, slot),
                onTap: () {
                  if (s.containerNames[slot].isEmpty) {
                    editContainerFlow(context, ref, slot);
                  } else {
                    manageContainerFlow(context, ref, slot);
                  }
                },
              ),
            ],
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Site settings
// ---------------------------------------------------------------------------
/// The Site settings page on its own. The Shield popover's Site Settings button opens it.
/// Tor bridge settings, opened from the Tor Connecting card. Same page as Privacy & Security,
/// where Tor Bridge Configuration lives.
class TorBridgeSettingsPage extends StatelessWidget {
  const TorBridgeSettingsPage({super.key});
  @override
  Widget build(BuildContext context) => const _PrivacySecuritySettings();
}

class SiteSettingsPage extends StatelessWidget {
  const SiteSettingsPage({super.key});
  @override
  Widget build(BuildContext context) => const _SiteSettings();
}

class _SiteSettings extends ConsumerWidget {
  const _SiteSettings();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    // Live count of hosts with a custom override (parseOverrides drops invalid entries, so this matches what applies).
    final overrideCount = SitePolicySnapshot.parseOverrides(s.siteOverridesJson)
        .length;
    final locationLabel = SitePolicySnapshot.siteLocationForMode(
      s.locationMode,
    );
    return SubScreen(
      title: 'Site settings',
      children: [
        CardBlock(
          children: [
            ActionRow(
              title:
                  'All Sites ($overrideCount ${overrideCount == 1 ? 'override' : 'overrides'})',
              subtitle: 'Per-domain storage usage & permission overrides',
              iconName: 'globe',
              onTap: () => Navigator.of(
                context,
              ).push(OxidePageRoute(builder: (_) => const _AllSitesSettings())),
            ),
          ],
        ),
        // Protection rows: an active switch means protection is on.
        const GroupLabel('Permissions'),
        CardBlock(
          children: [
            ActionRow(
              title: 'Location',
              subtitle: locationLabel,
              iconName: 'map_pin',
              onTap: () => pickOption(
                context,
                'Location',
                SitePolicySnapshot.kSiteLocationOptions,
                locationLabel,
                n.setSiteLocation,
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Camera',
              subtitle: s.siteCamera,
              iconName: 'camera',
              onTap: () => pickOption(
                context,
                'Camera',
                ['Ask first', 'Blocked'],
                s.siteCamera,
                n.setSiteCamera,
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Microphone',
              subtitle: s.siteMic,
              iconName: 'mic',
              onTap: () => pickOption(
                context,
                'Microphone',
                ['Ask first', 'Blocked'],
                s.siteMic,
                n.setSiteMic,
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Notifications',
              subtitle: s.siteNotifications,
              iconName: 'bell',
              onTap: () => pickOption(
                context,
                'Notifications',
                ['Blocked', 'Ask first', 'Allowed'],
                s.siteNotifications,
                n.setSiteNotifications,
              ),
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Block Clipboard Reading',
              subtitle: 'Blocks reads from the page. Writes still work.',
              iconName: 'clipboard',
              value: s.siteClipboardBlocked,
              onChanged: n.setSiteClipboardBlocked,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Block Hardware & Motion Sensors',
              subtitle:
                  'Blocks motion events and the USB, Bluetooth and NFC APIs.',
              iconName: 'radio',
              value: s.siteSensorsBlocked,
              onChanged: n.setSiteSensorsBlocked,
            ),
          ],
        ),
        const GroupLabel('Content & Media'),
        CardBlock(
          children: [
            // The stored value is "JavaScript allowed". The row shows the opposite, so the switch means Block JavaScript.
            ToggleRow(
              title: 'Block JavaScript',
              subtitle:
                  'Global default. Per-site overrides are under All Sites.',
              iconName: 'code',
              value: !s.siteJavaScript,
              onChanged: (v) => n.setSiteJavaScript(!v),
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Block Pop-ups',
              subtitle: 'Allowed pop-ups open as new tabs with the same private/Tor isolation.',
              iconName: 'app_window',
              value: s.sitePopupsBlocked,
              onChanged: n.setSitePopupsBlocked,
            ),
            const DividerLine(),
            ActionRow(
              title: 'Autoplay Media',
              subtitle: s.siteAutoplay,
              iconName: 'circle_play',
              onTap: () => pickOption(
                context,
                'Autoplay Media',
                ['Blocked', 'Allowed'],
                s.siteAutoplay,
                n.setSiteAutoplay,
              ),
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Background Play',
              subtitle: 'A standard tab\'s playing video keeps its audio going with notification and lock-screen controls when you leave Oxide or lock the screen. Private and Tor tabs never play in the background.',
              iconName: 'circle_play',
              value: s.backgroundPlay,
              onChanged: n.setBackgroundPlay,
            ),
            const DividerLine(),
            // Real Widevine state in the subtitle; sheet has the choice
            // (Ask first / Blocked / Allowed) and the honest limits.
            const DrmSettingsRow(),
            const DividerLine(),
            ActionRow(
              title: 'Desktop Site (Default)',
              subtitle:
                  'New tabs open as ${s.siteDesktopDefault}. The menu switch still works per tab.',
              iconName: 'desktop',
              onTap: () => pickOption(
                context,
                'Desktop Site (Default)',
                ['Mobile', 'Desktop'],
                s.siteDesktopDefault,
                n.setSiteDesktopDefault,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Site settings: All Sites
// ---------------------------------------------------------------------------

/// Filter-list URL check for the Add dialog. Must match FilterDownloader.validateUrl on the native side.
String? _validateListUrl(String url) {
  if (!url.startsWith('https://')) return 'Only https:// lists are allowed.';
  if (url.length > 2048) return 'The URL is too long.';
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return 'That URL is not valid.';
  // Mirror the native checks here so a list native will refuse is
  // rejected at entry, not silently stored and failed at Force Update.
  if (uri.userInfo.isNotEmpty) return 'URLs with a user name are not allowed.';
  if (uri.hasPort && uri.port != 443) {
    return 'Only the standard https port is allowed.';
  }
  var host = uri.host.toLowerCase();
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  final localSuffix =
      host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local') ||
      host.endsWith('.home.arpa') ||
      host.endsWith('.internal');
  // Single-label names are intranet hosts, never public list hosts. (Native
  // also refuses private IP literals; those still fail at download time.)
  if (localSuffix || (!host.contains('.') && !host.contains(':'))) {
    return 'Local or private network URLs are not allowed.';
  }
  return null;
}

void _addCustomFilterList(BuildContext context, WidgetRef ref) {
  final ctrl = TextEditingController();
  String? error;
  final route = showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: OxideColors.borderSubtle),
        ),
        title: Text('Add filter list'.tr, style: OxideTypography.screenHeader),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: TextInputType.url,
              style: TextStyle(color: OxideColors.textPrimary),
              decoration: dialogDeco('https://example.com/list.txt'),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  error!.tr,
                  style: TextStyle(color: OxideColors.statusBurn, fontSize: 12),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'Cancel'.tr,
              style: TextStyle(color: OxideColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () {
              final url = ctrl.text.trim();
              final err = _validateListUrl(url);
              if (err != null) {
                setD(() => error = err);
                return;
              }
              final current = customFilterUrls(ref.read(settingsProvider));
              if (!current.contains(url)) {
                ref
                    .read(settingsProvider.notifier)
                    .setCustomFilterUrls([...current, url].join('\n'));
              }
              Navigator.pop(ctx);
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
      ),
    ),
  );
  disposeWhenDone(route, [ctrl]);
}

/// Removing a custom list needs a confirmation — a stray tap while
/// scrolling must not silently drop it (re-adding means pasting the URL again
/// and a Force Update to re-download it).
Future<void> _removeCustomFilterList(
  BuildContext context,
  WidgetRef ref,
  String url,
) async {
  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: OxideColors.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: OxideColors.borderSubtle),
      ),
      title: Text(
        'Remove filter list?'.tr,
        style: OxideTypography.screenHeader,
      ),
      content: Text(
        '{0}\n\nIts rules stop applying. You can add it again later, then tap Force Update to download it.'
            .trf([url]),
        style: TextStyle(
          color: OxideColors.textSecondary,
          fontSize: 13,
          height: 1.45,
          fontFamily: OxideTypography.ui,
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
            'Remove'.tr,
            style: TextStyle(
              color: OxideColors.statusBurn,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
  if (go != true) return;
  // Re-read after the dialog, so a list added/removed meanwhile is not clobbered.
  final current = customFilterUrls(ref.read(settingsProvider));
  ref
      .read(settingsProvider.notifier)
      .setCustomFilterUrls(current.where((u) => u != url).join('\n'));
}

/// Manual, user-triggered download only.
Future<void> _forceUpdateLists(BuildContext context, WidgetRef ref) async {
  final items = filterDownloadItems(ref.read(settingsProvider));
  if (items.isEmpty) {
    OxideToast.show(context, 'No lists are enabled.');
    return;
  }
  OxideToast.show(
    context,
    'Updating ${items.length} list${items.length == 1 ? '' : 's'}...',
  );
  final r = await PlatformService.instance.downloadFilterLists(items);
  if (r['ok'] == true) {
    await FilterListMeta.recordRun(
      rulesLoaded: (r['rulesLoaded'] as num?)?.toInt() ?? 0,
    );
  }
  if (!context.mounted) return;
  if (r['ok'] != true) {
    OxideToast.show(context, 'Could not update the lists.');
    return;
  }
  final results = (r['results'] as List? ?? const []).whereType<Map>().toList();
  if (results.any((e) => e['cancelled'] == true)) {
    final done = results.where((e) => e['ok'] == true).length;
    OxideToast.show(
      context,
      'Update cancelled. $done '
      '${done == 1 ? 'list was' : 'lists were'} updated; '
      'the rest kept their previous lists.',
    );
    return;
  }
  final failed = results.where((e) => e['ok'] != true).toList();
  final okCount = results.length - failed.length;
  final msg = failed.isEmpty
      ? 'Updated $okCount lists. ${r['rulesLoaded']} rules loaded.'
      : 'Updated $okCount of ${results.length} lists. The rest could not be reached — check your connection and try again.';
  OxideToast.show(context, msg);
}

String _overrideSummary(Map<String, String> perms) =>
    perms.entries.map((e) => '${e.key}: ${e.value}').join(', ');

class _AllSitesSettings extends ConsumerStatefulWidget {
  const _AllSitesSettings();
  @override
  ConsumerState<_AllSitesSettings> createState() => _AllSitesSettingsState();
}

class _AllSitesSettingsState extends ConsumerState<_AllSitesSettings> {
  Future<void> _addSite() async {
    final host = await showDialog<String>(
      context: context,
      builder: (_) => const AddSiteDialog(),
    );
    if (host == null || !mounted) return;
    Navigator.of(context)
        .push(OxidePageRoute(builder: (_) => _SiteOverrideEditor(host: host)));
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final overrides = SitePolicySnapshot.parseOverrides(s.siteOverridesJson);
    final hosts = overrides.keys.toList()..sort();
    return SubScreen(
      title: 'All Sites',
      children: [
        const GroupLabel('Per-site permission overrides'),
        CardBlock(
          children: [
            ActionRow(
              title: '+ Add site',
              subtitle: 'Override permissions for one host',
              iconName: 'plus',
              onTap: _addSite,
            ),
            for (final h in hosts) ...[
              const DividerLine(),
              ActionRow(
                title: h,
                subtitle: _overrideSummary(overrides[h]!),
                iconName: 'globe',
                onTap: () => Navigator.of(context).push(
                  OxidePageRoute(builder: (_) => _SiteOverrideEditor(host: h)),
                ),
              ),
            ],
          ],
        ),
        if (hosts.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              'No overrides yet. Every site uses the global Site settings.'.tr,
              style: TextStyle(color: OxideColors.textSecondary, fontSize: 12),
            ),
          ),
      ],
    );
  }
}

/// Per-host permission overrides. "Use global" removes the override for that permission.
class _SiteOverrideEditor extends ConsumerWidget {
  const _SiteOverrideEditor({required this.host});
  final String host;

  static const _rows = <MapEntry<String, String>>[
    MapEntry('location', 'Location'),
    MapEntry('camera', 'Camera'),
    MapEntry('mic', 'Microphone'),
    MapEntry('drm', 'Protected content (DRM)'),
    MapEntry('autoplay', 'Autoplay media'),
    MapEntry('javascript', 'JavaScript'),
    MapEntry('clipboard', 'Clipboard read'),
    MapEntry('sensors', 'Motion sensors / USB / Bluetooth / NFC'),
  ];

  static String _label(String? v) => switch (v) {
    'allow' => 'Allow',
    'block' => 'Block',
    'ask' => 'Ask first',
    _ => 'Use global',
  };

  void _save(WidgetRef ref, Map<String, Map<String, String>> all) {
    ref
        .read(settingsProvider.notifier)
        .setSiteOverridesJson(SitePolicySnapshot.encodeOverrides(all));
  }

  void _set(
    WidgetRef ref,
    Map<String, Map<String, String>> all,
    String key,
    String label,
  ) {
    final value = switch (label) {
      'Allow' => 'allow',
      'Block' => 'block',
      'Ask first' => 'ask',
      _ => null,
    };
    final perms = Map<String, String>.from(
      all[host] ?? const <String, String>{},
    );
    if (value == null) {
      perms.remove(key);
    } else {
      perms[key] = value;
    }
    if (perms.isEmpty) {
      all.remove(host);
    } else {
      all[host] = perms;
    }
    _save(ref, all);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final all = SitePolicySnapshot.parseOverrides(s.siteOverridesJson);
    final perms = all[host] ?? const <String, String>{};
    return SubScreen(
      title: host,
      children: [
        const GroupLabel('Overrides for this site'),
        CardBlock(
          children: [
            for (int i = 0; i < _rows.length; i++) ...[
              if (i > 0) const DividerLine(),
              Builder(
                builder: (context) {
                  final key = _rows[i].key;
                  final title = _rows[i].value;
                  final options = <String>[
                    'Use global',
                    'Allow',
                    'Block',
                    if (SitePolicySnapshot.askable.contains(key)) 'Ask first',
                  ];
                  final current = _label(perms[key]);
                  return ActionRow(
                    title: title,
                    subtitle: current,
                    onTap: () => pickOption(
                      context,
                      title,
                      options,
                      current,
                      (v) => _set(ref, all, key, v),
                    ),
                  );
                },
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),
        CardBlock(
          children: [
            ActionRow(
              title: 'Remove all overrides for this site',
              onTap: () {
                all.remove(host);
                _save(ref, all);
                Navigator.pop(context);
              },
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Downloads: the settings live in download_settings_screen.dart.
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// Accessibility
// ---------------------------------------------------------------------------
class _AccessibilitySettings extends ConsumerWidget {
  const _AccessibilitySettings();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    // Three grouped cards. The preview and the slider share textScale (fontSizeFactor).
    return SubScreen(
      title: 'Accessibility',
      children: [
        const GroupLabel('Text & Reading'),
        CardBlock(
          children: [
            SampleTextPreview(scale: s.textScale),
            PageTextSizeControl(
              title: 'Default Webpage Text Size',
              value: s.textScale,
              onChanged: n.setTextScale,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Automatic Font Size Boost',
              subtitle: 'Enlarges small text on desktop-formatted pages',
              value: s.fontInflation,
              onChanged: n.setFontInflation,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Show Reader View Button on Articles',
              subtitle: 'Reader Mode icon in the address bar on articles',
              value: s.showReaderButton,
              onChanged: n.setShowReaderButton,
            ),
          ],
        ),
        const GroupLabel('Visual & Motion'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'Reduce Motion',
              subtitle: 'Asks sites for less motion and simplifies transitions',
              value: s.reduceMotion,
              onChanged: n.setReduceMotion,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'High-Contrast Focus Rings',
              subtitle: 'Outlines the item with keyboard or D-pad focus',
              value: s.highContrastFocus,
              onChanged: n.setHighContrastFocus,
            ),
          ],
        ),
        const GroupLabel('Zoom & Navigation'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'Force Enable Zoom',
              subtitle:
                  'Pinch and double-tap zoom even when a site disables it',
              value: s.forceEnableZoom,
              onChanged: n.setForceEnableZoom,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Always Show Page Scrollbars',
              subtitle: 'Asks web pages to keep scrollbars visible',
              value: s.pageScrollbars,
              onChanged: n.setPageScrollbars,
            ),
            const DividerLine(),
            ToggleRow(
              title: 'Simplified Tab List',
              subtitle: 'Large-text, high-contrast list in the Tab Switcher',
              value: s.simplifiedTabList,
              onChanged: n.setSimplifiedTabList,
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 4. About
// ---------------------------------------------------------------------------
class _AboutSettings extends ConsumerStatefulWidget {
  const _AboutSettings();
  @override
  ConsumerState<_AboutSettings> createState() => _AboutSettingsState();
}

class _AboutSettingsState extends ConsumerState<_AboutSettings> {
  // Fetched once, not on every rebuild (Tor bootstrap ticks rebuild
  // this page, which used to refetch and flash "Unavailable").
  late final Future<Map<String, dynamic>> _shieldStats = PlatformService
      .instance
      .getShieldStats();
  late final Future<String?> _ublockVersion = readUblockVersion();

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final tor = ref.watch(torProvider);
    // One word per state, so the row stays on one line.
    final torLabel =
        switch (tor.phase) {
          TorPhase.off => 'Off',
          TorPhase.starting => 'Starting (${tor.bootstrap}%)',
          TorPhase.connected => 'Active',
          TorPhase.error => 'Error',
        } +
        // Pending/restart state is part of the honest status.
        (tor.configPending ? ' · Tor setting pending' : '') +
        (tor.restartRequired ? ' · bridges apply after restart' : '');
    return SubScreen(
      title: 'About Oxide Browser',
      children: [
        Center(
          child: Column(
            children: [
              const SizedBox(height: 8),
              SvgPicture.asset(
                'assets/icons/ic_oxide_logo.svg',
                width: 72,
                height: 72,
              ),
              const SizedBox(height: 12),
              Text('Oxide Browser'.tr, style: OxideTypography.brandTitle),
              const SizedBox(height: 8),
              const _VersionBadge(label: 'v1.2.10 · Build 22'),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const _SetDefaultBrowserButton(),
        const SizedBox(height: 16),
        const GroupLabel('Updates'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'Automatic update notifications',
              subtitle: 'Checks Google Play about once a day and notifies you when a newer Oxide is ready. Tap the notification to update inside Oxide.',
              iconName: 'bell',
              iconColor: OxideColors.accentPrimary,
              value: settings.updateReminderEnabled,
              onChanged: (v) => ref
                  .read(settingsProvider.notifier)
                  .setUpdateReminderEnabled(v),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Check for updates',
              subtitle: 'Checks Google Play now',
              iconName: 'refresh',
              iconColor: OxideColors.accentPrimary,
              onTap: () async {
                // Real Play check: start the flexible in-app flow when
                // an update is ready, install when already downloaded,
                // say so when current. Non-Play installs fall back to
                // the Play listing.
                final r = await PlatformService.instance.checkPlayUpdate(
                  force: true,
                );
                if (!context.mounted) return;
                switch (r['state']) {
                  case 'available':
                    final started = await PlatformService.instance
                        .startPlayUpdate();
                    if (!context.mounted) return;
                    if (started['state'] == 'started') {
                      OxideToast.show(
                        context,
                        'Downloading the Oxide update in the background.',
                      );
                    } else if (started['state'] == 'downloaded') {
                      await PlatformService.instance.completePlayUpdate();
                    } else {
                      final opened = await PlatformService.instance
                          .openPlayStoreListing();
                      if (context.mounted && opened['ok'] != true) {
                        OxideToast.show(context, 'Could not open Google Play.');
                      }
                    }
                  case 'downloaded':
                    await PlatformService.instance.completePlayUpdate();
                  case 'not_available':
                    OxideToast.show(context, 'Oxide is up to date.');
                  case 'in_progress':
                    OxideToast.show(
                      context,
                      'Downloading the Oxide update in the background.',
                    );
                  default:
                    final opened = await PlatformService.instance
                        .openPlayStoreListing();
                    if (context.mounted && opened['ok'] != true) {
                      OxideToast.show(context, 'Could not open Google Play.');
                    }
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 16),
        const GroupLabel('Protection'),
        CardBlock(
          children: [
            FutureBuilder<Map<String, dynamic>>(
              future: _shieldStats,
              builder: (context, snap) {
                final rules = snap.data?['rulesLoaded'];
                final suffix = rules is int ? ' · $rules rules' : '';
                return FutureBuilder<String?>(
                  future: _ublockVersion,
                  builder: (context, vSnap) {
                    final v = vSnap.data;
                    return _infoRow(
                      'Ad & Tracker Shield',
                      v == null
                          ? 'uBlock Origin$suffix'
                          : 'uBlock Origin $v$suffix',
                    );
                  },
                );
              },
            ),
            const DividerLine(),
            _infoRow('Tor', torLabel),
            const DividerLine(),
            _infoRow('App License', 'GNU GPL-3.0'),
          ],
        ),
        const SizedBox(height: 14),
        CardBlock(
          children: [
            ActionRow(
              title: 'Check for filter updates',
              onTap: () {
                OxideToast.show(
                  context,
                  'uBlock Origin keeps its own lists up to date (its setting, on by default). It pauses while Tor is on. Oxide\'s own lists update daily by default; Force Update checks now.',
                );
              },
            ),
            const DividerLine(),
            ActionRow(
              title: 'Privacy Policy',
              subtitle: 'What stays on your device, and the few exceptions',
              iconName: 'shield_check',
              iconColor: OxideColors.accentPrimary,
              onTap: () => Navigator.of(context).push(
                OxidePageRoute<void>(
                  builder: (_) => const PrivacyPolicyScreen(),
                ),
              ),
            ),
            const DividerLine(),
            ActionRow(
              title: 'Open-Source Licenses',
              onTap: () => Navigator.of(context).push(
                OxidePageRoute<void>(
                  builder: (_) => const _OpenSourceLicensesScreen(),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        Center(
          child: Column(
            children: [
              Text(
                'Made in Love with Pineapple 🍍'.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 13,
                  color: OxideColors.textSecondary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '© 2026 Orin Developers'.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 12,
                  color: OxideColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// One line per fact: label on the left, value on the right, both kept to a single line.
  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Flexible(
            flex: 5,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: OxideTypography.settingTitle,
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            flex: 6,
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 13,
                color: OxideColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Version pill under the app name. Replaces the duplicate version and build rows.
class _VersionBadge extends StatelessWidget {
  final String label;
  const _VersionBadge({required this.label});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: OxideColors.textSecondary,
        ),
      ),
    );
  }
}

/// Primary action under the hero. Opens Android's default apps page.
class _SetDefaultBrowserButton extends StatelessWidget {
  const _SetDefaultBrowserButton();
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: OxideColors.accentPrimary,
        ),
        onPressed: () async {
          final r = await PlatformService.instance.openDefaultAppsSettings();
          if (!context.mounted) return;
          if (r['ok'] != true) {
            OxideToast.show(
              context,
              'Could not open the default apps settings.',
            );
          }
        },
        child: Text(
          'Set as Default Browser'.tr,
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
        ),
      ),
    );
  }
}

/// Open-Source Licenses: every attribution, left-aligned, as title and subtitle rows.
class _OpenSourceLicensesScreen extends StatelessWidget {
  const _OpenSourceLicensesScreen();
  @override
  Widget build(BuildContext context) {
    return SubScreen(
      title: 'Open-Source Licenses',
      children: [
        const GroupLabel('Attributions'),
        CardBlock(
          children: [
            const _AttributionRow(
              title: 'Oxide Browser',
              subtitle: 'GNU GPL-3.0. See LICENSE.',
            ),
            const DividerLine(),
            const _AttributionRow(
              title: 'Mozilla GeckoView',
              subtitle: 'Page rendering engine. Mozilla Public License 2.0.',
            ),
            const DividerLine(),
            const _AttributionRow(
              title: 'Tor Project',
              subtitle:
                  'Onion routing for Onion tabs. Tor is BSD-3-Clause licensed.',
            ),
            const DividerLine(),
            FutureBuilder<String?>(
              future: readUblockVersion(),
              builder: (context, snap) => _AttributionRow(
                title: snap.data == null
                    ? 'uBlock Origin'
                    : 'uBlock Origin ${snap.data}',
                subtitle: 'By Raymond Hill. GNU GPL-3.0. Ad and tracker blocker, installed from addons.mozilla.org. Filter lists from uAssets, GNU GPL-3.0.',
              ),
            ),
            const DividerLine(),
            const _AttributionRow(
              title: 'EasyList and EasyPrivacy',
              subtitle: 'The EasyList authors (easylist.to). Dual-licensed GNU GPL-3.0 and CC BY-SA 3.0.',
            ),
            const DividerLine(),
            const _AttributionRow(
              title: 'Google Sans Flex',
              subtitle: 'Copyright 2022 The Google Sans Flex Project Authors. SIL Open Font License 1.1. Used for all app text.',
            ),
          ],
        ),
      ],
    );
  }
}

/// Left-aligned title and subtitle. Not tappable, so no chevron.
class _AttributionRow extends StatelessWidget {
  final String title;
  final String subtitle;
  const _AttributionRow({required this.title, required this.subtitle});
  @override
  Widget build(BuildContext context) {
    // CardBlock centres its rows, so the row takes the full width first. Otherwise the text centres.
    return SizedBox(
      width: double.infinity,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title.tr, style: OxideTypography.settingTitle),
            const SizedBox(height: 3),
            Text(subtitle.tr, style: OxideTypography.settingSubtitle),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Helpers for simple pick dialogs
// ---------------------------------------------------------------------------

class _IndexEntry {
  const _IndexEntry(this.section, this.title, this.page);
  final String section;
  final String title;
  final Widget Function() page;
}

/// Shield rows that exist only while uBlock is activated (installed and
/// enabled); settings search hides them otherwise. Deliberately not listed:
/// 'uBlock Origin – Filters & Badware' — that is one of Oxide Shield's own
/// filter lists and is always shown. Kept outside the generated index below
/// so regenerating it does not drop the filtering.
const Set<String> _ublockShieldIndexTitles = {
  'uBlock Origin',
  'Let uBlock Origin handle blocking',
};

bool _isUblockShieldIndexEntry(_IndexEntry e) =>
    e.section == 'Oxide Shields' && _ublockShieldIndexTitles.contains(e.title);

// BEGIN GENERATED SETTINGS INDEX (tools/gen_settings_index.py)
List<_IndexEntry> _settingsIndex() => [
  _IndexEntry(
    'Data & Transfer',
    'On-device encryption',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'Import from another browser',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'Back up Oxide (encrypted)',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'Restore from backup',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'NAS Backup (WebDAV)',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'RSS Reader',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'Translation',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'Media Playlist',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'Notes & Clippings',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'Profiles',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'Extension Permissions',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Data & Transfer',
    'Oxide Sync',
    () => const _DataTransferSettings(),
  ),
  _IndexEntry(
    'Oxide Sync',
    'Start New Sync Chain',
    () => const _SyncSettings(),
  ),
  _IndexEntry('Oxide Sync', 'Scan Sync QR Code', () => const _SyncSettings()),
  _IndexEntry(
    'Oxide Sync',
    'No active sync chain',
    () => const _SyncSettings(),
  ),
  _IndexEntry('Oxide Sync', 'Bookmarks', () => const _SyncSettings()),
  _IndexEntry('Oxide Sync', 'Open Tabs', () => const _SyncSettings()),
  _IndexEntry('Oxide Sync', 'Settings', () => const _SyncSettings()),
  _IndexEntry('Oxide Sync', 'Speed Dial', () => const _SyncSettings()),
  _IndexEntry('Oxide Sync', 'Reading List', () => const _SyncSettings()),
  _IndexEntry('Oxide Sync', 'Send to Device', () => const _SyncSettings()),
  _IndexEntry('Oxide Sync', 'Shield Exceptions', () => const _SyncSettings()),
  _IndexEntry('Oxide Sync', 'History', () => const _SyncSettings()),
  _IndexEntry('Oxide Sync', 'Leave Sync Chain', () => const _SyncSettings()),
  _IndexEntry(
    'Search engine',
    'Configure Instance',
    () => const _SearchEngineSettings(),
  ),
  _IndexEntry(
    'Search engine',
    'Add Custom Search Engine',
    () => const _SearchEngineSettings(),
  ),
  _IndexEntry(
    'Search engine',
    'Suggestions from History & Bookmarks',
    () => const _SearchEngineSettings(),
  ),
  _IndexEntry(
    'Search engine',
    'Search-Engine Suggestions',
    () => const _SearchEngineSettings(),
  ),
  _IndexEntry(
    'Search engine',
    'Top Sites on Home',
    () => const _SearchEngineSettings(),
  ),
  _IndexEntry(
    'Search engine',
    'Search Shortcuts / Bangs (!ddg, !w, !gh)',
    () => const _SearchEngineSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Save Passwords',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Never Saved Sites',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Auto Sign-in',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Biometric Lock for Passwords',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Biometric Tab Lock',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Passkeys',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Password Generator',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Export Logins (Encrypted)',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Import Logins (Encrypted)',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Import Logins from CSV',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Passwords & Autofill',
    'Autofill Service',
    () => const _PasswordsSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'App language',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Home wallpaper',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Your photo wallpaper',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Clock & greeting on Home',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Wallpaper dim',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Remove wallpaper',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Floating Bottom Dock',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Toolbar Shortcut',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Customise Toolbar & Menu',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Show Home Button',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Show Privacy Shield Stats on Home',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Glass',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Appearance & Themes',
    'Animation Speed',
    () => const _AppearanceSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Site exceptions (Shields down)',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry('Oxide Shields', 'uBlock Origin', () => const _ShieldsSettings()),
  _IndexEntry(
    'Oxide Shields',
    'Let uBlock Origin handle blocking',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry('Oxide Shields', 'EasyList', () => const _ShieldsSettings()),
  _IndexEntry('Oxide Shields', 'EasyPrivacy', () => const _ShieldsSettings()),
  _IndexEntry(
    'Oxide Shields',
    'uBlock Origin – Filters & Badware',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Phishing.Database – Active Phishing Domains',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Update filter lists daily',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Regional & language lists',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Add Custom Filter List URL',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry('Oxide Shields', 'Custom rules', () => const _ShieldsSettings()),
  _IndexEntry(
    'Oxide Shields',
    'Force Update All Lists',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Reload Bundled Filter Lists',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Block All Third-Party Cookies',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Block All Cookies',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Only Cross-Site Trackers',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Auto-Reject Cookie Banners',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Strip Tracking URL Parameters (Query Stripping)',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Block CNAME Cloaked Trackers',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Block Bounce Tracking',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Block Local Network Access',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Auto-Shred Sites',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'Identity Shield',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Oxide Shields',
    'HTTPS-Only Mode',
    () => const _ShieldsSettings(),
  ),
  _IndexEntry(
    'Fake location',
    'Custom coordinates',
    () => const _MockLocationSettings(),
  ),
  _IndexEntry(
    'Fake location',
    'Save custom location',
    () => const _MockLocationSettings(),
  ),
  _IndexEntry(
    'Fake location',
    'Random offset',
    () => const _MockLocationSettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Use encrypted DNS (DNS over HTTPS)',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Strict encrypted DNS (fail closed)',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'DNS provider',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Custom DNS address',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Open Android Private DNS settings',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Domain registration lookup (RDAP)',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Fake location & device identity',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Tor Status',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Tor Routing Mode',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Start Tor in Background on Launch',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Tor Bridge Configuration',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Custom Bridge Lines',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Auto-Redirect .onion Sites',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Circuit Reuse Limit',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Video-call IP leak protection',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Block Screenshots & Recents Preview in Private Tabs',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Global Privacy Control & Do-Not-Track',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Lite Mode (Data Saver)',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Open the Original Page Instead of AMP',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Network, security & permissions',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Clear Browsing Data',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Disk Cache for Standard Tabs',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Auto-Clear Data on Exit',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Privacy & Security',
    'Clear After',
    () => const _PrivacySecuritySettings(),
  ),
  _IndexEntry(
    'Identity Shield',
    'Phone model',
    () => const _IdentityShieldSettings(),
  ),
  _IndexEntry(
    'Identity Shield',
    'Browser identity',
    () => const _IdentityShieldSettings(),
  ),
  _IndexEntry(
    'Identity Shield',
    'Custom screen',
    () => const _IdentityShieldSettings(),
  ),
  _IndexEntry(
    'Identity Shield',
    'Language',
    () => const _IdentityShieldSettings(),
  ),
  _IndexEntry(
    'Identity Shield',
    'Block location',
    () => const _IdentityShieldSettings(),
  ),
  _IndexEntry(
    'Identity Shield',
    'Ask every time',
    () => const _IdentityShieldSettings(),
  ),
  _IndexEntry(
    'Identity Shield',
    'Fake location',
    () => const _IdentityShieldSettings(),
  ),
  _IndexEntry(
    'Identity Shield',
    'Block motion & orientation sensors',
    () => const _IdentityShieldSettings(),
  ),
  _IndexEntry(
    'Identity Shield',
    'Identity Self-Test',
    () => const _IdentityShieldSettings(),
  ),
  _IndexEntry('Burn', 'Centre button', () => const BurnSettingsScreen()),
  _IndexEntry('Burn', 'History to burn', () => const BurnSettingsScreen()),
  _IndexEntry(
    'Burn',
    'Automatically wipe cache & cookies',
    () => const BurnSettingsScreen(),
  ),
  _IndexEntry('Site settings', 'Location', () => const _SiteSettings()),
  _IndexEntry('Site settings', 'Camera', () => const _SiteSettings()),
  _IndexEntry('Site settings', 'Microphone', () => const _SiteSettings()),
  _IndexEntry('Site settings', 'Notifications', () => const _SiteSettings()),
  _IndexEntry(
    'Site settings',
    'Block Clipboard Reading',
    () => const _SiteSettings(),
  ),
  _IndexEntry(
    'Site settings',
    'Block Hardware & Motion Sensors',
    () => const _SiteSettings(),
  ),
  _IndexEntry('Site settings', 'Block JavaScript', () => const _SiteSettings()),
  _IndexEntry('Site settings', 'Block Pop-ups', () => const _SiteSettings()),
  _IndexEntry('Site settings', 'Autoplay Media', () => const _SiteSettings()),
  _IndexEntry('Site settings', 'Background Play', () => const _SiteSettings()),
  _IndexEntry(
    'Site settings',
    'Desktop Site (Default)',
    () => const _SiteSettings(),
  ),
  _IndexEntry('All Sites', 'Add site', () => const _AllSitesSettings()),
  _IndexEntry(
    'Accessibility',
    'Default Webpage Text Size',
    () => const _AccessibilitySettings(),
  ),
  _IndexEntry(
    'Accessibility',
    'Automatic Font Size Boost',
    () => const _AccessibilitySettings(),
  ),
  _IndexEntry(
    'Accessibility',
    'Show Reader View Button on Articles',
    () => const _AccessibilitySettings(),
  ),
  _IndexEntry(
    'Accessibility',
    'Reduce Motion',
    () => const _AccessibilitySettings(),
  ),
  _IndexEntry(
    'Accessibility',
    'High-Contrast Focus Rings',
    () => const _AccessibilitySettings(),
  ),
  _IndexEntry(
    'Accessibility',
    'Force Enable Zoom',
    () => const _AccessibilitySettings(),
  ),
  _IndexEntry(
    'Accessibility',
    'Always Show Page Scrollbars',
    () => const _AccessibilitySettings(),
  ),
  _IndexEntry(
    'Accessibility',
    'Simplified Tab List',
    () => const _AccessibilitySettings(),
  ),
  _IndexEntry(
    'About Oxide Browser',
    'Automatic update notifications',
    () => const _AboutSettings(),
  ),
  _IndexEntry(
    'About Oxide Browser',
    'Check for updates',
    () => const _AboutSettings(),
  ),
  _IndexEntry(
    'About Oxide Browser',
    'Check for filter updates',
    () => const _AboutSettings(),
  ),
  _IndexEntry(
    'About Oxide Browser',
    'Privacy Policy',
    () => const _AboutSettings(),
  ),
  _IndexEntry(
    'About Oxide Browser',
    'Open-Source Licenses',
    () => const _AboutSettings(),
  ),
];
// END GENERATED SETTINGS INDEX

/// Label for the encrypted DNS provider choice.
String _dnsLabel(EncryptedDnsProvider v) => encryptedDnsLabel(v);

/// Custom DNS-over-HTTPS address editor. HTTPS only; invalid input stays in
/// the dialog with the reason, nothing is saved.
void _showCustomDnsDialog(
  BuildContext context,
  SettingsNotifier n,
  SettingsState s,
) {
  final ctrl = TextEditingController(text: s.customDnsUrl);
  String? error;
  final route = showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: OxideColors.borderSubtle),
        ),
        title: Text(
          'Custom DNS address'.tr,
          style: OxideTypography.screenHeader,
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'The operator of this resolver sees the names you look up. Use your NextDNS profile address or a home resolver. A home-network address only works on that network. This address is never backed up or synced.'
                    .tr,
                style: TextStyle(
                  color: OxideColors.textSecondary,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                keyboardType: TextInputType.url,
                autocorrect: false,
                style: TextStyle(color: OxideColors.textPrimary),
                decoration: dialogDeco('https://dns.nextdns.io/your-id'),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    error!.tr,
                    style: const TextStyle(
                      color: OxideColors.statusBurn,
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'Cancel'.tr,
              style: TextStyle(color: OxideColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () {
              final valid = validateCustomDnsUrl(ctrl.text);
              if (valid == null) {
                setD(
                  () => error = 'Enter an https address without a password or # fragment, for example https://dns.nextdns.io/your-id',
                );
                return;
              }
              n.setCustomDnsUrl(valid);
              Navigator.pop(ctx);
              OxideToast.show(context, 'Custom DNS address saved.');
            },
            child: Text(
              'Use this address'.tr,
              style: TextStyle(
                color: OxideColors.accentPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    ),
  );
  route.whenComplete(ctrl.dispose);
}
