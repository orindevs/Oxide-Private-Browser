import 'dart:async';

import 'package:flutter/material.dart';

import '../models/settings_model.dart';
import '../services/app_language.dart';
import '../theme/oxide_motion.dart';
import '../theme/oxide_text_scaling.dart';

import 'package:flutter/services.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'oxide_glass.dart';
import 'oxide_layout.dart';

export 'oxide_glass.dart';
export 'oxide_layout.dart';

/// Shared settings primitives (rows, cards, sub-screen frame, pickers).
/// Used by settings_screen.dart and by the Vault, Downloads, and Sync screens so every
/// settings-style surface matches DESIGN.md.

/// Settings-search deep-link highlight. Tapping a search result
/// sets the target row title here, then pushes the section page; the
/// matching kit row scrolls itself into view and pulses an accent tint
/// once, then clears. Static (not route arguments) so every existing
/// sub-screen constructor keeps working unchanged.
class SettingsHighlight {
  SettingsHighlight._();
  static final ValueNotifier<String?> target = ValueNotifier(null);
  static Timer? _clearTimer;

  static String _norm(String t) => t.trim().toLowerCase();

  static void set(String title) {
    _clearTimer?.cancel();
    target.value = _norm(title);
    // Safety: never leave a stale highlight for a later manual visit.
    _clearTimer = Timer(const Duration(seconds: 6), () => target.value = null);
  }

  static bool matches(String title) =>
      target.value != null && target.value == _norm(title);

  /// Clears any pending highlight and cancels its safety timer. Callers
  /// must use this rather than poking [target] directly, which would
  /// leave the timer running against a later highlight.
  static void clear() {
    _clearTimer?.cancel();
    _clearTimer = null;
    target.value = null;
  }

  static void clearIf(String title) {
    if (matches(title)) clear();
  }
}

/// Wraps a settings row: when [title] is the deep-link target, scrolls it
/// into view and shows a fading accent wash + border for ~2.4 s.
class HighlightableRow extends StatefulWidget {
  const HighlightableRow({super.key, required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  State<HighlightableRow> createState() => _HighlightableRowState();
}

class _HighlightableRowState extends State<HighlightableRow> {
  bool _lit = false;
  Timer? _fade;

  @override
  void initState() {
    super.initState();
    if (SettingsHighlight.matches(widget.title)) {
      _lit = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await Scrollable.ensureVisible(
          context,
          alignment: 0.25,
          duration: OxideMotion.dIn(context, const Duration(milliseconds: 320)),
          curve: Curves.easeOutCubic,
        );
        _fade = Timer(const Duration(milliseconds: 2400), () {
          if (mounted) setState(() => _lit = false);
          SettingsHighlight.clearIf(widget.title);
        });
      });
    }
  }

  @override
  void dispose() {
    _fade?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: OxideMotion.dIn(context, const Duration(milliseconds: 350)),
      decoration: BoxDecoration(
        color: _lit ? OxideColors.accentTint : Colors.transparent,
        border: Border.all(
          color: _lit ? OxideColors.accentPrimary : Colors.transparent,
          width: 1.2,
        ),
        borderRadius: BorderRadius.circular(10),
      ),
      child: widget.child,
    );
  }
}

/// Ember-glass ambient backdrop for every settings surface: a warm
/// accent wash + two soft ember glows over the canvas, so the translucent
/// glass cards and header pill have something to refract against. Solid
/// style / high contrast / Battery Saver get the plain canvas, matching
/// [OxideGlassBox]'s fallback. No blur: this sits behind scrolling lists.
class SettingsGlassBackground extends StatelessWidget {
  const SettingsGlassBackground({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: OxideGlass.systemSolid,
      builder: (context, _, _) {
        if (OxideGlass.effective(context) == GlassStyle.solid) {
          return ColoredBox(color: OxideColors.bgCanvas, child: child);
        }
        final dark = OxideColors.bgCanvas.computeLuminance() < 0.5;
        final accent = OxideColors.accentPrimary;
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color.alphaBlend(
                  accent.withValues(alpha: dark ? 0.10 : 0.06),
                  OxideColors.bgCanvas,
                ),
                OxideColors.bgCanvas,
                Color.alphaBlend(
                  accent.withValues(alpha: dark ? 0.05 : 0.03),
                  OxideColors.bgCanvas,
                ),
              ],
              stops: const [0, 0.45, 1],
            ),
          ),
          child: Stack(
            children: [
              Positioned(
                top: -140,
                right: -100,
                child: _EmberGlow(
                  size: 320,
                  color: accent.withValues(alpha: dark ? 0.16 : 0.10),
                ),
              ),
              Positioned(
                bottom: -160,
                left: -120,
                child: _EmberGlow(
                  size: 300,
                  color: accent.withValues(alpha: dark ? 0.08 : 0.05),
                ),
              ),
              child,
            ],
          ),
        );
      },
    );
  }
}

class _EmberGlow extends StatelessWidget {
  const _EmberGlow({required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
        ),
      ),
    );
  }
}

class SubScreen extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> children;
  const SubScreen({required this.title, this.subtitle, required this.children});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<AppLanguage>(
        valueListenable: AppStrings.notifier,
        builder: (context, _, _) => _build(context),
      );

  Widget _build(BuildContext context) {
    // Settings rows are laid out for font scales up to 2x; clamp beyond.
    return OxideTextScaling.clamped(
      context,
      Scaffold(
        backgroundColor: OxideColors.bgCanvas,
        // Ember glass frame + cards over the ambient ember backdrop
        //; card alpha is floored so body text stays readable.
        body: SettingsGlassBackground(
          child: SafeArea(
            bottom: false,
            // Foldable/tablet: settings stay a centred reading column
            // instead of stretching edge to edge (no-op on phones).
            child: OxideContentWidth(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 12, 0),
                    child: OxideGlassBox(
                      radius: 20,
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        4,
                        2,
                        12,
                        2,
                      ),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: 'Back'.tr,
                            onPressed: () => Navigator.of(context).maybePop(),
                            icon: OxideIcon(
                              'back',
                              color: OxideColors.textPrimary,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              title.tr,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: OxideTypography.screenHeader,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (subtitle != null)
                    Padding(
                      // Breathing room between the glass heading pill and
                      // its tagline; the list's top padding completes the
                      // gap below the tagline.
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 2),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          subtitle!.tr,
                          style: OxideTypography.settingSubtitle,
                        ),
                      ),
                    ),
                  Expanded(
                    child: ListView(
                      padding: EdgeInsets.fromLTRB(
                        kOxidePageGutter,
                        subtitle != null ? 10 : kOxidePageGutter,
                        kOxidePageGutter,
                        32,
                      ),
                      children: children,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class GroupLabel extends StatelessWidget {
  final String text;
  const GroupLabel(this.text);
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<AppLanguage>(
        valueListenable: AppStrings.notifier,
        builder: (context, _, _) => _build(context),
      );

  Widget _build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, kOxideSectionGap, 4, 10),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 12,
            decoration: BoxDecoration(
              color: OxideColors.accentPrimary,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text.tr.toUpperCase(),
              style: OxideTypography.sectionHeader,
            ),
          ),
        ],
      ),
    );
  }
}

/// The settings card: ember glass on every settings screen and
/// subpage. Translucent warm tint + ember edge over the ambient backdrop;
/// alpha floored for readability, opaque under Solid/high-contrast/
/// Battery Saver. Material transparency keeps row ink ripples visible
/// over the glass instead of painting behind it.
class CardBlock extends StatelessWidget {
  final List<Widget> children;
  const CardBlock({required this.children});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: OxideGlass.systemSolid,
      builder: (context, _, _) => Container(
        decoration: OxideGlass.cardDecoration(context, radius: 14),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Material(
            type: MaterialType.transparency,
            child: Column(children: children),
          ),
        ),
      ),
    );
  }
}

class ToggleRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? iconName;
  final Color? iconColor;
  final Widget? trailingExtra;

  /// Vertical padding per row. 8 by default; Tabs & Navigation passes 12 so its rows match ActionRow.
  final double verticalPadding;
  const ToggleRow({
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
    this.iconName,
    this.iconColor,
    this.trailingExtra,
    this.verticalPadding = 8,
  });

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<AppLanguage>(
        valueListenable: AppStrings.notifier,
        builder: (context, _, _) => _build(context),
      );

  Widget _build(BuildContext context) {
    return HighlightableRow(
      title: title,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 14,
          vertical: verticalPadding,
        ),
        child: Row(
          children: [
            if (iconName != null) ...[
              OxideIcon(
                iconName!,
                size: 20,
                color: iconColor ?? OxideColors.textSecondary,
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title.tr, style: OxideTypography.settingTitle),
                  if (subtitle != null) ...[
                    const SizedBox(height: 3),
                    Text(subtitle!.tr, style: OxideTypography.settingSubtitle),
                  ],
                ],
              ),
            ),
            if (trailingExtra != null) trailingExtra!,
            Switch(
              value: value,
              onChanged: (v) {
                HapticFeedback.selectionClick();
                onChanged(v);
              },
            ),
          ],
        ),
      ),
    );
  }
}

class SelectRow<T> extends StatelessWidget {
  final String title;
  final String? subtitle;
  final T value;
  final T groupValue;
  final ValueChanged<T> onChanged;
  final Widget? leading; // Optional logo before the title
  const SelectRow({
    required this.title,
    this.subtitle,
    required this.value,
    required this.groupValue,
    required this.onChanged,
    this.leading,
  });

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<AppLanguage>(
        valueListenable: AppStrings.notifier,
        builder: (context, _, _) => _build(context),
      );

  Widget _build(BuildContext context) {
    final selected = value == groupValue;
    return HighlightableRow(
      title: title,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onChanged(value);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              if (leading != null) ...[leading!, const SizedBox(width: 12)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title.tr, style: OxideTypography.settingTitle),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(subtitle!.tr, style: OxideTypography.settingSubtitle),
                    ],
                  ],
                ),
              ),
              AnimatedContainer(
                duration: OxideMotion.dIn(
                  context,
                  const Duration(milliseconds: 150),
                ),
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: selected
                      ? OxideColors.accentPrimary
                      : Colors.transparent,
                  border: Border.all(
                    color: selected
                        ? OxideColors.accentPrimary
                        : OxideColors.borderSubtle,
                    width: 1.5,
                  ),
                ),
                child: selected
                    ? OxideIcon('check', size: 14, color: OxideColors.onAccent)
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ActionRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  final String? iconName;
  final Color? titleColor;
  final Color? iconColor;

  /// Replaces the chevron at the end of the row: an inline spinner, a count, and so on.
  final Widget? trailing;
  const ActionRow({
    required this.title,
    this.subtitle,
    required this.onTap,
    this.iconName,
    this.titleColor,
    this.iconColor,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<AppLanguage>(
        valueListenable: AppStrings.notifier,
        builder: (context, _, _) => _build(context),
      );

  Widget _build(BuildContext context) {
    return HighlightableRow(
      title: title,
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              if (iconName != null) ...[
                OxideIcon(
                  iconName!,
                  size: 20,
                  color: iconColor ?? OxideColors.textSecondary,
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title.tr,
                      style: OxideTypography.settingTitle.copyWith(
                        color: titleColor,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(subtitle!.tr, style: OxideTypography.settingSubtitle),
                    ],
                  ],
                ),
              ),
              trailing ??
                  OxideIcon(
                    'chevron_right',
                    color: OxideColors.textSecondary,
                    size: 20,
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A row that cannot be changed. No chevron and no tap. A muted status label sits at the end.
class StatusRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final String? iconName;
  final String status;
  const StatusRow({
    super.key,
    required this.title,
    this.subtitle,
    this.iconName,
    required this.status,
  });

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<AppLanguage>(
        valueListenable: AppStrings.notifier,
        builder: (context, _, _) => _build(context),
      );

  Widget _build(BuildContext context) {
    return HighlightableRow(
      title: title,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            if (iconName != null) ...[
              OxideIcon(iconName!, size: 20, color: OxideColors.textSecondary),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title.tr, style: OxideTypography.settingTitle),
                  if (subtitle != null) ...[
                    const SizedBox(height: 3),
                    Text(subtitle!.tr, style: OxideTypography.settingSubtitle),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                status.tr,
                textAlign: TextAlign.end,
                style: OxideTypography.settingSubtitle.copyWith(
                  color: OxideColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DividerLine extends StatelessWidget {
  const DividerLine();
  @override
  Widget build(BuildContext context) => Container(
    height: 1,
    margin: const EdgeInsets.symmetric(horizontal: 14),
    color: OxideColors.borderSubtle.withValues(alpha: 0.65),
  );
}

// ---------------------------------------------------------------------------
/// The one dialog shape (radius 16, hairline border on the elevated
/// surface). Every AlertDialog in the app uses this — directly or via the
/// DialogTheme in main.dart — so consent/warning dialogs never fall back
/// to Material defaults.
RoundedRectangleBorder get oxideDialogShape => RoundedRectangleBorder(
  borderRadius: BorderRadius.circular(16),
  side: BorderSide(color: OxideColors.accentPrimary.withValues(alpha: 0.28)),
);

/// Dialog "Cancel" action: secondary text, never the accent.
Widget dialogCancelButton(BuildContext context, [String label = 'Cancel']) {
  return TextButton(
    onPressed: () => Navigator.pop(context),
    child: Text(label.tr, style: TextStyle(color: OxideColors.textSecondary)),
  );
}

/// Dialog confirm action: accent (or burn-red when [danger]), semibold.
Widget dialogActionButton(
  String label,
  VoidCallback onPressed, {
  bool danger = false,
}) {
  return TextButton(
    onPressed: onPressed,
    child: Text(
      label.tr,
      style: TextStyle(
        color: danger ? OxideColors.statusBurn : OxideColors.accentPrimary,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

InputDecoration dialogDeco(String hint) {
  return InputDecoration(
    hintText: hint.tr,
    hintStyle: TextStyle(
      color: OxideColors.textSecondary,
      fontFamily: OxideTypography.ui,
      fontSize: 14,
    ),
    filled: true,
    fillColor: OxideColors.surfaceCard.withValues(alpha: 0.55),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: OxideColors.borderSubtle),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: OxideColors.accentPrimary),
    ),
  );
}

// ---------------------------------------------------------------------------
Future<void> pickOption(
  BuildContext context,
  String title,
  List<String> options,
  String current,
  ValueChanged<String> onSelected,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: kOxideSheetMaxWidth),
    backgroundColor: Colors.transparent,
    builder: (context) {
      return OxideTextScaling.clamped(
        context,
        Padding(
          padding: const EdgeInsets.all(12),
          child: OxideGlassSheet(
            margin: EdgeInsets.zero,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.85,
              ),
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(top: 6, bottom: 10),
                        decoration: BoxDecoration(
                          color: OxideColors.borderSubtle,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            title.tr,
                            style: OxideTypography.screenHeader.copyWith(
                              fontSize: 18,
                            ),
                          ),
                        ),
                      ),
                      for (final opt in options)
                        ListTile(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            onSelected(opt);
                            Navigator.pop(context);
                          },
                          title: Text(
                            opt.tr,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 14,
                              color: opt == current
                                  ? OxideColors.accentPrimary
                                  : OxideColors.textPrimary,
                              fontWeight: opt == current
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                          trailing: opt == current
                              ? OxideIcon(
                                  'check',
                                  color: OxideColors.accentPrimary,
                                  size: 20,
                                )
                              : null,
                        ),
                      const SizedBox(height: 6),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

Future<void> pickEnumOption<T>(
  BuildContext context,
  String title,
  List<T> values,
  T current,
  String Function(T) label,
  ValueChanged<T> onSelected,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: kOxideSheetMaxWidth),
    backgroundColor: Colors.transparent,
    builder: (context) {
      return OxideTextScaling.clamped(
        context,
        Padding(
          padding: const EdgeInsets.all(12),
          child: OxideGlassSheet(
            margin: EdgeInsets.zero,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.85,
              ),
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(top: 6, bottom: 10),
                        decoration: BoxDecoration(
                          color: OxideColors.borderSubtle,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            title.tr,
                            style: OxideTypography.screenHeader.copyWith(
                              fontSize: 18,
                            ),
                          ),
                        ),
                      ),
                      for (final v in values)
                        ListTile(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            onSelected(v);
                            Navigator.pop(context);
                          },
                          title: Text(
                            label(v).tr,
                            style: TextStyle(
                              fontFamily: OxideTypography.ui,
                              fontSize: 14,
                              color: v == current
                                  ? OxideColors.accentPrimary
                                  : OxideColors.textPrimary,
                              fontWeight: v == current
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                          trailing: v == current
                              ? OxideIcon(
                                  'check',
                                  color: OxideColors.accentPrimary,
                                  size: 20,
                                )
                              : null,
                        ),
                      const SizedBox(height: 6),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
