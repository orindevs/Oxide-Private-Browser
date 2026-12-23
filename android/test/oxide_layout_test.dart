import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/widgets/oxide_layout.dart';
import 'package:oxide_browser/widgets/settings_kit.dart';

void main() {
  group('window classes and tab grid columns', () {
    test('breakpoints at 600 and 840', () {
      expect(oxideWindowClass(599), OxideWindowClass.compact);
      expect(oxideWindowClass(600), OxideWindowClass.medium);
      expect(oxideWindowClass(839), OxideWindowClass.medium);
      expect(oxideWindowClass(840), OxideWindowClass.expanded);
    });

    test('grid gains a column per class; card stack stays one', () {
      expect(oxideTabGridColumns(390), 2);
      expect(oxideTabGridColumns(700), 3);
      expect(oxideTabGridColumns(1100), 4);
      expect(oxideTabGridColumns(1100, cardStack: true), 1);
    });
  });

  group('hinge-free segment', () {
    const size = Size(1000, 800);
    ui.DisplayFeature hinge(double left, double width) => ui.DisplayFeature(
      bounds: Rect.fromLTWH(left, 0, width, 800),
      type: ui.DisplayFeatureType.hinge,
      state: ui.DisplayFeatureState.postureHalfOpened,
    );

    test('no features means no segment', () {
      expect(oxideWidestHingeFreeSegment(size, const []), isNull);
    });

    test('widest side of a vertical hinge wins', () {
      final segment = oxideWidestHingeFreeSegment(size, [hinge(600, 20)]);
      expect(segment, const Rect.fromLTWH(0, 0, 600, 800));
      final flipped = oxideWidestHingeFreeSegment(size, [hinge(380, 20)]);
      expect(flipped, const Rect.fromLTRB(400, 0, 1000, 800));
    });

    test('horizontal fold is ignored for width', () {
      final fold = ui.DisplayFeature(
        bounds: const Rect.fromLTWH(0, 390, 1000, 20),
        type: ui.DisplayFeatureType.fold,
        state: ui.DisplayFeatureState.postureHalfOpened,
      );
      expect(oxideWidestHingeFreeSegment(size, [fold]), isNull);
    });
  });

  Future<void> pumpAt(
    WidgetTester tester,
    Size size,
    Widget child, {
    List<ui.DisplayFeature> features = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.displayFeatures = features;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
  }

  testWidgets('content width is a no-op on a phone', (tester) async {
    await pumpAt(
      tester,
      const Size(390, 800),
      const OxideContentWidth(child: SizedBox.expand(key: Key('c'))),
    );
    expect(tester.getSize(find.byKey(const Key('c'))).width, 390);
  });

  testWidgets('content caps and centres on an expanded window', (tester) async {
    await pumpAt(
      tester,
      const Size(1200, 800),
      const OxideContentWidth(child: SizedBox.expand(key: Key('c'))),
    );
    final rect = tester.getRect(find.byKey(const Key('c')));
    expect(rect.width, kOxideContentMaxWidth);
    expect(rect.left, (1200 - kOxideContentMaxWidth) / 2);
  });

  testWidgets('content avoids the hinge on a half-open foldable', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const Size(1000, 800),
      const OxideContentWidth(child: SizedBox.expand(key: Key('c'))),
      features: [
        ui.DisplayFeature(
          bounds: const Rect.fromLTWH(490, 0, 20, 800),
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ],
    );
    final rect = tester.getRect(find.byKey(const Key('c')));
    // Centred in one 490dp half, never astride the 490–510 hinge.
    expect(rect.width, 490);
    expect(rect.right <= 490 || rect.left >= 510, isTrue);
  });

  testWidgets('SubScreen caps its column on a tablet', (tester) async {
    await pumpAt(
      tester,
      const Size(1100, 800),
      const SubScreen(title: 'Settings', children: [Text('row')]),
    );
    final row = tester.getRect(find.text('row'));
    expect(row.left, greaterThan(150));
  });

  testWidgets('SubScreen spaces heading, tagline and content', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const Size(390, 800),
      const SubScreen(
        title: 'Containers',
        subtitle: 'Up to five named groups of standard tabs',
        children: [Text('row')],
      ),
    );
    final title = tester.getRect(find.text('Containers'));
    final subtitle = tester.getRect(
      find.text('Up to five named groups of standard tabs'),
    );
    final row = tester.getRect(find.text('row'));
    // Tagline clears the heading pill, content clears the tagline.
    expect(subtitle.top - title.bottom, greaterThanOrEqualTo(12));
    expect(row.top - subtitle.bottom, greaterThanOrEqualTo(10));
  });

  testWidgets('empty state shows icon, title, message and action', (
    tester,
  ) async {
    var tapped = false;
    await pumpAt(
      tester,
      const Size(390, 800),
      Center(
        child: OxideEmptyState(
          compact: true,
          icon: 'download',
          title: 'No downloads yet',
          message: 'Files you download appear here.',
          actionLabel: 'Paste Link to Download',
          onAction: () => tapped = true,
        ),
      ),
    );
    expect(find.text('No downloads yet'), findsOneWidget);
    expect(find.text('Files you download appear here.'), findsOneWidget);
    await tester.tap(find.text('Paste Link to Download'));
    expect(tapped, isTrue);
  });
}
