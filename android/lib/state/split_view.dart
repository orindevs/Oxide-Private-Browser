import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/tab_model.dart';

/// Dual-live split view: two tabs, each in its own GeckoView surface.
/// The primary pane is always the active tab, so the omnibox, dock, find bar
/// and Back keep acting on the primary. Focusing the secondary swaps the two
/// panes (and makes that tab active) instead of adding a second chrome.
/// Both panes are live sessions: each tab already owns a GeckoSession, and
/// the native side now hosts a second surface for the secondary pane
/// (GeckoPageBridge pane roles). Nothing here is persisted: split is a
/// viewing arrangement, not session state, and a restart starts unsplit.
class SplitViewState {
  final String? primaryId;
  final String? secondaryId;

  /// Fraction of the split axis given to the primary pane.
  final double ratio;

  const SplitViewState({this.primaryId, this.secondaryId, this.ratio = 0.5});

  bool get active =>
      primaryId != null && secondaryId != null && primaryId != secondaryId;

  SplitViewState swapped() => SplitViewState(
    primaryId: secondaryId,
    secondaryId: primaryId,
    ratio: 1 - ratio,
  );

  SplitViewState withRatio(double value) => SplitViewState(
    primaryId: primaryId,
    secondaryId: secondaryId,
    ratio: value.clamp(kSplitMinRatio, kSplitMaxRatio).toDouble(),
  );

  @override
  bool operator ==(Object other) =>
      other is SplitViewState &&
      other.primaryId == primaryId &&
      other.secondaryId == secondaryId &&
      other.ratio == ratio;

  @override
  int get hashCode => Object.hash(primaryId, secondaryId, ratio);
}

const double kSplitMinRatio = 0.25;
const double kSplitMaxRatio = 0.75;

/// Split view is a tablet/foldable feature: it is only offered (and only
/// renders) on windows at least this wide, in dp. A normal phone in
/// portrait is narrower, so no split entry point shows there at all
/// (owner: two live panes on a phone did not work for him,
/// and an option that cannot work should not be shown). Rotating a phone
/// to landscape, unfolding a foldable, or a tablet all cross this width,
/// matching the Material medium window class the layout kit uses.
const double kSplitViewMinWidth = 600;

bool splitViewSupported(double windowWidth) =>
    windowWidth >= kSplitViewMinWidth;

/// A tab can sit in a split pane only when it shows a real page. The new-tab
/// page is Home, not a page, and has no live session to render.
bool splitEligible(TabModel tab) =>
    tab.url.isNotEmpty && tab.url != 'oxide://newtab';

/// Tabs offered as the secondary pane for [primary]: same kind only, so a
/// standard page never shares the screen (or a screenshot) with a private or
/// onion page, and the two panes never mix isolation contexts.
List<TabModel> splitCandidates(List<TabModel> tabs, TabModel primary) => [
  for (final t in tabs)
    if (t.id != primary.id &&
        t.kind == primary.kind &&
        // Standard panes stay in one Space: another Space's tab
        // titles never surface in this Space's split picker.
        (primary.kind != TabKind.standard || t.spaceId == primary.spaceId) &&
        splitEligible(t))
      t,
];

/// The split that should actually render for [activeId], or null.
/// - Either tab closed, ineligible, or of a different kind: no split.
/// - The secondary became active (picked in the tab grid): the panes swap,
/// so the active tab is primary again and split survives the switch.
/// - A third tab became active: no split (the user left the pair).
SplitViewState? reconcileSplit(
  SplitViewState split,
  List<TabModel> tabs,
  String? activeId,
) {
  if (!split.active || activeId == null) return null;
  TabModel? primary;
  TabModel? secondary;
  for (final t in tabs) {
    if (t.id == split.primaryId) primary = t;
    if (t.id == split.secondaryId) secondary = t;
  }
  if (primary == null || secondary == null) return null;
  if (primary.kind != secondary.kind) return null;
  if (primary.kind == TabKind.standard &&
      primary.spaceId != secondary.spaceId) {
    return null;
  }
  if (!splitEligible(primary) || !splitEligible(secondary)) return null;
  if (activeId == split.primaryId) return split;
  if (activeId == split.secondaryId) return split.swapped();
  return null;
}

class SplitViewNotifier extends StateNotifier<SplitViewState> {
  SplitViewNotifier() : super(const SplitViewState());

  void open(String primaryId, String secondaryId) {
    if (primaryId == secondaryId) return;
    state = SplitViewState(
      primaryId: primaryId,
      secondaryId: secondaryId,
      ratio: state.ratio,
    );
  }

  void close() {
    if (state.active) state = SplitViewState(ratio: state.ratio);
  }

  /// Adopts a reconciled split (e.g. after the secondary was picked in the
  /// tab grid and the panes swapped). No-op when nothing changed.
  void adopt(SplitViewState? next) {
    if (next == null) {
      close();
    } else if (next != state) {
      state = next;
    }
  }

  void setRatio(double ratio) {
    if (state.active) state = state.withRatio(ratio);
  }
}

final splitViewProvider =
    StateNotifierProvider<SplitViewNotifier, SplitViewState>(
      (ref) => SplitViewNotifier(),
    );
