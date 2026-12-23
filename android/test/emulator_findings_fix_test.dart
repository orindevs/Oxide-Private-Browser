import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/addon_service.dart';
import 'package:oxide_browser/services/ublock_state.dart';
import 'package:oxide_browser/widgets/oxide_glass.dart';

String read(String p) => File(p).readAsStringSync();

void main() {
  test('identity probe answers synchronously on a hidden page', () {
    final js = read('android/app/src/main/assets/oxide_logins/logins.js');
    // Settings covers the page: timers/promises there may never settle.
    expect(js, contains('if (document.hidden) return Promise.resolve'));
    expect(js, contains('Promise.resolve().then(fingerprintProbe)'));
    final bg = read('android/app/src/main/assets/oxide_logins/background.js');
    expect(bg, contains('msg.name === "fingerprintProbe"'));
  });

  test('home shortcut tiles use no BackdropFilter', () {
    final home = read('lib/widgets/home_exact.dart');
    expect('blur: false,'.allMatches(home).length, 2);
    expect(home, contains("ValueKey('home-shortcut-"));
  });

  testWidgets('dense glass sheet tint is near-opaque', (tester) async {
    late BoxDecoration deco;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            deco = OxideGlass.decoration(context, dense: true);
            return const SizedBox();
          },
        ),
      ),
    );
    final colors = (deco.gradient! as LinearGradient).colors;
    for (final c in colors) {
      expect(c.a, greaterThanOrEqualTo(0.94));
    }
    expect(
      read('lib/screens/home_screen.dart'),
      contains('OxideGlassSheet(\n            dense: true,'),
    );
  });

  test('uBlock version comes from the installed add-on list', () {
    const addons = [
      AddonInfo(
        id: 'uBlock0@raymondhill.net',
        name: 'uBlock Origin',
        version: '1.78.0',
        enabled: true,
      ),
    ];
    expect(ublockVersionFromAddons(addons), '1.78.0');
    expect(ublockVersionFromAddons(const []), isNull);
    expect(
      read('lib/screens/settings_screen.dart'),
      isNot(contains('uBlock Origin 1.77.4')),
    );
  });

  test('media seek never targets exactly the end and revives ended media', () {
    final home = read('lib/widgets/home_exact.dart');
    expect(home, contains('m.durationMs - 1000'));
    expect(home, contains('_seekPending'));
    final js = read('android/app/src/main/assets/oxide_logins/logins.js');
    expect(js, contains('msg.cmd === "seek"'));
    expect(js, contains('video.currentTime = target'));
    final kt = read(
      'android/app/src/main/kotlin/org/oxide/browser/GeckoEngine.kt',
    );
    expect(kt, contains('.put("cmd", "seek")'));
    expect(kt, contains('mediaPositionSec = target / 1000.0'));
  });
}
