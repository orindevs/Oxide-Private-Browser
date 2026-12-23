import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/widgets/oxide_glass.dart';
import 'package:oxide_browser/widgets/settings_kit.dart';

Widget _wrap(Widget child, {bool highContrast = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(highContrast: highContrast),
    child: child,
  ),
);

void main() {
  tearDown(() {
    OxideGlass.apply(GlassStyle.subtle);
    OxideGlass.applySystemSolid(false);
  });

  testWidgets('settings card is translucent ember glass, no blur', (
    tester,
  ) async {
    OxideGlass.apply(GlassStyle.subtle);
    late BoxDecoration deco;
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) {
            deco = OxideGlass.cardDecoration(context);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(deco.gradient, isNotNull);
    final gradient = deco.gradient! as LinearGradient;
    // Alpha-floored for body-text readability, but still translucent.
    for (final c in gradient.colors) {
      expect(c.a, greaterThanOrEqualTo(0.72));
      expect(c.a, lessThan(1.0));
    }
    // Ember edge, not the old flat hairline.
    final border = deco.border! as Border;
    expect(border.top.color.a, greaterThan(0));
    expect(
      border.top.color.r,
      greaterThan(border.top.color.b),
      reason: 'border should be warm/ember',
    );
  });

  testWidgets('card falls back opaque for solid and high contrast', (
    tester,
  ) async {
    OxideGlass.apply(GlassStyle.solid);
    late BoxDecoration solid;
    late BoxDecoration contrast;
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) {
            solid = OxideGlass.cardDecoration(context);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(solid.gradient, isNull);
    expect(solid.color, OxideColors.surfaceCard);

    OxideGlass.apply(GlassStyle.vivid);
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) {
            contrast = OxideGlass.cardDecoration(context);
            return const SizedBox();
          },
        ),
        highContrast: true,
      ),
    );
    expect(contrast.gradient, isNull);
    expect(contrast.color, OxideColors.surfaceCard);
  });

  testWidgets('SubScreen + CardBlock render glass without BackdropFilter', (
    tester,
  ) async {
    OxideGlass.apply(GlassStyle.subtle);
    await tester.pumpWidget(
      _wrap(
        const SubScreen(
          title: 'Privacy & Security',
          subtitle: 'Glass everywhere',
          children: [
            GroupLabel('Protection'),
            CardBlock(
              children: [
                ToggleRow(
                  title: 'HTTPS-Only',
                  value: true,
                  onChanged: _noop,
                ),
              ],
            ),
          ],
        ),
      ),
    );
    expect(find.text('Privacy & Security'), findsOneWidget);
    expect(find.byType(SettingsGlassBackground), findsOneWidget);
    expect(find.byType(CardBlock), findsOneWidget);
    // Scrolling settings lists must never pay per-card blur.
    expect(find.byType(BackdropFilter), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

void _noop(bool _) {}
