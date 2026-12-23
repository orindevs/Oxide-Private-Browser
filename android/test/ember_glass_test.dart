import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/widgets/oxide_glass.dart';

Widget _wrap(Widget child, {bool highContrast = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(highContrast: highContrast),
    child: Scaffold(body: child),
  ),
);

void main() {
  tearDown(() => OxideGlass.apply(GlassStyle.subtle));

  test('default setting is subtle', () {
    expect(const SettingsState().glassStyle, GlassStyle.subtle);
  });

  testWidgets('subtle is faux glass: no BackdropFilter, even static', (
    tester,
  ) async {
    OxideGlass.apply(GlassStyle.subtle);
    await tester.pumpWidget(
      _wrap(const OxideGlassBox(child: Text('dock'))),
    );
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.text('dock'), findsOneWidget);
  });

  testWidgets('vivid blurs static surfaces but never over web', (
    tester,
  ) async {
    OxideGlass.apply(GlassStyle.vivid);
    await tester.pumpWidget(
      _wrap(const OxideGlassBox(child: Text('home card'))),
    );
    expect(find.byType(BackdropFilter), findsOneWidget);

    await tester.pumpWidget(
      _wrap(const OxideGlassBox(overWeb: true, child: Text('pill'))),
    );
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('solid and high-contrast fall back opaque, no blur', (
    tester,
  ) async {
    OxideGlass.apply(GlassStyle.solid);
    await tester.pumpWidget(_wrap(const OxideGlassBox(child: Text('x'))));
    expect(find.byType(BackdropFilter), findsNothing);
    expect(OxideGlass.tintAlpha(GlassStyle.solid), 1.0);

    OxideGlass.apply(GlassStyle.vivid);
    await tester.pumpWidget(
      _wrap(const OxideGlassBox(child: Text('y')), highContrast: true),
    );
    expect(find.byType(BackdropFilter), findsNothing);
  });

  test('over-web tint keeps contrast alpha', () {
    expect(OxideGlass.tintAlpha(GlassStyle.subtle, overWeb: true), 0.86);
    expect(OxideGlass.tintAlpha(GlassStyle.vivid, overWeb: true), 0.86);
    expect(OxideGlass.tintAlpha(GlassStyle.subtle), 0.78);
  });
}
