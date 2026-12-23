// Made in Love with Pineapple 🍍
// © 2026 Orin Developers

import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Disposes the text controllers a dialog or sheet used, once that route has closed.
/// [route] is the Future returned by showDialog or showModalBottomSheet. That future completes
/// when the route is POPPED, not when its exit animation finishes, so disposal must wait
/// well past one frame: the closing route can still rebuild its TextFields with
/// the controller for the remaining ~150-300 ms. We wait for the longest standard
/// dialog/sheet exit animation plus a frame before disposing.
void disposeWhenDone(
  Future<Object?> route,
  List<TextEditingController> controllers,
) {
  var disposed = false;
  void disposeOnce() {
    if (disposed) return;
    disposed = true;
    for (final controller in controllers) {
      controller.dispose();
    }
  }

  route.whenComplete(() {
    // 400 ms covers Material dialog (150 ms) and bottom-sheet (~250-300 ms)
    // exit animations with margin; then one post-frame callback so no
    // in-flight build can touch a disposed controller.
    Timer(const Duration(milliseconds: 400), () {
      SchedulerBinding.instance.addPostFrameCallback((_) => disposeOnce());
      // A post-frame callback only runs when a frame is drawn; on an idle
      // app nothing may schedule one, leaving the controllers undisposed.
      SchedulerBinding.instance.scheduleFrame();
    });
  });
}
