import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Increment to ask the browser screen to focus the address bar (used by the "Search" launcher shortcut).
final omniboxFocusRequestProvider = StateProvider<int>((ref) => 0);
