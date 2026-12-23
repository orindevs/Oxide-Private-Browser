// Batch C: theme lite (custom accent + local wallpaper), Reader width /
// dyslexia spacing / ruler / TTS voice, downloads queue, one-time coach
// marks, settings-search deep-link highlight, icon audit + GitHub dial.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/download_item.dart';
import 'package:oxide_browser/models/settings_json.dart';
import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/screens/reader_view.dart';
import 'package:oxide_browser/services/home_wallpaper.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/theme/oxide_palette.dart';
import 'package:oxide_browser/widgets/appearance_widgets.dart';
import 'package:oxide_browser/widgets/coach_marks.dart';
import 'package:oxide_browser/widgets/settings_kit.dart';
import 'package:oxide_browser/widgets/site_icon.dart';
import 'package:shared_preferences/shared_preferences.dart';

ReaderArticle _article() => ReaderArticle(
  title: 'A Long Article',
  byline: 'By Someone',
  host: 'example.com',
  blocks: [
    for (var i = 0; i < 6; i++)
      ReaderBlock('p', 'Paragraph $i with enough words to read comfortably.'),
  ],
);

Widget _reader(ReaderPrefs prefs, ValueChanged<ReaderPrefs> onChanged) =>
    MaterialApp(
      home: Scaffold(
        body: ReaderView(
          article: _article(),
          loading: false,
          fallbackTitle: 'A Long Article',
          fallbackHost: 'example.com',
          prefs: prefs,
          onPrefsChanged: onChanged,
          onBackToPage: () {},
        ),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HomeWallpaper.resetForTest();
    SettingsHighlight.clear();
  });

  group('custom accent (theme lite)', () {
    test('hex validation normalises and refuses junk', () {
      expect(normalizeAccentHex('#ff6b2b'), '#FF6B2B');
      expect(normalizeAccentHex('3B82F6'), '#3B82F6');
      expect(normalizeAccentHex('#FFF'), isNull);
      expect(normalizeAccentHex('red'), isNull);
      expect(normalizeAccentHex(''), isNull);
      expect(customAccentColor('junk'), const Color(0xFFFF6B2B));
    });

    test('contrast normalisation keeps hue, clamps lightness', () {
      for (final seed in [
        const Color(0xFF0000FF), // too dark/saturated
        const Color(0xFFFFFF00), // too light
        const Color(0xFF101010), // near black
      ]) {
        final out = HSLColor.fromColor(normalizeCustomAccent(seed));
        expect(out.lightness, inInclusiveRange(0.38, 0.62));
      }
      final blue = HSLColor.fromColor(
        normalizeCustomAccent(const Color(0xFF0000FF)),
      );
      expect(blue.hue, closeTo(240, 2));
    });

    test('applyAppearance custom + settings JSON round-trip', () {
      applyAppearance(
        ThemeModeSetting.oledDark,
        AccentColorSetting.custom,
        systemDark: true,
        customAccentHex: '#2563EB',
      );
      expect(
        HSLColor.fromColor(OxideColors.accentPrimary).hue,
        closeTo(221, 6),
      );
      const s = SettingsState(
        accentColor: AccentColorSetting.custom,
        customAccentHex: '#2563EB',
      );
      final back = settingsStateFromJson(s.toJson(), const SettingsState());
      expect(back.accentColor, AccentColorSetting.custom);
      expect(back.customAccentHex, '#2563EB');
      // Invalid stored hex keeps the previous value, never reaches palette.
      expect(s.copyWith(customAccentHex: 'junk').customAccentHex, '#2563EB');
      // Restore default tokens for later tests.
      applyAppearance(
        ThemeModeSetting.oledDark,
        AccentColorSetting.oxideEmber,
        systemDark: true,
      );
    });

    test('hue slider hex is a valid accent', () {
      for (final hue in [0.0, 120.0, 240.0, 359.0]) {
        expect(
          normalizeAccentHex(CustomAccentHueSlider.hexForHue(hue)),
          isNotNull,
        );
      }
    });
  });

  group('home wallpaper', () {
    test('dim choices clamp and label', () {
      expect(HomeWallpaper.clampDim(0.35), 0.35);
      expect(HomeWallpaper.clampDim(0.9), HomeWallpaper.defaultDim);
      expect(HomeWallpaper.dimLabel(0.75), 'Strong dim');
    });

    test('missing wallpaper file is dropped on load', () async {
      SharedPreferences.setMockInitialValues({
        'home_wallpaper_path_v1': '/nonexistent/home_wallpaper.img',
        'home_wallpaper_dim_v1': 0.75,
      });
      await HomeWallpaper.ensureLoaded();
      expect(HomeWallpaper.state.value.path, isNull);
      expect(HomeWallpaper.state.value.dim, 0.75);
    });
  });

  group('reader prefs', () {
    test('width caps are ordered; prefs round-trip', () async {
      expect(
        readerWidthCap(ReaderWidth.narrow),
        lessThan(readerWidthCap(ReaderWidth.standard)),
      );
      expect(
        readerWidthCap(ReaderWidth.standard),
        lessThan(readerWidthCap(ReaderWidth.wide)),
      );
      const prefs = ReaderPrefs(
        width: ReaderWidth.narrow,
        dyslexiaFriendly: true,
        readingRuler: true,
        ttsVoiceName: 'en-us-x-voice',
      );
      await prefs.save();
      final back = await ReaderPrefs.load();
      expect(back.width, ReaderWidth.narrow);
      expect(back.dyslexiaFriendly, isTrue);
      expect(back.readingRuler, isTrue);
      expect(back.ttsVoiceName, 'en-us-x-voice');
    });

    testWidgets('width cap constrains column; dyslexia spacing applies', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      // Coach already seen so it cannot cover the article.
      SharedPreferences.setMockInitialValues({'coach_seen_reader_v1': true});
      await tester.pumpWidget(
        _reader(
          const ReaderPrefs(width: ReaderWidth.narrow, dyslexiaFriendly: true),
          (_) {},
        ),
      );
      await tester.pump();
      // Scope to ReaderView: the first ConstrainedBox in the whole tree is
      // a framework one (maxWidth: infinity), not the reader column.
      final box = tester.widget<ConstrainedBox>(
        find
            .descendant(
              of: find.byType(ReaderView),
              matching: find.byType(ConstrainedBox),
            )
            .first,
      );
      expect(box.constraints.maxWidth, readerWidthCap(ReaderWidth.narrow));
      // textContaining matches the EditableText inside SelectableText,
      // so match the SelectableText widget itself by its data.
      final text = tester.widget<SelectableText>(
        find.byWidgetPredicate(
          (w) =>
              w is SelectableText && (w.data?.contains('Paragraph 0') ?? false),
        ),
      );
      expect(text.style!.letterSpacing, greaterThan(0));
      expect(text.style!.wordSpacing, greaterThan(0));
      expect(text.style!.height, greaterThan(1.7));
    });

    testWidgets('ruler handle drags; chips toggle prefs', (tester) async {
      SharedPreferences.setMockInitialValues({'coach_seen_reader_v1': true});
      ReaderPrefs? changed;
      await tester.pumpWidget(
        _reader(const ReaderPrefs(readingRuler: true), (p) => changed = p),
      );
      await tester.pump();
      final handle = find.byKey(const ValueKey('reader-ruler-handle'));
      expect(handle, findsOneWidget);
      final before = tester.getTopLeft(handle).dy;
      await tester.drag(handle, const Offset(0, 120));
      await tester.pump();
      expect(tester.getTopLeft(handle).dy, greaterThan(before));
      // Settings chips live at the end of the article. Name the article
      // ListView's Scrollable explicitly: SelectableText blocks add their
      // own Scrollables, so the default finder matches several.
      await tester.scrollUntilVisible(
        find.text('Dyslexia spacing'),
        300,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(find.text('Dyslexia spacing'));
      expect(changed?.dyslexiaFriendly, isTrue);
      await tester.tap(find.textContaining('Width:'));
      expect(changed?.width, ReaderWidth.wide);
    });

    testWidgets('voice picker lists network voices and selects', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'coach_seen_reader_v1': true});
      const channel = MethodChannel('org.oxide.browser/platform');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'ttsVoices') {
          return {
            'ok': true,
            'voices': [
              {'name': 'en-local', 'locale': 'en-US', 'network': false},
              {'name': 'en-cloud', 'locale': 'en-GB', 'network': true},
            ],
          };
        }
        return {'ok': true};
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      ReaderPrefs? changed;
      await tester.pumpWidget(_reader(const ReaderPrefs(), (p) => changed = p));
      await tester.pump();
      await tester.tap(find.text('Voice'));
      await tester.pumpAndSettle();
      expect(find.text('en-local'), findsOneWidget);
      expect(find.textContaining('network voice'), findsOneWidget);
      await tester.tap(find.text('en-local'));
      await tester.pumpAndSettle();
      expect(changed?.ttsVoiceName, 'en-local');
    });
  });

  group('downloads queue', () {
    final jobs = <Map<String, dynamic>>[
      {'id': 1, 'status': 'paused', 'downloaded': 50, 'total': 100},
      {'id': 2, 'status': 'pending', 'downloaded': 0, 'total': -1},
      {'id': 3, 'status': 'running', 'downloaded': 25, 'total': 100},
      {'id': 4, 'status': 'waiting_wifi', 'downloaded': 0, 'total': 10},
      {'id': 5, 'status': 'failed', 'downloaded': 0, 'total': 10},
    ];

    test('summary buckets, label and aggregate progress', () {
      final q = downloadQueueSummary(jobs);
      expect(q.running, 1);
      expect(q.queued, 2);
      expect(q.paused, 1);
      expect(q.attention, 1);
      expect(q.label, contains('1 downloading'));
      expect(q.label, contains('2 queued'));
      expect(q.progress, closeTo(75 / 200, 0.001));
    });

    test('order is running, queued, paused, attention; positions', () {
      expect(
        [for (final j in sortDownloadQueue(jobs)) j['id']],
        [3, 2, 4, 1, 5],
      );
      expect(downloadQueuePosition(jobs, 2), 1);
      expect(downloadQueuePosition(jobs, 4), 2);
      expect(downloadQueuePosition(jobs, 3), isNull);
    });
  });

  group('coach marks', () {
    testWidgets('shows once, Next advances, Done persists', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                CoachMarkOverlay(surface: 'home', steps: kHomeCoachSteps),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Shield stats'), findsOneWidget);
      await tester.tap(find.text('Next'));
      await tester.pump();
      expect(find.text('Speed Dial'), findsOneWidget);
      await tester.tap(find.text('Skip'));
      await tester.pump();
      expect(find.text('Speed Dial'), findsNothing);
      expect(await CoachMarks.seen('home'), isTrue);
    });

    testWidgets('seen surface never shows', (tester) async {
      SharedPreferences.setMockInitialValues({'coach_seen_reader_v1': true});
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                CoachMarkOverlay(surface: 'reader', steps: kReaderCoachSteps),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('coach-reader')), findsNothing);
    });

    testWidgets('golden: home coach card', (tester) async {
      tester.view.physicalSize = const Size(390, 320);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            backgroundColor: OxideColors.bgCanvas,
            body: const Stack(
              children: [
                CoachMarkOverlay(
                  surface: 'home',
                  steps: kHomeCoachSteps,
                  bottomInset: 24,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('goldens/batch_c_coach.png'),
      );
    });
  });

  group('settings deep-link highlight', () {
    testWidgets('target row is lit, others are not', (tester) async {
      SettingsHighlight.set('Home wallpaper');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                ActionRow(title: 'Glass', subtitle: 'Subtle', onTap: () {}),
                ActionRow(
                  title: 'Home wallpaper',
                  subtitle: 'None',
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      final containers = tester
          .widgetList<AnimatedContainer>(find.byType(AnimatedContainer))
          .toList();
      final lit = containers.where(
        (c) =>
            (c.decoration as BoxDecoration?)?.color == OxideColors.accentTint,
      );
      expect(lit, hasLength(1));
      // clear() also cancels the 6 s safety timer; poking target.value
      // directly would leave it pending past the end of the test.
      SettingsHighlight.clear();
      expect(SettingsHighlight.target.value, isNull);
    });
  });

  group('icon audit + GitHub dial', () {
    test('dark-glyph hosts get a light backdrop', () {
      expect(siteIconNeedsLightBackdrop('github.com'), isTrue);
      expect(siteIconNeedsLightBackdrop('www.github.com'), isTrue);
      expect(siteIconNeedsLightBackdrop('en.wikipedia.org'), isTrue);
      expect(siteIconNeedsLightBackdrop('duckduckgo.com'), isFalse);
      expect(siteIconNeedsLightBackdrop('notgithub.com'), isFalse);
    });

    test('lib uses one icon set at legible sizes', () {
      // Stroke audit: Lucide glyphs below 12dp lose their stroke on
      // high-density screens, and Material Icons would mix stroke weights.
      final small = RegExp(r"OxideIcon\('[^']+', size: (?:[0-9]|1[01])\b");
      // Word boundary so EngineIcons./LucideIcons. (our own sets) do not
      // false-positive; only the Material Icons class is banned.
      final materialIcons = RegExp(r'\bIcons\.');
      for (final f
          in Directory('lib')
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.dart'))) {
        final src = f.readAsStringSync();
        expect(small.hasMatch(src), isFalse, reason: '${f.path} small icon');
        expect(
          materialIcons.hasMatch(src),
          isFalse,
          reason: '${f.path} uses Material Icons',
        );
      }
    });
  });
}
