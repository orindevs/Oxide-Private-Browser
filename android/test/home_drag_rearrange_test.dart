// Made in Love with Pineapple 🍍
// © 2026 Orin Developers
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/services/home_customization.dart';
import 'package:oxide_browser/services/home_widgets.dart';
import 'package:oxide_browser/widgets/home_exact.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Drag handles on Home are opt-in (25 Dec 2026): the grip pills over
/// Weather / Now Playing / Focus looked cluttered, so Customize Home
/// gets a "Drag to rearrange" switch, off by default. Off = clean
/// cards, no grips, no reorderable list. On = grips appear.
///
/// Screenshots (real clock, so capture only under --update-goldens):
///   TZ=Asia/Dubai flutter test test/home_drag_rearrange_test.dart \
///     --update-goldens
/// writes docs/evidence/home-drag-off.png and home-drag-on.png.

Widget _home({required bool dragRearrange}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: ThemeData.dark(),
  home: Scaffold(
    body: Stack(
      fit: StackFit.expand,
      children: [
        const HomeExactWallpaper(),
        SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
            child: HomeExactView(
              shortcuts: const [
                HomeShortcut(
                  title: 'YouTube',
                  url: 'https://youtube.com',
                  initial: 'Y',
                  color: Colors.red,
                ),
                HomeShortcut(
                  title: 'GitHub',
                  url: 'https://github.com',
                  initial: 'G',
                  color: Colors.white,
                ),
                HomeShortcut(
                  title: 'X',
                  url: 'https://x.com',
                  initial: 'X',
                  color: Colors.white,
                ),
                HomeShortcut(
                  title: 'Figma',
                  url: 'https://figma.com',
                  initial: 'F',
                  color: Colors.purple,
                ),
                HomeShortcut(
                  title: 'Reddit',
                  url: 'https://reddit.com',
                  initial: 'R',
                  color: Colors.orange,
                ),
                HomeShortcut(
                  title: 'Twitch',
                  url: 'https://twitch.tv',
                  initial: 'T',
                  color: Colors.deepPurple,
                ),
                HomeShortcut(
                  title: 'Notion',
                  url: 'https://notion.so',
                  initial: 'N',
                  color: Colors.white,
                ),
                HomeShortcut(
                  title: 'Linear',
                  url: 'https://linear.app',
                  initial: 'L',
                  color: Colors.indigo,
                ),
              ],
              profileName: null,
              weather: null,
              media: HomeMediaData.empty,
              focus: const HomeFocusData(
                running: false,
                todaySeconds: 0,
                goalMinutes: 180,
              ),
              dragRearrange: dragRearrange,
              onCustomize: () {},
              onSearchTap: () {},
              onShortcutTap: (_) {},
              onShortcutLongPress: (_) {},
              onAddShortcut: () {},
              onWeatherTap: () {},
              onWeatherLongPress: () {},
              onMediaPlayPause: () {},
              onMediaNext: () {},
              onMediaPrevious: () {},
              onMediaSeek: (_) {},
              onMediaQueue: () {},
              onFocusTap: () {},
              onFocusLongPress: () {},
            ),
          ),
        ),
      ],
    ),
  ),
);

Future<void> _pump(WidgetTester tester, {required bool drag}) async {
  tester.view.physicalSize = const Size(824, 2400);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_home(dragRearrange: drag));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 350)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HomeCustomization.resetForTest();
  });

  test(
    'drag rearrange is off by default and persists when turned on',
    () async {
      expect(HomeCustomization.state.value.dragRearrange, isFalse);
      await HomeCustomization.ensureLoaded();
      expect(HomeCustomization.state.value.dragRearrange, isFalse);
      await HomeCustomization.setDragRearrange(true);
      expect(HomeCustomization.state.value.dragRearrange, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('home_drag_rearrange_v1'), isTrue);
      // Other toggles keep the drag choice (record copy, not reset).
      await HomeCustomization.setShowFocus(false);
      expect(HomeCustomization.state.value.dragRearrange, isTrue);
    },
  );

  testWidgets('off: clean Home, no grips, no reorderable list', (tester) async {
    await _pump(tester, drag: false);
    expect(find.byType(ReorderableListView), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Drag to rearrange')), findsNothing);
    expect(find.text('Weather is off'), findsOneWidget);
    expect(find.text('Nothing playing'), findsOneWidget);
    expect(find.text('Start a focus session'), findsOneWidget);
    if (autoUpdateGoldenFiles) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-drag-off.png'),
      );
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on: grip handles appear on every section', (tester) async {
    await _pump(tester, drag: true);
    expect(find.byType(ReorderableListView), findsOneWidget);
    // Shortcuts + Weather + Now Playing + Focus.
    expect(
      find.bySemanticsLabel(RegExp('Drag to rearrange')),
      findsNWidgets(4),
    );
    if (autoUpdateGoldenFiles) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-drag-on.png'),
      );
    }
    await tester.pumpWidget(const SizedBox());
  });
}
