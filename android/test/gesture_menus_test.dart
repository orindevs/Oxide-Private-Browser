import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oxide_browser/models/tab_model.dart';
import 'package:oxide_browser/services/page_context.dart';
import 'package:oxide_browser/widgets/address_bar_menu.dart';
import 'package:oxide_browser/widgets/page_context_sheet.dart';

/// Browser gestures vs Chrome/Brave/Firefox/Opera: address-bar long-press,
/// follow-finger tab-grid pull, two-finger history swipe, media long-press,
/// plus pins for the gestures that already existed (pull-to-refresh toggle,
/// address-bar tab swipe, tab swipe-to-close with Undo, edge history).
void main() {
  group('address-bar long-press actions', () {
    test('full menu on a web page with clipboard text', () {
      expect(
        addressActionsFor(
          hasPage: true,
          extensionPage: false,
          hasClipboard: true,
        ),
        [
          AddressAction.copyUrl,
          AddressAction.copyCleanLink,
          AddressAction.pasteAndGo,
          AddressAction.paste,
          AddressAction.share,
          AddressAction.editUrl,
        ],
      );
    });

    test('no paste rows when the clipboard is empty', () {
      final actions = addressActionsFor(
        hasPage: true,
        extensionPage: false,
        hasClipboard: false,
      );
      expect(actions, isNot(contains(AddressAction.pasteAndGo)));
      expect(actions, isNot(contains(AddressAction.paste)));
    });

    test('extension page hides clean-link and share, keeps copy/edit', () {
      final actions = addressActionsFor(
        hasPage: true,
        extensionPage: true,
        hasClipboard: false,
      );
      expect(actions, [AddressAction.copyUrl, AddressAction.editUrl]);
    });

    test('new-tab page only offers paste', () {
      expect(
        addressActionsFor(
          hasPage: false,
          extensionPage: false,
          hasClipboard: true,
        ),
        [AddressAction.pasteAndGo, AddressAction.paste],
      );
      expect(
        addressActionsFor(
          hasPage: false,
          extensionPage: false,
          hasClipboard: false,
        ),
        isEmpty,
      );
    });

    testWidgets('sheet shows rows and runs the tapped action', (tester) async {
      AddressAction? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAddressBarMenu(
                  context,
                  url: 'https://example.com/page',
                  actions: addressActionsFor(
                    hasPage: true,
                    extensionPage: false,
                    hasClipboard: true,
                  ),
                  onAction: (a) => picked = a,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('https://example.com/page'), findsOneWidget);
      expect(find.text('Copy Clean Link'), findsOneWidget);
      await tester.tap(find.text('Paste and Go'));
      await tester.pumpAndSettle();
      expect(picked, AddressAction.pasteAndGo);
    });
  });

  group('follow-finger tab-grid pull', () {
    test('pill tracks the finger 1:1, then rubber-bands', () {
      expect(GridPull.visualOffset(40, atBottom: false), 40);
      expect(GridPull.visualOffset(72, atBottom: false), 72);
      expect(GridPull.visualOffset(172, atBottom: false), 96); // capped
      expect(GridPull.visualOffset(-50, atBottom: false), -10); // away
    });

    test('bottom bar mirrors: up opens, drawn upward', () {
      expect(GridPull.visualOffset(-40, atBottom: true), -40);
      expect(GridPull.toward(-40, atBottom: true), 40);
      expect(GridPull.pastCommit(-56, atBottom: true), isTrue);
      expect(GridPull.pastCommit(56, atBottom: true), isFalse);
    });

    test('commit distance', () {
      expect(GridPull.pastCommit(55, atBottom: false), isFalse);
      expect(GridPull.pastCommit(56, atBottom: false), isTrue);
    });
  });

  group('two-finger history swipe', () {
    TwoFingerSwipeTracker tracker() {
      final t = TwoFingerSwipeTracker();
      t.down(1, const Offset(100, 20));
      t.down(2, const Offset(160, 20));
      return t;
    }

    test('right swipe goes back, once', () {
      final t = tracker();
      expect(t.move(1, const Offset(180, 24)), isNull); // one finger only
      expect(t.move(2, const Offset(240, 24)), HistoryGesture.back);
      expect(t.move(2, const Offset(300, 24)), isNull); // already fired
      expect(t.up(1), isTrue); // multi-touch: suppress double-tap
      expect(t.up(2), isTrue);
    });

    test('left swipe goes forward', () {
      final t = tracker();
      t.move(1, const Offset(20, 20));
      expect(t.move(2, const Offset(80, 20)), HistoryGesture.forward);
    });

    test('pinch and vertical drags never fire', () {
      final pinch = tracker();
      pinch.move(1, const Offset(20, 20));
      expect(pinch.move(2, const Offset(240, 20)), isNull);
      final vertical = tracker();
      vertical.move(1, const Offset(180, 120));
      expect(vertical.move(2, const Offset(240, 120)), isNull);
    });

    test('single finger is not multi-touch', () {
      final t = TwoFingerSwipeTracker();
      t.down(1, Offset.zero);
      expect(t.active, isFalse);
      expect(t.up(1), isFalse);
    });
  });

  group('media long-press (video/audio)', () {
    test('actions mirror image rules', () {
      expect(
        pageActionsFor(
          TabKind.standard,
          hasLink: false,
          hasImage: false,
          hasMedia: true,
        ),
        [
          PageAction.openMediaNewTab,
          PageAction.saveMedia,
          PageAction.shareMedia,
        ],
      );
      final priv = pageActionsFor(
        TabKind.privateTab,
        hasLink: false,
        hasImage: false,
        hasMedia: true,
      );
      expect(priv, isNot(contains(PageAction.saveMedia)));
      final ext = pageActionsFor(
        TabKind.standard,
        hasLink: false,
        hasImage: false,
        hasMedia: true,
        extensionPage: true,
      );
      expect(ext, isNot(contains(PageAction.shareMedia)));
    });

    test('target classification and empty-press guard', () {
      const video = PageContextTarget(
        srcUrl: 'https://example.com/v.mp4',
        type: PageContextType.video,
      );
      expect(video.hasMedia, isTrue);
      expect(video.hasActions, isTrue);
      expect(const PageContextTarget().hasActions, isFalse);
    });
  });

  group('existing gestures stay wired (verified, not rebuilt)', () {
    final browser = File('lib/screens/browser_screen.dart').readAsStringSync();
    final settings = File('lib/screens/settings_screen.dart')
        .readAsStringSync();
    final grid = File('lib/screens/tab_grid_screen.dart').readAsStringSync();

    test('pull-to-refresh toggle sits in the compact Gestures section', () {
      final gestures = settings.indexOf("GroupLabel('Gestures')");
      final pull = settings.indexOf("'Pull-to-Refresh Web Pages'");
      expect(gestures, greaterThan(0));
      expect(pull, greaterThan(gestures));
      expect(settings, contains('onChanged: n.setPullToRefresh'));
    });

    test('address-bar swipe switches tabs; long-press opens the menu', () {
      expect(browser, contains('onHorizontalDragUpdate'));
      expect(browser, contains('swipeToSwitchTabs'));
      expect(browser, contains('onLongPress: focused ? null'));
      expect(browser, contains('_showAddressMenu(tab)'));
    });

    test('tab swipe-to-close offers Undo', () {
      expect(grid, contains('SwipeDismiss('));
      expect(grid, contains("actionLabel: 'Undo'"));
    });

    test(
      'double-tap/pinch zoom is Gecko APZ, force-zoom rewrites viewport',
      () {
        final ext = File('lib/services/web_extensions.dart').readAsStringSync();
        expect(ext, contains('user-scalable'));
        expect(settings, contains('double-tap zoom'));
      },
    );
  });
}
