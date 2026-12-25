// Chrome-style tab groups (25 Dec 2026): the grid group card is a
// colour-dot header over a 2x2 preview grid ("+N" past four), and
// tapping it opens a separate group page — not the old sheet whose
// text rendered with Flutter's yellow double-underline because the
// overlay route had no Material ancestor.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:oxide_browser/models/settings_model.dart';
import 'package:oxide_browser/models/tab_group.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/screens/tab_grid_screen.dart';
import 'package:oxide_browser/services/favicon_fetcher.dart';
import 'package:oxide_browser/services/favicon_store.dart';
import 'package:oxide_browser/services/thumbnail_store.dart';
import 'package:oxide_browser/widgets/tab_icon.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';

Future<Uint8List> _thumbnailPng(Color accent) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 240, 300),
    Paint()..color = const Color(0xFFF2F0EB),
  );
  canvas.drawRect(const Rect.fromLTWH(0, 0, 240, 44), Paint()..color = accent);
  final line = Paint()..color = const Color(0xFFB9B4AA);
  for (var i = 0; i < 7; i++) {
    canvas.drawRect(
      Rect.fromLTWH(18, 66.0 + i * 30, i.isEven ? 204 : 150, 11),
      line,
    );
  }
  final image = await recorder.endRecording().toImage(240, 300);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

Future<Uint8List> _faviconPng(Color bg, String letter) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(0, 0, 64, 64),
      const Radius.circular(14),
    ),
    Paint()..color = bg,
  );
  final tp = TextPainter(
    text: TextSpan(
      text: letter,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 38,
        fontWeight: FontWeight.w800,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, Offset((64 - tp.width) / 2, (64 - tp.height) / 2));
  final image = await recorder.endRecording().toImage(64, 64);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'burn_on_exit': false,
    });
    ThumbnailStore.clearAll();
    FaviconStore.resetForTest();
    FaviconFetcher.resetForTest();
  });

  testWidgets('group card is 2x2 and opens the separate group page', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final notifier = BrowserNotifier();
    final gid = notifier.createGroup('Group 1', kTabGroupColors.first)!;
    final now = DateTime.now();
    final sites = <(String, String, Color)>[
      (
        'Medium articles - Google Search',
        'https://www.google.com/',
        Colors.blue,
      ),
      ('GitHub — Oxide', 'https://github.com/orindevs', Colors.black87),
      ('Docs — Notes', 'https://docs.google.com/', Colors.green),
      ('Drive — Shared files', 'https://drive.google.com/', Colors.teal),
      ('Example', 'https://example.com/', Colors.deepOrange),
    ];
    for (var i = 0; i < sites.length; i++) {
      notifier.restoreTab(
        TabModel(
          id: 'g${i + 1}',
          title: sites[i].$1,
          url: sites[i].$2,
          displayHost: Uri.parse(sites[i].$2).host,
          kind: TabKind.standard,
          lastActiveAt: now,
          groupId: gid,
        ),
        i + 1,
      );
    }
    await tester.runAsync(() async {
      for (var i = 0; i < sites.length; i++) {
        ThumbnailStore.seedForTest(
          'g${i + 1}',
          await _thumbnailPng(sites[i].$3),
        );
        // Cached website favicons: every tab shows its site's icon,
        // never a globe.
        await FaviconStore.put(
          Uri.parse(sites[i].$2).host,
          await _faviconPng(sites[i].$3, sites[i].$1.characters.first),
        );
      }
    });
    final settings = SettingsNotifier()..setTabLayout(TabLayout.grid2);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          browserProvider.overrideWith((ref) => notifier),
          settingsProvider.overrideWith((ref) => settings),
        ],
        child: MaterialApp(
          home: TabGridScreen(
            onClose: () {},
            onOpenSettings: () {},
            onBurn: () {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // 2x2 previews: three member tiles + the "+2" overflow tile.
    expect(find.byKey(ValueKey('group-card-$gid')), findsOneWidget);
    for (final id in ['g1', 'g2', 'g3']) {
      expect(find.byKey(ValueKey('group-preview-$id')), findsOneWidget);
    }
    expect(
      find.byKey(const ValueKey('group-preview-overflow')),
      findsOneWidget,
    );
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('5 tabs'), findsOneWidget);

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pump();
    // Group previews carry cached favicons (images), no letter/globe fallback.
    expect(find.byKey(const ValueKey('site-letter-fallback')), findsNothing);
    await expectLater(
      find.byType(TabGridScreen),
      matchesGoldenFile('goldens/tab_group_card_2x2.png'),
    );

    // Tap opens the separate group page, Chrome-style.
    await tester.tap(find.byKey(ValueKey('group-card-$gid')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-page-title')), findsOneWidget);
    expect(find.text('Group 1'), findsOneWidget);
    expect(find.text('5 tabs'), findsOneWidget);
    expect(find.text('Medium articles - Google Search'), findsOneWidget);
    // No yellow underline: the page text sits under a Material and
    // carries no underline decoration.
    final title = tester.widget<Text>(
      find.byKey(const ValueKey('group-page-title')),
    );
    expect(title.style?.decoration, isNot(TextDecoration.underline));
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('group-page-title')),
        matching: find.byType(Material),
      ),
      findsWidgets,
    );
    // The old sheet copy is gone from the page.
    expect(
      find.text('Drag a tab here to take it out of the group'),
      findsNothing,
    );

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pump();
    await expectLater(
      find.byType(Scaffold).last,
      matchesGoldenFile('goldens/tab_group_page.png'),
    );

    // Overflow carries the group actions.
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    expect(find.text('Edit group'), findsOneWidget);
    expect(find.text('Bookmark all tabs in group'), findsOneWidget);
    expect(find.text('Close all tabs in group'), findsOneWidget);
    expect(find.text('Delete group'), findsOneWidget);
    await tester.tapAt(const Offset(20, 400));
    await tester.pumpAndSettle();

    // Back returns to the grid.
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('group-card-$gid')), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('standard tab fetches+caches favicon on miss, private never', (
    tester,
  ) async {
    final fetched = <Uri>[];
    FaviconFetcher.allowed = true;
    FaviconFetcher.fetcher = (uri) async {
      fetched.add(uri);
      return _faviconPng(Colors.deepOrange, 'E');
    };
    TabModel tab(String id, TabKind kind) => TabModel(
      id: id,
      title: 'Example',
      url: 'https://example.com/page',
      displayHost: 'example.com',
      kind: kind,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              TabIcon(
                tab: tab('a', TabKind.standard),
                size: 24,
                color: Colors.white,
              ),
              TabIcon(
                tab: tab('b', TabKind.privateTab),
                size: 24,
                color: Colors.white,
              ),
            ],
          ),
        ),
      ),
    );
    // Letter chip while fetching, never a globe.
    expect(find.byKey(const ValueKey('site-letter-fallback')), findsOneWidget);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(fetched, isNotEmpty);
    expect(FaviconStore.forHost('example.com'), isNotNull);
    expect(find.byKey(const ValueKey('site-letter-fallback')), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });
}
