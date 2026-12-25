// Inactive items page (25 Dec 2026): Chrome-style separate screen
// opened from the tab grid's inactive card / grid button, grouping
// inactive tabs into coloured group cards plus single-tab cards,
// with a full-width Close all. Also pins the grid dock Burn flame
// to the accent colour (it rendered black with no explicit colour).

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
import 'package:oxide_browser/services/favicon_store.dart';
import 'package:oxide_browser/services/thumbnail_store.dart';
import 'package:oxide_browser/state/browser_provider.dart';
import 'package:oxide_browser/state/settings_provider.dart';
import 'package:oxide_browser/theme/oxide_colors.dart';
import 'package:oxide_browser/widgets/oxide_icon.dart';

TabModel _tab(
  String id, {
  required String title,
  required String url,
  required DateTime lastActiveAt,
  String? groupId,
}) {
  return TabModel(
    id: id,
    title: title,
    url: url,
    displayHost: Uri.tryParse(url)?.host ?? url,
    kind: TabKind.standard,
    lastActiveAt: lastActiveAt,
    groupId: groupId,
  );
}

/// A real PNG standing in for a cached favicon: coloured tile + letter.
Future<Uint8List> _faviconPng(Color bg, String letter) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 64, 64), Paint()..color = bg);
  final painter = TextPainter(
    text: TextSpan(
      text: letter,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 40,
        fontWeight: FontWeight.w700,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  painter.paint(
    canvas,
    Offset((64 - painter.width) / 2, (64 - painter.height) / 2),
  );
  final image = await recorder.endRecording().toImage(64, 64);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

/// A real PNG standing in for a cached page thumbnail: pale page,
/// coloured header band and text lines.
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'burn_on_exit': false,
    });
    FaviconStore.resetForTest();
    ThumbnailStore.clearAll();
  });

  Future<BrowserNotifier> pumpGrid(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    final notifier = BrowserNotifier();
    final gid = notifier.createGroup('Research', kTabGroupColors[1])!;
    final now = DateTime.now();
    var index = 1;
    void add(
      String id,
      String title,
      String url,
      int daysAgo, {
      String? groupId,
    }) {
      notifier.restoreTab(
        _tab(
          id,
          title: title,
          url: url,
          lastActiveAt: now.subtract(Duration(days: daysAgo)),
          groupId: groupId,
        ),
        index++,
      );
    }

    add(
      'g1',
      'Drive — Shared files',
      'https://drive.google.com/',
      34,
      groupId: gid,
    );
    add(
      'g2',
      'GitHub — Oxide',
      'https://github.com/orindevs',
      30,
      groupId: gid,
    );
    add('g3', 'Docs — Notes', 'https://docs.google.com/', 27, groupId: gid);
    add('s1', 'Old research notes', 'https://example.com/notes', 34);
    add('s2', 'Train timetable', 'https://example.com/trains', 27);
    // PNG generation needs the real async zone (engine futures do
    // not complete under the fake-async test clock).
    await tester.runAsync(() async {
      // Cached favicons (disk cache) + cached thumbnails, as a real
      // inactive tab would have from when it was last visited. The
      // tabs themselves carry no live favicon (restored session).
      await FaviconStore.put(
        'drive.google.com',
        await _faviconPng(const Color(0xFF1FA463), 'D'),
      );
      await FaviconStore.put(
        'github.com',
        await _faviconPng(const Color(0xFF24292F), 'G'),
      );
      await FaviconStore.put(
        'docs.google.com',
        await _faviconPng(const Color(0xFF4285F4), 'D'),
      );
      await FaviconStore.put(
        'example.com',
        await _faviconPng(const Color(0xFFF5A524), 'E'),
      );
      ThumbnailStore.seedForTest(
        'g1',
        await _thumbnailPng(const Color(0xFF1FA463)),
      );
      ThumbnailStore.seedForTest(
        'g2',
        await _thumbnailPng(const Color(0xFF24292F)),
      );
      ThumbnailStore.seedForTest(
        'g3',
        await _thumbnailPng(const Color(0xFF4285F4)),
      );
      ThumbnailStore.seedForTest(
        's1',
        await _thumbnailPng(const Color(0xFF8A5A2B)),
      );
      ThumbnailStore.seedForTest(
        's2',
        await _thumbnailPng(const Color(0xFF31597F)),
      );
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
    return notifier;
  }

  testWidgets('dock Burn flame follows the accent, never black', (
    tester,
  ) async {
    await pumpGrid(tester);
    final flames = tester
        .widgetList<OxideIcon>(find.byType(OxideIcon))
        .where((i) => i.name == 'burn_flame')
        .toList();
    expect(flames, isNotEmpty);
    for (final flame in flames) {
      expect(flame.color, OxideColors.accentPrimary);
    }
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('inactive card opens the separate Chrome-style page', (
    tester,
  ) async {
    final notifier = await pumpGrid(tester);
    expect(find.text('(5) inactive items'), findsOneWidget);
    expect(find.text('Unused or duplicate tabs and groups'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('inactive-items-card')));
    await tester.pumpAndSettle();

    expect(find.text('5 inactive items'), findsOneWidget);
    expect(find.text('3 tabs'), findsOneWidget);
    expect(find.text('Old research notes'), findsWidgets);
    expect(find.byKey(const ValueKey('inactive-close-all')), findsOneWidget);
    // Cached thumbnails fill the previews and cached favicons show
    // instead of the globe (tabs carry no live favicon here).
    for (final id in ['g1', 'g2', 'g3', 's1', 's2']) {
      expect(
        find.byKey(ValueKey('inactive-thumbnail-$id')),
        findsOneWidget,
        reason: 'cached thumbnail for $id',
      );
    }
    final globes = tester
        .widgetList<OxideIcon>(find.byType(OxideIcon))
        .where((i) => i.name == 'globe')
        .length;
    expect(globes, 0, reason: 'cached favicons replace the globe');
    expect(find.text('Close all'), findsOneWidget);

    // Let the cached favicon/thumbnail PNGs actually decode (engine
    // work) so the golden shows them, not black tiles.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pump();
    await expectLater(
      find.byType(Scaffold).last,
      matchesGoldenFile('goldens/inactive_items_page.png'),
    );

    // Close all empties the page (Undo toast expires after).
    await tester.tap(find.byKey(const ValueKey('inactive-close-all')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('0 inactive items'), findsOneWidget);
    expect(
      notifier.state.tabs.where((t) => t.id != 'initial').length,
      lessThan(5),
    );
    await tester.pump(const Duration(seconds: 5));
  });
}
