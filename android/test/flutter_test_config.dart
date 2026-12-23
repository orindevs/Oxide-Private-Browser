import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Loads the app's own fonts (Google Sans Flex) so golden text matches the device.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  const families = <String, List<String>>{
    'GoogleSansFlex': [
      'assets/fonts/GoogleSansFlex-Regular.ttf',
      'assets/fonts/GoogleSansFlex-Medium.ttf',
      'assets/fonts/GoogleSansFlex-SemiBold.ttf',
      'assets/fonts/GoogleSansFlex-Bold.ttf',
    ],
  };
  // Lucide icon font (lucide_icons_flutter, 15 Dec 2026). Without it every Lucide glyph draws as an empty box.
  final lucide = FontLoader('packages/lucide_icons_flutter/Lucide');
  lucide.addFont(rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'));
  await lucide.load();
  for (final entry in families.entries) {
    final loader = FontLoader(entry.key);
    for (final path in entry.value) {
      loader.addFont(rootBundle.load(path));
    }
    await loader.load();
  }
  await testMain();
}
