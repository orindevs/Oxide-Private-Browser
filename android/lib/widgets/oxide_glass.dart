import 'dart:ui';

import 'package:flutter/material.dart';

import '../models/settings_model.dart';
import '../theme/oxide_colors.dart';

/// Ember glass: frosted warm-dark glass for floating chrome only.
/// Performance contract (see BROWSER_SCAN_GLASS_RESEARCH.md):
/// - [GlassStyle.subtle] (default) is *faux* glass: translucent tint +
/// gradient + border + shadow, no [BackdropFilter]. Safe over a live
/// GeckoView, where real blur cost GPU time on every scroll frame.
/// - [GlassStyle.vivid] adds real backdrop blur (sigma 14, saturate)
/// only when [overWeb] is false — static surfaces such as home cards,
/// onboarding and the settings frame. Never over web content/video.
/// - [GlassStyle.solid], high-contrast accessibility, reduced motion
/// (which also signals reduce-transparency intent on Android), Battery
/// Saver, or a system reduce-transparency flag fall back to the opaque
/// palette surface ([systemSolid], fed from native). Sigma is never
/// animated.
/// Contrast: the dark tint is at least 78% opaque in subtle mode, so
/// primary text stays ~10:1 even over a worst-case white page; secondary
/// text stays AA. Muted text must not be placed on glass (batch B:
/// [OxideColors.textMuted] measures ~2.3:1 on over-web glass over a
/// white page and ~3.4:1 even on solid canvas — below AA for the small
/// text it is used for). Use [onGlassPrimary]/[onGlassSecondary]/
/// [onGlassAccent]; the ratios are pinned by test against worst-case
/// white and black backdrops via [surfaceOver]/[contrastRatio].
class OxideGlass {
  OxideGlass._();

  /// Current user choice, applied from settings in main() like OxideMotion,
  /// so plain widgets (toast, dock) need no provider plumbing.
  static GlassStyle style = GlassStyle.subtle;

  static void apply(GlassStyle v) => style = v;

  /// True while the OS asks for solid surfaces: Battery Saver on, or a
  /// reduce-transparency accessibility flag set. Native pushes changes
  /// (MainActivity glassSystemState); [OxideGlassBox] listens, so an open
  /// sheet goes solid the moment Battery Saver turns on. The user's
  /// chosen [style] is untouched and returns when the flag clears.
  static final ValueNotifier<bool> systemSolid = ValueNotifier<bool>(false);

  static void applySystemSolid(bool v) {
    if (systemSolid.value != v) systemSolid.value = v;
  }

  /// Effective style after accessibility fallbacks.
  static GlassStyle effective(BuildContext context, {GlassStyle? override}) {
    final mq = MediaQuery.maybeOf(context);
    if (systemSolid.value ||
        (mq != null &&
            (mq.highContrast || mq.disableAnimations || mq.invertColors))) {
      return GlassStyle.solid;
    }
    return override ?? style;
  }

  /// Tint alpha for a style. Solid is fully opaque.
  static double tintAlpha(GlassStyle s, {bool overWeb = false}) => switch (s) {
    GlassStyle.solid => 1.0,
    // Over web content keep the stronger tint for contrast.
    GlassStyle.subtle => overWeb ? 0.86 : 0.78,
    GlassStyle.vivid => overWeb ? 0.86 : 0.62,
  };

  /// Foreground tokens that stay AA on glass over any page.
  /// [OxideColors.textMuted] is banned on glass; secondary is the floor.
  static Color get onGlassPrimary => OxideColors.textPrimary;
  static Color get onGlassSecondary => OxideColors.textSecondary;

  /// Accent text/icons on glass. The raw accent is ~4.4:1 on dark glass
  /// over a white page and ~2.1:1 on light glass over a black page, so
  /// it is lightened on dark palettes and darkened on light ones — then
  /// stepped further, if needed, until it actually reaches AA
  /// against the worst-case glass surface for that palette. A fixed
  /// offset was not enough for every accent (ember on light glass over
  /// a black page landed at 4.43:1; monochrome far below), and custom /
  /// Material You accents cannot be pre-checked at all.
  static Color get onGlassAccent {
    final dark = OxideColors.bgCanvas.computeLuminance() < 0.5;
    // Worst case: dark glass is lightest over a white page, light glass
    // is darkest over a black page. Passing there passes everywhere.
    final worst = surfaceOver(
      dark ? Colors.white : Colors.black,
      GlassStyle.subtle,
      overWeb: true,
    );
    var hsl = HSLColor.fromColor(
      dark ? OxideColors.accentGradientStart : OxideColors.accentHover,
    );
    if (!dark) {
      hsl = hsl.withLightness((hsl.lightness - 0.14).clamp(0.0, 1.0));
    }
    // Bounded: at most ~50 steps of 0.02 lightness, stopping at the
    // black/white end of the scale where no further step can help.
    while (contrastRatio(hsl.toColor(), worst) < 4.5) {
      final next = dark ? hsl.lightness + 0.02 : hsl.lightness - 0.02;
      if (next < 0.0 || next > 1.0) break;
      hsl = hsl.withLightness(next);
    }
    return hsl.toColor();
  }

  /// The glass tint composited over [backdrop] — the surface colour a
  /// foreground actually sits on, for contrast checks.
  static Color surfaceOver(
    Color backdrop,
    GlassStyle s, {
    bool overWeb = false,
  }) {
    final dark = OxideColors.bgCanvas.computeLuminance() < 0.5;
    final tint = dark ? const Color(0xFF121214) : Colors.white;
    if (s == GlassStyle.solid) return OxideColors.surfaceElevated;
    return Color.alphaBlend(
      tint.withValues(alpha: tintAlpha(s, overWeb: overWeb)),
      backdrop,
    );
  }

  /// WCAG contrast ratio between two opaque colours, 1.21.
  static double contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final hi = la > lb ? la : lb;
    final lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  /// Ember-glass card decoration for settings cards: the same warm
  /// translucent tint + ember edge as [decoration], but with a lighter
  /// shadow and an alpha floor so long settings lists stay readable and
  /// cheap — no per-card [BackdropFilter], however many cards scroll by.
  /// Solid style / high contrast / Battery Saver fall back to the opaque
  /// card surface, exactly like [OxideGlassBox].
  static BoxDecoration cardDecoration(
    BuildContext context, {
    double radius = 14,
    bool active = false,
  }) {
    final s = effective(context);
    if (s == GlassStyle.solid) {
      return BoxDecoration(
        color: OxideColors.surfaceCard,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: active
              ? OxideColors.accentPrimary.withValues(alpha: 0.80)
              : OxideColors.borderSubtle,
        ),
      );
    }
    final dark = OxideColors.bgCanvas.computeLuminance() < 0.5;
    final tint = dark ? const Color(0xFF17171B) : Colors.white;
    // Floor the alpha: cards carry body text, unlike floating chrome.
    final a = tintAlpha(s) < 0.72 ? 0.72 : tintAlpha(s);
    final top = Color.alphaBlend(
      OxideColors.accentPrimary.withValues(
        alpha: dark ? (active ? 0.24 : 0.13) : (active ? 0.14 : 0.07),
      ),
      tint,
    );
    final bottom = Color.alphaBlend(
      OxideColors.accentPrimary.withValues(alpha: dark ? 0.03 : 0.02),
      tint,
    );
    return BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          top.withValues(alpha: a),
          tint.withValues(alpha: a),
          bottom.withValues(alpha: a),
        ],
        stops: const [0, 0.55, 1],
      ),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: active
            ? OxideColors.accentPrimary.withValues(alpha: 0.80)
            : OxideColors.accentPrimary.withValues(alpha: dark ? 0.18 : 0.22),
      ),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: dark ? 0.32 : 0.10),
          blurRadius: 16,
          offset: const Offset(0, 6),
        ),
      ],
    );
  }

  static const double blurSigma = 14;
  static const double saturation = 1.4;

  /// Decoration for a glass surface. [active] adds the ember edge.
  static BoxDecoration decoration(
    BuildContext context, {
    double radius = 20,
    bool overWeb = false,
    bool active = false,
    GlassStyle? override,
    Color? base,
    bool dense = false,
  }) {
    final s = effective(context, override: override);
    final dark = OxideColors.bgCanvas.computeLuminance() < 0.5;
    final tint = base ?? (dark ? const Color(0xFF121214) : Colors.white);
    // Dense sheets carry long text over busy app content (Customize Home
    // over the wallpaper/clock): floor the tint so text behind the sheet
    // cannot bleed through, while keeping the ember-glass edge/gradient.
    final rawA = tintAlpha(s, overWeb: overWeb);
    final a = dense && rawA < 0.94 ? 0.94 : rawA;
    final top = Color.alphaBlend(
      OxideColors.accentPrimary.withValues(alpha: dark ? 0.07 : 0.04),
      tint,
    );
    return BoxDecoration(
      gradient: s == GlassStyle.solid
          ? null
          : LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                top.withValues(alpha: a),
                tint.withValues(alpha: a),
              ],
            ),
      color: s == GlassStyle.solid
          ? (base ?? OxideColors.surfaceElevated)
          : null,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: active
            ? OxideColors.accentPrimary.withValues(alpha: 0.35)
            : (dark
                  ? Colors.white.withValues(alpha: 0.10)
                  : Colors.black.withValues(alpha: 0.08)),
      ),
      boxShadow: const [
        BoxShadow(
          color: Color(0x73000000),
          blurRadius: 24,
          offset: Offset(0, 10),
        ),
      ],
    );
  }
}

/// Glass container. Wraps [child] in ember glass; real blur only for
/// vivid + static ([overWeb] false) surfaces.
class OxideGlassBox extends StatelessWidget {
  const OxideGlassBox({
    super.key,
    required this.child,
    this.radius = 20,
    this.padding,
    this.overWeb = false,
    this.active = false,
    this.style,
    this.base,
    this.dense = false,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;

  /// True when floating over web content/video: faux glass always.
  final bool overWeb;
  final bool active;
  final GlassStyle? style;
  final Color? base;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    // Rebuild when Battery Saver / reduce-transparency flips mid-sheet.
    return ValueListenableBuilder<bool>(
      valueListenable: OxideGlass.systemSolid,
      builder: (context, _, _) => _build(context),
    );
  }

  Widget _build(BuildContext context) {
    final s = OxideGlass.effective(context, override: style);
    // Unstyled text/icons inside glass default to the AA primary token,
    // never an inherited muted colour (explicit child styles still win).
    final content = DefaultTextStyle.merge(
      style: TextStyle(color: OxideGlass.onGlassPrimary),
      child: IconTheme.merge(
        data: IconThemeData(color: OxideGlass.onGlassPrimary),
        child: child,
      ),
    );
    final box = Container(
      padding: padding,
      decoration: OxideGlass.decoration(
        context,
        radius: radius,
        overWeb: overWeb,
        active: active,
        override: style,
        base: base,
        dense: dense,
      ),
      child: content,
    );
    if (s != GlassStyle.vivid || overWeb) {
      return ClipRRect(borderRadius: BorderRadius.circular(radius), child: box);
    }
    // Vivid static surface: one real blur, saturated, clipped to shape.
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ImageFilter.compose(
          outer: ImageFilter.blur(
            sigmaX: OxideGlass.blurSigma,
            sigmaY: OxideGlass.blurSigma,
          ),
          inner: const ColorFilter.matrix(_saturationMatrix),
        ),
        child: box,
      ),
    );
  }

  // Saturation 1.4x colour matrix.
  static const List<double> _saturationMatrix = [
    1.2848,
    -0.2432,
    -0.0416,
    0,
    0,
    -0.1152,
    1.1568,
    -0.0416,
    0,
    0,
    -0.1152,
    -0.2432,
    1.3584,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ];
}

/// Drag handle for a bottom sheet: a 36x4 pill in a wide, tall hit
/// area. Sheets used to hand-roll a decorative pill inside their
/// scroll view, so dragging it scrolled the content (or did nothing)
/// instead of closing the sheet — the scrollable won the gesture.
/// This handle tracks the pointer with a [Listener], which never
/// enters the gesture arena, so the drag always reaches it.
/// [onDrag] reports the downward distance while dragging (the sheet
/// follows the finger); releasing past [dismissDistance] or with a
/// fast downward flick calls [onDismiss], otherwise [onDrag] is
/// called with 0 so the sheet snaps back.
class OxideSheetDragHandle extends StatefulWidget {
  const OxideSheetDragHandle({
    super.key,
    this.onDrag,
    this.onDismiss,
    this.dismissDistance = 90,
  });

  final ValueChanged<double>? onDrag;
  final VoidCallback? onDismiss;
  final double dismissDistance;

  @override
  State<OxideSheetDragHandle> createState() => _OxideSheetDragHandleState();
}

class _OxideSheetDragHandleState extends State<OxideSheetDragHandle> {
  double? _startY;
  double _dy = 0;
  Duration? _startAt;
  bool _dragging = false;

  void _down(PointerDownEvent e) {
    _startY = e.position.dy;
    _dy = 0;
    _startAt = e.timeStamp;
  }

  void _move(PointerMoveEvent e) {
    final start = _startY;
    if (start == null) return;
    _dy = (e.position.dy - start).clamp(0, 400);
    if (!_dragging && _dy > 2 && mounted) {
      setState(() => _dragging = true);
    }
    widget.onDrag?.call(_dy);
  }

  void _end(PointerEvent e) {
    final startAt = _startAt;
    final elapsedMs = startAt == null
        ? 1
        : (e.timeStamp - startAt).inMilliseconds.clamp(1, 100000);
    final velocity = _dy / elapsedMs * 1000; // px per second
    final dismiss = _dy >= widget.dismissDistance || velocity > 700;
    _startY = null;
    _startAt = null;
    // The modal sheet's own drag may have dismissed and disposed
    // this handle before the pointer-up arrives.
    if (_dragging && mounted) setState(() => _dragging = false);
    if (dismiss) {
      widget.onDismiss?.call();
    } else {
      widget.onDrag?.call(0);
    }
    _dy = 0;
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Drag down to close',
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _end,
        onPointerCancel: _end,
        child: SizedBox(
          width: 96,
          height: 30,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: _dragging ? 48 : 36,
              height: 4,
              decoration: BoxDecoration(
                color: _dragging
                    ? OxideColors.accentPrimary
                    : OxideColors.borderSubtle,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The one floating-sheet shape: 12dp margin, radius 20, ember glass,
/// Material transparency so ListTile/InkWell ink still paints. Sheets
/// over web content pass [overWeb] (faux glass, stronger tint); sheets
/// over app chrome leave it false so Vivid may blur. Reader, vault,
/// Private, Tor and error surfaces deliberately do NOT use this — they
/// stay solid (see sweep).
///
/// Every sheet gets a working drag handle overlaid at the top centre:
/// dragging it down moves the whole sheet with the finger and closes
/// it past the threshold; a short drag snaps back. Sheets must not
/// draw their own decorative pill (it sits inside the scroll view and
/// cannot close anything) — leave top padding for the handle instead.
/// Pass [dragHandle] false only for a sheet that must not be
/// drag-dismissed at all.
class OxideGlassSheet extends StatefulWidget {
  const OxideGlassSheet({
    super.key,
    required this.child,
    this.overWeb = false,
    this.padding,
    this.margin = const EdgeInsets.all(12),
    this.solid = false,
    this.dense = false,
    this.dragHandle = true,
  });

  final Widget child;
  final bool overWeb;

  /// Force the opaque surface (Private/Tor variants of a sheet that is
  /// glass on standard tabs).
  final bool solid;

  /// Near-opaque ember glass for text-heavy sheets over busy content.
  final bool dense;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry margin;

  /// Show the drag-to-close handle. Default true.
  final bool dragHandle;

  @override
  State<OxideGlassSheet> createState() => _OxideGlassSheetState();
}

class _OxideGlassSheetState extends State<OxideGlassSheet>
    with SingleTickerProviderStateMixin {
  double _dragDy = 0;
  late final AnimationController _snap = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );

  @override
  void dispose() {
    _snap.dispose();
    super.dispose();
  }

  void _onDrag(double dy) {
    _snap.stop();
    if (dy == 0 && _dragDy > 0) {
      // Short drag released: animate back to rest.
      final from = _dragDy;
      _snap.reset();
      final anim = Tween<double>(begin: from, end: 0).animate(
        CurvedAnimation(parent: _snap, curve: Curves.easeOut),
      );
      void tick() {
        if (mounted) setState(() => _dragDy = anim.value);
      }

      anim.addListener(tick);
      _snap.forward().whenComplete(() => anim.removeListener(tick));
      return;
    }
    setState(() => _dragDy = dy);
  }

  void _dismiss() {
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final sheet = Padding(
      padding: widget.margin,
      child: Material(
        type: MaterialType.transparency,
        child: OxideGlassBox(
          radius: 20,
          overWeb: widget.overWeb,
          style: widget.solid ? GlassStyle.solid : null,
          dense: widget.dense,
          padding: widget.padding,
          child: widget.dragHandle
              ? Stack(
                  children: [
                    widget.child,
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: OxideSheetDragHandle(
                          onDrag: _onDrag,
                          onDismiss: _dismiss,
                        ),
                      ),
                    ),
                  ],
                )
              : widget.child,
        ),
      ),
    );
    if (_dragDy == 0) return sheet;
    return Transform.translate(offset: Offset(0, _dragDy), child: sheet);
  }
}
