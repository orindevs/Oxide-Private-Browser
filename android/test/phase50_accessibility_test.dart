// 16 Dec 2026: Accessibility suite (phase 50). Three grouped cards, a live text preview, and the
// settings that reach GeckoView, the page scripts, the motion helper and the tab switcher.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/main.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/reader_view.dart';
import 'package:oxide_browser/screens/settings_screen.dart';
import 'package:oxide_browser/services/web_extensions.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/theme/oxide_motion.dart';
import 'package:oxide_browser/widgets/appearance_widgets.dart';

const _channels = [
  'org.oxide.browser/platform',
  'org.oxide.browser/shield_events',
  'org.oxide.browser/tor_events',
  'org.oxide.browser/permission_events',
  'org.oxide.browser/gecko',
  'org.oxide.browser/gecko_events',
];

void _mockChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final name in _channels) {
    messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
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
  messenger.setMockStreamHandler(
    const EventChannel('org.oxide.browser/addon_events'),
    MockStreamHandler.inline(onListen: (args, events) {}, onCancel: (args) {}),
  );
}

Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _pumpApp(
  WidgetTester tester,
  Map<String, Object> prefs, {
  double height = 2600,
}) async {
  _mockChannels();
  SharedPreferences.setMockInitialValues(prefs);
  tester.view.physicalSize = Size(390, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(const ProviderScope(child: OxideApp()));
  await _settle(tester);
}

Future<void> _push(WidgetTester tester, Widget page) async {
  final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
  nav.push(MaterialPageRoute(builder: (_) => page));
  await tester.pump();
  await _settle(tester, 10);
}

ReaderArticle _article(int paragraphs, int chars) => ReaderArticle(
  title: 'Title',
  byline: '',
  host: 'example.org',
  blocks: [
    for (var i = 0; i < paragraphs; i++)
      ReaderBlock('p', 'x' * (chars ~/ (paragraphs == 0 ? 1 : paragraphs))),
  ],
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Settings fields (16 Dec 2026)', () {
    test('the new accessibility fields have their defaults', () {
      const s = SettingsState();
      expect(s.fontInflation, isFalse);
      expect(s.reduceMotion, isFalse);
      expect(s.pageScrollbars, isFalse);
      expect(s.showReaderButton, isTrue);
      expect(s.simplifiedTabList, isFalse);
    });

    test('the fields survive a JSON round trip', () {
      const s = SettingsState(
        fontInflation: true,
        reduceMotion: true,
        pageScrollbars: true,
        showReaderButton: false,
        simplifiedTabList: true,
        textScale: 1.75,
      );
      final back = settingsStateFromJson(
        jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>,
        const SettingsState(),
      );
      expect(back.fontInflation, isTrue);
      expect(back.reduceMotion, isTrue);
      expect(back.pageScrollbars, isTrue);
      expect(back.showReaderButton, isFalse);
      expect(back.simplifiedTabList, isTrue);
      expect(back.textScale, closeTo(1.75, 0.0001));
    });

    test('each setter stores its value', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(settingsProvider.notifier);
      n.setFontInflation(true);
      n.setPageScrollbars(true);
      n.setShowReaderButton(false);
      n.setSimplifiedTabList(true);
      final s = c.read(settingsProvider);
      expect(s.fontInflation, isTrue);
      expect(s.pageScrollbars, isTrue);
      expect(s.showReaderButton, isFalse);
      expect(s.simplifiedTabList, isTrue);
    });

    test('Reduce Motion turns off app transitions at once and restores them when cleared', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final n = c.read(settingsProvider.notifier);
      n.setReduceMotion(true);
      expect(c.read(settingsProvider).reduceMotion, isTrue);
      expect(OxideMotion.reduced, isTrue);
      expect(OxideMotion.d(const Duration(milliseconds: 200)), Duration.zero);
      n.setReduceMotion(false);
      expect(OxideMotion.reduced, isFalse);
      expect(
        OxideMotion.d(const Duration(milliseconds: 200)),
        const Duration(milliseconds: 200),
      );
    });
  });

  group('Text size maps to fontSizeFactor (16 Dec 2026)', () {
    test('the range is 80% to 200%', () {
      expect(kPageTextScaleMin, 0.80);
      expect(kPageTextScaleMax, 2.00);
    });

    test('the percentage follows the slider, clamped to 80 and 200', () {
      expect(textZoomPercentFor(kPageTextScaleMin), 80);
      expect(textZoomPercentFor(kPageTextScaleMax), 200);
      expect(textZoomPercentFor(1.25), 125);
      expect(textZoomPercentFor(3.0), 200);
    });
  });

  group('Page scripts (16 Dec 2026)', () {
    test('the script is empty when every option is off', () {
      expect(
        accessibilityScript(forceZoom: false, highContrast: false),
        isEmpty,
      );
    });

    test('Reduce Motion sends prefers-reduced-motion: reduce and quiets animations and transitions', () {
      final js = accessibilityScript(
        forceZoom: false,
        highContrast: false,
        reduceMotion: true,
      );
      expect(js, contains('prefers-reduced-motion'));
      expect(js, contains('prefers-reduced-motion\\s*:\\s*reduce'));
      expect(js, contains('animation-duration:0.001ms'));
      expect(js, contains('transition-duration:0.001ms'));
    });

    test(
      'Always Show Page Scrollbars asks for classic scrollbars only when on',
      () {
        expect(
          accessibilityScript(forceZoom: false, highContrast: false),
          isNot(contains('scrollbar-width')),
        );
        final js = accessibilityScript(
          forceZoom: false,
          highContrast: false,
          pageScrollbars: true,
        );
        expect(js, contains('scrollbar-width:auto'));
      },
    );

    test('the existing zoom and focus-ring options still work', () {
      final js = accessibilityScript(forceZoom: true, highContrast: true);
      expect(js, contains('user-scalable'));
      expect(js, contains(':focus-visible'));
    });
  });

  group('Reader icon on articles (16 Dec 2026)', () {
    test('three paragraphs and 600 characters count as an article', () {
      expect(_article(3, 600).looksLikeArticle, isTrue);
    });

    test('two paragraphs do not, even with plenty of text', () {
      expect(_article(2, 900).looksLikeArticle, isFalse);
    });

    test('short text does not, even with several paragraphs', () {
      expect(_article(5, 200).looksLikeArticle, isFalse);
    });
  });

  group('Accessibility screen (16 Dec 2026)', () {
    testWidgets('the preview scales with the text size', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SampleTextPreview(scale: 2.0))),
      );
      final big = tester.widget<Text>(
        find.byKey(const ValueKey('sample_text_preview')),
      );
      expect(big.style?.fontSize, closeTo(30, 0.01));
      expect(find.text('Sample Text · 200%'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SampleTextPreview(scale: 0.8))),
      );
      final small = tester.widget<Text>(
        find.byKey(const ValueKey('sample_text_preview')),
      );
      expect(small.style?.fontSize, closeTo(12, 0.01));
      expect(find.text('Sample Text · 80%'), findsOneWidget);
    });

    testWidgets('three grouped cards hold the new rows', (tester) async {
      await _pumpApp(tester, {'has_completed_onboarding': true});
      await _push(tester, const SettingsScreen());
      await tester.tap(find.text('Accessibility').first);
      await _settle(tester, 10);
      expect(tester.takeException(), isNull);

      expect(find.text('TEXT & READING'), findsOneWidget);
      expect(find.text('VISUAL & MOTION'), findsOneWidget);
      expect(find.text('ZOOM & NAVIGATION'), findsOneWidget);
      expect(find.byType(SampleTextPreview), findsOneWidget);
      expect(find.text('Default Webpage Text Size'), findsOneWidget);
      expect(find.text('Automatic Font Size Boost'), findsOneWidget);
      expect(find.text('Show Reader View Button on Articles'), findsOneWidget);
      expect(find.text('Reduce Motion'), findsOneWidget);
      expect(find.text('High-Contrast Focus Rings'), findsOneWidget);
      expect(
        find.text('Outlines the item with keyboard or D-pad focus'),
        findsOneWidget,
      );
      expect(find.text('Force Enable Zoom'), findsOneWidget);
      expect(find.text('Always Show Page Scrollbars'), findsOneWidget);
      expect(find.text('Simplified Tab List'), findsOneWidget);
    });
  });
}
