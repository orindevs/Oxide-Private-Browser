/// Scroll-linked chrome hide: the top bar / dock translate in proportion to
/// the page scroll delta (Chrome/Brave behaviour), instead of the old binary
/// spring that fired once a single delta crossed 6 dp.
/// Pure logic, no widgets: [value] is 1 = chrome fully shown, 0 = fully
/// hidden. The caller feeds page scroll deltas in, drives its animation
/// value from [value] while scrolling, and springs to [snapTarget] when the
/// scroll settles. The GeckoView size never changes — the chrome overlays
/// the page — so tracking the finger here cannot resize the page.
class ChromeScrollLink {
  /// Scroll distance (dp) that moves the chrome from shown to hidden.
  /// Roughly the top-bar height, so the bar tracks the page 1:1.
  static const double travel = 72;

  /// The chrome only starts hiding once the page is this far from the top,
  /// so a short page / top bounce never hides it (existing behaviour).
  static const double hideAfterOffset = 24;

  /// Direction hysteresis: reversing the chrome (shown->hiding or
  /// hiding->shown) needs this much accumulated scroll in the new
  /// direction before the bars move. Gecko scroll events jitter by a
  /// few dp around a slow scroll or at rest; without this the bars
  /// shook, following every alternating delta 1:1. Deliberate
  /// reversals cross 14dp almost instantly, so the chrome still
  /// feels attached to the finger.
  static const double reverseThreshold = 14;

  double _value = 1;

  /// Current travel direction: 1 hiding (scroll down), -1 showing
  /// (scroll up), 0 none yet.
  int _direction = 0;

  /// Accumulated scroll against [_direction], absorbed until it
  /// crosses [reverseThreshold].
  double _reverseAccum = 0;

  double get value => _value;

  /// Majority-shown state, for touch/semantics gating while partially hidden.
  bool get visible => _value > 0.5;

  bool get settled => _value == 0 || _value == 1;

  void reset([double value = 1]) {
    _value = value.clamp(0.0, 1.0);
    _direction = 0;
    _reverseAccum = 0;
  }

  /// Applies one page scroll event. [delta] > 0 is scrolling down (content
  /// moving up, chrome hides); [delta] < 0 scrolls back up (chrome shows).
  /// [pinned] is the page asking to keep the toolbar on screen
  /// (GeckoDisplay.shouldPinOnScreen).
  double apply({
    required double offset,
    required double delta,
    bool pinned = false,
  }) {
    if (pinned || offset <= 0) {
      reset(1);
      return _value;
    }
    if (delta == 0) return _value;
    // Sub-pixel jitter never moves the bars.
    if (delta.abs() < 0.5) return _value;
    final sign = delta > 0 ? 1 : -1;
    if (_direction != 0 && sign != _direction) {
      _reverseAccum += delta.abs();
      if (_reverseAccum < reverseThreshold) return _value;
      // Deliberate reversal: move by only the part past the
      // threshold, so the bars never jump.
      final excess = _reverseAccum - reverseThreshold;
      _direction = sign;
      _reverseAccum = 0;
      _value = (_value - sign * excess / travel).clamp(0.0, 1.0);
      return _value;
    }
    // Same direction again: first cancel any absorbed reverse
    // jitter, so symmetric +/- noise nets to zero instead of
    // drifting the bars one way.
    if (_reverseAccum > 0) {
      final cancel = delta.abs() < _reverseAccum
          ? delta.abs()
          : _reverseAccum;
      _reverseAccum -= cancel;
      final rest = delta.abs() - cancel;
      if (rest <= 0) return _value;
      _value = (_value - sign * rest / travel).clamp(0.0, 1.0);
      return _value;
    }
    _direction = sign;
    // Near the top, downward scrolls don't start hiding yet; upward
    // scrolls always bring the chrome back. A single delta that crosses
    // the threshold hides by only the part past it, so the chrome never
    // lags a fast first flick by a whole event.
    var effective = delta;
    if (delta > 0 && offset <= hideAfterOffset) return _value;
    if (delta > 0 && offset - delta < hideAfterOffset) {
      effective = offset - hideAfterOffset;
    }
    _value = (_value - effective / travel).clamp(0.0, 1.0);
    return _value;
  }

  /// Where the chrome should settle when scrolling stops.
  /// [valueVelocity] is d(value)/second at release: a fast downward fling
  /// (negative) hides even from mostly-shown, and vice versa; a slow release
  /// settles to whichever side it is already past half of.
  double snapTarget(double valueVelocity) {
    if (valueVelocity <= -0.8) return 0;
    if (valueVelocity >= 0.8) return 1;
    return _value >= 0.5 ? 1 : 0;
  }
}

/// GeckoView dynamic-toolbar values for the scroll-hidden chrome (top
/// address bar + auto-hide dock), in device pixels.
/// GeckoView's sign convention (Fenix EngineViewClippingBehavior, the
/// two-toolbar variant): [maxHeightPx] is the **combined** reserved
/// height of both toolbars — Gecko keeps the layout viewport (ICB)
/// that much shorter than the view. The caller translates the page
/// view down by the shown part of the top bar, so with the chrome
/// fully shown a site's fixed top bar rests below the address bar and
/// its fixed bottom bar (e.g. YouTube's) rests above the dock, with a
/// clip of **0**. As the chrome slides away, [bottomClipPx] goes
/// **negative** by the total hidden amount (top hidden + bottom
/// hidden): fully hidden it is `-maxHeightPx`, the translation is 0,
/// and the page fills the screen edge to edge — no black strip where
/// the address bar was. A positive clip (the old code) double-counted
/// the clearance — YouTube's bar floated a whole dock-height above
/// the shown dock, and stayed floating when the dock hid.
/// The page itself is never resized: maxHeightPx is constant for a
/// given clearance/reserve, only the clip (and the caller's page
/// translation) moves with the slide ([shownFraction] 1 = shown,
/// 0 = hidden). The page view always extends behind the dock, so
/// [clearanceDp] is always part of the reserve; [autoHide] only
/// decides whether the dock's share is reclaimed as the chrome hides
/// (a fixed dock keeps its clearance at every fraction, while the
/// top bar — which scroll-hides in every dock mode — always gives
/// its [topReserveDp] back). Pass clearance 0 in fullscreen.
({int maxHeightPx, int bottomClipPx}) dynamicToolbarInsets({
  required bool autoHide,
  required double clearanceDp,
  double topReserveDp = 0,
  required double shownFraction,
  required double devicePixelRatio,
}) {
  final bottomDp = clearanceDp > 0 ? clearanceDp : 0.0;
  final topDp = topReserveDp > 0 ? topReserveDp : 0.0;
  final totalDp = bottomDp + topDp;
  if (totalDp <= 0 || devicePixelRatio <= 0) {
    return (maxHeightPx: 0, bottomClipPx: 0);
  }
  final maxPx = (totalDp * devicePixelRatio).round();
  // Hidden amount: the top reserve always, plus the dock clearance
  // only when the dock itself hides. 0 when shown.
  final hiddenDp = topDp + (autoHide ? bottomDp : 0.0);
  final rawHidden =
      (hiddenDp * (1.0 - shownFraction.clamp(0.0, 1.0)) * devicePixelRatio)
          .round()
          .clamp(0, maxPx);
  // Quantize to 4 px steps so a slow scroll does not send a
  // method-channel update per device pixel; the endpoints stay exact
  // so settled chrome is fully reserved (0) or fully reclaimed
  // (hiddenMaxPx, which is -maxPx only when the dock also hides).
  final hiddenMaxPx = (hiddenDp * devicePixelRatio).round();
  final hiddenPx = rawHidden == 0 || rawHidden == hiddenMaxPx
      ? rawHidden
      : (rawHidden / 4).round() * 4;
  return (maxHeightPx: maxPx, bottomClipPx: -hiddenPx.clamp(0, maxPx));
}
