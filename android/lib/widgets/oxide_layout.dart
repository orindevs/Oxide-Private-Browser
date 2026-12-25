import 'dart:ui' as ui;
import '../services/app_language.dart';

import 'package:flutter/material.dart';

import '../theme/oxide_colors.dart';
import '../theme/oxide_typography.dart';
import 'oxide_icon.dart';

/// Foldable / split-screen layout kit + the one empty-state shape.
/// Breakpoints follow the Material window-size classes the rest of the
/// app already implies (split view goes side-by-side at 600dp):
/// compact < 600, medium 600–839, expanded >= 840. Phone layouts are
/// untouched: every helper below is a no-op at compact widths except
/// [OxideEmptyState], which only restyles what was already there.
const double kOxideMediumWidth = 600;
const double kOxideExpandedWidth = 840;

/// Reading/settings column cap. Wider than this and settings rows,
/// home cards and list rows stretch into unreadable ribbons on a
/// foldable's inner screen or a tablet.
const double kOxideContentMaxWidth = 720;

/// Dialogs and bottom sheets cap here so they stay a focused card
/// instead of a full-width slab on expanded windows.
const double kOxideSheetMaxWidth = 560;

/// Shared spacing rhythm (re-audit 2026-12-23): one page gutter, one
/// card gap, one card padding, one section gap. Screens that hand-roll
/// 10/14/15px variants drift apart visually; new card/section surfaces
/// use these instead of inventing a neighbour value.
const double kOxidePageGutter = 16;
const double kOxideCardGap = 12;
const double kOxideCardPadding = 14;
const double kOxideSectionGap = 20;
const double kOxideRowGap = 8;

enum OxideWindowClass { compact, medium, expanded }

OxideWindowClass oxideWindowClass(double width) {
  if (width >= kOxideExpandedWidth) return OxideWindowClass.expanded;
  if (width >= kOxideMediumWidth) return OxideWindowClass.medium;
  return OxideWindowClass.compact;
}

/// Tab-grid columns for a window [width] wide. Card Stack stays one
/// tall column by design; the grid gains a column per size class so
/// cards keep roughly their phone proportions instead of ballooning.
int oxideTabGridColumns(double width, {bool cardStack = false}) {
  if (cardStack) return 1;
  return switch (oxideWindowClass(width)) {
    OxideWindowClass.compact => 2,
    OxideWindowClass.medium => 3,
    OxideWindowClass.expanded => 4,
  };
}

/// The widest horizontal segment of [size] that no vertical hinge or
/// fold crosses, or null when there is no such feature. Content that
/// centres itself in the full width can otherwise sit astride the
/// hinge of a half-open foldable.
Rect? oxideWidestHingeFreeSegment(Size size, List<ui.DisplayFeature> features) {
  final cuts = <Rect>[
    for (final f in features)
      if ((f.type == ui.DisplayFeatureType.hinge ||
              f.type == ui.DisplayFeatureType.fold) &&
          f.bounds.width < f.bounds.height &&
          f.bounds.left > 0 &&
          f.bounds.right < size.width)
        f.bounds,
  ]..sort((a, b) => a.left.compareTo(b.left));
  if (cuts.isEmpty) return null;
  var best = Rect.fromLTWH(0, 0, cuts.first.left, size.height);
  var cursor = cuts.first.right;
  for (final cut in cuts.skip(1)) {
    final segment = Rect.fromLTRB(cursor, 0, cut.left, size.height);
    if (segment.width > best.width) best = segment;
    cursor = cut.right;
  }
  final tail = Rect.fromLTRB(cursor, 0, size.width, size.height);
  if (tail.width > best.width) best = tail;
  return best;
}

/// Centres [child] in a column at most [maxWidth] wide. On a window
/// with a vertical hinge the column centres in the widest hinge-free
/// segment instead of across the fold. Assumes it spans the window
/// width (true for every screen root that uses it); nested in a
/// narrower parent it simply caps and centres within that parent.
class OxideContentWidth extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  const OxideContentWidth({
    super.key,
    required this.child,
    this.maxWidth = kOxideContentMaxWidth,
  });

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.maxWidth;
        if (!available.isFinite || available <= maxWidth) return child;
        var left = (available - maxWidth) / 2;
        // Only trust hinge coordinates when we really span the window;
        // in split-screen multi-window the window is the whole surface
        // Flutter sees, so this still holds there.
        if ((available - media.size.width).abs() < 1) {
          final segment = oxideWidestHingeFreeSegment(
            media.size,
            media.displayFeatures,
          );
          if (segment != null && segment.width >= 320) {
            final width = maxWidth < segment.width ? maxWidth : segment.width;
            left = segment.left + (segment.width - width) / 2;
            return Padding(
              padding: EdgeInsets.only(
                left: left,
                right: available - left - width,
              ),
              child: child,
            );
          }
        }
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: left),
          child: child,
        );
      },
    );
  }
}

/// The one empty state: muted icon, short title, one plain sentence
/// saying what fills it (and where the data lives), optional action.
/// Modelled on the Downloads empty state, which was the only screen
/// that had the full shape; [compact] is the in-card variant for
/// list screens that keep their header/search above it.
class OxideEmptyState extends StatelessWidget {
  final String icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool compact;
  const OxideEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 20 : 32,
        vertical: compact ? 20 : 32,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          OxideIcon(
            icon,
            size: compact ? 32 : 44,
            color: OxideColors.textMuted,
          ),
          SizedBox(height: compact ? 12 : 16),
          Text(
            title.tr,
            style: compact
                ? OxideTypography.settingTitle.copyWith(
                    fontWeight: FontWeight.w600,
                  )
                : OxideTypography.screenHeader,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Text(
              message.tr,
              style: OxideTypography.settingSubtitle,
              textAlign: TextAlign.center,
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 16),
            FilledButton(
              onPressed: onAction,
              style: FilledButton.styleFrom(minimumSize: const Size(44, 44)),
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}

/// Loading half of the empty/loading/error triad: a labelled spinner,
/// never a bare one, so the wait says what it is waiting for. The label
/// is a live region for screen readers.
class OxideLoadingState extends StatelessWidget {
  final String label;
  final bool compact;
  const OxideLoadingState({
    super.key,
    required this.label,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: label,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 20,
          vertical: compact ? 20 : 32,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: OxideColors.accentPrimary),
            const SizedBox(height: 14),
            Text(
              label.tr,
              style: OxideTypography.settingSubtitle,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

/// Error half of the triad: what failed, that nothing was changed where
/// that is true (callers word [message] honestly), and a 44dp Retry.
/// Solid surface, never glass — errors stay readable over anything.
class OxideErrorState extends StatelessWidget {
  final String title;
  final String message;
  final VoidCallback? onRetry;
  final bool compact;
  const OxideErrorState({
    super.key,
    required this.title,
    required this.message,
    this.onRetry,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 20 : 32,
          vertical: compact ? 20 : 32,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            OxideIcon(
              'alert_circle',
              size: compact ? 32 : 44,
              color: OxideColors.statusBurn,
            ),
            SizedBox(height: compact ? 12 : 16),
            Text(
              title.tr,
              style: compact
                  ? OxideTypography.settingTitle.copyWith(
                      fontWeight: FontWeight.w600,
                    )
                  : OxideTypography.screenHeader,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(
                message.tr,
                style: OxideTypography.settingSubtitle,
                textAlign: TextAlign.center,
              ),
            ),
            if (onRetry != null) ...[
              const SizedBox(height: 16),
              FilledButton(
                onPressed: onRetry,
                style: FilledButton.styleFrom(minimumSize: const Size(44, 44)),
                child: Text('Retry'.tr),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
