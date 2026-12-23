import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Audit fix (Phase 17, decision D8): the font licence text ships in the app, and About names the font.
void main() {
  test('the OFL licence text is declared as an app asset', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('- assets/fonts/OFL-GoogleSansFlex.txt'));
    expect(File('assets/fonts/OFL-GoogleSansFlex.txt').existsSync(), isTrue);
  });

  test('About names Google Sans Flex, its copyright and its licence', () {
    final src = File('lib/screens/settings_screen.dart').readAsStringSync();
    // 16 Dec 2026: attributions moved to the Open-Source Licenses sub-screen as title + subtitle rows.
    expect(src, contains("title: 'Google Sans Flex'"));
    expect(src, contains('Copyright 2022 The Google Sans Flex Project Authors'));
    expect(src, contains('SIL Open Font License 1.1'));
  });
}
