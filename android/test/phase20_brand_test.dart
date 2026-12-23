import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/brand/oxide_mark.dart';
import 'package:oxide_browser/theme/oxide_typography.dart';

int _pngWidth(String path) {
  final b = File(path).readAsBytesSync();
  return ByteData.sublistView(b, 16, 20).getUint32(0);
}

void main() {
  group('brand mark (20.1)', () {
    testWidgets('the mark draws at the requested size', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Center(child: OxideMark(size: 64)))));
      expect(tester.getSize(find.byType(OxideMark)), const Size(64, 64));
    });

    testWidgets('the lockup shows the wordmark in the app font', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: OxideLockup(height: 56))));
      expect(find.text('BROWSER'), findsOneWidget);
      final rich = tester.widget<RichText>(find.byType(RichText).first);
      expect(rich.text.style?.fontFamily, OxideTypography.ui);
    });

    test('no Space Grotesk font is used anywhere in the app code', () {
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        expect(f.readAsStringSync(), isNot(contains('SpaceGrotesk')), reason: f.path);
      }
    });
  });

  group('Android icons (20.1)', () {
    const res = 'android/app/src/main/res';

    test('launcher icons exist at every density with the kit sizes', () {
      expect(_pngWidth('$res/mipmap-mdpi/ic_launcher.png'), 48);
      expect(_pngWidth('$res/mipmap-hdpi/ic_launcher.png'), 72);
      expect(_pngWidth('$res/mipmap-xhdpi/ic_launcher.png'), 96);
      expect(_pngWidth('$res/mipmap-xxhdpi/ic_launcher.png'), 144);
      expect(_pngWidth('$res/mipmap-xxxhdpi/ic_launcher.png'), 192);
    });

    test('adaptive icon and monochrome layer are present', () {
      expect(File('$res/mipmap-anydpi-v26/ic_launcher.xml').existsSync(), isTrue);
      expect(File('$res/drawable/ic_launcher_monochrome.xml').existsSync(), isTrue);
    });

    test('notification icon exists at every density', () {
      for (final d in ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
        expect(File('$res/drawable-$d/ic_stat_oxide.png').existsSync(), isTrue, reason: d);
      }
    });

    test('ic_launcher_background is defined once, with the ember value', () {
      final colors = File('$res/values/colors.xml').readAsStringSync();
      expect(colors, contains('<color name="ic_launcher_background">#FF6B2B</color>'));
      final all = Directory('$res/values').listSync().whereType<File>();
      final count = all.where((f) => f.readAsStringSync().contains('name="ic_launcher_background"')).length;
      expect(count, 1);
    });

    test('the in-app logo file is the brand Split mark (all 12 uses)', () {
      final svg = File('assets/icons/ic_oxide_logo.svg').readAsStringSync();
      expect(svg, contains('#FF6B2B'));
      expect(svg, contains('#E04F16'));
      expect(svg, isNot(contains('url(#og)')));
      expect(File('brand/previous_ic_oxide_logo_gear.svg').existsSync(), isTrue);
    });

    test('brand files are in the repo under brand/', () {
      expect(File('brand/store/play_store_icon_512.png').existsSync(), isTrue);
      expect(File('brand/store/feature_graphic_1024x500.png').existsSync(), isTrue);
      expect(File('brand/README_brand_kit.md').existsSync(), isTrue);
    });
  });
}
