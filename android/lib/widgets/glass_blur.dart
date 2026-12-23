import 'dart:ui';

import 'package:flutter/widgets.dart';

/// Blur above the web view (the find bar and the floating dock). Off by default: blur over a
/// live GeckoView costs GPU time on every frame and was one cause of slow scrolling. A later Debug screen
/// switch can turn it back on.
bool blurAboveWebView = false;

/// Wraps [child] in a backdrop blur only while [blurAboveWebView] is on. Otherwise [child] is returned as is.
Widget glassBlur({required double sigma, required Widget child}) {
  if (!blurAboveWebView) return child;
  return BackdropFilter(
    filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
    child: child,
  );
}
