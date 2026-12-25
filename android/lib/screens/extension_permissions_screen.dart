import 'package:flutter/material.dart';
import '../services/app_language.dart';
import 'package:flutter/services.dart';

import '../services/addon_service.dart';
import '../services/extension_permissions.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/oxide_toast.dart';
import '../widgets/settings_kit.dart';

/// Extension Permissions review: what each installed extension is allowed
/// to do, in plain language, grouped by reach (Needs care / Worth knowing /
/// Ordinary). Read-only — switching an extension off or removing it stays
/// in Extensions & Add-ons. Data comes from AddonService.list (granted
/// permissions and origins reported by GeckoView).
class ExtensionPermissionsScreen extends StatefulWidget {
  /// Injectable for tests; defaults to the real add-on list.
  final Future<List<AddonInfo>> Function()? loader;

  const ExtensionPermissionsScreen({super.key, this.loader});

  @override
  State<ExtensionPermissionsScreen> createState() =>
      _ExtensionPermissionsScreenState();
}

class _ExtensionPermissionsScreenState
    extends State<ExtensionPermissionsScreen> {
  List<ExtensionPermissionReview>? _reviews;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final addons = await (widget.loader ?? AddonService.list)();
      if (!mounted) return;
      setState(() {
        _reviews = ExtensionPermissions.reviewAll(addons);
        _failed = false;
      });
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() => _failed = true);
      OxideToast.show(context, AddonService.explain(e.code));
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reviews = _reviews;
    return SubScreen(
      title: 'Extension Permissions',
      subtitle:
          'What each extension is allowed to do, in plain language. '
          'This is a review only — switch extensions off or remove them in '
          'Extensions & Add-ons.',
      children: [
        if (reviews == null && !_failed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: OxideColors.accentPrimary,
                ),
              ),
            ),
          )
        else if (_failed)
          CardBlock(
            children: [
              ActionRow(
                title: 'Could not read your extensions',
                subtitle:
                    'Oxide could not read your extensions. Nothing was changed.',
                iconName: 'triangle_alert',
                iconColor: OxideColors.statusBurn,
                trailing: Text(
                  'Try again'.tr,
                  style: OxideTypography.settingSubtitle.copyWith(
                    color: OxideColors.accentPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () {
                  setState(() => _failed = false);
                  _reload();
                },
              ),
            ],
          )
        else if (reviews!.isEmpty)
          const CardBlock(
            children: [
              StatusRow(
                title: 'No extensions installed',
                subtitle:
                    'When you install one, what it can do will be listed here.',
                iconName: 'extensions',
                status: '',
              ),
            ],
          )
        else
          for (final review in reviews) ...[
            _AddonHeader(review: review),
            if (review.isEmpty)
              const CardBlock(
                children: [
                  StatusRow(
                    title: 'No special permissions',
                    subtitle: 'This extension holds no extra access.',
                    iconName: 'shield_check',
                    status: '',
                  ),
                ],
              )
            else
              for (final group in review.groups) ...[
                GroupLabel(group.risk.label),
                CardBlock(
                  children: [
                    for (final (i, info) in group.items.indexed) ...[
                      if (i > 0) const DividerLine(),
                      _PermissionRow(info: info),
                    ],
                  ],
                ),
              ],
            const SizedBox(height: 8),
          ],
      ],
    );
  }
}

Color _riskColor(PermissionRisk risk) => switch (risk) {
  PermissionRisk.high => OxideColors.statusBurn,
  PermissionRisk.notable => OxideColors.statusSlow,
  PermissionRisk.ordinary => OxideColors.statusSuccess,
};

String _riskIcon(PermissionRisk risk) => switch (risk) {
  PermissionRisk.high => 'triangle_alert',
  PermissionRisk.notable => 'info',
  PermissionRisk.ordinary => 'check_circle',
};

class _AddonHeader extends StatelessWidget {
  final ExtensionPermissionReview review;
  const _AddonHeader({required this.review});

  @override
  Widget build(BuildContext context) {
    final addon = review.addon;
    final highest = review.highest;
    final details = [
      if (addon.version.isNotEmpty) 'Version ${addon.version}',
      addon.enabled ? 'On' : 'Off',
      if (addon.bundled) 'Bundled with Oxide',
      addon.allowedInPrivate
          ? 'Allowed in Private & Tor tabs'
          : 'Standard tabs only',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OxideIcon('extensions', size: 20, color: OxideColors.accentPrimary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  addon.name.isEmpty ? addon.id : addon.name,
                  style: OxideTypography.settingTitle,
                ),
                const SizedBox(height: 3),
                Text(details, style: OxideTypography.settingSubtitle),
                const SizedBox(height: 3),
                Text(review.summary, style: OxideTypography.settingSubtitle),
              ],
            ),
          ),
          if (highest != null) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: OxideColors.accentTint,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: OxideColors.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OxideIcon(
                    _riskIcon(highest),
                    size: 13,
                    color: _riskColor(highest),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    highest.label,
                    style: OxideTypography.settingSubtitle.copyWith(
                      color: _riskColor(highest),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  final PermissionInfo info;
  const _PermissionRow({required this.info});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OxideIcon(info.iconName, size: 20, color: _riskColor(info.risk)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(info.title, style: OxideTypography.settingTitle),
                const SizedBox(height: 3),
                Text(info.explanation, style: OxideTypography.settingSubtitle),
                const SizedBox(height: 3),
                Text(
                  info.id,
                  style: OxideTypography.settingSubtitle.copyWith(
                    color: OxideColors.textMuted,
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
