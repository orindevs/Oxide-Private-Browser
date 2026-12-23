import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A snapshot that covers an incoming tab until its live page is active (transitions pass).
/// A swipe commit sets it before the tab changes; the new page clears it 50 ms after its session is active.
class SwipeHandoff {
  final String tabId;
  final Uint8List bytes;

  const SwipeHandoff({required this.tabId, required this.bytes});
}

final swipeHandoffProvider = StateProvider<SwipeHandoff?>((ref) => null);
