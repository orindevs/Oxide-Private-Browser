import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/load_error_text.dart';
import 'package:oxide_browser/widgets/load_error_card.dart';

void main() {
  testWidgets('offline card golden', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LoadErrorCard(
            message: offlineLoadMessage(),
            url: 'https://example.com/',
            offline: true,
            onRetry: () {},
            onOpenHome: () {},
            onOpenReadingList: () {},
            onOpenDownloads: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await expectLater(
      find.byType(LoadErrorCard),
      matchesGoldenFile('goldens/offline_card.png'),
    );
  });
}
