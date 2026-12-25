// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/page_context.dart';
import 'package:oxide_browser/widgets/page_context_sheet.dart';
import 'package:oxide_browser/widgets/peek_preview.dart';

/// Goldens: Chrome-shaped long-press menus in Oxide ember glass
/// (25 Dec 2026). Link menu = Chrome's exact list, Oxide-mapped;
/// image menu is its own list. No Google Lens, nothing fetched.
/// Regenerate:
/// flutter test --update-goldens test/long_press_menu_golden_test.dart
void main() {
  Future<void> pumpMenu(WidgetTester tester, Widget menu) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(fontFamily: 'GoogleSansFlex'),
        home: Scaffold(
          backgroundColor: const Color(0xFF171310),
          body: Align(alignment: Alignment.bottomCenter, child: menu),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('long-press link menu golden (Chrome list)', (tester) async {
    await pumpMenu(
      tester,
      PeekPreviewCard(
        data: PeekPreviewData.fromTarget(
          const PageContextTarget(
            linkUrl: 'https://www.nytimes.com/2026/12/25/world/story.html?utm_source=x',
            title:
                'China Uses Spies and Front Companies in Its Hunt '
                'for Taiwan Chips',
          ),
          source: TabKind.standard,
        ),
        containerNames: const ['Personal', 'Work', '', ''],
        onAction: (_, slot) {},
      ),
    );
    expect(find.text('Open in New Tab'), findsOneWidget);
    expect(find.text('Open in Private Tab'), findsOneWidget);
    expect(find.text('Open in Tor Tab'), findsOneWidget);
    expect(find.text('Download Link'), findsOneWidget);
    expect(find.text('Share Link'), findsOneWidget);
    await expectLater(
      find.byType(PeekPreviewCard),
      matchesGoldenFile('goldens/long_press_link_menu.png'),
    );
  });

  testWidgets('long-press image menu golden (own list, no Lens)', (
    tester,
  ) async {
    await pumpMenu(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showPageContextSheet(
            context,
            target: const PageContextTarget(
              srcUrl: 'https://images.example.com/photos/harbour-wall.jpg',
              altText: 'The harbour wall at dawn',
              type: PageContextType.image,
            ),
            source: TabKind.standard,
            containerNames: const [],
            onAction: (_, slot) {},
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Open Image in New Tab'), findsOneWidget);
    expect(find.text('Save Image'), findsOneWidget);
    expect(find.text('Share Image'), findsOneWidget);
    expect(find.textContaining('Lens'), findsNothing);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/long_press_image_menu.png'),
    );
  });
}
