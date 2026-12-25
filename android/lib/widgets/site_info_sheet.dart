import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/app_language.dart';

import '../models/tab_model.dart';
import '../services/rdap_whois.dart';
import '../services/site_policy.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_glass.dart';
import 'oxide_icon.dart';
import 'oxide_toast.dart';

/// Rules behind the site information sheet. Plain functions, so they can be tested.
class SiteInfoRules {
  SiteInfoRules._();

  /// Permissions the sheet can change, in order. Notifications is shown separately because
  /// this browser cannot allow it (see [SitePolicySnapshot.fromSettings]).
  static const permissions = <MapEntry<String, String>>[
    MapEntry('camera', 'Camera'),
    MapEntry('mic', 'Microphone'),
    MapEntry('location', 'Location'),
  ];

  /// Overrides are stored under the bare host: no "www.", no port, no IPv6
  /// brackets, no trailing dot, lower case. `displayHost` may be
  /// `example.com:8443` or `[::1]:8080`; without stripping, the override
  /// lookup walked `example.com:8443` → `com:8443` and never matched.
  /// A bare IPv6 literal (`::1`, several colons) is kept whole.
  static String hostKey(String host) {
    var h = host.trim().toLowerCase();
    if (h.startsWith('[')) {
      final end = h.indexOf(']');
      if (end > 0) h = h.substring(1, end);
    } else {
      final colon = h.indexOf(':');
      if (colon > 0 &&
          colon == h.lastIndexOf(':') &&
          RegExp(r'^\d+$').hasMatch(h.substring(colon + 1))) {
        h = h.substring(0, colon);
      }
    }
    while (h.endsWith('.')) {
      h = h.substring(0, h.length - 1);
    }
    return h.startsWith('www.') ? h.substring(4) : h;
  }

  /// The words shown for a stored choice. Null means "no override, use the global setting".
  static String choiceLabel(String? v) => switch (v) {
    'allow' => 'Allow',
    'block' => 'Block',
    'ask' => 'Ask first',
    _ => 'Use global setting',
  };

  /// Returns a copy of [all] with [key] for [host] set to [value]. A null [value] removes the
  /// override. "ask" is only kept for permissions that can prompt; otherwise it becomes "block".
  static Map<String, Map<String, String>> setPermission(
    Map<String, Map<String, String>> all,
    String host,
    String key,
    String? value,
  ) {
    final out = <String, Map<String, String>>{
      for (final e in all.entries) e.key: Map<String, String>.from(e.value),
    };
    // Normalise here too, so a caller passing displayHost (host:port)
    // cannot store an override under a key lookups will never produce.
    final storedHost = hostKey(host);
    final perms = out[storedHost] ?? <String, String>{};
    if (value == null) {
      perms.remove(key);
    } else {
      perms[key] = (value == 'ask' && !SitePolicySnapshot.askable.contains(key))
          ? 'block'
          : value;
    }
    if (perms.isEmpty) {
      out.remove(storedHost);
    } else {
      out[storedHost] = perms;
    }
    return out;
  }

  /// The override actually in force for [host]/[key]: exact host first, then
  /// nearest parent domain — the same walk as siteOverrideValue.
  /// Returns the value and the host it is stored under (null value: none).
  static ({String? value, String? sourceHost}) effectiveOverride(
    Map<String, Map<String, String>> all,
    String host,
    String key,
  ) {
    var cursor = hostKey(host);
    // IP literals have no parent domain: 192.168.1.1 must not inherit an
    // override stored for "168.1.1"/"1.1", and:1 matches only itself.
    final isIp =
        cursor.contains(':') ||
        RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(cursor);
    // Same boundary as enforcement (siteOverrideValue): never walk up
    // to a public suffix (github.io, co.uk, com), so an entry stored
    // there is not shown as inherited by every site under it.
    final labels = cursor.split('.');
    final minLabels = labels.length < publicSuffixLabelCount(labels) + 1
        ? labels.length
        : publicSuffixLabelCount(labels) + 1;
    while (cursor.isNotEmpty) {
      final v = all[cursor]?[key];
      if (v != null) return (value: v, sourceHost: cursor);
      if (isIp) break;
      final parts = cursor.split('.');
      if (parts.length <= minLabels) break;
      cursor = parts.sublist(1).join('.');
    }
    return (value: null, sourceHost: null);
  }

  /// Returns a copy of [all] without any permission overrides for [host].
  static Map<String, Map<String, String>> resetHost(
    Map<String, Map<String, String>> all,
    String host,
  ) {
    final storedHost = hostKey(host);
    final out = <String, Map<String, String>>{
      for (final e in all.entries)
        if (e.key != storedHost) e.key: Map<String, String>.from(e.value),
    };
    return out;
  }

  /// Plain-English line for the connection, from what the tab knows.
  static String connectionText(TabModel tab) {
    if (tab.isOnion) {
      return 'Connected through Tor. The site is reached through the onion network.';
    }
    if (tab.isSecure) return 'Your connection to this site is encrypted.';
    return 'Not secure. Anyone on the same network could read what you send or see here.';
  }

  /// Certificate lines in plain English. [cert] is the map from the engine, or null.
  static List<String> certificateLines(
    Map<dynamic, dynamic>? cert,
    DateTime now,
  ) {
    if (cert == null) {
      return const ['Certificate details are not available for this page.'];
    }
    if (cert['sslError'] == true) {
      return const [
        'The connection was blocked because the certificate has a problem.',
      ];
    }
    final lines = <String>[];
    final issuedTo = '${cert['issuedTo'] ?? ''}'.trim();
    final issuedBy = '${cert['issuedBy'] ?? ''}'.trim();
    if (issuedTo.isNotEmpty) lines.add('Issued to: $issuedTo');
    if (issuedBy.isNotEmpty) lines.add('Issued by: $issuedBy');
    final from = cert['validFrom'];
    final until = cert['validUntil'];
    if (from is num) lines.add('Valid from: ${_date(from.toInt())}');
    if (until is num) {
      final expired = DateTime.fromMillisecondsSinceEpoch(until.toInt())
          .isBefore(now);
      lines.add(
        expired
            ? 'Expired on: ${_date(until.toInt())}'
            : 'Valid until: ${_date(until.toInt())}',
      );
    }
    final covered = cert['coveredDomains'];
    if (covered is List && covered.isNotEmpty) {
      lines.add(
        'Covers: ${covered.take(6).join(', ')}${covered.length > 6 ? ' and ${covered.length - 6} more' : ''}',
      );
    }
    return lines.isEmpty ? const ['Certificate: valid chain'] : lines;
  }

  /// Mixed content line. [cert] is the engine's map; the flags are absent on older builds.
  /// Returns null for pages that are not secure, because mixed content only applies to them.
  static String mixedContentLine(
    Map<dynamic, dynamic>? cert, {
    required bool secure,
  }) {
    if (!secure) return '';
    if (cert == null ||
        (!cert.containsKey('mixedActive') &&
            !cert.containsKey('mixedPassive'))) {
      return 'Mixed content: not checked yet for this page.';
    }
    if (cert['mixedActive'] == true) {
      return 'Mixed content: this page loaded scripts or frames without encryption. That is a risk.';
    }
    if (cert['mixedPassive'] == true) {
      return 'Mixed content: this page loaded some images or media without encryption.';
    }
    return 'Mixed content: none found on this page.';
  }

  static String dateLabel(int ms) => _date(ms);

  static String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }
}

/// Lock icon sheet. Connection, certificate and permissions.
/// Shields toggle lives in the Shield popover only (duplicate removed).
/// No cookie or stored-data list (owner decision 1).
class SiteInfoSheet extends ConsumerStatefulWidget {
  const SiteInfoSheet({
    super.key,
    required this.tab,
    required this.loadCertificate,
    this.rdapLookupOverride,
  });

  final TabModel tab;
  final Future<Map<String, dynamic>?> Function()? loadCertificate;

  /// Test seam: replaces the network RDAP lookup in goldens.
  final Future<RdapResult?> Function(String host)? rdapLookupOverride;

  @override
  ConsumerState<SiteInfoSheet> createState() => _SiteInfoSheetState();
}

class _SiteInfoSheetState extends ConsumerState<SiteInfoSheet> {
  Future<Map<String, dynamic>?>? _cert;
  RdapResult? _rdap;
  bool _rdapLoading = false;
  bool _rdapFailed = false;

  @override
  void initState() {
    super.initState();
    if (widget.tab.isSecure && !widget.tab.isOnion) {
      _cert = widget.loadCertificate?.call();
    }
  }

  String get _host => SiteInfoRules.hostKey(widget.tab.displayHost);

  /// In private/onion tabs nothing here may be persisted — writing
  /// the host to settings would leave an on-disk record of a private visit.
  bool get _persistBlocked => widget.tab.isPrivate;

  void _setPermission(String key, String? value) {
    if (_persistBlocked) return;
    // A saved Allow is keyed by host only, so it would also apply to
    // the plain-http and non-standard-port versions of this site.
    // Only offer it from the normal https address; Block/Ask stay
    // available everywhere.
    if (value == 'allow') {
      final uri = Uri.tryParse(widget.tab.url);
      final normalHttps =
          uri != null &&
          uri.scheme == 'https' &&
          (!uri.hasPort || uri.port == 443);
      if (!normalHttps) {
        OxideToast.show(
          context,
          'Allow can only be saved from the normal https address of this site.'
              .tr,
        );
        return;
      }
    }
    final all = SitePolicySnapshot.parseOverrides(
      ref.read(settingsProvider).siteOverridesJson,
    );
    // "Use global setting" must clear the entry actually in force,
    // which may be stored under a parent domain.
    final target = value == null
        ? (SiteInfoRules.effectiveOverride(all, _host, key).sourceHost ?? _host)
        : _host;
    final next = SiteInfoRules.setPermission(all, target, key, value);
    ref
        .read(settingsProvider.notifier)
        .setSiteOverridesJson(SitePolicySnapshot.encodeOverrides(next));
  }

  void _resetPermissions() {
    if (_persistBlocked) return;
    var all = SitePolicySnapshot.parseOverrides(
      ref.read(settingsProvider).siteOverridesJson,
    );
    // Reset the effective entries, including inherited parent ones.
    for (final p in SiteInfoRules.permissions) {
      final source = SiteInfoRules.effectiveOverride(
        all,
        _host,
        p.key,
      ).sourceHost;
      if (source != null) {
        all = SiteInfoRules.setPermission(all, source, p.key, null);
      }
    }
    final next = SiteInfoRules.resetHost(all, _host);
    ref
        .read(settingsProvider.notifier)
        .setSiteOverridesJson(SitePolicySnapshot.encodeOverrides(next));
  }

  TextStyle _text({double size = 13, Color? color, FontWeight? weight}) =>
      TextStyle(
        fontFamily: OxideTypography.ui,
        fontSize: size,
        height: 1.4,
        color: color ?? OxideColors.textSecondary,
        fontWeight: weight,
      );

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Text(
      title.toUpperCase(),
      style: _text(
        size: 11,
        color: OxideColors.textMuted,
        weight: FontWeight.w600,
      ),
    ),
  );

  /// Chrome-style certificate viewer: every field comes from the
  /// real X509 certificate Gecko negotiated; a field Gecko does not
  /// expose reads "Not available", never invented.
  void _showCertificateDetails(Map<dynamic, dynamic>? cert) {
    String field(String key) {
      final v = cert?[key];
      final t = v == null ? '' : '$v'.trim();
      return t.isEmpty ? 'Not available'.tr : t;
    }

    String dnPart(String dn, String part) {
      for (final piece in dn.split(',')) {
        final p = piece.trim();
        if (p.startsWith('$part=')) return p.substring(part.length + 1);
      }
      return 'Not available'.tr;
    }

    final subjectDn = '${cert?['subjectDn'] ?? ''}';
    final issuerDn = '${cert?['issuerDn'] ?? ''}';
    final covered = cert?['coveredDomains'];
    final rows = <(String, String)>[
      ('Issued to'.tr, field('issuedTo')),
      ('Organisation'.tr, dnPart(subjectDn, 'O')),
      ('Issued by'.tr, field('issuedBy')),
      ('Issuer organisation'.tr, dnPart(issuerDn, 'O')),
      (
        'Valid from'.tr,
        cert?['validFrom'] is num
            ? SiteInfoRules.dateLabel((cert!['validFrom'] as num).toInt())
            : 'Not available'.tr,
      ),
      (
        'Valid until'.tr,
        cert?['validUntil'] is num
            ? SiteInfoRules.dateLabel((cert!['validUntil'] as num).toInt())
            : 'Not available'.tr,
      ),
      ('Serial number'.tr, field('serialNumber')),
      (
        'Version'.tr,
        cert?['version'] == null ? 'Not available'.tr : 'V${cert!['version']}',
      ),
      ('Signature algorithm'.tr, field('signatureAlgorithm')),
      ('Public key'.tr, field('publicKey')),
      ('SHA-256 fingerprint'.tr, field('sha256Fingerprint')),
      ('SHA-1 fingerprint'.tr, field('sha1Fingerprint')),
      (
        'Covers'.tr,
        covered is List && covered.isNotEmpty
            ? covered.join(', ')
            : 'Not available'.tr,
      ),
    ];
    // Compact two-column layout: short fields pair up side by side so
    // the sheet stays short; long fingerprints and the covered-domain
    // list keep the full width.
    Widget cell((String, String) row) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          row.$1,
          style: _text(
            size: 10,
            color: OxideColors.textMuted,
            weight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 1),
        SelectableText(
          row.$2,
          style: _text(size: 12, color: OxideColors.textPrimary),
        ),
      ],
    );
    Widget pair(int a, int b) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: cell(rows[a])),
          const SizedBox(width: 16),
          Expanded(child: cell(rows[b])),
        ],
      ),
    );
    Widget full(int i) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: cell(rows[i]),
    );
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: OxideColors.surfaceElevated,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
        contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
        actionsPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        title: Row(
          children: [
            OxideIcon('lock', size: 18, color: OxideColors.statusSuccess),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Certificate details'.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: OxideColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: double.maxFinite,
            // Short cap; long certificates scroll inside the sheet.
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.62,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                pair(0, 1), // Issued to | Organisation
                pair(2, 3), // Issued by | Issuer organisation
                pair(4, 5), // Valid from | Valid until
                pair(6, 7), // Serial number | Version
                pair(8, 9), // Signature algorithm | Public key
                full(10), // SHA-256 fingerprint
                full(11), // SHA-1 fingerprint
                full(12), // Covers
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            style: TextButton.styleFrom(
              foregroundColor: OxideColors.accentPrimary,
            ),
            child: Text('Close'.tr),
          ),
        ],
      ),
    );
  }

  Future<void> _lookupRdap({required bool consentOnce}) async {
    final tab = widget.tab;
    // Hard rule: never Private/Tor, whatever the switch says. The
    // query would leave Tor and tell the registry the real IP.
    if (tab.isPrivate || tab.isOnion) return;
    final enabled = ref.read(settingsProvider).rdapWhoisEnabled;
    if (!enabled && !consentOnce) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: OxideColors.surfaceElevated,
          title: Text(
            'Look up domain registration?'.tr,
            style: TextStyle(color: OxideColors.textPrimary),
          ),
          content: Text(
            'Only the domain name is sent to rdap.org and the registry. '
                    'They will see your IP address. This never runs in '
                    'Private or Tor tabs.'
                .tr,
            style: TextStyle(color: OxideColors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              style: TextButton.styleFrom(
                foregroundColor: OxideColors.accentPrimary,
              ),
              child: Text('Cancel'.tr),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'once'),
              style: TextButton.styleFrom(
                foregroundColor: OxideColors.accentPrimary,
              ),
              child: Text('Look up once'.tr),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'always'),
              style: TextButton.styleFrom(
                foregroundColor: OxideColors.accentPrimary,
              ),
              child: Text('Always allow'.tr),
            ),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == 'always') {
        ref.read(settingsProvider.notifier).setRdapWhoisEnabled(true);
      }
    }
    setState(() {
      _rdapLoading = true;
      _rdapFailed = false;
    });
    final result = await (widget.rdapLookupOverride ?? rdapLookup)(_host);
    if (!mounted) return;
    setState(() {
      _rdapLoading = false;
      _rdap = result;
      _rdapFailed = result == null;
    });
  }

  Widget _card(List<Widget> children) => Container(
    width: double.infinity,
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
    decoration: BoxDecoration(
      color: OxideColors.surfaceCard,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: OxideColors.borderSubtle),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tab = widget.tab;
    final settings = ref.watch(settingsProvider);
    final overrides = SitePolicySnapshot.parseOverrides(
      settings.siteOverridesJson,
    );
    final effective = <String, ({String? value, String? sourceHost})>{
      for (final p in SiteInfoRules.permissions)
        p.key: SiteInfoRules.effectiveOverride(overrides, _host, p.key),
    };
    final hasEffective = effective.values.any((e) => e.value != null);
    final secure = tab.isSecure;
    final statusColor = tab.isOnion
        ? OxideColors.statusOnion
        : (secure ? OxideColors.statusSuccess : OxideColors.statusBurn);
    final domain = rdapRegistrableDomain(_host);

    return OxideGlassSheet(
      overWeb: true,
      solid: tab.isPrivate,
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      padding: EdgeInsets.zero,
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 560,
            maxHeight: MediaQuery.sizeOf(context).height * 0.88,
          ),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: OxideColors.borderSubtle,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  // Header: lock tile, host, connection state.
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: OxideColors.accentTint,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: OxideColors.borderSubtle),
                        ),
                        child: Center(
                          child: OxideIcon(
                            secure || tab.isOnion ? 'lock' : 'lock_open',
                            size: 22,
                            color: statusColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _host.isEmpty ? 'This page'.tr : _host,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: _text(
                                size: 17,
                                color: OxideColors.textPrimary,
                                weight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              tab.isOnion
                                  ? 'Tor · onion site'.tr
                                  : secure
                                  ? 'Secure connection'.tr
                                  : 'Not secure'.tr,
                              style: _text(size: 12.5, color: statusColor),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    SiteInfoRules.connectionText(tab),
                    style: _text(color: OxideColors.textSecondary),
                  ),

                  _section('Certificate'.tr),
                  _card([
                    if (!secure || tab.isOnion)
                      Text(
                        tab.isOnion
                            ? 'Onion sites do not use a normal certificate.'
                            : 'Not secure (HTTP): there is no certificate.',
                        style: _text(),
                      )
                    else
                      FutureBuilder<Map<String, dynamic>?>(
                        future: _cert,
                        builder: (context, snap) {
                          if (snap.connectionState != ConnectionState.done) {
                            return Text(
                              'Checking certificate...'.tr,
                              style: _text(),
                            );
                          }
                          final cert = snap.data?['cert'];
                          final map = cert is Map ? cert : null;
                          final lines = [
                            ...SiteInfoRules.certificateLines(
                              map,
                              DateTime.now(),
                            ),
                            SiteInfoRules.mixedContentLine(map, secure: secure),
                          ];
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final l in lines)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 3),
                                  child: Text(l, style: _text()),
                                ),
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: () => _showCertificateDetails(map),
                                icon: OxideIcon(
                                  'lock',
                                  size: 15,
                                  color: OxideColors.accentPrimary,
                                ),
                                label: Text(
                                  'Certificate details'.tr,
                                  style: TextStyle(
                                    fontFamily: OxideTypography.ui,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: OxideColors.accentPrimary,
                                  ),
                                ),
                                style: OutlinedButton.styleFrom(
                                  side: BorderSide(
                                    color: OxideColors.accentPrimary.withValues(
                                      alpha: 0.55,
                                    ),
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  minimumSize: const Size(0, 40),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                  ]),

                  _section('Domain registration'.tr),
                  _card([
                    if (tab.isPrivate || tab.isOnion)
                      Text(
                        'Not available in Private or Tor tabs. A lookup '
                                'would send the domain outside Tor.'
                            .tr,
                        style: _text(),
                      )
                    else if (domain == null)
                      Text(
                        'No domain to look up for this page.'.tr,
                        style: _text(),
                      )
                    else if (_rdap != null)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _rdap!.domain,
                            style: _text(
                              color: OxideColors.textPrimary,
                              weight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          for (final l in _rdap!.lines)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 3),
                              child: Text(l, style: _text()),
                            ),
                        ],
                      )
                    else ...[
                      Text(
                        settings.rdapWhoisEnabled
                            ? 'Who registered $domain, and when it expires.'
                            : 'Off. Tap to look up who registered $domain. '
                                  'Only the domain name is sent.',
                        style: _text(),
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        onPressed: _rdapLoading
                            ? null
                            : () => _lookupRdap(consentOnce: false),
                        icon: OxideIcon(
                          'search',
                          size: 15,
                          color: OxideColors.accentPrimary,
                        ),
                        label: Text(
                          _rdapLoading
                              ? 'Looking up...'.tr
                              : 'Look up domain registration'.tr,
                          style: TextStyle(
                            fontFamily: OxideTypography.ui,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: OxideColors.accentPrimary,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(
                            color: OxideColors.accentPrimary.withValues(
                              alpha: 0.55,
                            ),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          minimumSize: const Size(0, 40),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                      if (_rdapFailed) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Lookup failed. Check your connection and try again.'
                              .tr,
                          style: _text(size: 12, color: OxideColors.statusBurn),
                        ),
                      ],
                    ],
                  ]),

                  _section('Permissions for this site'.tr),
                  _card([
                    if (_persistBlocked)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(
                          'Private/Tor tab: site choices are not saved here, so this visit leaves no record.'
                              .tr,
                          style: _text(size: 11, color: OxideColors.textMuted),
                        ),
                      ),
                    for (final p in SiteInfoRules.permissions)
                      _permissionRow(
                        p.key,
                        p.value,
                        effective[p.key]!.value,
                        inheritedFrom: effective[p.key]!.sourceHost == _host
                            ? null
                            : effective[p.key]!.sourceHost,
                      ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(
                        children: [
                          OxideIcon(
                            'bell',
                            size: 18,
                            color: OxideColors.textSecondary,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Notifications'.tr,
                              style: _text(color: OxideColors.textPrimary),
                            ),
                          ),
                          Text(
                            'Always blocked'.tr,
                            style: _text(
                              size: 12,
                              color: OxideColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      'Notifications cannot be allowed in this browser yet.'.tr,
                      style: _text(size: 11, color: OxideColors.textMuted),
                    ),
                    const SizedBox(height: 4),
                    TextButton(
                      onPressed: (_persistBlocked || !hasEffective)
                          ? null
                          : () {
                              _resetPermissions();
                              setState(() {});
                            },
                      child: Text('Reset permissions for this site'.tr),
                    ),
                  ]),

                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _permissionRow(
    String key,
    String label,
    String? value, {
    String? inheritedFrom,
  }) {
    final askable = SitePolicySnapshot.askable.contains(key);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          OxideIcon(
            switch (key) {
              'camera' => 'camera',
              'mic' => 'mic',
              _ => 'map_pin',
            },
            size: 18,
            color: OxideColors.textSecondary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(label.tr, style: _text(color: OxideColors.textPrimary)),
          ),
          PopupMenuButton<String>(
            enabled: !_persistBlocked,
            tooltip: 'Choose what $label does on this site',
            onSelected: (v) {
              _setPermission(key, v == 'global' ? null : v);
              setState(() {});
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'global',
                child: Text('Use global setting'.tr),
              ),
              PopupMenuItem(value: 'allow', child: Text('Allow'.tr)),
              if (askable)
                PopupMenuItem(value: 'ask', child: Text('Ask first'.tr)),
              PopupMenuItem(value: 'block', child: Text('Block'.tr)),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: OxideColors.surfaceElevated,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: OxideColors.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    inheritedFrom == null
                        ? SiteInfoRules.choiceLabel(value)
                        : '${SiteInfoRules.choiceLabel(value)} · from $inheritedFrom',
                    style: _text(size: 12, color: OxideColors.textPrimary),
                  ),
                  const SizedBox(width: 4),
                  OxideIcon(
                    'chevron_down',
                    size: 14,
                    color: OxideColors.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
