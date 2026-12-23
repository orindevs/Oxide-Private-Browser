import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Home-to-site transition. Set when Home opens a site or a search in a tab. The tab's page is then
/// covered by the page skeleton until its first paint (fcp), its stop, or its error, or until a 2000 ms fallback.
/// It is for one navigation only. Links inside a page and Back or Forward never start one.
enum HomeTransitionPhase {
  /// Covered, waiting for this navigation's start event (its number is not known yet).
  awaitingStart,

  /// Covered, and this navigation has started. Its fcp, stop, or error ends the cover.
  loading,

  /// The cover is fading out (150 ms). It is removed after the fade.
  fading,
}

class HomeTransition {
  final String tabId;
  final HomeTransitionPhase phase;

  /// The native navigation number of this load, set on its start event.
  final int? nav;

  /// Counts transitions, so a new one (even for the same tab) is recognised as new.
  final int token;

  const HomeTransition({
    required this.tabId,
    required this.phase,
    required this.token,
    this.nav,
  });

  HomeTransition copyWith({HomeTransitionPhase? phase, int? nav}) => HomeTransition(
        tabId: tabId,
        phase: phase ?? this.phase,
        token: token,
        nav: nav ?? this.nav,
      );
}

class HomeTransitionNotifier extends StateNotifier<HomeTransition?> {
  HomeTransitionNotifier() : super(null);

  int _token = 0;

  /// Called by the shell when Home opens a site. A new transition replaces any earlier one.
  void begin(String tabId) {
    _token++;
    state = HomeTransition(tabId: tabId, phase: HomeTransitionPhase.awaitingStart, token: _token);
  }

  /// This navigation has started. Its number is kept so only its own fcp, stop, or error ends the cover.
  void started(int nav) {
    final s = state;
    if (s == null || s.phase != HomeTransitionPhase.awaitingStart) return;
    state = s.copyWith(phase: HomeTransitionPhase.loading, nav: nav);
  }

  void fade() {
    final s = state;
    if (s == null || s.phase == HomeTransitionPhase.fading) return;
    state = s.copyWith(phase: HomeTransitionPhase.fading);
  }

  void clear() => state = null;
}

final homeTransitionProvider =
    StateNotifierProvider<HomeTransitionNotifier, HomeTransition?>((ref) => HomeTransitionNotifier());
