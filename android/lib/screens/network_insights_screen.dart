import 'dart:async';
import '../services/app_language.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/download_item.dart' show formatBytes;
import '../services/network_insights.dart';
import '../services/site_policy.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

/// Network, TLS & permissions: one grouped page reached from
/// Privacy & Security, so Settings gains no new top-level row. Holds the
/// data meter, the opt-in local network log, recent TLS warnings and
/// per-site permission auto-revoke. OLED/ember tokens throughout, same
/// cards and rows as the rest of Settings.
class NetworkInsightsScreen extends ConsumerStatefulWidget {
  const NetworkInsightsScreen({super.key});

  @override
  ConsumerState<NetworkInsightsScreen> createState() =>
      _NetworkInsightsScreenState();
}

enum _LogFilter { all, pages, blocked, warnings }

class _NetworkInsightsScreenState extends ConsumerState<NetworkInsightsScreen> {
  _LogFilter _filter = _LogFilter.all;
  final Set<String> _expanded = {};

  @override
  void initState() {
    super.initState();
    unawaited(_loadAndSweep());
  }

  Future<void> _loadAndSweep() async {
    await NetworkInsights.ensureLoaded();
    if (!mounted) return;
    // Opening the page is also a sweep point, so an expired grant is
    // revoked (and shown as gone) rather than merely labelled expired.
    final next = await NetworkInsights.runRevokeSweep(
      ref.read(settingsProvider).siteOverridesJson,
    );
    if (next != null && mounted) {
      ref.read(settingsProvider.notifier).setSiteOverridesJson(next);
      OxideToast.show(context, 'Expired site permissions were revoked.');
    }
  }

  String _periodLabel(int days) => days == 0 ? 'Never' : 'After $days days';

  @override
  Widget build(BuildContext context) {
    // Rebuild on settings changes (grants list) and on log/meter writes.
    final settings = ref.watch(settingsProvider);
    return ValueListenableBuilder<int>(
      valueListenable: NetworkInsights.revision,
      builder: (context, _, _) {
        final now = DateTime.now();
        return SubScreen(
          title: 'Network, security & permissions',
          subtitle: 'Stored on this phone only. Nothing here is sent anywhere.',
          children: [
            const GroupLabel('Data meter'),
            _meterCard(now),
            const GroupLabel('Network log'),
            _logCard(),
            const GroupLabel('Security warnings'),
            _tlsCard(),
            const GroupLabel('Permission auto-revoke'),
            _revokeCard(settings.siteOverridesJson, now),
          ],
        );
      },
    );
  }

  // --- Data meter -------------------------------------------------------

  Widget _meterCard(DateTime now) {
    final today = NetworkInsights.meterFor(now);
    final week = NetworkInsights.meterWeek(now);
    final total = NetworkInsights.meterTotal(now);
    final peak = week.fold<int>(
      1,
      (m, e) => (e.meter.loads + e.meter.blocked) > m
          ? e.meter.loads + e.meter.blocked
          : m,
    );
    return CardBlock(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
          child: Row(
            children: [
              _stat('Loads today', '${today.loads}'),
              _stat('Blocked today', '${today.blocked}'),
              _stat('Est. saved', formatBytes(today.estimatedSavedBytes)),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
          child: Text(
            'Last 7 days: ${total.loads} loads, ${total.errors} failed, '
            '${total.blocked} blocked, ${total.httpLoads} unencrypted, '
            '${total.tlsWarnings} security warnings.',
            style: OxideTypography.settingSubtitle,
          ),
        ),
        // Compact 7-day bars: ember = page loads, muted = blocked.
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final e in week)
                Expanded(
                  child: Column(
                    children: [
                      SizedBox(
                        height: 44,
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: Container(
                            width: 14,
                            height:
                                3 +
                                41 * ((e.meter.loads + e.meter.blocked) / peak),
                            decoration: BoxDecoration(
                              color: OxideColors.accentPrimary.withValues(
                                alpha: 0.85,
                              ),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _weekday(e.day),
                        style: TextStyle(
                          fontFamily: OxideTypography.ui,
                          fontSize: 10,
                          color: OxideColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const DividerLine(),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: Text(
            'Counts only, no site names. Exact amounts are not available, '
            'so saved data is an estimate per blocked request. '
            'Downloads are not included.',
            style: OxideTypography.settingSubtitle,
          ),
        ),
        ActionRow(
          title: 'Reset data meter',
          iconName: 'trash',
          onTap: () async {
            await NetworkInsights.clearMeter();
            if (mounted) OxideToast.show(context, 'Data meter reset.');
          },
        ),
      ],
    );
  }

  Widget _stat(String label, String value) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: OxideColors.textPrimary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 2),
        Text(label, style: OxideTypography.settingSubtitle),
      ],
    ),
  );

  static String _weekday(DateTime d) =>
      const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][d.weekday - 1];

  // --- Network log ------------------------------------------------------

  List<NetLogEntry> get _filtered => switch (_filter) {
    _LogFilter.all => NetworkInsights.entries,
    _LogFilter.pages =>
      NetworkInsights.entries
          .where((e) => e.kind == NetEntryKind.page)
          .toList(),
    _LogFilter.blocked =>
      NetworkInsights.entries
          .where((e) => e.kind == NetEntryKind.blocked)
          .toList(),
    _LogFilter.warnings => NetworkInsights.warnings,
  };

  Widget _logCard() {
    final groups = NetworkInsights.groupedByHost(_filtered);
    return CardBlock(
      children: [
        ToggleRow(
          title: 'Keep a network log on this phone',
          subtitle:
              'Off by default. Host names only — never full addresses, '
              'paths or searches. Private, Tor and container tabs are '
              'never recorded. Kept 7 days, newest '
              '${NetworkInsights.maxEntries}. Turning it off clears it.',
          iconName: 'list',
          value: NetworkInsights.logOn,
          onChanged: (v) => unawaited(NetworkInsights.setLogOn(v)),
        ),
        if (NetworkInsights.logOn) ...[
          const DividerLine(),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: Wrap(
              spacing: 8,
              children: [
                for (final f in _LogFilter.values)
                  ChoiceChip(
                    label: Text(switch (f) {
                      _LogFilter.all => 'All',
                      _LogFilter.pages => 'Pages',
                      _LogFilter.blocked => 'Blocked',
                      _LogFilter.warnings => 'Warnings',
                    }),
                    selected: _filter == f,
                    onSelected: (_) => setState(() => _filter = f),
                    selectedColor: OxideColors.accentTint,
                    backgroundColor: OxideColors.surfaceElevated,
                    side: BorderSide(
                      color: _filter == f
                          ? OxideColors.accentPrimary
                          : OxideColors.borderSubtle,
                    ),
                    labelStyle: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 12,
                      color: _filter == f
                          ? OxideColors.accentPrimary
                          : OxideColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          if (groups.isEmpty)
            const OxideEmptyState(
              compact: true,
              icon: 'globe',
              title: 'Nothing recorded yet',
              message:
                  'Browse in a standard tab and loads, blocked '
                  'requests and warnings will appear here, grouped '
                  'by site. Stored on this phone only.',
            )
          else
            for (final group in groups.entries) ...[
              const DividerLine(),
              _hostGroup(group.key, group.value),
            ],
          const DividerLine(),
          ActionRow(
            title: 'Clear network log',
            iconName: 'trash',
            onTap: () async {
              await NetworkInsights.clearLog();
              if (mounted) OxideToast.show(context, 'Network log cleared.');
            },
          ),
        ],
      ],
    );
  }

  Widget _hostGroup(String host, List<NetLogEntry> entries) {
    final expanded = _expanded.contains(host);
    final blocked = entries.where((e) => e.kind == NetEntryKind.blocked).length;
    final warnings = entries.where((e) => e.isWarning).length;
    final summary = [
      '${entries.length} ${entries.length == 1 ? 'entry' : 'entries'}',
      if (blocked > 0) '$blocked blocked',
      if (warnings > 0) '$warnings warning${warnings == 1 ? '' : 's'}',
    ].join(' · ');
    return Column(
      children: [
        InkWell(
          onTap: () => setState(
            () => expanded ? _expanded.remove(host) : _expanded.add(host),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                OxideIcon(
                  warnings > 0 ? 'triangle_alert' : 'globe',
                  size: 18,
                  color: warnings > 0
                      ? OxideColors.statusSlow
                      : OxideColors.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        host,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: OxideTypography.settingTitle,
                      ),
                      Text(summary, style: OxideTypography.settingSubtitle),
                    ],
                  ),
                ),
                OxideIcon(
                  expanded ? 'chevron_up' : 'chevron_down',
                  size: 18,
                  color: OxideColors.textMuted,
                ),
              ],
            ),
          ),
        ),
        if (expanded)
          for (final e in entries.take(20))
            Padding(
              padding: const EdgeInsets.fromLTRB(42, 2, 14, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _entryLine(e),
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 12,
                        color: e.isWarning
                            ? OxideColors.statusSlow
                            : OxideColors.textSecondary,
                      ),
                    ),
                  ),
                  Text(
                    _time(e.at),
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 11,
                      color: OxideColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  static String _entryLine(NetLogEntry e) => switch (e.kind) {
    NetEntryKind.page =>
      e.outcome == 'loaded'
          ? 'Page loaded (${e.scheme})'
                '${e.durationMs == null ? '' : ' · ${e.durationMs} ms'}'
          : 'Page failed (${e.scheme})'
                '${e.detail == null ? '' : ' · ${e.detail}'}',
    NetEntryKind.blocked => 'Request blocked by Shields',
    NetEntryKind.warning => e.detail ?? 'Security warning',
  };

  static String _time(DateTime at) {
    final now = DateTime.now();
    final hh = at.hour.toString().padLeft(2, '0');
    final mm = at.minute.toString().padLeft(2, '0');
    final sameDay =
        at.year == now.year && at.month == now.month && at.day == now.day;
    return sameDay ? '$hh:$mm' : '${at.day}/${at.month} $hh:$mm';
  }

  // --- TLS warnings -----------------------------------------------------

  Widget _tlsCard() {
    final warnings = NetworkInsights.warnings.take(8).toList();
    return CardBlock(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              OxideIcon(
                'shield_lock',
                size: 18,
                color: OxideColors.accentPrimary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Certificate failures are blocked with no bypass. '
                  'Warnings from your loads — expired or mismatched '
                  'certificates, mixed content, plain HTTP — are listed '
                  'here when the network log is on. Tap the lock in the '
                  'address bar for a page certificate.',
                  style: OxideTypography.settingSubtitle,
                ),
              ),
            ],
          ),
        ),
        if (warnings.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Text(
              NetworkInsights.logOn
                  ? 'No security warnings recorded.'
                  : 'Turn on the network log to keep warning history.',
              style: OxideTypography.settingSubtitle,
            ),
          )
        else
          for (final w in warnings) ...[
            const DividerLine(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  const OxideIcon(
                    'triangle_alert',
                    size: 18,
                    color: OxideColors.statusSlow,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          w.detail ?? 'Security warning',
                          style: OxideTypography.settingTitle,
                        ),
                        Text(w.host, style: OxideTypography.settingSubtitle),
                      ],
                    ),
                  ),
                  Text(
                    _time(w.at),
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 11,
                      color: OxideColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
      ],
    );
  }

  // --- Permission auto-revoke -------------------------------------------

  Widget _revokeCard(String siteOverridesJson, DateTime now) {
    final overrides = SitePolicySnapshot.parseOverrides(siteOverridesJson);
    final grants = <({String host, String key})>[
      for (final host in overrides.entries)
        for (final perm in host.value.entries)
          if (PermissionRevoke.sensitiveKeys.contains(perm.key) &&
              perm.value == 'allow')
            (host: host.key, key: perm.key),
    ]..sort((a, b) => '${a.host}|${a.key}'.compareTo('${b.host}|${b.key}'));
    final period = NetworkInsights.revokeDays;
    return CardBlock(
      children: [
        ActionRow(
          title: 'Revoke unused site permissions',
          subtitle:
              '${_periodLabel(period)}. Applies to per-site Allow choices '
              'for location, camera, microphone, notifications and DRM. '
              'Age counts from when Oxide first saw the grant. Blocks '
              'and content choices are never changed.',
          iconName: 'timer',
          onTap: () => pickOption(
            context,
            'Revoke unused site permissions',
            [for (final d in PermissionRevoke.periodChoices) _periodLabel(d)],
            _periodLabel(period),
            (picked) async {
              final days = PermissionRevoke.periodChoices.firstWhere(
                (d) => _periodLabel(d) == picked,
              );
              await NetworkInsights.setRevokeDays(days);
              await _loadAndSweep();
            },
          ),
        ),
        if (grants.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 12),
            child: Text(
              'No site currently has an Allow permission to age out.'.tr,
              style: OxideTypography.settingSubtitle,
            ),
          )
        else
          for (final grant in grants) ...[
            const DividerLine(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${grant.host} · ${_permLabel(grant.key)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: OxideTypography.settingTitle,
                        ),
                        Text(
                          _grantSubtitle(grant.host, grant.key, period, now),
                          style: OxideTypography.settingSubtitle,
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      await NetworkInsights.renewStamp(grant.host, grant.key);
                      if (mounted) {
                        OxideToast.show(
                          context,
                          'Kept. The clock restarted for ${grant.host}.',
                        );
                      }
                    },
                    child: Text(
                      'Keep'.tr,
                      style: TextStyle(color: OxideColors.accentPrimary),
                    ),
                  ),
                  TextButton(
                    onPressed: () => _revokeNow(grant.host, grant.key),
                    child: Text(
                      'Revoke'.tr,
                      style: const TextStyle(color: OxideColors.statusBurn),
                    ),
                  ),
                ],
              ),
            ),
          ],
      ],
    );
  }

  String _grantSubtitle(String host, String key, int period, DateTime now) {
    final left = PermissionRevoke.daysLeft(
      firstSeenMs: NetworkInsights.stamps['$host|$key'],
      periodDays: period,
      now: now,
    );
    if (period == 0) return 'Allowed · auto-revoke is off';
    if (left == null) return 'Allowed · clock starts at the next check';
    if (left == 0) return 'Allowed · revokes at the next check';
    return 'Allowed · revokes in $left day${left == 1 ? '' : 's'}';
  }

  void _revokeNow(String host, String key) {
    final overrides = SitePolicySnapshot.parseOverrides(
      ref.read(settingsProvider).siteOverridesJson,
    );
    overrides[host]?.remove(key);
    if (overrides[host]?.isEmpty ?? false) overrides.remove(host);
    ref
        .read(settingsProvider.notifier)
        .setSiteOverridesJson(SitePolicySnapshot.encodeOverrides(overrides));
    OxideToast.show(context, 'Revoked ${_permLabel(key)} for $host.');
  }

  static String _permLabel(String key) => switch (key) {
    'mic' => 'Microphone',
    'drm' => 'DRM',
    _ => '${key[0].toUpperCase()}${key.substring(1)}',
  };
}
