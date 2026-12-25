import 'dart:io';

import '../services/app_language.dart';

import 'package:flutter/material.dart';

import '../services/home_wallpaper.dart';
import '../theme/oxide_colors.dart';
import 'oxide_glass.dart';
import 'oxide_icon.dart';
import 'oxide_toast.dart';

/// Wallpaper picker: thumbnail grid of the built-in HD
/// scenes plus a custom-photo tile. The custom image is copied into
/// app-private storage by native code (see HomeWallpaper), applied to
/// standard Home only, and can be removed/reset to Ember Hills here.
/// Shared by Customize Home and Settings > Appearance.
class WallpaperPicker extends StatelessWidget {
  const WallpaperPicker({super.key});

  Future<void> _pickCustom(BuildContext context) async {
    final err = await HomeWallpaper.pickAndSet();
    if (!context.mounted) return;
    OxideToast.show(
      context,
      err ?? 'Wallpaper set. It stays on this phone only.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: HomeWallpaper.state,
      builder: (context, wp, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 0.78,
            children: [
              for (final preset in HomeWallpaper.presets)
                _tile(
                  context,
                  label: HomeWallpaper.presetLabel(preset),
                  selected: wp.path == null && wp.preset == preset,
                  image: Image.asset(
                    HomeWallpaper.presetAsset(preset),
                    fit: BoxFit.cover,
                    // Thumbnail decode only; Home decodes the full asset.
                    cacheWidth: 320,
                  ),
                  onTap: () async {
                    if (wp.path != null) await HomeWallpaper.clear();
                    await HomeWallpaper.setPreset(preset);
                  },
                ),
              _tile(
                context,
                label: 'Your photo'.tr,
                selected: wp.path != null,
                image: wp.path != null
                    ? Image.file(
                        File(wp.path!),
                        fit: BoxFit.cover,
                        cacheWidth: 320,
                        errorBuilder: (_, __, ___) => _customPlaceholder(),
                      )
                    : _customPlaceholder(),
                onTap: () => _pickCustom(context),
              ),
            ],
          ),
          if (wp.path != null) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final dim in HomeWallpaper.dimChoices)
                  ChoiceChip(
                    label: Text(HomeWallpaper.dimLabel(dim).tr),
                    selected: HomeWallpaper.clampDim(wp.dim) == dim,
                    onSelected: (_) => HomeWallpaper.setDim(dim),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await HomeWallpaper.clear();
                      if (context.mounted) {
                        OxideToast.show(context, 'Custom wallpaper removed.');
                      }
                    },
                    icon: const OxideIcon('trash', size: 16),
                    label: Text('Remove custom'.tr),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await HomeWallpaper.resetToDefault();
                      if (context.mounted) {
                        OxideToast.show(
                          context,
                          'Wallpaper reset to Ember Hills.',
                        );
                      }
                    },
                    icon: const OxideIcon('refresh', size: 16),
                    label: Text('Reset default'.tr),
                  ),
                ),
              ],
            ),
          ] else if (wp.preset != 'ember') ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => HomeWallpaper.resetToDefault(),
                icon: const OxideIcon('refresh', size: 16),
                label: Text('Reset to Ember Hills'.tr),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _customPlaceholder() => ColoredBox(
    color: OxideColors.surfaceElevated,
    child: Center(
      child: OxideIcon('plus', size: 26, color: OxideColors.textSecondary),
    ),
  );

  Widget _tile(
    BuildContext context, {
    required String label,
    required bool selected,
    required Widget image,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      label: selected
          ? 'Wallpaper {0}, selected'.trf([label.tr])
          : 'Wallpaper {0}'.trf([label.tr]),
      child: GestureDetector(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: selected
                        ? OxideColors.accentPrimary
                        : OxideColors.borderSubtle,
                    width: selected ? 2.4 : 1,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      image,
                      if (selected)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: OxideColors.accentPrimary,
                            ),
                            child: const Center(
                              child: OxideIcon(
                                'check',
                                size: 14,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              label.tr,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: OxideColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Bottom-sheet wrapper so Settings > Appearance opens the same picker.
Future<void> showWallpaperPickerSheet(BuildContext context) {
  HomeWallpaper.ensureLoaded();
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) => OxideGlassSheet(
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'Home wallpaper'.tr,
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  ('Built-in scenes, or your own photo. '
                          'Private and Tor Home stay flat.')
                      .tr,
                ),
              ),
              WallpaperPicker(),
            ],
          ),
        ),
      ),
    ),
  );
}
