// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/app_language.dart';

import '../brand/oxide_mark.dart';
import '../models/settings_model.dart';
import '../services/platform_service.dart';
import '../state/settings_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_toast.dart';

/// Settings > Appearance & Themes > App icon: Ember (default), White
/// (white mark on black) or Black (black mark on white). Switching swaps
/// the enabled launcher alias natively; the app is not restarted.
class AppIconPicker extends ConsumerStatefulWidget {
  const AppIconPicker({super.key});

  @override
  ConsumerState<AppIconPicker> createState() => _AppIconPickerState();
}

class _AppIconPickerState extends ConsumerState<AppIconPicker> {
  String? _selected;
  bool _busy = false;

  static const _options = <(String, String, Color, Color)>[
    // variant, label, tile colour, mark colour
    ('ember', 'Ember', OxideBrandColors.ember, OxideBrandColors.ink),
    ('white', 'White', Color(0xFF000000), Color(0xFFFFFFFF)),
    ('black', 'Black', Color(0xFFFFFFFF), Color(0xFF000000)),
  ];

  @override
  void initState() {
    super.initState();
    PlatformService.instance.appIconVariant().then((v) {
      if (mounted && v != null) setState(() => _selected = v);
    });
  }

  Future<void> _pick(String variant, String label) async {
    if (_busy || variant == _selected) return;
    setState(() => _busy = true);
    final ok = await PlatformService.instance.setAppIconVariant(variant);
    if (!mounted) return;
    if (ok) {
      // Match the in-app accent to the icon: White icon = white accent
      // on every control, outline and icon; Black = monochrome;
      // Ember = Oxide Ember. Accent can still be changed separately
      // in Appearance afterwards.
      ref.read(settingsProvider.notifier).setAccentColor(switch (variant) {
        'white' => AccentColorSetting.white,
        'black' => AccentColorSetting.monochrome,
        _ => AccentColorSetting.oxideEmber,
      });
    }
    setState(() {
      _busy = false;
      if (ok) _selected = variant;
    });
    OxideToast.show(
      context,
      ok
          ? '{0} icon set. It updates on your Home screen when you leave Oxide. If a pinned icon stays old, remove and re-add it.'
                .trf([label.tr])
          : 'Could not change the app icon.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(
        children: [
          for (final (variant, label, tile, mark) in _options) ...[
            Expanded(child: _tile(variant, label, tile, mark)),
            if (variant != _options.last.$1) const SizedBox(width: 12),
          ],
        ],
      ),
    );
  }

  Widget _tile(String variant, String label, Color tile, Color mark) {
    final selected = _selected == variant;
    return Semantics(
      button: true,
      selected: selected,
      label: '{0} app icon'.trf([label.tr]),
      child: GestureDetector(
        onTap: () => _pick(variant, label),
        child: Column(
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                // Ember preview uses the real launcher gradient.
                gradient: variant == 'ember'
                    ? const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFFFF8533), Color(0xFFE04F16)],
                      )
                    : null,
                color: variant == 'ember' ? null : tile,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: selected
                      ? OxideColors.accentPrimary
                      : OxideColors.borderSubtle,
                  width: selected ? 2.5 : 1,
                ),
              ),
              child: Center(child: OxideMark.mono(size: 40, color: mark)),
            ),
            const SizedBox(height: 8),
            Text(
              label.tr,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontFamilyFallback: OxideTypography.uiFallback,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected
                    ? OxideColors.textPrimary
                    : OxideColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
