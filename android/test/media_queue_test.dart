import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/screens/home_screen.dart';
import 'package:oxide_browser/screens/p2_screens.dart';
import 'package:oxide_browser/services/home_customization.dart';
import 'package:oxide_browser/services/home_wallpaper.dart';
import 'package:oxide_browser/services/home_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 22 Dec 2026: Home's Now Playing queue button opened the tab grid.
/// It now opens the Media Queue: the live session with controls on
/// top, then the saved playlist. Evidence golden:
///   TZ=Asia/Dubai flutter test test/media_queue_test.dart --update-goldens
/// writes docs/evidence/home-media-queue.png (seeded playlist below is
/// test data; the app shows only the user's real saved media).

const _platform = MethodChannel('org.oxide.browser/platform');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    HomeWallpaper.resetForTest();
    HomeCustomization.resetForTest();
    SharedPreferences.setMockInitialValues({
      'coach_seen_home_v1': true,
      'media_playlist_v1': jsonEncode([
        {'title': 'Saved track', 'url': 'https://example.com/saved-track.mp3'},
      ]),
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_platform, (call) async => {'ok': true});
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_platform, null);
  });

  testWidgets('queue button opens Media Queue, not the tab grid', (
    tester,
  ) async {
    var tabGridOpens = 0;
    final c = ProviderContainer();
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(824, 1830);
    tester.view.devicePixelRatio = 2;
    tester.view.padding = const FakeViewPadding(top: 56);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            brightness: Brightness.dark,
            fontFamily: 'GoogleSansFlex',
            colorScheme: const ColorScheme.dark(
              primary: Color(0xFFFF6B2B),
              secondary: Color(0xFFFF6B2B),
            ),
          ),
          home: Scaffold(
            backgroundColor: const Color(0xFF0D0A0A),
            body: HomeScreen(
              onOpenSettings: () {},
              onOpenTabGrid: () => tabGridOpens++,
              onBurn: () {},
              onOpenUrl: (_) {},
              onSearch: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final queueButton = find.bySemanticsLabel('Open media queue');
    expect(queueButton, findsOneWidget);
    await tester.ensureVisible(queueButton);
    await tester.pump();
    await tester.tap(queueButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump(const Duration(milliseconds: 100));

    expect(tabGridOpens, 0, reason: 'queue button must not open tab grid');
    expect(find.text('Media Queue'), findsOneWidget);
    expect(find.text('NOW PLAYING'), findsOneWidget);
    // Honest empty session (mock platform reports no media), and the
    // saved playlist underneath it.
    expect(find.text('Nothing playing'), findsWidgets);
    expect(find.text('SAVED MEDIA'), findsOneWidget);
    expect(find.text('Saved track'), findsOneWidget);

    if (autoUpdateGoldenFiles) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('../docs/evidence/home-media-queue.png'),
      );
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('queue shows live session and controls fire', (tester) async {
    var playPause = 0, next = 0, prev = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData.dark(),
          home: MediaPlaylistScreen(
            onOpen: (_) {},
            nowPlaying: const HomeMediaData(
              hasMedia: true,
              title: 'Queue title',
              artist: 'Queue artist',
              host: 'youtube.com',
              playing: true,
              positionMs: 65000,
              durationMs: 260000,
            ),
            onMediaPlayPause: () => playPause++,
            onMediaNext: () => next++,
            onMediaPrevious: () => prev++,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Media Queue'), findsOneWidget);
    expect(find.text('Queue title'), findsOneWidget);
    expect(find.textContaining('youtube.com'), findsOneWidget);
    expect(find.textContaining('Playing'), findsOneWidget);
    expect(find.text('1:05 / 4:20'), findsOneWidget);
    expect(find.text('Saved track'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('Pause'));
    await tester.tap(find.bySemanticsLabel('Next track'));
    await tester.tap(find.bySemanticsLabel('Previous track'));
    expect(playPause, 1);
    expect(next, 1);
    expect(prev, 1);
    // Let the queue's post-control refresh timer fire before disposal.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('plain playlist from Settings keeps its title', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData.dark(),
          home: MediaPlaylistScreen(onOpen: (_) {}),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Media Playlist'), findsOneWidget);
    expect(find.text('Media Queue'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
