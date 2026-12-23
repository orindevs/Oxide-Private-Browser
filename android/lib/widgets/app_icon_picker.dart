// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'package:flutter/material.dart';

import '../brand/oxide_mark.dart';
import '../services/platform_service.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_toast.dart';

/// Settings > Appearance & Themes > App icon: Ember (default), White
/// (white mark on black) or Black (black mark on white). Switching swaps
/// the enabled launcher alias natively; the app is not restarted.
class AppIconPicker extends StatefulWidget {
  const AppIconPicker({super.key});

  @override
  State<AppIconPicker> createState() => _AppIconPickerState();
}

class _AppIconPickerState extends State<AppIconPicker> {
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
    setState(() {
      _busy = false;
      if (ok) _selected = variant;
    });
    OxideToast.show(
      context,
      ok
          ? '$label icon set. Your Home screen may take a moment to update.'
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
      label: '$label app icon',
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
              child: Center(
                child: OxideMark.mono(size: 40, color: mark),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: TextStyle(
                fontFamily: OxideTypography.ui,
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
