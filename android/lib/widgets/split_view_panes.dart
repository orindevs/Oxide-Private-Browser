import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/app_language.dart';

import '../models/tab_model.dart';
import '../state/split_view.dart';
import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';
import 'oxide_layout.dart';
import 'tab_icon.dart';

/// Width at or above which the panes sit side by side; below it they stack.
/// A phone in portrait stacks (each pane keeps a usable width), landscape
/// and tablets go side by side.
const double kSplitSideBySideMinWidth = 600;

bool splitSideBySide(double width) => width >= kSplitSideBySideMinWidth;

/// Two live panes with a draggable divider and a header per pane.
/// The primary pane is the active tab (the chrome acts on it). The secondary
/// header carries the actions: tap it (or the swap button) to focus that tab
/// the panes swap, so focus always means "primary" — and the close button
/// ends split view without closing either tab. The divider drag reports a
/// new ratio through [onRatioChanged]; the caller owns the state.
class SplitViewPanes extends StatelessWidget {
  final TabModel primaryTab;
  final TabModel secondaryTab;
  final Widget primary;
  final Widget secondary;
  final double ratio;
  final ValueChanged<double> onRatioChanged;

  /// Focus the secondary tab (panes swap; it becomes the active tab).
  final VoidCallback onFocusSecondary;

  /// End split view. Neither tab is closed.
  final VoidCallback onCloseSplit;

  const SplitViewPanes({
    super.key,
    required this.primaryTab,
    required this.secondaryTab,
    required this.primary,
    required this.secondary,
    required this.ratio,
    required this.onRatioChanged,
    required this.onFocusSecondary,
    required this.onCloseSplit,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final sideBySide = splitSideBySide(constraints.maxWidth);
        final axis = sideBySide ? Axis.horizontal : Axis.vertical;
        final extent = sideBySide
            ? constraints.maxWidth
            : constraints.maxHeight;
        var clamped = ratio.clamp(kSplitMinRatio, kSplitMaxRatio).toDouble();
        // Half-open foldable: when the divider would sit near the
        // hinge, rest it on the hinge so neither pane is creased.
        // A deliberate drag away from the hinge still wins.
        final media = MediaQuery.of(context);
        final segment = oxideWidestHingeFreeSegment(
          media.size,
          media.displayFeatures,
        );
        if (segment != null &&
            (constraints.maxWidth - media.size.width).abs() < 1) {
          final hingeFraction = sideBySide
              ? (segment.left == 0
                    ? segment.right / media.size.width
                    : segment.left / media.size.width)
              : null;
          if (hingeFraction != null && (hingeFraction - clamped).abs() < 0.08) {
            clamped = hingeFraction
                .clamp(kSplitMinRatio, kSplitMaxRatio)
                .toDouble();
          }
        }
        final divider = _SplitDivider(
          axis: axis,
          onDrag: (delta) {
            if (extent <= 0) return;
            onRatioChanged(clamped + delta / extent);
          },
        );
        final panes = <Widget>[
          Expanded(
            flex: (clamped * 1000).round(),
            child: _Pane(tab: primaryTab, focused: true, child: primary),
          ),
          divider,
          Expanded(
            flex: ((1 - clamped) * 1000).round(),
            child: _Pane(
              tab: secondaryTab,
              focused: false,
              onHeaderTap: onFocusSecondary,
              onSwap: onFocusSecondary,
              onCloseSplit: onCloseSplit,
              child: secondary,
            ),
          ),
        ];
        return sideBySide ? Row(children: panes) : Column(children: panes);
      },
    );
  }
}

class _Pane extends StatelessWidget {
  final TabModel tab;
  final bool focused;
  final Widget child;
  final VoidCallback? onHeaderTap;
  final VoidCallback? onSwap;
  final VoidCallback? onCloseSplit;

  const _Pane({
    required this.tab,
    required this.focused,
    required this.child,
    this.onHeaderTap,
    this.onSwap,
    this.onCloseSplit,
  });

  @override
  Widget build(BuildContext context) {
    final title = tab.title.trim().isEmpty ? tab.displayHost : tab.title.trim();
    // The title area carries the pane semantics and the focus tap; the
    // header buttons keep their own semantics outside it.
    final titleArea = Semantics(
      button: onHeaderTap != null,
      label: focused
          ? 'Focused pane: $title'
          : 'Pane: $title. Tap to focus this tab.',
      child: ExcludeSemantics(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onHeaderTap == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onHeaderTap!();
                },
          child: Row(
            children: [
              TabIcon(
                tab: tab,
                size: 14,
                color: focused
                    ? OxideColors.accentPrimary
                    : OxideColors.textMuted,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  title.tr,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: OxideTypography.ui,
                    fontSize: 12,
                    fontWeight: focused ? FontWeight.w700 : FontWeight.w500,
                    color: focused
                        ? OxideColors.textPrimary
                        : OxideColors.textSecondary,
                  ),
                ),
              ),
              if (tab.isLoading)
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: OxideColors.accentPrimary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final header = Container(
      height: 34,
      padding: const EdgeInsets.only(left: 10, right: 4),
      decoration: BoxDecoration(
        // Focused pane header is elevated; the unfocused one recedes to
        // the card surface, matching tab-card active/inactive states.
        color: focused ? OxideColors.surfaceElevated : OxideColors.surfaceCard,
        border: Border(
          bottom: BorderSide(
            color: focused
                ? OxideColors.accentPrimary
                : OxideColors.borderSubtle,
            width: focused ? 2 : 1,
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(child: titleArea),
          if (onSwap != null)
            _headerButton(
              icon: 'arrow_left_right',
              label: 'Focus this tab'.tr,
              onTap: onSwap!,
            ),
          if (onCloseSplit != null)
            _headerButton(
              icon: 'close',
              label: 'Close split view'.tr,
              onTap: onCloseSplit!,
            ),
        ],
      ),
    );
    return Column(
      children: [
        header,
        // The live page. Expanded (tight) so the platform view always gets a
        // real size; a loose size here is what once collapsed the page area
        // to width 0 and queued the first load forever.
        Expanded(child: child),
      ],
    );
  }

  Widget _headerButton({
    required String icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      label: label,
      child: ExcludeSemantics(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: SizedBox(
            width: 34,
            height: 34,
            child: Center(
              child: OxideIcon(
                icon,
                size: 16,
                color: OxideColors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SplitDivider extends StatelessWidget {
  final Axis axis;
  final ValueChanged<double> onDrag;

  const _SplitDivider({required this.axis, required this.onDrag});

  @override
  Widget build(BuildContext context) {
    final horizontal = axis == Axis.horizontal;
    return Semantics(
      label: 'Split divider. Drag to resize the panes.'.tr,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: horizontal ? (d) => onDrag(d.delta.dx) : null,
        onVerticalDragUpdate: horizontal ? null : (d) => onDrag(d.delta.dy),
        child: Container(
          key: const ValueKey('split-divider'),
          width: horizontal ? 14 : null,
          height: horizontal ? null : 14,
          color: OxideColors.bgCanvas,
          alignment: Alignment.center,
          child: Container(
            width: horizontal ? 4 : 44,
            height: horizontal ? 44 : 4,
            decoration: BoxDecoration(
              color: OxideColors.borderDashed,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ),
      ),
    );
  }
}
