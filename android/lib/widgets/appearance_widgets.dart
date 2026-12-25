import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/app_language.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/settings_model.dart';
import '../state/browser_provider.dart';
import '../state/settings_provider.dart';
import '../state/system_accent_provider.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_motion.dart';
import '../theme/oxide_palette.dart';
import '../theme/oxide_typography.dart';
import 'oxide_glass.dart';
import 'oxide_icon.dart';
import 'oxide_toast.dart';

/// Visual pieces of Settings > Appearance & Themes: a live mini-browser, a swatch row,
/// address-bar wireframes and a page text size control. Every piece reads the same OxideColors
/// tokens the app uses, so each preview matches what the app shows.

/// Motion for colour and position changes. Same 220 ms settle as the rest of the Appearance screen.
const Duration kAppearanceSettle = Duration(milliseconds: 220);

/// Range of the Default Page Text Size slider, defined in settings_model.dart.
const double kPageTextMin = kPageTextScaleMin;
const double kPageTextMax = kPageTextScaleMax;

String accentLabel(AccentColorSetting a) => switch (a) {
  AccentColorSetting.oxideEmber => 'Oxide Ember',
  AccentColorSetting.torViolet => 'Tor Violet',
  AccentColorSetting.cobaltBlue => 'Cobalt Blue',
  AccentColorSetting.emerald => 'Emerald',
  AccentColorSetting.monochrome => 'Monochrome',
  AccentColorSetting.white => 'White',
  AccentColorSetting.materialYou => 'Material You',
  AccentColorSetting.custom => 'Custom',
};

String themeModeLabel(ThemeModeSetting m) => switch (m) {
  ThemeModeSetting.oledDark => 'OLED Matte',
  ThemeModeSetting.pitchBlack => 'Pitch Black',
  ThemeModeSetting.system => 'System Follow',
};

String _themeModeHint(ThemeModeSetting m) => switch (m) {
  ThemeModeSetting.oledDark =>
    'Near-black grey canvas. The default dark theme.',
  ThemeModeSetting.pitchBlack => 'Pure black canvas for OLED screens.',
  ThemeModeSetting.system =>
    'Follows your phone. Dark uses OLED Matte, light uses the light palette.',
};

BoxDecoration _cardDecoration(BuildContext context, {double radius = 16}) =>
    OxideGlass.cardDecoration(context, radius: radius);

double _clampPageText(double v) => clampPageTextScale(v);

// ---------------------------------------------------------------------------
// 1. Live mini-browser preview
// ---------------------------------------------------------------------------

/// Top card of the Appearance screen. Rebuilds whenever Theme Mode, Accent Color, Address Bar
/// Position, Dock or Page Text Size changes.
class AppearancePreviewCard extends ConsumerWidget {
  const AppearancePreviewCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final dials = ref.watch(browserProvider.select((b) => b.speedDials));
    final systemAccent = ref.watch(systemAccentProvider).valueOrNull?.first;
    final barAtBottom = s.addressBarPosition == AddressBarPosition.bottom;
    final pageText = (s.textScale * 100).round();
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: _cardDecoration(context),
      child: Row(
        children: [
          MiniBrowser(
            barAtBottom: barAtBottom,
            compactDock: s.dockMode == DockMode.minimalist,
            textScale: _clampPageText(s.textScale),
            accent: accentSwatchColor(
              s.accentColor,
              systemAccent: systemAccent,
              customAccentHex: s.customAccentHex,
            ),
            dialInitials: [for (final d in dials.take(4)) d.initial],
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Preview'.tr, style: OxideTypography.settingSubtitle),
                const SizedBox(height: 4),
                Text(
                  themeModeLabel(s.themeMode).tr,
                  style: OxideTypography.settingTitle,
                ),
                const SizedBox(height: 8),
                _SummaryLine(
                  dot: accentSwatchColor(
                    s.accentColor,
                    systemAccent: systemAccent,
                    customAccentHex: s.customAccentHex,
                  ),
                  text: accentLabel(s.accentColor).tr,
                ),
                const SizedBox(height: 6),
                _SummaryLine(
                  text:
                      (barAtBottom ? 'Address bar: bottom' : 'Address bar: top')
                          .tr,
                ),
                const SizedBox(height: 6),
                _SummaryLine(text: 'Page text: {0}%'.trf([pageText])),
                const SizedBox(height: 10),
                Text(
                  'Changes apply as you pick them.'.tr,
                  style: OxideTypography.settingSubtitle,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryLine extends StatelessWidget {
  final Color? dot;
  final String text;
  const _SummaryLine({this.dot, required this.text});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (dot != null) ...[
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
        ],
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: OxideTypography.ui,
              fontFamilyFallback: OxideTypography.uiFallback,
              fontSize: 13,
              color: OxideColors.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}

/// A small phone-shaped browser: address pill (top or above the dock), page text, speed dial tiles
/// and the floating dock. Positions and colours animate for the 220 ms settle.
class MiniBrowser extends StatelessWidget {
  final bool barAtBottom;
  final bool compactDock;
  final double textScale;
  final Color accent;
  final List<String> dialInitials;

  const MiniBrowser({
    super.key,
    required this.barAtBottom,
    required this.compactDock,
    required this.textScale,
    required this.accent,
    required this.dialInitials,
  });

  static const double width = 128;
  static const double height = 226;
  static const double _pillHeight = 20;

  @override
  Widget build(BuildContext context) {
    final dockHeight = compactDock ? 14.0 : 20.0;
    const dockBottom = 8.0;
    return SizedBox(
      width: width,
      height: height,
      child: AnimatedContainer(
        duration: OxideMotion.dIn(context, kAppearanceSettle),
        curve: Curves.easeOutCubic,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: OxideColors.bgCanvas,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: OxideColors.borderSubtle, width: 1.5),
        ),
        child: Stack(
          children: [
            Positioned(
              left: 10,
              right: 10,
              top: 40,
              child: _PageBody(
                dialInitials: dialInitials,
                accent: accent,
                textScale: textScale,
              ),
            ),
            AnimatedPositioned(
              key: const ValueKey('preview-address-bar'),
              duration: OxideMotion.dIn(context, kAppearanceSettle),
              curve: Curves.easeOutCubic,
              left: 8,
              right: 8,
              top: barAtBottom ? null : 10,
              bottom: barAtBottom ? dockBottom + dockHeight + 6 : null,
              height: _pillHeight,
              child: _Pill(accent: accent),
            ),
            AnimatedPositioned(
              key: const ValueKey('preview-dock'),
              duration: OxideMotion.dIn(context, kAppearanceSettle),
              curve: Curves.easeOutCubic,
              left: 14,
              right: 14,
              bottom: dockBottom,
              height: dockHeight,
              child: _Dock(accent: accent, compact: compactDock),
            ),
          ],
        ),
      ),
    );
  }
}

class _PageBody extends StatelessWidget {
  final List<String> dialInitials;
  final Color accent;
  final double textScale;
  const _PageBody({
    required this.dialInitials,
    required this.accent,
    required this.textScale,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 52,
          height: 5,
          decoration: BoxDecoration(
            color: accent,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Oxide keeps your reading clear.'.tr,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: OxideTypography.ui,
            fontFamilyFallback: OxideTypography.uiFallback,
            fontSize: 9 * textScale,
            height: 1.35,
            color: OxideColors.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        // Speed Dial tiles: four slots, filled from the user's first dials.
        Row(
          children: [
            // 4 × 22 dp tiles + 3 × 3 dp gaps = 97 dp, which fits the 105 dp inner width of the preview.
            for (var i = 0; i < 4; i++) ...[
              if (i > 0) const SizedBox(width: 3),
              _DialTile(
                initial: i < dialInitials.length ? dialInitials[i] : null,
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _DialTile extends StatelessWidget {
  final String? initial;
  const _DialTile({this.initial});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 22,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Text(
        initial ?? '',
        style: TextStyle(
          fontFamily: OxideTypography.ui,
          fontFamilyFallback: OxideTypography.uiFallback,
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: OxideColors.textPrimary,
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final Color accent;
  const _Pill({required this.accent});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: OxideColors.surfaceElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Container(
              height: 4,
              decoration: BoxDecoration(
                color: OxideColors.textMuted,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Dock extends StatelessWidget {
  final Color accent;
  final bool compact;
  const _Dock({required this.accent, required this.compact});

  @override
  Widget build(BuildContext context) {
    final dot = compact ? 3.0 : 4.0;
    return Container(
      decoration: BoxDecoration(
        color: OxideColors.surfaceDock,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (var i = 0; i < 4; i++)
            Container(
              width: dot,
              height: dot,
              decoration: BoxDecoration(
                color: i == 0 ? accent : OxideColors.textSecondary,
                shape: BoxShape.circle,
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 2. Theme mode and accent swatches
// ---------------------------------------------------------------------------

/// Theme Mode as three segments with a one-line hint for the current choice.
class ThemeModeSegments extends StatelessWidget {
  final ThemeModeSetting value;
  final ValueChanged<ThemeModeSetting> onChanged;
  const ThemeModeSegments({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(4),
          decoration: _cardDecoration(context, radius: 14),
          child: Row(
            children: [
              for (final m in ThemeModeSetting.values)
                Expanded(
                  child: _Segment(
                    label: themeModeLabel(m),
                    selected: m == value,
                    onTap: () => onChanged(m),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
          child: Text(
            _themeModeHint(value).tr,
            style: OxideTypography.settingSubtitle,
          ),
        ),
      ],
    );
  }
}

class _Segment extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _Segment({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label.tr,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: OxideMotion.dIn(context, kAppearanceSettle),
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? OxideColors.accentTint : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? OxideColors.accentPrimary : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: Text(
            label.tr,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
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
        ),
      ),
    );
  }
}

/// Section label with the active colour's name: "ACCENT COLOR · Tor Violet".
class AccentSectionLabel extends StatelessWidget {
  final String name;
  const AccentSectionLabel({super.key, required this.name});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 10),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: 'ACCENT COLOR'.tr,
              style: OxideTypography.sectionHeader,
            ),
            TextSpan(
              text: '  ·  ${name.tr}',
              style: OxideTypography.sectionHeader,
            ),
          ],
        ),
      ),
    );
  }
}

/// One horizontal row of circular swatches, one per accent. Material You shows the wallpaper's
/// tones, or a locked swatch on Android older than 12.
class AccentSwatchRow extends StatelessWidget {
  final AccentColorSetting selected;
  final ValueChanged<AccentColorSetting> onChanged;
  final List<Color>? systemColors;
  final String customAccentHex;
  const AccentSwatchRow({
    super.key,
    required this.selected,
    required this.onChanged,
    this.systemColors,
    this.customAccentHex = kDefaultCustomAccentHex,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
      decoration: _cardDecoration(context, radius: 14),
      // Wrap, not Row: eight 44dp swatches overflow a narrow phone
      // (352dp + padding) instead of flowing onto a second line.
      child: Wrap(
        alignment: WrapAlignment.spaceEvenly,
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final a in AccentColorSetting.values)
            _AccentSwatch(
              accent: a,
              selected: a == selected,
              systemColors: systemColors,
              customAccentHex: customAccentHex,
              onTap: () {
                if (!accentAvailable(a, systemAccent: systemColors?.first)) {
                  OxideToast.show(
                    context,
                    'Material You needs Android 12 or newer.',
                  );
                  return;
                }
                onChanged(a);
              },
            ),
        ],
      ),
    );
  }
}

class _AccentSwatch extends StatelessWidget {
  final AccentColorSetting accent;
  final bool selected;
  final List<Color>? systemColors;
  final String customAccentHex;
  final VoidCallback onTap;
  const _AccentSwatch({
    required this.accent,
    required this.selected,
    required this.systemColors,
    required this.customAccentHex,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final name = accentLabel(accent);
    final available = accentAvailable(
      accent,
      systemAccent: systemColors?.first,
    );
    final isMaterial = accent == AccentColorSetting.materialYou;
    final fill = accentSwatchColor(
      accent,
      systemAccent: systemColors?.first,
      customAccentHex: customAccentHex,
    );
    final checkColor = fill.computeLuminance() > 0.5
        ? Colors.black87
        : Colors.white;
    return Semantics(
      button: true,
      selected: selected,
      enabled: available,
      label: available
          ? '{0} accent'.trf([name.tr])
          : '{0} accent, needs Android 12 or newer'.trf([name.tr]),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: OxideMotion.dIn(context, kAppearanceSettle),
          width: 44,
          height: 44,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? OxideColors.textPrimary : Colors.transparent,
              width: 2,
            ),
          ),
          child: ClipOval(
            child: Container(
              color: isMaterial && !available
                  ? OxideColors.surfaceElevated
                  : fill,
              alignment: Alignment.center,
              child: isMaterial && available && systemColors != null
                  ? Stack(
                      alignment: Alignment.center,
                      children: [
                        Positioned.fill(
                          child: CustomPaint(
                            painter: _WedgePainter(systemColors!),
                          ),
                        ),
                        if (selected)
                          OxideIcon('check', size: 18, color: checkColor),
                      ],
                    )
                  : isMaterial && !available
                  ? OxideIcon('ban', size: 16, color: OxideColors.textMuted)
                  : selected
                  ? OxideIcon('check', size: 18, color: checkColor)
                  : accent == AccentColorSetting.custom
                  ? OxideIcon('palette', size: 16, color: checkColor)
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

/// Four quarter-circles in the wallpaper tones (Material You swatch).
class _WedgePainter extends CustomPainter {
  final List<Color> colors;
  _WedgePainter(this.colors);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    for (var i = 0; i < 4; i++) {
      canvas.drawArc(
        rect,
        -math.pi / 2 + i * math.pi / 2,
        math.pi / 2,
        true,
        Paint()..color = colors[i % colors.length],
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WedgePainter old) => old.colors != colors;
}

/// Custom accent hue picker (theme lite): one hue slider in the
/// card style. Saturation/lightness are fixed in the legible band (see
/// normalizeCustomAccent), so every position stays readable.
class CustomAccentHueSlider extends StatelessWidget {
  const CustomAccentHueSlider({
    super.key,
    required this.hex,
    required this.onChanged,
  });

  final String hex;
  final ValueChanged<String> onChanged;

  static String hexForHue(double hue) {
    final c = HSLColor.fromAHSL(1, hue % 360, 0.85, 0.55).toColor();
    String two(double v) =>
        (v * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return '#${two(c.r)}${two(c.g)}${two(c.b)}'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final hue = HSLColor.fromColor(customAccentColor(hex)).hue;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
      decoration: _cardDecoration(context, radius: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: normalizeCustomAccent(customAccentColor(hex)),
                  shape: BoxShape.circle,
                  border: Border.all(color: OxideColors.borderSubtle),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Custom accent · ${normalizeAccentHex(hex) ?? hex}',
                  style: OxideTypography.settingTitle,
                ),
              ),
            ],
          ),
          Slider(
            value: hue,
            min: 0,
            max: 360,
            divisions: 72,
            activeColor: OxideColors.accentPrimary,
            onChanged: (v) => onChanged(hexForHue(v)),
          ),
          Text(
            ('Hue only — brightness is kept in the readable range for '
                    'dark and light themes.')
                .tr,
            style: OxideTypography.settingSubtitle,
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 3. Address bar position cards
// ---------------------------------------------------------------------------

/// Two side-by-side wireframe cards: URL bar at the top, URL bar at the bottom.
class AddressBarChoice extends StatelessWidget {
  final AddressBarPosition value;
  final ValueChanged<AddressBarPosition> onChanged;
  const AddressBarChoice({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _BarCard(
            position: AddressBarPosition.top,
            selected: value == AddressBarPosition.top,
            onTap: () => onChanged(AddressBarPosition.top),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _BarCard(
            position: AddressBarPosition.bottom,
            selected: value == AddressBarPosition.bottom,
            onTap: () => onChanged(AddressBarPosition.bottom),
          ),
        ),
      ],
    );
  }
}

class _BarCard extends StatelessWidget {
  final AddressBarPosition position;
  final bool selected;
  final VoidCallback onTap;
  const _BarCard({
    required this.position,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isTop = position == AddressBarPosition.top;
    final label = isTop ? 'Top' : 'Bottom';
    return Semantics(
      button: true,
      selected: selected,
      label: 'Address bar at $label${isTop ? ', default' : ''}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: OxideMotion.dIn(context, kAppearanceSettle),
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
          decoration: OxideGlass.cardDecoration(
            context,
            radius: 14,
            active: selected,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _Wireframe(barAtBottom: !isTop),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      label.tr,
                      style: TextStyle(
                        fontFamily: OxideTypography.ui,
                        fontFamilyFallback: OxideTypography.uiFallback,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: OxideColors.textPrimary,
                      ),
                    ),
                  ),
                  if (isTop)
                    Text('Default'.tr, style: OxideTypography.settingSubtitle),
                  if (selected) ...[
                    const SizedBox(width: 6),
                    OxideIcon(
                      'check_circle',
                      size: 16,
                      color: OxideColors.accentPrimary,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A wireframe phone: grey lines for the page, a bar for the URL and a bar for the dock.
class _Wireframe extends StatelessWidget {
  final bool barAtBottom;
  const _Wireframe({required this.barAtBottom});

  @override
  Widget build(BuildContext context) {
    final bar = Container(
      height: 8,
      decoration: BoxDecoration(
        color: OxideColors.textMuted,
        borderRadius: BorderRadius.circular(4),
      ),
    );
    return Container(
      height: 104,
      decoration: BoxDecoration(
        color: OxideColors.bgCanvas,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Stack(
        children: [
          Positioned(
            left: 10,
            right: 10,
            top: barAtBottom ? 12 : 30,
            child: Column(
              children: [
                for (final w in [1.0, 0.8, 0.9, 0.6])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: FractionallySizedBox(
                      widthFactor: w,
                      alignment: AlignmentDirectional.centerStart,
                      child: Container(
                        height: 4,
                        decoration: BoxDecoration(
                          color: OxideColors.borderSubtle,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Positioned(
            left: 10,
            right: 10,
            top: barAtBottom ? null : 8,
            bottom: barAtBottom ? 26 : null,
            child: bar,
          ),
          Positioned(
            left: 22,
            right: 22,
            bottom: 8,
            child: Container(
              height: 10,
              decoration: BoxDecoration(
                color: OxideColors.surfaceDock,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: OxideColors.borderSubtle),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 4. Default page text size
// ---------------------------------------------------------------------------

/// Default Page Text Size. The only page-size control: 85–150% in 5% steps, default 100%.
/// Replaces the old Accessibility Text Scaling slider.
class PageTextSizeControl extends StatelessWidget {
  final double value;
  final ValueChanged<double> onChanged;
  final String title;
  const PageTextSizeControl({
    super.key,
    required this.value,
    required this.onChanged,
    this.title = 'Default Page Text Size',
  });

  @override
  Widget build(BuildContext context) {
    final pct = (value * 100).round();
    final inRange =
        value >= kPageTextMin - 0.001 && value <= kPageTextMax + 0.001;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title.tr, style: OxideTypography.settingTitle),
              ),
              Text(
                '$pct%',
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontFamilyFallback: OxideTypography.uiFallback,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: OxideColors.textPrimary,
                ),
              ),
            ],
          ),
          Slider(
            value: _clampPageText(value),
            min: kPageTextMin,
            max: kPageTextMax,
            // 5% steps across the range ( 80% to 200% is 24 steps).
            divisions: ((kPageTextMax - kPageTextMin) / 0.05).round(),
            label: '$pct%',
            activeColor: OxideColors.accentPrimary,
            inactiveColor: OxideColors.borderSubtle,
            onChanged: (v) => onChanged((v * 20).round() / 20),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  inRange
                      ? 'Scales text on web pages in Oxide.'
                      : 'Out of range. Set it between ${(kPageTextMin * 100).round()}% and ${(kPageTextMax * 100).round()}%.',
                  style: OxideTypography.settingSubtitle,
                ),
              ),
              if ((value - 1.0).abs() > 0.001)
                TextButton(
                  onPressed: () => onChanged(1.0),
                  child: Text(
                    'Reset'.tr,
                    style: TextStyle(
                      color: OxideColors.accentPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Live sample for the page text size. Rebuilds as the slider moves.
class SampleTextPreview extends StatelessWidget {
  final double scale;
  const SampleTextPreview({super.key, required this.scale});
  @override
  Widget build(BuildContext context) {
    final pct = (scale * 100).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: OxideColors.bgCanvas,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: OxideColors.borderSubtle),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Sample Text · {0}%'.trf([pct]),
              style: OxideTypography.settingSubtitle,
            ),
            const SizedBox(height: 6),
            Text(
              'The quick brown fox jumps over the lazy dog. Oxide shows web pages at this size.'
                  .tr,
              key: const ValueKey('sample_text_preview'),
              style: TextStyle(
                fontFamily: OxideTypography.ui,
                fontFamilyFallback: OxideTypography.uiFallback,
                fontSize: 15 * scale,
                height: 1.4,
                color: OxideColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 5. Bottom bar style
// ---------------------------------------------------------------------------

/// Picks the bottom bar look: the floating pill, or the edge-to-edge docked bar. Each card shows a mini
/// phone with stylised page content, the site's own bottom menu, and a mini Oxide bar. The bar uses the current
/// accent, the compact setting and the address-bar position, so the card matches what the app will show.
class DockStylePicker extends StatelessWidget {
  final DockStyle value;
  final ValueChanged<DockStyle> onChanged;
  final bool compact;
  final bool barAtBottom;

  const DockStylePicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.compact = false,
    this.barAtBottom = false,
  });

  void _pick(DockStyle style) {
    HapticFeedback.selectionClick();
    onChanged(style);
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _DockStyleCard(
            style: DockStyle.floating,
            title: 'Floating Pill'.tr,
            subtitle: 'Floating \u00B7 Hides on scroll'.tr,
            selected: value == DockStyle.floating,
            compact: compact,
            barAtBottom: barAtBottom,
            onTap: () => _pick(DockStyle.floating),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _DockStyleCard(
            style: DockStyle.docked,
            title: 'Full-Width Bar'.tr,
            subtitle: 'Edge-to-edge \u00B7 Zero overlap'.tr,
            selected: value == DockStyle.docked,
            compact: compact,
            barAtBottom: barAtBottom,
            onTap: () => _pick(DockStyle.docked),
          ),
        ),
      ],
    );
  }
}

class _DockStyleCard extends StatelessWidget {
  final DockStyle style;
  final String title;
  final String subtitle;
  final bool selected;
  final bool compact;
  final bool barAtBottom;
  final VoidCallback onTap;

  const _DockStyleCard({
    required this.style,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.compact,
    required this.barAtBottom,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '$title. $subtitle${selected ? ', selected' : ''}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: OxideMotion.dIn(context, kAppearanceSettle),
          padding: const EdgeInsets.all(10),
          decoration: OxideGlass.cardDecoration(
            context,
            radius: 14,
            active: selected,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Stack(
                children: [
                  _MiniBottomBarPhone(
                    style: style,
                    compact: compact,
                    barAtBottom: barAtBottom,
                  ),
                  PositionedDirectional(
                    top: 6,
                    end: 6,
                    child: AnimatedScale(
                      scale: selected ? 1 : 0,
                      duration: OxideMotion.dIn(context, kAppearanceSettle),
                      curve: Curves.easeOutBack,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: OxideColors.accentPrimary,
                          shape: BoxShape.circle,
                        ),
                        child: Center(
                          child: OxideIcon(
                            'check',
                            size: 14,
                            color: OxideColors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                title.tr,
                style: TextStyle(
                  fontFamily: OxideTypography.ui,
                  fontFamilyFallback: OxideTypography.uiFallback,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: OxideColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(subtitle.tr, style: OxideTypography.settingSubtitle),
            ],
          ),
        ),
      ),
    );
  }
}

/// A mini phone for the bottom bar picker: page lines, the site's own bottom menu, and the Oxide bar in
/// the chosen style. The address bar sits at the top of the phone, or inside the bar when it is at the bottom.
class _MiniBottomBarPhone extends StatelessWidget {
  final DockStyle style;
  final bool compact;
  final bool barAtBottom;

  const _MiniBottomBarPhone({
    required this.style,
    required this.compact,
    required this.barAtBottom,
  });

  @override
  Widget build(BuildContext context) {
    final docked = style == DockStyle.docked;
    final rowH = docked ? (compact ? 16.0 : 20.0) : (compact ? 14.0 : 18.0);
    final headerH = barAtBottom ? 8.0 : 0.0;
    // The border is part of the box height: 1 px on the docked top edge, 2 px around the floating pill.
    final barBox = rowH + headerH + (docked ? 1 : 2);
    return Container(
      height: 116,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: OxideColors.bgCanvas,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: OxideColors.borderSubtle),
      ),
      child: Stack(
        children: [
          // Stylised page content.
          Positioned(
            left: 10,
            right: 10,
            top: barAtBottom ? 10 : 22,
            child: Column(
              children: [
                for (final w in [1.0, 0.75, 0.9, 0.55])
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: FractionallySizedBox(
                      widthFactor: w,
                      alignment: AlignmentDirectional.centerStart,
                      child: Container(
                        height: 4,
                        decoration: BoxDecoration(
                          color: OxideColors.borderSubtle,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // The address bar at the top, when it is not at the bottom.
          if (!barAtBottom)
            Positioned(
              top: 6,
              left: 8,
              right: 8,
              child: Container(
                height: 8,
                decoration: BoxDecoration(
                  color: OxideColors.textMuted,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
          // The website's own bottom menu, which the Oxide bar sits over.
          Positioned(
            left: 10,
            right: 10,
            bottom: barBox + 8,
            height: 10,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                for (var i = 0; i < 4; i++)
                  Container(
                    width: 12,
                    height: 6,
                    decoration: BoxDecoration(
                      color: OxideColors.textMuted.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
              ],
            ),
          ),
          // The Oxide bar: a floating pill, or an edge-to-edge bar.
          if (docked)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                height: barBox,
                decoration: BoxDecoration(
                  color: OxideColors.surfaceCard,
                  border: Border(
                    top: BorderSide(color: OxideColors.borderSubtle),
                  ),
                ),
                child: _miniBarContent(rowH, headerH),
              ),
            )
          else
            Positioned(
              left: 8,
              right: 8,
              bottom: 6,
              child: Container(
                height: barBox,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: OxideColors.surfaceDock,
                  borderRadius: BorderRadius.circular(barBox / 2),
                  border: Border.all(color: OxideColors.borderSubtle),
                ),
                child: _miniBarContent(rowH, headerH),
              ),
            ),
        ],
      ),
    );
  }

  /// Five slots, the middle one in the current accent, and a small address line when the bar holds it.
  Widget _miniBarContent(double rowH, double headerH) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (headerH > 0)
          SizedBox(
            height: headerH,
            child: Center(
              child: Container(
                height: 4,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: OxideColors.borderSubtle,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        SizedBox(
          height: rowH,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              for (var i = 0; i < 5; i++)
                Container(
                  width: i == 2 ? 8 : 5,
                  height: i == 2 ? 8 : 5,
                  decoration: BoxDecoration(
                    color: i == 2
                        ? OxideColors.accentPrimary
                        : OxideColors.textMuted,
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
