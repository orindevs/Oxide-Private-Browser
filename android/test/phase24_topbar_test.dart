import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/browser_screen.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';

/// Address bar layout (12 Dec 2026): Home outside the pill, resting pill with the shield inside,
/// focused pill with an empty field, QR or clear, and the Current Page Card under the bar.

const _channels = [
  'org.oxide.browser/platform',
  'org.oxide.browser/shield_events',
  'org.oxide.browser/tor_events',
  'org.oxide.browser/permission_events',
  'org.oxide.browser/gecko',
  'org.oxide.browser/gecko_events',
];

const _url = 'https://m.youtube.com/watch?v=1';

void _mockChannels(List<String> clipboardWrites) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in _channels) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
      if (call.method == 'takeMigrationNotice') return false;
      if (call.method == 'vaultAvailable') {
        return {'ok': true, 'available': false};
      }
      return <String, Object?>{
        'ok': false,
        'available': false,
        'status': 'off',
      };
    });
  }
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      clipboardWrites.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  messenger.setMockMethodCallHandler(
    SystemChannels.textInput,
    (call) async => null,
  );
  // The page is a native GeckoView platform view. Tests have no native side, so accept its create and dispose.
  messenger.setMockMethodCallHandler(
    const MethodChannel('flutter/platform_views'),
    (call) async => null,
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('flutter/platform_views_2'),
    (call) async => null,
  );
}

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _pump(WidgetTester tester, List<String> clipboardWrites) async {
  _mockChannels(clipboardWrites);
  SharedPreferences.setMockInitialValues(const {
    'has_completed_onboarding': true,
  });
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  const tab = TabModel(
    id: 't1',
    title: 'YouTube',
    url: _url,
    displayHost: 'm.youtube.com',
    displayPath: '/watch?v=1',
    blockedCount: 12,
  );
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        home: BrowserScreen(
          tab: tab,
          onOpenSettings: () {},
          onOpenTabGrid: () {},
          onBurn: () {},
        ),
      ),
    ),
  );
  await _settle(tester);
}

/// The resting URL is a RichText, so match on its plain text.
Finder _urlText() => find.byWidgetPredicate(
  (w) => w is RichText && w.text.toPlainText().contains('m.youtube.com'),
  description: 'RichText with m.youtube.com',
);

void main() {
  testWidgets(
    'resting: Home is outside the pill, the shield is inside it, and the page card is hidden',
    (tester) async {
      await _pump(tester, []);
      expect(_urlText(), findsOneWidget);
      // The live blocked count sits on the shield badge inside the pill.
      expect(find.text('12'), findsOneWidget);
      expect(find.byTooltip('Edit URL'), findsNothing);
      expect(find.byType(EditableText), findsNothing);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/phase24_resting.png'),
      );
      // Drain the translate-offer check's 700 ms delay.
      await tester.pump(const Duration(milliseconds: 800));
    },
  );

  testWidgets(
    'focused: empty field with the hint, QR scanner, and the Current Page Card',
    (tester) async {
      await _pump(tester, []);
      await tester.tap(_urlText());
      await _settle(tester);

      final field = tester.widget<EditableText>(find.byType(EditableText));
      expect(field.controller.text, isEmpty);
      expect(find.text('Search or type URL'), findsOneWidget);
      expect(find.byTooltip('Share'), findsOneWidget);
      expect(find.byTooltip('Copy URL'), findsOneWidget);
      // No Edit button: tapping the card identity edits the address.
      expect(find.byTooltip('Edit URL'), findsNothing);
      expect(find.text('Edit'), findsNothing);
      expect(find.text('YouTube'), findsOneWidget);
      // The clipboard "Paste and go" chip moved out of the bar (12 Dec 2026).
      expect(find.text('Paste and go'), findsNothing);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/phase24_focused.png'),
      );
    },
  );

  testWidgets(
    'tapping the card identity fills the field with the full address and puts the caret at the end',
    (tester) async {
      await _pump(tester, []);
      await tester.tap(_urlText());
      await _settle(tester);
      await tester.tap(find.text('m.youtube.com  ·  Tap to edit'));
      await _settle(tester);

      final field = tester.widget<EditableText>(find.byType(EditableText));
      expect(field.controller.text, _url);
      expect(
        field.controller.selection,
        TextSelection.collapsed(offset: _url.length),
      );
    },
  );

  testWidgets('Copy URL copies the full address and shows a confirmation', (
    tester,
  ) async {
    final writes = <String>[];
    await _pump(tester, writes);
    await tester.tap(_urlText());
    await _settle(tester);
    await tester.tap(find.byTooltip('Copy URL'));
    await _settle(tester);

    expect(writes, [_url]);
    expect(find.text('Link copied.'), findsOneWidget);
    // Let the toast finish its auto-hide timer before teardown.
    await tester.pump(const Duration(seconds: 5));
    await _settle(tester);
  });
  testWidgets(
    'menu: Reload sits where Back was, Back is gone, and the menu opens above the bottom ⋮',
    (tester) async {
      await _pump(tester, []);
      final more = find.byWidgetPredicate(
        (w) => w is OxideIcon && w.name == 'more_vert',
      );
      expect(more, findsOneWidget);
      await tester.tap(more);
      await _settle(tester);

      expect(find.text('Reload'), findsOneWidget);
      expect(find.text('Back'), findsNothing);
      expect(find.text('Forward'), findsOneWidget);
      // 14 Dec 2026 (owner spec): the sheet sits above the bottom bar, at 12 px from the right edge.
      // 16 Dec 2026: the card is opaque (no BackdropFilter), so it is found by its rounded clip.
      final sheet = find
          .ancestor(of: find.text('Forward'), matching: find.byType(ClipRRect))
          .first;
      expect(
        tester.getBottomLeft(sheet).dy,
        lessThan(tester.getTopLeft(more).dy),
      );
      expect(tester.getTopRight(sheet).dx, closeTo(390 - 12, 2));
    },
  );

  testWidgets('menu: Reload calls reload for the active tab', (tester) async {
    final calls = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    await _pump(tester, []);
    messenger.setMockMethodCallHandler(
      const MethodChannel('org.oxide.browser/gecko'),
      (call) async {
        calls.add(call.method);
        if (call.method == 'takeMigrationNotice') return false;
        return <String, Object?>{
          'ok': true,
          'available': false,
          'status': 'off',
        };
      },
    );
    await tester.tap(
      find.byWidgetPredicate((w) => w is OxideIcon && w.name == 'more_vert'),
    );
    await _settle(tester);
    await tester.tap(find.text('Reload'));
    await _settle(tester);

    expect(calls.where((c) => c.toLowerCase().contains('reload')), isNotEmpty);
  });
}
