import 'dart:io';

import '../services/app_language.dart';

import 'oxide_glass.dart';

import 'package:flutter/material.dart';

import '../services/addon_service.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';

/// The install sheet for a manual add-on install (AMO link or .xpi file).
/// It replaces the raw AlertDialog. Engine ids and the author's e-mail address are never shown.
/// Known permissions become plain labels; unknown ones are shown verbatim with a warning
/// consent must never silently omit a requested capability.

/// The uBlock Origin id (uBlock0@raymondhill.net). Its scope line differs from the other add-ons.
const String kUblockAddonId = 'uBlock0@raymondhill.net';

/// Colours from the spec. Kept for compatibility; the sheet itself
/// now uses palette tokens so it stays readable in the light palette.
const Color kSheetSurface = Color(0xFF131316);
const Color kSheetHairline = Color(0xFF28282E);
const Color kSheetSecondaryFill = Color(0xFF1C1C21);
const Color kSheetSecondaryLabel = Color(0xFFC9C9D1);

/// Plain labels for the permissions and sites the add-on asks for.
class AddonPermissionSummary {
  final List<String> permissions;
  final List<String> sites;

  /// How many more sites are not listed (the "and X more sites" line).
  final int extraSites;

  /// Requested permissions/origins with no plain label, verbatim.
  /// Shown with a warning; never dropped.
  final List<String> unknown;

  const AddonPermissionSummary({
    required this.permissions,
    required this.sites,
    required this.extraSites,
    this.unknown = const [],
  });
}

const String kAllWebsitesLabel = 'Access your data for all websites';

const Map<String, String> _permissionLabels = {
  'webRequest': 'Inspect and block web requests (ads & trackers)',
  'webRequestBlocking': 'Inspect and block web requests (ads & trackers)',
  'storage': 'Store extension settings locally',
  'unlimitedStorage': 'Store extension settings locally',
  'history': 'Access browsing history',
  'clipboardRead': 'Read or write clipboard',
  'clipboardWrite': 'Read or write clipboard',
  'notifications': 'Display notifications',
  'activeTab': 'Access the current tab when you use the add-on',
  'alarms': 'Schedule timers and alarms',
  'bookmarks': 'Read and modify bookmarks',
  'browsingData': 'Clear browsing data (history, cookies, cache)',
  'captivePortal': 'Detect sign-in pages on Wi-Fi networks',
  'clipboard': 'Read or write clipboard',
  'contextMenus': 'Add items to context menus',
  'cookies': 'Read and modify website cookies',
  'declarativeNetRequest': 'Block or modify web requests',
  'declarativeNetRequestFeedback': 'See which web requests it blocked',
  'devtools': 'Add panels to developer tools',
  'dns': 'Look up DNS records',
  'downloads': 'Download files and read download history',
  'find': 'Search text in pages',
  'geolocation': 'Access your location',
  'identity': 'Sign in with web identity providers',
  'idle': 'Detect when the device is idle',
  'management': 'Manage other add-ons (enable, disable, remove)',
  'menus': 'Add items to menus',
  'menusOverrideContext': 'Replace context menus',
  'nativeMessaging': 'Talk to programs installed on this device',
  'pkcs11': 'Access security devices and certificates',
  'privacy': 'Change browser privacy settings',
  'proxy': 'Route traffic through a proxy (can see and redirect browsing)',
  'scripting': 'Run scripts in web pages',
  'search': 'Read and change search settings',
  'sessions': 'Access recently closed tabs and windows',
  'tabHide': 'Hide tabs',
  'tabs': 'Access browser tabs',
  'telemetry': 'Access browser usage data',
  'theme': 'Change the browser theme',
  'topSites': 'See your most visited sites',
  'userScripts': 'Run user scripts in web pages',
  'webNavigation': 'Observe page navigation',
  'webRequestFilterResponse': 'Read and modify web response contents',
};

/// The "all websites" patterns, in every form the engine can send them.
const Set<String> _allWebsitePatterns = {
  '<all_urls>',
  '*://*/*',
  'http://*/*',
  'https://*/*',
  'http(s)://*/*',
};

/// Maps the engine's permissions and host patterns to labels. Pure, so it can be tested.
/// - Known permissions map to one label each. Duplicates collapse.
/// - All-website patterns (<all_urls>, *://*/*, http(s)://*/*) become one "all websites" label.
/// - Other host patterns become "Access data on <domain>", deduplicated, and at most [maxSites] are listed.
/// - Anything else unknown is returned verbatim in `unknown` for a warning line.
/// Only id/e-mail-shaped entries (with '@') are skipped; they are not permissions.
AddonPermissionSummary summarizeAddonPermissions(
  List<String> permissions,
  List<String> origins, {
  int maxSites = 3,
}) {
  final labels = <String>[];
  final unknown = <String>[];
  void addLabel(String label) {
    if (!labels.contains(label)) labels.add(label);
  }

  void addUnknown(String entry) {
    if (!unknown.contains(entry)) unknown.add(entry);
  }

  final sites = <String>[];
  var allWebsites = false;

  // One entry from either list: a permission name or a host pattern.
  // Anything unrecognised is kept verbatim in [unknown] (with a
  // warning in the sheet), never dropped. Only id/e-mail-shaped entries
  // (containing '@') are skipped: they are not permissions.
  void handle(String raw, {required bool isOrigin}) {
    final entry = raw.trim();
    if (entry.isEmpty || entry.contains('@')) return;
    if (_allWebsitePatterns.contains(entry)) {
      allWebsites = true;
      return;
    }
    if (!isOrigin) {
      final label = _permissionLabels[entry];
      if (label != null) {
        addLabel(label);
        return;
      }
    }
    if (entry.startsWith('file://')) {
      addLabel('Access files on this device ($entry)');
      return;
    }
    final domain = _domainOf(entry);
    if (domain != null) {
      if (!sites.contains(domain)) sites.add(domain);
      return;
    }
    addUnknown(entry);
  }

  for (final p in permissions) {
    handle(p, isOrigin: false);
  }
  for (final o in origins) {
    handle(o, isOrigin: true);
  }
  if (allWebsites) addLabel(kAllWebsitesLabel);

  final shown = sites.take(maxSites).toList();
  final extra = sites.length - shown.length;
  return AddonPermissionSummary(
    permissions: labels,
    sites: [for (final d in shown) 'Access data on $d'],
    extraSites: extra < 0 ? 0 : extra,
    unknown: unknown,
  );
}

/// The host of a match pattern such as https://*.example.com/* or *://example.com/*. Null for anything else.
String? _domainOf(String pattern) {
  final m = RegExp(r'^(?:\*|https?|wss?|ws|file|ftp)://([^/]+)/')
      .firstMatch(pattern);
  if (m == null) return null;
  var host = m.group(1) ?? '';
  if (host.startsWith('*.')) host = host.substring(2);
  if (host.isEmpty || host == '*' || host.contains('@') || host.contains('<')) {
    return null;
  }
  return host;
}

/// The scope line under the permissions. uBlock is enabled in every mode. Other add-ons run in Standard only.
String addonScopeNote(String addonId) => addonId == kUblockAddonId
    ? 'Enabled automatically in Standard, Private, and Tor tabs.'
    : 'Runs in Standard tabs only (off in Private & Tor tabs by default).';

/// Shows the install sheet. Returns true only when the user taps Add to Oxide. Dismissing counts as Cancel.
Future<bool> showAddonInstallSheet(
  BuildContext context,
  AddonPrompt prompt,
) async {
  final allow = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => AddonInstallSheet(prompt: prompt),
  );
  return allow ?? false;
}

class AddonInstallSheet extends StatelessWidget {
  final AddonPrompt prompt;

  const AddonInstallSheet({super.key, required this.prompt});

  @override
  Widget build(BuildContext context) {
    // Every requested site is listed (the sheet scrolls); consent must
    // never hide origins behind an "and X more" count.
    final summary = summarizeAddonPermissions(
      prompt.permissions,
      prompt.origins,
      maxSites: 100000,
    );
    final creator = prompt.creator.trim();
    final version = prompt.version.trim();
    // The prompt carries no verified install source, so never claim
    // this came from Firefox Add-ons: a sideloaded .xpi sets its own
    // name, creator and version.
    final subtitleParts = <String>[
      if (creator.isNotEmpty) 'by {0}'.trf([creator]),
      if (version.isNotEmpty) 'v$version',
    ];
    final name = prompt.name.isEmpty ? prompt.id : prompt.name;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: OxideGlassSheet(
          key: const ValueKey('addon-install-sheet'),
          overWeb: true,
          margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _SheetIcon(name: name, iconPath: prompt.iconPath),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Add {0}?'.trf([name]),
                            key: const ValueKey('addon-sheet-title'),
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: OxideColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            subtitleParts.join(' · '),
                            key: const ValueKey('addon-sheet-subtitle'),
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 12.5,
                              color: OxideColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'Oxide cannot verify where this add-on came from. Only add it if you trust the place you got it from.'
                      .tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 13,
                    height: 1.35,
                    color: OxideColors.statusSlow,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'This add-on asks for these permissions:'.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 13,
                    color: OxideColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                if (summary.permissions.isEmpty &&
                    summary.sites.isEmpty &&
                    summary.unknown.isEmpty)
                  Text(
                    'No special permissions.'.tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 13,
                      color: OxideColors.textPrimary,
                    ),
                  ),
                for (final label in summary.permissions) _bullet(label),
                for (final label in summary.sites) _bullet(label),
                if (summary.extraSites > 0)
                  _bullet(
                    summary.extraSites == 1
                        ? 'and 1 more site'.tr
                        : 'and {0} more sites'.trf([summary.extraSites]),
                    translated: true,
                  ),
                for (final entry in summary.unknown)
                  _bullet(
                    'Other permission requested: "{0}" — Oxide cannot describe this one. Only install if you trust this add-on.'
                        .trf([entry]),
                    warning: true,
                    translated: true,
                  ),
                const SizedBox(height: 14),
                Container(
                  key: const ValueKey('addon-scope-note'),
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: OxideColors.accentTint,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    addonScopeNote(prompt.id).tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 12.5,
                      height: 1.35,
                      color: OxideColors.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 46,
                        child: OutlinedButton(
                          key: const ValueKey('addon-sheet-cancel'),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: OxideColors.surfaceElevated,
                            foregroundColor: OxideColors.textPrimary,
                            side: BorderSide(color: OxideColors.borderSubtle),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                          onPressed: () => Navigator.of(context).pop(false),
                          child: Text(
                            'Cancel'.tr,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SizedBox(
                        height: 46,
                        child: ElevatedButton(
                          key: const ValueKey('addon-sheet-add'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: OxideColors.accentPrimary,
                            foregroundColor: OxideColors.onAccent,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(999),
                            ),
                          ),
                          onPressed: () => Navigator.of(context).pop(true),
                          child: Text(
                            'Add to Oxide'.tr,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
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

  /// Permission/site labels from [summarizeAddonPermissions] are English;
  /// the two that carry a domain or file pattern become templates so the
  /// domain/pattern itself stays untranslated.
  String _bulletText(String label) {
    const sitePrefix = 'Access data on ';
    if (label.startsWith(sitePrefix)) {
      return 'Access data on {0}'.trf([label.substring(sitePrefix.length)]);
    }
    const filePrefix = 'Access files on this device (';
    if (label.startsWith(filePrefix) && label.endsWith(')')) {
      return 'Access files on this device ({0})'.trf([
        label.substring(filePrefix.length, label.length - 1),
      ]);
    }
    return label.tr;
  }

  Widget _bullet(
    String label, {
    bool warning = false,
    bool translated = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          warning ? '⚠  ' : '•  ',
          style: TextStyle(
            color: warning ? OxideColors.statusSlow : OxideColors.accentPrimary,
            fontSize: 13,
          ),
        ),
        Expanded(
          child: Text(
            translated ? label : _bulletText(label),
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontSize: 13,
              height: 1.3,
              color: warning ? OxideColors.statusSlow : OxideColors.textPrimary,
            ),
          ),
        ),
      ],
    ),
  );
}

/// 44x44 icon: the engine's 96 px file when it exists, otherwise a letter monogram.
class _SheetIcon extends StatelessWidget {
  final String name;
  final String? iconPath;

  const _SheetIcon({required this.name, required this.iconPath});

  @override
  Widget build(BuildContext context) {
    final letter = name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
    final monogram = Center(
      child: Text(
        letter,
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: OxideColors.accentPrimary,
        ),
      ),
    );
    return Container(
      key: const ValueKey('addon-sheet-icon'),
      width: 44,
      height: 44,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: OxideColors.accentTint,
        borderRadius: BorderRadius.circular(12),
      ),
      child: iconPath == null
          ? monogram
          : Image.file(
              File(iconPath!),
              width: 44,
              height: 44,
              fit: BoxFit.cover,
              errorBuilder: (context, error, stack) => monogram,
            ),
    );
  }
}
