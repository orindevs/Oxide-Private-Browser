import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A short message from code that has no screen of its own (for example a page-started download).
/// The shell shows it as a toast and clears it.
final noticeProvider = StateProvider<String?>((ref) => null);
