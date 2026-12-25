// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

// Settings > Burn: the centre button's action, how much standard history a
// Burn removes, and Burn Session on Exit. Opened from the Settings root
// Burn tile (which keeps its quick on-exit switch).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/settings_model.dart';
import '../services/app_language.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import '../widgets/oxide_icon.dart';
import '../widgets/settings_kit.dart';

class BurnSettingsScreen extends ConsumerWidget {
  const BurnSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final n = ref.read(settingsProvider.notifier);
    return SubScreen(
      title: 'Burn',
      subtitle: 'Button action, history range and wipe on exit',
      children: [
        const GroupLabel('Centre button'),
        CardBlock(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
              child: Row(
                children: [
                  Expanded(
                    child: _CenterActionChoice(
                      iconName: 'burn_flame',
                      label: 'Burn',
                      subtitle: 'Wipe browsing data',
                      selected: s.dockCenterAction == DockCenterAction.burn,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        n.setDockCenterAction(DockCenterAction.burn);
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _CenterActionChoice(
                      iconName: 'settings',
                      label: 'Settings',
                      subtitle: 'Open Settings instead',
                      selected: s.dockCenterAction == DockCenterAction.settings,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        n.setDockCenterAction(DockCenterAction.settings);
                      },
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
              child: Text(
                'Standard tabs only. Private and Tor tabs always keep the Burn button.'
                    .tr,
                style: OxideTypography.settingSubtitle,
              ),
            ),
          ],
        ),
        const GroupLabel('History to burn'),
        CardBlock(
          children: [
            for (final (i, range) in BurnRange.values.indexed) ...[
              if (i > 0) const DividerLine(),
              _BurnRangeRow(
                range: range,
                selected: s.burnRange == range,
                onTap: () {
                  HapticFeedback.selectionClick();
                  n.setBurnRange(range);
                },
              ),
            ],
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
          child: Text(
            'The range limits standard history and recently closed tabs. Cookies, cache, site data, archived tabs and logs are always cleared fully, and Private and Tor Burns always wipe their whole session.'
                .tr,
            style: OxideTypography.settingSubtitle,
          ),
        ),
        const GroupLabel('Burn Session on Exit'),
        CardBlock(
          children: [
            ToggleRow(
              title: 'Automatically wipe cache & cookies',
              subtitle: 'Runs when you close Oxide or remove it from Recents',
              iconName: 'burn_flame',
              iconColor: OxideColors.statusBurn,
              value: s.burnOnExit,
              onChanged: (v) => n.setBurnOnExit(v),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: OxideGlass.cardDecoration(context, radius: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  OxideIcon('info', color: OxideColors.accentPrimary, size: 18),
                  const SizedBox(width: 8),
                  Text(
                    'What gets wiped'.tr,
                    style: TextStyle(
                      fontFamily: OxideTypography.ui,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: OxideColors.textPrimary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const _Bullet('Data sites saved on this phone'),
              const _Bullet('Cookies from all sites'),
              const _Bullet('Temporary page files'),
              const _Bullet('Saved website sign-ins'),
              const _Bullet('All open tabs'),
              const SizedBox(height: 10),
              Text(
                'This runs when you close Oxide or remove it from Recents.'.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontSize: 12,
                  height: 1.5,
                  color: OxideColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CenterActionChoice extends StatelessWidget {
  const _CenterActionChoice({
    required this.iconName,
    required this.label,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });
  final String iconName;
  final String label;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label.tr,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          decoration: BoxDecoration(
            color: selected
                ? OxideColors.accentPrimary.withValues(alpha: 0.16)
                : OxideColors.surfaceCard.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? OxideColors.accentPrimary
                  : OxideColors.borderSubtle,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 38,
                decoration: BoxDecoration(
                  color: OxideColors.accentPrimary,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Center(
                  child: OxideIcon(iconName, size: 21, color: Colors.white),
                ),
              ),
              const SizedBox(height: 7),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      label.tr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontSize: 13,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: selected
                            ? OxideColors.accentPrimary
                            : OxideColors.textPrimary,
                      ),
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 3),
                    OxideIcon(
                      'check',
                      size: 13,
                      color: OxideColors.accentPrimary,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              Text(
                subtitle.tr,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: OxideTypography.settingSubtitle,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BurnRangeRow extends StatelessWidget {
  const _BurnRangeRow({
    required this.range,
    required this.selected,
    required this.onTap,
  });

  final BurnRange range;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return HighlightableRow(
      title: range.label,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  range.label.tr,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 14,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected
                        ? OxideColors.accentPrimary
                        : OxideColors.textPrimary,
                  ),
                ),
              ),
              if (selected)
                OxideIcon(
                  'check_circle',
                  size: 20,
                  color: OxideColors.accentPrimary,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Bullet extends StatelessWidget {
  final String text;
  const _Bullet(this.text);
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: SizedBox(
              width: 5,
              height: 5,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: OxideColors.accentPrimary,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontSize: 13,
                height: 1.45,
                color: OxideColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
