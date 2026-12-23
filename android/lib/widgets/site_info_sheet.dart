import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/tab_model.dart';
import '../services/site_policy.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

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
    while (cursor.isNotEmpty) {
      final v = all[cursor]?[key];
      if (v != null) return (value: v, sourceHost: cursor);
      if (isIp) break;
      final dot = cursor.indexOf('.');
      cursor = dot >= 0 ? cursor.substring(dot + 1) : '';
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

/// Lock icon sheet. Connection, certificate, permissions and per-site shields.
/// No cookie or stored-data list (owner decision 1).
class SiteInfoSheet extends ConsumerStatefulWidget {
  const SiteInfoSheet({
    super.key,
    required this.tab,
    required this.loadCertificate,
    required this.shieldsOn,
    required this.onToggleShields,
  });

  final TabModel tab;
  final Future<Map<String, dynamic>?> Function()? loadCertificate;
  final bool shieldsOn;
  final ValueChanged<bool> onToggleShields;

  @override
  ConsumerState<SiteInfoSheet> createState() => _SiteInfoSheetState();
}

class _SiteInfoSheetState extends ConsumerState<SiteInfoSheet> {
  Future<Map<String, dynamic>?>? _cert;
  late bool _shields = widget.shieldsOn;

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
    padding: const EdgeInsets.only(top: 16, bottom: 6),
    child: Text(
      title.toUpperCase(),
      style: _text(
        size: 11,
        color: OxideColors.textMuted,
        weight: FontWeight.w600,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final tab = widget.tab;
    final overrides = SitePolicySnapshot.parseOverrides(
      ref.watch(settingsProvider).siteOverridesJson,
    );
    // Show the effective (possibly inherited) override per permission.
    final effective = <String, ({String? value, String? sourceHost})>{
      for (final p in SiteInfoRules.permissions)
        p.key: SiteInfoRules.effectiveOverride(overrides, _host, p.key),
    };
    final hasEffective = effective.values.any((e) => e.value != null);
    final secure = tab.isSecure;
    final statusColor = tab.isOnion
        ? OxideColors.statusOnion
        : (secure ? OxideColors.statusSuccess : OxideColors.textMuted);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _host.isEmpty ? 'This page' : _host,
                style: _text(
                  size: 17,
                  color: OxideColors.textPrimary,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  OxideIcon(
                    secure || tab.isOnion ? 'lock' : 'lock_open',
                    size: 18,
                    color: statusColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      SiteInfoRules.connectionText(tab),
                      style: _text(color: OxideColors.textPrimary),
                    ),
                  ),
                ],
              ),

              _section('Certificate'),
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
                      return Text('Checking certificate...', style: _text());
                    }
                    final cert = snap.data?['cert'];
                    final map = cert is Map ? cert : null;
                    final lines = [
                      ...SiteInfoRules.certificateLines(map, DateTime.now()),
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
                      ],
                    );
                  },
                ),

              _section('Permissions for this site'),
              if (_persistBlocked)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    'Private/Tor tab: site choices are not saved here, so this visit leaves no record.',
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
                    Expanded(
                      child: Text(
                        'Notifications',
                        style: _text(color: OxideColors.textPrimary),
                      ),
                    ),
                    Text(
                      'Always blocked',
                      style: _text(size: 12, color: OxideColors.textMuted),
                    ),
                  ],
                ),
              ),
              Text(
                'Notifications cannot be allowed in this browser yet.',
                style: _text(size: 11, color: OxideColors.textMuted),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: (_persistBlocked || !hasEffective)
                    ? null
                    : () {
                        _resetPermissions();
                        setState(() {});
                      },
                child: const Text('Reset permissions for this site'),
              ),

              _section('Shields'),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Shields on for this site',
                      style: _text(color: OxideColors.textPrimary),
                    ),
                  ),
                  Switch(
                    value: _shields,
                    // The shields-off set is persisted by host, so it
                    // must not be changed from a private/onion tab.
                    onChanged: _persistBlocked
                        ? null
                        : (v) {
                            setState(() => _shields = v);
                            widget.onToggleShields(v);
                          },
                  ),
                ],
              ),
              Text(
                _persistBlocked
                    ? 'Shields choices are not saved for private/Tor sites.'
                    : 'Turning Shields off lets this site load trackers and ads.',
                style: _text(size: 11, color: OxideColors.textMuted),
              ),
            ],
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
          Expanded(
            child: Text(label, style: _text(color: OxideColors.textPrimary)),
          ),
          PopupMenuButton<String>(
            enabled: !_persistBlocked,
            tooltip: 'Choose what $label does on this site',
            onSelected: (v) {
              _setPermission(key, v == 'global' ? null : v);
              setState(() {});
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'global',
                child: Text('Use global setting'),
              ),
              const PopupMenuItem(value: 'allow', child: Text('Allow')),
              if (askable)
                const PopupMenuItem(value: 'ask', child: Text('Ask first')),
              const PopupMenuItem(value: 'block', child: Text('Block')),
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
