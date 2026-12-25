// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/app_language.dart';
import '../services/drm_support.dart';
import '../services/platform_service.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_glass.dart';
import 'oxide_icon.dart';

/// Settings > Site settings > Protected Content (DRM / Widevine).
///
/// The row subtitle carries the phone's real Widevine state (Android
/// MediaDrm, never guessed); tapping opens a sheet with the choice
/// (Ask first / Blocked / Allowed), what this phone reports, and the
/// honest limits. Playback itself is GeckoView EME through Android's
/// Widevine with the per-site permission — Oxide never bypasses DRM.
class DrmSettingsRow extends ConsumerStatefulWidget {
  const DrmSettingsRow({super.key, this.supportOverride});

  /// Test seam: replaces the platform-channel probe in goldens.
  final Future<DrmSupport> Function()? supportOverride;

  @override
  ConsumerState<DrmSettingsRow> createState() => _DrmSettingsRowState();
}

class _DrmSettingsRowState extends ConsumerState<DrmSettingsRow> {
  late final Future<DrmSupport> _support =
      widget.supportOverride?.call() ??
      PlatformService.instance.getDrmSupport().then(DrmSupport.fromMap);

  @override
  Widget build(BuildContext context) {
    final choice = ref.watch(settingsProvider).siteDrm;
    return InkWell(
      onTap: () => showDrmSheet(
        context,
        support: _support,
        supportOverride: widget.supportOverride,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            OxideIcon(
              'shield_check',
              size: 20,
              color: OxideColors.textSecondary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Protected Content (DRM / Widevine)'.tr,
                    style: OxideTypography.settingTitle,
                  ),
                  const SizedBox(height: 3),
                  FutureBuilder<DrmSupport>(
                    future: _support,
                    builder: (context, snap) {
                      final status = snap.hasData
                          ? snap.data!.shortStatus
                          : 'Checking Widevine on this phone...'.tr;
                      return Text(
                        '${choice.tr} · $status',
                        style: OxideTypography.settingSubtitle,
                      );
                    },
                  ),
                ],
              ),
            ),
            OxideIcon(
              'chevron_right',
              color: OxideColors.textSecondary,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}

/// The DRM detail sheet: choice, real phone state, plain-language limits.
Future<void> showDrmSheet(
  BuildContext context, {
  Future<DrmSupport>? support,
  Future<DrmSupport> Function()? supportOverride,
}) {
  final future =
      support ??
      supportOverride?.call() ??
      PlatformService.instance.getDrmSupport().then(DrmSupport.fromMap);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => OxideGlassSheet(
      margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      padding: EdgeInsets.zero,
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 560,
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.88,
          ),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
              child: _DrmSheetBody(support: future),
            ),
          ),
        ),
      ),
    ),
  );
}

class _DrmSheetBody extends ConsumerWidget {
  const _DrmSheetBody({required this.support});
  final Future<DrmSupport> support;

  TextStyle _text({double size = 13, Color? color, FontWeight? weight}) =>
      TextStyle(
        fontFamily: OxideTypography.ui,
        fontSize: size,
        height: 1.45,
        color: color ?? OxideColors.textSecondary,
        fontWeight: weight,
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final choice = ref.watch(settingsProvider).siteDrm;
    final notifier = ref.read(settingsProvider.notifier);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 4),
        const SizedBox(height: 14),
        Row(
          children: [
            OxideIcon(
              'shield_check',
              size: 20,
              color: OxideColors.accentPrimary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Protected Content (DRM / Widevine)'.tr,
                style: _text(
                  size: 16,
                  color: OxideColors.textPrimary,
                  weight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          'Some streaming sites protect video with DRM. With your '
                  "permission, Oxide plays it through Android's built-in "
                  'Widevine. Oxide never removes or bypasses DRM.'
              .tr,
          style: _text(),
        ),
        const SizedBox(height: 14),
        // Choice: same three values the site policy enforces.
        for (final option in const ['Ask first', 'Blocked', 'Allowed'])
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => notifier.setSiteDrm(option),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      option.tr,
                      style: _text(
                        size: 14,
                        color: OxideColors.textPrimary,
                        weight: option == choice
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                  if (option == choice)
                    OxideIcon(
                      'check',
                      size: 18,
                      color: OxideColors.accentPrimary,
                    ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: OxideColors.surfaceCard,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: OxideColors.borderSubtle),
          ),
          child: FutureBuilder<DrmSupport>(
            future: support,
            builder: (context, snap) {
              if (!snap.hasData) {
                return Text(
                  'Checking Widevine on this phone...'.tr,
                  style: _text(),
                );
              }
              final d = snap.data!;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      OxideIcon(
                        d.available ? 'shield_check' : 'shield_off',
                        size: 16,
                        color: d.available
                            ? OxideColors.statusSuccess
                            : OxideColors.statusBurn,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          d.shortStatus,
                          style: _text(
                            color: OxideColors.textPrimary,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  // shortStatus already names the level; skip its line.
                  for (final line in d.detailLines.skip(
                    !d.available || d.securityLevel.isNotEmpty ? 1 : 0,
                  ))
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(line, style: _text(size: 12)),
                    ),
                  // No "this site" text here: Settings has no site. The
                  // prompt a site triggers carries drmUnavailableText.
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        Text(drmIdentifierWarning, style: _text(size: 12)),
        const SizedBox(height: 8),
        Text(
          'A site may still refuse to play, or limit quality, in Oxide. '
                  "That choice is the site's — Oxide cannot promise every "
                  'service will work.'
              .tr,
          style: _text(size: 12),
        ),
        const SizedBox(height: 8),
        Text(
          'Change this for one site in the site sheet (tap the lock) or '
                  'under All Sites.'
              .tr,
          style: _text(size: 12, color: OxideColors.textMuted),
        ),
      ],
    );
  }
}
